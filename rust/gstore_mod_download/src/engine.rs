//! 分段传输引擎：探测 → 切段 → 多连接并发 → 续传 → 合并 → 校验 → 原子落盘。
//!
//! 相对既有 Dart 引擎（`dio_download_engine.dart`）补齐的工业能力：
//! - **服务器一致性校验**：续传前比对 ETag/Last-Modified/总长，不一致则整体重下
//!   （否则会把两个版本的文件拼在一起——静默损坏，比失败更糟）
//! - **分段级重试 + 指数退避 + 抖动**：单段失败不影响其它段
//! - **分段各自落盘 `.part{i}`**：续传的最小单位，不必重下已完成的段
//! - **磁盘空间预检**：开工前判断可用空间，避免跑到一半失败
//! - **合并期单遍算 sha256 + 原子 rename**：最终文件不会出现"半个 APK"
//! - **进度节流上报**：独立 ticker 采样，而不是每个 chunk 都跨 FFI

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::{Duration, Instant};

use reqwest::header::{
    ACCEPT_ENCODING, ACCEPT_RANGES, CONTENT_LENGTH, CONTENT_RANGE, ETAG, LAST_MODIFIED, RANGE,
};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};
use tokio::task::JoinSet;

use crate::model::{FailKind, Segment, ServerMeta};

/// 取消检测的轮询间隔：所有 sleep/等待都用它切片，保证取消耗时远小于网络超时。
const CANCEL_POLL: Duration = Duration::from_millis(20);
/// 磁盘峰值预留余量（元数据/对齐/合并期临时占用）
const DISK_MARGIN: u64 = 16 << 20;
/// 合理最大文件长度保护（1 PiB，超过视为异常响应/参数）
const MAX_TOTAL_BYTES: u64 = 1 << 50;

/// 单段最小长度：太小会让连接开销吃掉收益（工业下载器通用做法）
const MIN_SEGMENT_SIZE: u64 = 1 << 20; // 1 MiB
/// 默认并发连接数（分段数上限）
pub const DEFAULT_CONNECTIONS: u32 = 4;
/// 单段最大重试次数
pub const DEFAULT_MAX_RETRIES: u32 = 4;
/// 读超时（连接由 client 统一配置）
const READ_TIMEOUT: Duration = Duration::from_secs(30);
/// 进度采样周期：合并上报，避免跨 FFI 风暴
/// 本段进度写回共享快照的步长（避免每个 chunk 都加锁）
const SEG_REPORT_STEP: u64 = 256 * 1024;

const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);
/// 速率采样窗口：与既有 Dart 侧一致（3s 滚动窗口）
pub const SPEED_WINDOW: Duration = Duration::from_secs(3);

/// 探测结果：决定能否分段、总长、一致性指纹。
#[derive(Debug, Clone, Default)]
pub struct Probe {
    pub supports_range: bool,
    pub total: Option<u64>,
    pub meta: ServerMeta,
}

/// 进度回调（由调用方桥接到 C ABI 的 `emit_event`）。
pub trait ProgressSink: Send + Sync {
    /// `segments` 为 `Some` 时表示分段快照需要下发（分段完成状态变化时）。
    fn on_progress(&self, received: u64, total: u64, segments: Option<Vec<Segment>>);
    /// 带速率/ETA 的进度。默认退化为 `on_progress`，既有实现无需改动。
    fn on_progress_ex(
        &self,
        received: u64,
        total: u64,
        segments: Option<Vec<Segment>>,
        _speed_bps: u64,
        _eta_sec: Option<u64>,
    ) {
        self.on_progress(received, total, segments);
    }
    /// 状态流转（connecting → downloading 等）。
    fn on_status(&self, _status: crate::model::TaskStatus) {}
}

/// 速率采样：滚动窗口内取首尾差值算平均速率。
///
/// 用窗口平均而不是"上次 tick 到现在"的瞬时差值——分段并发下瞬时值抖动极大，
/// 面板上会看到速度乱跳。ETA 由 `(total - received) / speed` 得出。
pub struct SpeedSampler {
    window: Duration,
    samples: std::collections::VecDeque<(std::time::Instant, u64)>,
}

impl SpeedSampler {
    pub fn new(window: Duration) -> Self {
        Self {
            window,
            samples: std::collections::VecDeque::new(),
        }
    }

    pub fn sample(&mut self, received: u64, total: u64) -> (u64, Option<u64>) {
        self.sample_at(std::time::Instant::now(), received, total)
    }

    /// 显式时间版本（便于确定性测试）。
    pub fn sample_at(
        &mut self,
        now: std::time::Instant,
        received: u64,
        total: u64,
    ) -> (u64, Option<u64>) {
        self.samples.push_back((now, received));
        // 至少保留两个样本，否则算不出区间速率
        while self.samples.len() > 2 {
            let (t0, _) = self.samples[0];
            if now.saturating_duration_since(t0) > self.window {
                self.samples.pop_front();
            } else {
                break;
            }
        }
        let Some(&(t0, b0)) = self.samples.front() else {
            return (0, None);
        };
        let dt = now.saturating_duration_since(t0).as_secs_f64();
        if dt < 0.05 {
            return (0, None); // 采样间隔过短，读数无意义
        }
        let speed = ((received.saturating_sub(b0)) as f64 / dt).max(0.0) as u64;
        let eta = if speed > 0 && total > received {
            Some(((total - received) as f64 / speed as f64) as u64)
        } else {
            None
        };
        (speed, eta)
    }
}

/// 实例级共享令牌桶限速器（跨任务、跨连接共享同一额度）。
///
/// 采用虚拟时间（leaky-bucket）预约：每次 `wait(bytes)` 预约 `bytes / limit`
/// 的传输时间并等待到该预约完成，因此：
/// - 首次请求也不会获得"免费突发"，测试与线上行为都稳定；
/// - 并发连接按预约顺序串行化，总吞吐不会超过实例上限；
/// - `set_limit` 会重置虚拟时间并提升 generation，使后续等待按新上限重新预约；
/// - 等待以 25ms 切片并在 `cancel` 置位时尽快返回 `false`。
pub struct SharedRateLimiter {
    state: StdMutex<LimiterState>,
}

#[derive(Debug)]
struct LimiterState {
    limit: Option<u64>,
    next_free: Instant,
    generation: u64,
}

impl std::fmt::Debug for SharedRateLimiter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let limit = self
            .state
            .lock()
            .map(|s| s.limit)
            .unwrap_or_else(|poisoned| poisoned.into_inner().limit);
        f.debug_struct("SharedRateLimiter")
            .field("limit_bps", &limit)
            .finish()
    }
}

fn normalize_limit(limit_bps: Option<u64>) -> Option<u64> {
    match limit_bps {
        Some(0) => None,
        other => other,
    }
}

impl SharedRateLimiter {
    pub fn new(limit_bps: Option<u64>) -> Self {
        Self {
            state: StdMutex::new(LimiterState {
                limit: normalize_limit(limit_bps),
                next_free: Instant::now(),
                generation: 0,
            }),
        }
    }

    /// 更新实例级上限（`None` 或 `Some(0)` = 不限速）。立即对后续 `wait` 生效。
    pub fn set_limit(&self, limit_bps: Option<u64>) {
        let mut st = self
            .state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        st.limit = normalize_limit(limit_bps);
        st.next_free = Instant::now();
        st.generation = st.generation.wrapping_add(1);
    }

    /// 等待 `bytes` 字节的传输额度。返回 `false` 表示等待期间被取消。
    pub async fn wait(&self, bytes: u64, cancel: &AtomicBool) -> bool {
        if bytes == 0 {
            return !cancel.load(Ordering::SeqCst);
        }
        if cancel.load(Ordering::SeqCst) {
            return false;
        }
        loop {
            let (delay, generation) = {
                let mut st = self
                    .state
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
                let limit = match st.limit {
                    Some(l) if l > 0 => l,
                    _ => return !cancel.load(Ordering::SeqCst),
                };
                let now = Instant::now();
                if st.next_free < now {
                    st.next_free = now;
                }
                let start = st.next_free;
                // 限制单次预约时长，避免异常大 bytes 造成 Instant 溢出；
                // 正常网络 chunk 远小于该值。
                let secs = (bytes as f64 / limit as f64).min(365.0 * 24.0 * 3600.0);
                let dur = Duration::from_secs_f64(secs);
                let end = start
                    .checked_add(dur)
                    .unwrap_or_else(|| start + Duration::from_secs(365 * 24 * 3600));
                st.next_free = end;
                (end.saturating_duration_since(now), st.generation)
            };
            if delay.is_zero() {
                return !cancel.load(Ordering::SeqCst);
            }
            let mut remaining = delay;
            loop {
                if cancel.load(Ordering::SeqCst) {
                    return false;
                }
                let generation_changed = {
                    let st = self
                        .state
                        .lock()
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                    st.generation != generation
                };
                if generation_changed {
                    // 限速上限被修改：重新按新上限预约（set_limit 已重置虚拟时间）。
                    break;
                }
                if remaining.is_zero() {
                    return !cancel.load(Ordering::SeqCst);
                }
                let step = remaining.min(CANCEL_POLL);
                if !cancellable_sleep(step, cancel).await {
                    return false;
                }
                remaining = remaining.saturating_sub(step);
            }
        }
    }
}

/// 轮询取消标志的可等待 future（供 `select!` 与共享限速等待使用）。
async fn wait_for_cancel(cancel: &AtomicBool) {
    loop {
        if cancel.load(Ordering::SeqCst) {
            return;
        }
        tokio::time::sleep(CANCEL_POLL).await;
    }
}

/// 可取消 sleep：返回 `false` 表示被取消。
async fn cancellable_sleep(duration: Duration, cancel: &AtomicBool) -> bool {
    if cancel.load(Ordering::SeqCst) {
        return false;
    }
    tokio::select! {
        _ = tokio::time::sleep(duration) => !cancel.load(Ordering::SeqCst),
        _ = wait_for_cancel(cancel) => false,
    }
}

/// 一次下载需要的全部输入。
#[derive(Debug, Clone)]
pub struct DownloadParams {
    pub url: String,
    /// 最终文件路径（合并后落这里）
    pub dest: String,
    pub headers: Vec<(String, String)>,
    pub connections: u32,
    pub expected_sha256: Option<String>,
    pub max_retries: u32,
    /// 每秒字节上限（None = 不限速）。作为任务内限速器时生效；
    /// 若调用方提供了 `shared_limiter`，则以其为准（实例级全局限速）。
    pub speed_limit_bps: Option<u64>,
    /// 实例级共享令牌桶（None = 按 `speed_limit_bps` 建任务内限速器）
    pub shared_limiter: Option<Arc<SharedRateLimiter>>,
    /// 已有分段（续传用；空 = 全新）
    pub segments: Vec<Segment>,
    /// 上次记录的服务端指纹（用于一致性校验）
    pub prev_meta: ServerMeta,
    /// 需要校验指纹（续传场景为 true）
    pub verify_server_consistency: bool,

    /// 调用方提供的共享分段容器（可选）。
    ///
    /// 提供时引擎直接复用它，调用方可在 run 结束后据此**落库**——
    /// 否则分段只存在于内存里，面板重新进入页面查询时看不到任何分段记录。
    pub segments_out: Option<Arc<tokio::sync::Mutex<Vec<Segment>>>>,
}

impl Default for DownloadParams {
    fn default() -> Self {
        Self {
            url: String::new(),
            dest: String::new(),
            headers: Vec::new(),
            connections: DEFAULT_CONNECTIONS,
            expected_sha256: None,
            max_retries: DEFAULT_MAX_RETRIES,
            speed_limit_bps: None,
            shared_limiter: None,
            segments: Vec::new(),
            prev_meta: ServerMeta::default(),
            verify_server_consistency: false,

            segments_out: None,
        }
    }
}

/// 终态结果。
#[derive(Debug)]
pub enum Outcome {
    Completed { total: u64, sha256: Option<String> },
    Cancelled,
    Failed { kind: FailKind, message: String },
}

/// 执行一次下载（阻塞到终态）。取消通过 `cancel` 协作式生效。
pub async fn run(
    client: &reqwest::Client,
    params: &DownloadParams,
    sink: Arc<dyn ProgressSink>,
    cancel: Arc<AtomicBool>,
) -> Outcome {
    if cancel.load(Ordering::SeqCst) {
        return Outcome::Cancelled;
    }

    // 1) 探测
    sink.on_status(crate::model::TaskStatus::Connecting);
    let probe = match probe(client, &params.url, &params.headers).await {
        Ok(p) => p,
        Err((k, m)) => return Outcome::Failed { kind: k, message: m },
    };
    if cancel.load(Ordering::SeqCst) {
        return Outcome::Cancelled;
    }

    // 2) 服务器一致性：指纹变了就不能续传（否则拼接出损坏文件）
    if params.verify_server_consistency && !params.segments.is_empty() {
        if server_changed(&params.prev_meta, &probe) {
            // 注意必须 await：漏掉清理会残留旧段拼接出脏文件
            let _ = cleanup_parts(&params.dest, &params.segments).await;
            return Outcome::Failed {
                kind: FailKind::ServerChanged,
                message: "服务端文件已变更，需要重新下载".into(),
            };
        }
    }

    // 限速器：有实例级共享限速器时优先使用，否则按任务内 speed_limit_bps 构建。
    let limiter: Arc<SharedRateLimiter> = match &params.shared_limiter {
        Some(shared) => shared.clone(),
        None => Arc::new(SharedRateLimiter::new(params.speed_limit_bps)),
    };

    // 3) 磁盘空间预检（峰值按 2x total + 余量；父目录不存在时向上找存在祖先）
    if let Some(total) = probe.total {
        if let Err((kind, message)) = check_disk_space(&params.dest, total) {
            return Outcome::Failed { kind, message };
        }
    }

    let Some(total) = probe.total else {
        // 未知总长：单连接按实际写入字节数收尾
        return run_unknown_total(client, params, sink, cancel, limiter).await;
    };

    if total == 0 {
        // 零字节文件：不伪造 1 字节分段，直接落空文件并计算 sha256
        sink.on_progress_ex(0, 0, Some(Vec::new()), 0, None);
        sink.on_status(crate::model::TaskStatus::Downloading);
        let _ = cleanup_parts(&params.dest, &params.segments).await;
        let _ = tokio::fs::remove_file(part_path(&params.dest, 0)).await;
        if let Some(shared) = params.segments_out.clone() {
            *shared.lock().await = Vec::new();
        }
        return match finalize(&params.dest, &[], params.expected_sha256.as_deref(), 0).await {
            Ok(sha) => Outcome::Completed { total: 0, sha256: sha },
            Err((k, m)) => Outcome::Failed { kind: k, message: m },
        };
    }

    // 4) 切段（不支持 Range → 单连接整文件）
    let can_segment = probe.supports_range && total > 0;
    let mut segments = if can_segment {
        if params.segments.is_empty() {
            plan_segments(total, params.connections)
        } else {
            params.segments.clone()
        }
    } else {
        vec![Segment {
            index: 0,
            start_byte: 0,
            end_byte: total.saturating_sub(1),
            received: 0,
            done: false,
        }]
    };

    // 分段计划上报一次：面板要展示"分了多少段"以及每段区间。
    sink.on_progress_ex(0, total, Some(segments.clone()), 0, None);
    sink.on_status(crate::model::TaskStatus::Downloading);

    // 5) 分段并发下载
    let seeded = seed_progress(&mut segments, &params.dest);
    let done_bytes: Arc<AtomicU64> = Arc::new(AtomicU64::new(seeded));
    let segments = match params.segments_out.clone() {
        Some(shared) => {
            *shared.lock().await = segments;
            shared
        }
        None => Arc::new(tokio::sync::Mutex::new(segments)),
    };

    let (ticker_stop, ticker) =
        spawn_ticker(sink.clone(), done_bytes.clone(), total, segments.clone());

    let is_segmented = {
        let g = segments.lock().await;
        g.len() > 1 || g.iter().any(|s| s.start_byte != 0 || s.len() != total)
    };

    let mut set: JoinSet<Result<(u32, u64), (FailKind, String)>> = JoinSet::new();
    let seg_count = {
        let g = segments.lock().await;
        g.len()
    };
    for idx in 0..seg_count {
        let seg = {
            let g = segments.lock().await;
            g[idx].clone()
        };
        if seg.done {
            continue;
        }
        let client = client.clone();
        let url = params.url.clone();
        let headers = params.headers.clone();
        let dest = params.dest.clone();
        let cancel = cancel.clone();
        let done_bytes = done_bytes.clone();
        let segs = segments.clone();
        let sink2 = sink.clone();
        let max_retries = params.max_retries;
        let limiter = limiter.clone();
        set.spawn(async move {
            let r = download_segment_with_retry(
                &client,
                &url,
                &headers,
                &dest,
                &seg,
                cancel,
                max_retries,
                &limiter,
                done_bytes.clone(),
                &segs,
                Some(total),
                is_segmented,
            )
            .await;
            match r {
                Ok(()) => {
                    let snapshot = {
                        let mut g = segs.lock().await;
                        if let Some(s) = g.iter_mut().find(|s| s.index == seg.index) {
                            s.received = s.len();
                            s.done = true;
                        }
                        Some(g.clone())
                    };
                    sink2.on_progress(done_bytes.load(Ordering::Relaxed), total, snapshot);
                    Ok((seg.index, seg.len()))
                }
                Err(e) => Err(e),
            }
        });
    }

    let mut first_err: Option<(FailKind, String)> = None;
    while let Some(joined) = set.join_next().await {
        match joined {
            Ok(Ok(_)) => {}
            Ok(Err(e)) => {
                if first_err.is_none() {
                    first_err = Some(e);
                }
                // 一段放弃 → 整体收敛，避免半成品（只 abort 内部任务，不污染调用方取消 token）
                set.abort_all();
                break;
            }
            Err(_) => {}
        }
    }

    ticker_stop.store(true, Ordering::SeqCst);
    ticker.abort();

    if cancel.load(Ordering::SeqCst) {
        return Outcome::Cancelled;
    }
    if let Some((kind, message)) = first_err {
        if kind == FailKind::Cancelled {
            return Outcome::Cancelled;
        }
        return Outcome::Failed { kind, message };
    }

    // 6) 合并 + 校验 + 原子落盘
    let final_segments = { segments.lock().await.clone() };
    match finalize(&params.dest, &final_segments, params.expected_sha256.as_deref(), total).await {
        Ok(sha) => Outcome::Completed { total, sha256: sha },
        Err((k, m)) => Outcome::Failed { kind: k, message: m },
    }
}

/// 启动独立进度 ticker（节流上报 + 分段快照仅在变化时下发）。
fn spawn_ticker(
    sink: Arc<dyn ProgressSink>,
    done_bytes: Arc<AtomicU64>,
    total: u64,
    segs: Arc<tokio::sync::Mutex<Vec<Segment>>>,
) -> (Arc<AtomicBool>, tokio::task::JoinHandle<()>) {
    let stop = Arc::new(AtomicBool::new(false));
    let stop2 = stop.clone();
    let handle = tokio::spawn(async move {
        let mut sampler = SpeedSampler::new(SPEED_WINDOW);
        let mut last_snapshot: Option<Vec<Segment>> = None;
        loop {
            if stop2.load(Ordering::SeqCst) {
                break;
            }
            tokio::time::sleep(PROGRESS_INTERVAL).await;
            let r = done_bytes.load(Ordering::Relaxed);
            let (speed, eta) = sampler.sample(r, total);
            let snap = {
                let g = segs.lock().await;
                g.clone()
            };
            let changed = last_snapshot.as_ref().map_or(true, |prev| {
                prev.len() != snap.len()
                    || prev
                        .iter()
                        .zip(snap.iter())
                        .any(|(a, b)| a.received != b.received || a.done != b.done)
            });
            let payload = if changed {
                last_snapshot = Some(snap.clone());
                Some(snap)
            } else {
                None
            };
            sink.on_progress_ex(r, total, payload, speed, eta);
        }
    });
    (stop, handle)
}

/// 未知总长路径：单连接流式下载到 `.part0`，以实际写入字节数作为最终 total。
async fn run_unknown_total(
    client: &reqwest::Client,
    params: &DownloadParams,
    sink: Arc<dyn ProgressSink>,
    cancel: Arc<AtomicBool>,
    limiter: Arc<SharedRateLimiter>,
) -> Outcome {
    sink.on_progress_ex(0, 0, Some(Vec::new()), 0, None);
    sink.on_status(crate::model::TaskStatus::Downloading);

    let _ = cleanup_parts(&params.dest, &params.segments).await;
    let done_bytes = Arc::new(AtomicU64::new(0));
    let segments = match params.segments_out.clone() {
        Some(shared) => {
            *shared.lock().await = Vec::new();
            shared
        }
        None => Arc::new(tokio::sync::Mutex::new(Vec::new())),
    };
    let (ticker_stop, ticker) =
        spawn_ticker(sink.clone(), done_bytes.clone(), 0, segments.clone());

    let res = download_unknown_with_retry(
        client,
        &params.url,
        &params.headers,
        &params.dest,
        cancel.clone(),
        params.max_retries,
        &limiter,
        done_bytes.clone(),
        &segments,
    )
    .await;

    ticker_stop.store(true, Ordering::SeqCst);
    ticker.abort();

    match res {
        Ok(written) => {
            let final_seg = if written == 0 {
                let _ = tokio::fs::remove_file(part_path(&params.dest, 0)).await;
                Vec::new()
            } else {
                vec![Segment {
                    index: 0,
                    start_byte: 0,
                    end_byte: written - 1,
                    received: written,
                    done: true,
                }]
            };
            if !final_seg.is_empty() {
                *segments.lock().await = final_seg.clone();
            }
            let snapshot = { segments.lock().await.clone() };
            sink.on_progress_ex(written, written, Some(snapshot), 0, None);
            match finalize(&params.dest, &final_seg, params.expected_sha256.as_deref(), written)
                .await
            {
                Ok(sha) => Outcome::Completed {
                    total: written,
                    sha256: sha,
                },
                Err((k, m)) => Outcome::Failed { kind: k, message: m },
            }
        }
        Err((kind, message)) => {
            if kind == FailKind::Cancelled || cancel.load(Ordering::SeqCst) {
                Outcome::Cancelled
            } else {
                Outcome::Failed { kind, message }
            }
        }
    }
}

/// 探测：优先一次 `Range: bytes=0-0` 拿到 206 的 total/ETag/Last-Modified；
/// 仅在该响应不足以判定（非 206、缺 total）时回退 HEAD / 普通 GET，以减少 RTT。
///
/// 保留对非标准 CDN 的兼容：某些 CDN 对 `Range: bytes=0-0` 回 200 且
/// `Content-Length: 1`（仅本次响应长度）。此时按实际收到的 body 字节数判是否尊重
/// Range，完整总长必须另取 HEAD/普通 GET 的 Content-Length。
pub async fn probe(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
) -> Result<Probe, (FailKind, String)> {
    let req = apply_headers(client.get(url).header(RANGE, "bytes=0-0"), headers);
    let resp = req.send().await.map_err(classify_reqwest)?;
    let status = resp.status();

    if status.as_u16() == 206 {
        let h = resp.headers();
        let accept_ranges = header_string(h, ACCEPT_RANGES)
            .map(|s| s.to_ascii_lowercase().contains("bytes"))
            .unwrap_or(true);
        let etag = header_string(h, ETAG);
        let last_modified = header_string(h, LAST_MODIFIED);
        let total = header_string(h, CONTENT_RANGE)
            .and_then(|s| parse_content_range(&s))
            .and_then(|cr| cr.total);
        if let Some(total) = total {
            return Ok(Probe {
                supports_range: accept_ranges,
                total: Some(total),
                meta: ServerMeta {
                    etag,
                    last_modified,
                    total: Some(total),
                    supports_range: accept_ranges,
                },
            });
        }
        // 206 但未带可解析的 total：再回退 HEAD / 普通 GET
        let (head_total, head_etag, head_lm) = head_metadata(client, url, headers).await;
        let total = match head_total {
            Some(t) => Some(t),
            None => plain_content_length(client, url, headers).await,
        };
        return Ok(Probe {
            supports_range: accept_ranges,
            total,
            meta: ServerMeta {
                etag: etag.or(head_etag),
                last_modified: last_modified.or(head_lm),
                total,
                supports_range: accept_ranges,
            },
        });
    }

    if status.is_success() {
        // 200：可能"忽略了 Range"，也可能"按偏移正确返回了但用错了状态码"。
        // 判据只能是**实际收到的字节数**：请求 1 字节就只收到 1 字节 → 偏移被尊重。
        let resp_etag = header_string(resp.headers(), ETAG);
        let resp_lm = header_string(resp.headers(), LAST_MODIFIED);
        let got = count_body_prefix(resp, PROBE_BODY_CAP).await;
        let supports_range = got == 1;

        // 总长一律取 HEAD；HEAD 不可用时再打一次不带 Range 的 GET 读 Content-Length
        let (head_total, head_etag, head_lm) = head_metadata(client, url, headers).await;
        let total = match head_total {
            Some(t) => Some(t),
            None => plain_content_length(client, url, headers).await,
        };
        return Ok(Probe {
            supports_range,
            total,
            meta: ServerMeta {
                etag: head_etag.or(resp_etag),
                last_modified: head_lm.or(resp_lm),
                total,
                supports_range,
            },
        });
    }

    // 零字节文件：部分服务端对 `bytes=0-0` 回 416 + `Content-Range: bytes */0`
    if status.as_u16() == 416 {
        let cr_zero = header_string(resp.headers(), CONTENT_RANGE)
            .map(|s| s.trim().eq_ignore_ascii_case("bytes */0"))
            .unwrap_or(false);
        let (head_total, head_etag, head_lm) = head_metadata(client, url, headers).await;
        let total = match head_total {
            Some(t) => Some(t),
            None if cr_zero => Some(0),
            None => plain_content_length(client, url, headers).await,
        };
        if total == Some(0) {
            return Ok(Probe {
                supports_range: false,
                total: Some(0),
                meta: ServerMeta {
                    etag: head_etag,
                    last_modified: head_lm,
                    total: Some(0),
                    supports_range: false,
                },
            });
        }
        return Err(classify_status(416));
    }

    Err(classify_status(status.as_u16()))
}

fn has_header(headers: &[(String, String)], name: &str) -> bool {
    headers.iter().any(|(k, _)| k.eq_ignore_ascii_case(name))
}

/// 统一附加请求头；未显式指定时强制 `Accept-Encoding: identity`，
/// 避免 Range 偏移对应到压缩后的字节流。
fn apply_headers(
    mut req: reqwest::RequestBuilder,
    headers: &[(String, String)],
) -> reqwest::RequestBuilder {
    if !has_header(headers, "accept-encoding") {
        req = req.header(ACCEPT_ENCODING, "identity");
    }
    for (k, v) in headers {
        req = req.header(k.as_str(), v.as_str());
    }
    req
}

fn header_string(
    h: &reqwest::header::HeaderMap,
    name: reqwest::header::HeaderName,
) -> Option<String> {
    h.get(name)
        .and_then(|v| v.to_str().ok())
        .map(str::to_string)
}

/// HEAD 获取权威 Content-Length 与一致性指纹（成功才返回 Some）。
async fn head_metadata(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
) -> (Option<u64>, Option<String>, Option<String>) {
    let req = apply_headers(client.head(url), headers);
    match req.send().await {
        Ok(r) if r.status().is_success() => {
            let h = r.headers();
            (
                header_string(h, CONTENT_LENGTH).and_then(|s| s.trim().parse::<u64>().ok()),
                header_string(h, ETAG),
                header_string(h, LAST_MODIFIED),
            )
        }
        _ => (None, None, None),
    }
}

/// `Content-Range` 解析结果（`total = None` 表示 `*`）。
#[derive(Debug, Clone, PartialEq, Eq)]
struct ContentRange {
    start: u64,
    end: u64,
    total: Option<u64>,
}

fn parse_content_range(value: &str) -> Option<ContentRange> {
    let value = value.trim();
    let (unit, rest) = value.split_once(' ')?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let (range, total_part) = rest.trim().split_once('/')?;
    let (start_s, end_s) = range.trim().split_once('-')?;
    let start = start_s.trim().parse::<u64>().ok()?;
    let end = end_s.trim().parse::<u64>().ok()?;
    if start > end {
        return None;
    }
    let total = match total_part.trim() {
        "*" => None,
        s => Some(s.parse::<u64>().ok()?),
    };
    if let Some(t) = total {
        if end >= t {
            return None;
        }
    }
    Some(ContentRange { start, end, total })
}

/// 严格校验 206 的 `Content-Range` start/end/total，不匹配视为协议错误。
fn validate_segment_content_range(
    header: Option<&str>,
    expected_start: u64,
    expected_end: u64,
    expected_total: Option<u64>,
) -> Result<(), (FailKind, String)> {
    let raw = header.ok_or_else(|| {
        (
            FailKind::Protocol,
            "206 响应缺少 Content-Range".to_string(),
        )
    })?;
    let cr = parse_content_range(raw)
        .ok_or_else(|| (FailKind::Protocol, format!("Content-Range 非法：{raw}")))?;
    if cr.start != expected_start || cr.end != expected_end {
        return Err((
            FailKind::Protocol,
            format!(
                "Content-Range 区间不符：期望 {expected_start}-{expected_end}，实际 {}-{}",
                cr.start, cr.end
            ),
        ));
    }
    if let Some(total) = expected_total {
        match cr.total {
            Some(actual) if actual == total => {}
            other => {
                return Err((
                    FailKind::Protocol,
                    format!(
                        "Content-Range 总长不符：期望 {total}，实际 {}",
                        other
                            .map(|v| v.to_string())
                            .unwrap_or_else(|| "*".to_string())
                    ),
                ));
            }
        }
    }
    Ok(())
}

/// 探测阶段最多读的响应体字节数。
///
/// 上限很重要：若服务端忽略了 Range 而回整个文件，不能在这里把整包拖下来。
const PROBE_BODY_CAP: u64 = 4096;

/// 读响应体开头的字节数（最多 [PROBE_BODY_CAP] 字节后主动放弃）。
async fn count_body_prefix(mut resp: reqwest::Response, cap: u64) -> u64 {
    let mut n = 0u64;
    while n < cap {
        match tokio::time::timeout(READ_TIMEOUT, resp.chunk()).await {
            Ok(Ok(Some(c))) => n += c.len() as u64,
            _ => break,
        }
    }
    n
}

/// 不带 Range 请求一次，只取响应头里的 Content-Length（不读 body）。
async fn plain_content_length(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
) -> Option<u64> {
    let req = apply_headers(client.get(url), headers);
    let resp = req.send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    header_string(resp.headers(), CONTENT_LENGTH)
        .and_then(|s| s.trim().parse::<u64>().ok())
}

/// 按总长与期望连接数切段；受 [`MIN_SEGMENT_SIZE`] 约束，避免切出大量极小段。
/// 用**落盘实际字节**校正每段进度，并返回起跑时的总已下字节。
///
/// 必须对所有段求和（含"下到一半"的段）：早期实现只累加 `done == true` 的整段，
/// 部分下完的段其已有字节被整段漏算 —— 表现为暂停/继续几轮后**进度倒退**。
/// 以分段文件长度为准（而非 DB 里的 received），因为写库是节流的、进程被杀时会更旧。
pub fn seed_progress(segments: &mut [Segment], dest: &str) -> u64 {
    for s in segments.iter_mut() {
        let have = std::fs::metadata(part_path(dest, s.index))
            .map(|m| m.len())
            .unwrap_or(0)
            .min(s.len());
        s.received = have;
        s.done = have >= s.len();
    }
    segments.iter().map(|s| s.received).sum()
}

pub fn plan_segments(total: u64, connections: u32) -> Vec<Segment> {
    if total == 0 {
        return vec![Segment { index: 0, start_byte: 0, end_byte: 0, received: 0, done: false }];
    }
    let max_by_size = (total / MIN_SEGMENT_SIZE).max(1) as u32;
    let n = connections.max(1).min(max_by_size).max(1);
    let mut out = Vec::with_capacity(n as usize);
    let base = total / n as u64;
    let mut start = 0u64;
    for i in 0..n {
        let mut len = base;
        if i == n - 1 {
            len = total - start; // 最后一段吃掉余数，保证无缝覆盖
        }
        let end = start + len - 1;
        out.push(Segment { index: i, start_byte: start, end_byte: end, received: 0, done: false });
        start = end + 1;
    }
    out
}

/// 服务器是否变过：任一指纹不一致即认为变了（保守优先，避免拼接损坏）。
pub fn server_changed(prev: &ServerMeta, now: &Probe) -> bool {
    if let (Some(a), Some(b)) = (&prev.etag, &now.meta.etag) {
        if a != b {
            return true;
        }
    }
    if let (Some(a), Some(b)) = (&prev.last_modified, &now.meta.last_modified) {
        if a != b {
            return true;
        }
    }
    if let (Some(a), Some(b)) = (prev.total, now.total) {
        if a != b {
            return true;
        }
    }
    false
}

fn part_path(dest: &str, index: u32) -> PathBuf {
    PathBuf::from(format!("{dest}.part{index}"))
}

fn temp_path(dest: &str) -> PathBuf {
    PathBuf::from(format!("{dest}.merge"))
}

/// 磁盘峰值预留：2x total（分段 + 合并临时文件）再加固定余量；溢出或超上限返回 None。
fn required_disk_bytes(total: u64) -> Option<u64> {
    if total > MAX_TOTAL_BYTES {
        return None;
    }
    total.checked_mul(2)?.checked_add(DISK_MARGIN)
}

/// 从目标路径的父目录开始向上找第一个已存在的祖先目录（父目录可能尚未创建）。
fn nearest_existing_dir(dest: &str) -> Option<PathBuf> {
    let parent = Path::new(dest).parent();
    let mut cur = match parent {
        Some(p) if !p.as_os_str().is_empty() => p.to_path_buf(),
        _ => PathBuf::from("."),
    };
    loop {
        if cur.exists() {
            return Some(cur);
        }
        match cur.parent() {
            Some(p) if p != cur.as_path() => {
                if p.as_os_str().is_empty() {
                    return if Path::new(".").exists() {
                        Some(PathBuf::from("."))
                    } else {
                        None
                    };
                }
                cur = p.to_path_buf();
            }
            _ => return None,
        }
    }
}

fn check_disk_space(dest: &str, total: u64) -> Result<(), (FailKind, String)> {
    if total == 0 {
        return Ok(());
    }
    let Some(required) = required_disk_bytes(total) else {
        return Err((
            FailKind::Disk,
            format!("文件长度异常或超出安全上限：{total}"),
        ));
    };
    if let Some(dir) = nearest_existing_dir(dest) {
        let dir_s = dir.to_string_lossy().to_string();
        if let Some(free) = available_bytes(&dir_s) {
            if free < required {
                return Err((
                    FailKind::Disk,
                    format!(
                        "磁盘空间不足：需要约 {}（峰值预留 2x + {}），可用 {}",
                        human(required),
                        human(DISK_MARGIN),
                        human(free)
                    ),
                ));
            }
        }
    }
    Ok(())
}

/// 单段下载（含续传），失败按退避策略重试。
#[allow(clippy::too_many_arguments)]
async fn download_segment_with_retry(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
    dest: &str,
    seg: &Segment,
    cancel: Arc<AtomicBool>,
    max_retries: u32,
    limiter: &Arc<SharedRateLimiter>,
    done_bytes: Arc<AtomicU64>,
    segs: &Arc<tokio::sync::Mutex<Vec<Segment>>>,
    expected_total: Option<u64>,
    is_segmented: bool,
) -> Result<(), (FailKind, String)> {
    let mut attempt = 0u32;
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err((FailKind::Cancelled, "已取消".into()));
        }
        match download_segment_once(
            client,
            url,
            headers,
            dest,
            seg,
            cancel.clone(),
            limiter,
            done_bytes.clone(),
            segs,
            expected_total,
            is_segmented,
        )
        .await
        {
            Ok(()) => return Ok(()),
            Err((kind, msg)) => {
                if kind == FailKind::Cancelled {
                    return Err((kind, msg));
                }
                if attempt >= max_retries || !kind.is_retryable() {
                    return Err((kind, msg));
                }
                attempt += 1;
                if !cancellable_sleep(backoff_delay(attempt, seg.index), cancel.as_ref()).await {
                    return Err((FailKind::Cancelled, "已取消".into()));
                }
            }
        }
    }
}

/// 指数退避 + 抖动（抖动由段号参与，避免所有段同时重试打爆服务端）。
pub fn backoff_delay(attempt: u32, salt: u32) -> Duration {
    let base = 300u64.saturating_mul(1u64 << attempt.min(6)); // 300ms → 19.2s
    let jitter = ((salt as u64 * 2654435761) % 250) as u64; // 确定性抖动，便于测试
    Duration::from_millis(base + jitter)
}

/// 单次分段传输。续传时从 `start + 已落盘` 继续，而不是整段重下。
#[allow(clippy::too_many_arguments)]
async fn download_segment_once(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
    dest: &str,
    seg: &Segment,
    cancel: Arc<AtomicBool>,
    limiter: &Arc<SharedRateLimiter>,
    done_bytes: Arc<AtomicU64>,
    segs: &Arc<tokio::sync::Mutex<Vec<Segment>>>,
    expected_total: Option<u64>,
    is_segmented: bool,
) -> Result<(), (FailKind, String)> {
    let path = part_path(dest, seg.index);
    if let Some(dir) = path.parent() {
        tokio::fs::create_dir_all(dir).await.map_err(io_err)?;
    }

    // 已落盘长度：不能超过本段长度（超过说明是脏数据，整段重下）
    let mut have = tokio::fs::metadata(&path).await.map(|m| m.len()).unwrap_or(0);
    if have > seg.len() {
        let _ = tokio::fs::remove_file(&path).await;
        have = 0;
    }
    if have == seg.len() {
        return Ok(()); // 该段其实已完成（崩溃后重启的常见情形）
    }

    let start = seg.start_byte + have;
    let range = format!("bytes={start}-{}", seg.end_byte);

    let req = apply_headers(client.get(url).header(RANGE, range), headers);
    let resp = req.send().await.map_err(classify_reqwest)?;
    let status = resp.status().as_u16();

    if status == 206 {
        // 严格校验 Content-Range 的 start/end/total，防止错位/旧版本内容被写入
        let cr_header = header_string(resp.headers(), CONTENT_RANGE);
        validate_segment_content_range(cr_header.as_deref(), start, seg.end_byte, expected_total)?;
    } else if status == 200 {
        // 只有"单段覆盖整文件、从 0 开始"才允许 200；start > 0 或多段场景一律拒绝。
        let whole_file_single = !is_segmented
            && seg.start_byte == 0
            && have == 0
            && expected_total == Some(seg.len());
        if !whole_file_single {
            return Err((
                FailKind::Protocol,
                format!(
                    "分段 {} 请求 bytes={start}-{} 却收到 200（不支持 Range 或服务端变更）",
                    seg.index, seg.end_byte
                ),
            ));
        }
    } else {
        return Err(classify_status(status));
    }

    let mut resp = resp;
    let mut file = tokio::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .open(&path)
        .await
        .map_err(io_err)?;
    file.seek(std::io::SeekFrom::Start(have))
        .await
        .map_err(io_err)?;

    let remaining = seg.len().saturating_sub(have);
    let mut written_in_call = 0u64;
    let mut last_reported = 0u64;
    loop {
        if cancel.load(Ordering::SeqCst) {
            let _ = file.flush().await;
            return Err((FailKind::Cancelled, "已取消".into()));
        }
        let chunk_res = tokio::select! {
            _ = wait_for_cancel(&cancel) => {
                let _ = file.flush().await;
                return Err((FailKind::Cancelled, "已取消".into()));
            }
            r = tokio::time::timeout(READ_TIMEOUT, resp.chunk()) => r,
        };
        let chunk = match chunk_res {
            Err(_) => {
                let _ = file.flush().await;
                return Err((FailKind::Timeout, "读取超时".into()));
            }
            Ok(Err(e)) => {
                let _ = file.flush().await;
                return Err(classify_reqwest(e));
            }
            Ok(Ok(None)) => break,
            Ok(Ok(Some(c))) => c,
        };
        if chunk.is_empty() {
            continue;
        }
        let clen = chunk.len() as u64;
        if written_in_call > remaining || clen > remaining - written_in_call {
            let _ = file.flush().await;
            return Err((
                FailKind::Protocol,
                format!(
                    "分段 {} 响应体超过段长：已写 {} + {clen} > {remaining}",
                    seg.index, written_in_call
                ),
            ));
        }
        file.write_all(&chunk).await.map_err(io_err)?;
        written_in_call += clen;
        // 总进度按**字节**累加（原先只在整段完成时加，导致进度条按段跳）
        done_bytes.fetch_add(clen, Ordering::Relaxed);
        // 本段已下多少：每 SEG_REPORT_STEP 更新一次共享快照（每 chunk 加锁会拖慢下载）
        if written_in_call - last_reported >= SEG_REPORT_STEP {
            last_reported = written_in_call;
            let mut g = segs.lock().await;
            if let Some(s) = g.iter_mut().find(|s| s.index == seg.index) {
                s.received = have + written_in_call;
            }
        }
        if !limiter.wait(clen, cancel.as_ref()).await {
            let _ = file.flush().await;
            return Err((FailKind::Cancelled, "已取消".into()));
        }
    }
    file.flush().await.map_err(io_err)?;
    drop(file);

    // 校验本段落盘长度：不足说明服务端提前断流 → 交给上层重试
    let got = tokio::fs::metadata(&path).await.map(|m| m.len()).unwrap_or(0);
    if got < seg.len() {
        return Err((
            FailKind::Connect,
            format!("分段 {} 传输不完整：{got}/{}", seg.index, seg.len()),
        ));
    }
    Ok(())
}

/// 未知总长下载（含重试）：每次尝试截断重写 `.part0`，返回实际写入字节数。
#[allow(clippy::too_many_arguments)]
async fn download_unknown_with_retry(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
    dest: &str,
    cancel: Arc<AtomicBool>,
    max_retries: u32,
    limiter: &Arc<SharedRateLimiter>,
    done_bytes: Arc<AtomicU64>,
    _segs: &Arc<tokio::sync::Mutex<Vec<Segment>>>,
) -> Result<u64, (FailKind, String)> {
    let mut attempt = 0u32;
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err((FailKind::Cancelled, "已取消".into()));
        }
        match download_unknown_once(
            client,
            url,
            headers,
            dest,
            cancel.clone(),
            limiter,
            done_bytes.clone(),
        )
        .await
        {
            Ok(written) => return Ok(written),
            Err((kind, msg)) => {
                if kind == FailKind::Cancelled {
                    return Err((kind, msg));
                }
                if attempt >= max_retries || !kind.is_retryable() {
                    return Err((kind, msg));
                }
                attempt += 1;
                if !cancellable_sleep(backoff_delay(attempt, 0), cancel.as_ref()).await {
                    return Err((FailKind::Cancelled, "已取消".into()));
                }
            }
        }
    }
}

async fn download_unknown_once(
    client: &reqwest::Client,
    url: &str,
    headers: &[(String, String)],
    dest: &str,
    cancel: Arc<AtomicBool>,
    limiter: &Arc<SharedRateLimiter>,
    done_bytes: Arc<AtomicU64>,
) -> Result<u64, (FailKind, String)> {
    let path = part_path(dest, 0);
    if let Some(dir) = path.parent() {
        tokio::fs::create_dir_all(dir).await.map_err(io_err)?;
    }
    let req = apply_headers(client.get(url), headers);
    let resp = req.send().await.map_err(classify_reqwest)?;
    let status = resp.status().as_u16();
    if !(status == 200 || status == 206) {
        return Err(classify_status(status));
    }
    if status == 206 {
        if let Some(raw) = header_string(resp.headers(), CONTENT_RANGE) {
            let cr = parse_content_range(&raw)
                .ok_or_else(|| (FailKind::Protocol, format!("Content-Range 非法：{raw}")))?;
            if cr.start != 0 {
                return Err((
                    FailKind::Protocol,
                    format!("未知总长整文件流应从 0 开始，实际 {}", cr.start),
                ));
            }
        }
    }

    let mut resp = resp;
    let mut file = tokio::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(&path)
        .await
        .map_err(io_err)?;
    let mut written = 0u64;
    loop {
        if cancel.load(Ordering::SeqCst) {
            let _ = file.flush().await;
            done_bytes.fetch_sub(written, Ordering::Relaxed);
            return Err((FailKind::Cancelled, "已取消".into()));
        }
        let chunk_res = tokio::select! {
            _ = wait_for_cancel(&cancel) => {
                let _ = file.flush().await;
                done_bytes.fetch_sub(written, Ordering::Relaxed);
                return Err((FailKind::Cancelled, "已取消".into()));
            }
            r = tokio::time::timeout(READ_TIMEOUT, resp.chunk()) => r,
        };
        let chunk = match chunk_res {
            Err(_) => {
                let _ = file.flush().await;
                done_bytes.fetch_sub(written, Ordering::Relaxed);
                return Err((FailKind::Timeout, "读取超时".into()));
            }
            Ok(Err(e)) => {
                let _ = file.flush().await;
                done_bytes.fetch_sub(written, Ordering::Relaxed);
                return Err(classify_reqwest(e));
            }
            Ok(Ok(None)) => break,
            Ok(Ok(Some(c))) => c,
        };
        if chunk.is_empty() {
            continue;
        }
        let clen = chunk.len() as u64;
        if written
            .checked_add(clen)
            .map_or(true, |v| v > MAX_TOTAL_BYTES)
        {
            let _ = file.flush().await;
            done_bytes.fetch_sub(written, Ordering::Relaxed);
            return Err((FailKind::Disk, "文件长度溢出或超出安全上限".into()));
        }
        if let Err(e) = file.write_all(&chunk).await {
            let _ = file.flush().await;
            done_bytes.fetch_sub(written, Ordering::Relaxed);
            return Err(io_err(e));
        }
        written += clen;
        done_bytes.fetch_add(clen, Ordering::Relaxed);
        if !limiter.wait(clen, cancel.as_ref()).await {
            let _ = file.flush().await;
            done_bytes.fetch_sub(written, Ordering::Relaxed);
            return Err((FailKind::Cancelled, "已取消".into()));
        }
    }
    if let Err(e) = file.flush().await {
        done_bytes.fetch_sub(written, Ordering::Relaxed);
        return Err(io_err(e));
    }
    drop(file);
    Ok(written)
}

/// 合并分段 → 单遍算 sha256 → 原子 rename 到目标路径。
async fn finalize(
    dest: &str,
    segments: &[Segment],
    expected_sha256: Option<&str>,
    total: u64,
) -> Result<Option<String>, (FailKind, String)> {
    let mut ordered: Vec<&Segment> = segments.iter().collect();
    ordered.sort_by_key(|s| s.index);

    let tmp = temp_path(dest);
    if let Some(dir) = tmp.parent() {
        tokio::fs::create_dir_all(dir).await.map_err(io_err)?;
    }
    let mut out = tokio::fs::File::create(&tmp).await.map_err(io_err)?;
    let mut hasher = Sha256::new();
    let mut written = 0u64;
    // 复用单块 buffer（避免每个分段重新分配 256KiB）
    let mut buf = vec![0u8; 256 * 1024];

    for s in ordered {
        let p = part_path(dest, s.index);
        let mut f = match tokio::fs::File::open(&p).await {
            Ok(f) => f,
            Err(e) => {
                let _ = tokio::fs::remove_file(&tmp).await;
                return Err((FailKind::Disk, format!("分段文件缺失 {}: {e}", p.display())));
            }
        };
        loop {
            use tokio::io::AsyncReadExt;
            let n = f.read(&mut buf).await.map_err(io_err)?;
            if n == 0 {
                break;
            }
            hasher.update(&buf[..n]);
            out.write_all(&buf[..n]).await.map_err(io_err)?;
            written += n as u64;
        }
    }
    out.flush().await.map_err(io_err)?;
    drop(out);

    let actual = hex::encode(hasher.finalize());

    if written != total {
        let _ = tokio::fs::remove_file(&tmp).await;
        return Err((
            FailKind::Checksum,
            format!("长度不符：期望 {total}，实际 {written}"),
        ));
    }
    if let Some(exp) = expected_sha256 {
        if !exp.eq_ignore_ascii_case(&actual) {
            let _ = tokio::fs::remove_file(&tmp).await;
            return Err((
                FailKind::Checksum,
                format!("sha256 不符：期望 {exp}，实际 {actual}"),
            ));
        }
    }

    // 原子替换：同目录 rename，读到的是"完整文件"或"旧文件"，不会是半个
    tokio::fs::rename(&tmp, dest).await.map_err(io_err)?;
    // 清掉分段残留
    for s in segments {
        let _ = tokio::fs::remove_file(part_path(dest, s.index)).await;
    }
    Ok(Some(actual))
}

/// 清理所有分段残留（服务器变更 / 整体重下时用）。
pub async fn cleanup_parts(dest: &str, segments: &[Segment]) -> Result<(), String> {
    for s in segments {
        let _ = tokio::fs::remove_file(part_path(dest, s.index)).await;
    }
    let _ = tokio::fs::remove_file(temp_path(dest)).await;
    Ok(())
}

fn io_err(e: std::io::Error) -> (FailKind, String) {
    let kind = match e.kind() {
        std::io::ErrorKind::StorageFull => FailKind::Disk,
        _ => FailKind::Disk,
    };
    (kind, e.to_string())
}

fn classify_status(status: u16) -> (FailKind, String) {
    (FailKind::Http { status }, format!("HTTP {status}"))
}

/// reqwest 错误 → 失败分类（区分该重试与不该重试）。
pub fn classify_reqwest(e: reqwest::Error) -> (FailKind, String) {
    let msg = e.to_string();
    let lower = msg.to_ascii_lowercase();
    if e.is_timeout() || lower.contains("timed out") || lower.contains("timeout") {
        return (FailKind::Timeout, msg);
    }
    if lower.contains("dns")
        || lower.contains("name or service not known")
        || lower.contains("failed to lookup")
    {
        return (FailKind::Dns, msg);
    }
    if lower.contains("certificate") || lower.contains("tls") || lower.contains("handshake") {
        return (FailKind::Tls, msg);
    }
    if e.is_connect() {
        return (FailKind::Connect, msg);
    }
    // 响应体读取错误：reqwest 的 is_body / source 链里常是 io::Error（reset/EOF/broken pipe），
    // 属于可重试的连接/超时错误，不能落入不可重试的 Unknown。
    if let Some(kind) = source_io_kind(&e) {
        return match kind {
            std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock => {
                (FailKind::Timeout, msg)
            }
            _ => (FailKind::Connect, msg),
        };
    }
    if e.is_body() {
        return (FailKind::Connect, msg);
    }
    if lower.contains("connection")
        || lower.contains("reset")
        || lower.contains("broken pipe")
        || lower.contains("unexpected eof")
        || lower.contains("incomplete")
    {
        return (FailKind::Connect, msg);
    }
    (FailKind::Unknown, msg)
}

/// 遍历 error source 链，提取底层 io 错误类型或超时文案。
fn source_io_kind(e: &reqwest::Error) -> Option<std::io::ErrorKind> {
    let mut src: Option<&(dyn std::error::Error + 'static)> = std::error::Error::source(e);
    while let Some(s) = src {
        if let Some(io) = s.downcast_ref::<std::io::Error>() {
            return Some(io.kind());
        }
        let m = s.to_string().to_ascii_lowercase();
        if m.contains("timed out") || m.contains("timeout") {
            return Some(std::io::ErrorKind::TimedOut);
        }
        src = s.source();
    }
    None
}

/// 可用磁盘空间（字节）。用 `statvfs`，不引入额外依赖。
pub fn available_bytes(path: &str) -> Option<u64> {
    use std::ffi::CString;
    let c = CString::new(path).ok()?;
    unsafe {
        let mut st: libc::statvfs = std::mem::zeroed();
        if libc::statvfs(c.as_ptr(), &mut st) != 0 {
            return None;
        }
        Some(st.f_bavail as u64 * st.f_frsize as u64)
    }
}

fn human(bytes: u64) -> String {
    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = bytes as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    format!("{v:.1}{}", U[i])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::TaskStatus;
    use std::sync::atomic::AtomicUsize;

    struct NoopSink;
    impl ProgressSink for NoopSink {
        fn on_progress(&self, _r: u64, _t: u64, _s: Option<Vec<Segment>>) {}
    }

    struct CountingSink {
        calls: AtomicUsize,
    }
    impl ProgressSink for CountingSink {
        fn on_progress(&self, _r: u64, _t: u64, _s: Option<Vec<Segment>>) {
            self.calls.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// 起一个支持 Range 的本地 HTTP 服务（与 repo 模块测试同一套路）。
    fn spawn_range_server(body: Vec<u8>, etag: &'static str) -> String {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut sock) = stream else { continue };
                let body = body.clone();
                std::thread::spawn(move || {
                    let mut buf = [0u8; 8192];
                    let n = sock.read(&mut buf).unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let range = req.lines().find_map(|l| {
                        let l = l.to_ascii_lowercase();
                        l.strip_prefix("range: bytes=").map(|v| v.trim().to_string())
                    });
                    match range {
                        Some(r) => {
                            let (a, b) = r.split_once('-').unwrap_or(("0", ""));
                            let start: usize = a.parse().unwrap_or(0);
                            let end: usize = if b.is_empty() {
                                body.len().saturating_sub(1)
                            } else {
                                b.parse().unwrap_or(body.len() - 1)
                            };
                            let end = end.min(body.len().saturating_sub(1));
                            if start > end {
                                let _ = sock.write_all(b"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                                return;
                            }
                            let slice = &body[start..=end];
                            let head = format!(
                                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nAccept-Ranges: bytes\r\nETag: {}\r\nConnection: close\r\n\r\n",
                                slice.len(), start, end, body.len(), etag
                            );
                            let _ = sock.write_all(head.as_bytes());
                            let _ = sock.write_all(slice);
                        }
                        None => {
                            let head = format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nETag: {}\r\nConnection: close\r\n\r\n",
                                body.len(), etag
                            );
                            let _ = sock.write_all(head.as_bytes());
                            let _ = sock.write_all(&body);
                        }
                    }
                });
            }
        });
        format!("http://{addr}/file.bin")
    }

    fn tmpdir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("dl_test_{tag}_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&p);
        p
    }

    #[test]
    fn plan_segments_covers_whole_file_without_gap_or_overlap() {
        let segs = plan_segments(10 * 1024 * 1024, 4);
        assert_eq!(segs.len(), 4);
        assert_eq!(segs[0].start_byte, 0);
        assert_eq!(segs.last().unwrap().end_byte, 10 * 1024 * 1024 - 1);
        for w in segs.windows(2) {
            assert_eq!(w[0].end_byte + 1, w[1].start_byte, "分段必须无缝衔接");
        }
        let sum: u64 = segs.iter().map(|s| s.len()).sum();
        assert_eq!(sum, 10 * 1024 * 1024, "分段总长必须等于文件长度");
    }

    #[test]
    fn plan_segments_respects_min_size() {
        // 2 MiB 只够切 2 段（MIN_SEGMENT_SIZE = 1 MiB），请求 8 连接也不能切更多
        let segs = plan_segments(2 * 1024 * 1024, 8);
        assert_eq!(segs.len(), 2);
        // 极小文件退化为单段
        let segs = plan_segments(1000, 4);
        assert_eq!(segs.len(), 1);
    }

    #[test]
    fn plan_segments_handles_zero_and_odd_sizes() {
        assert_eq!(plan_segments(0, 4).len(), 1);
        let segs = plan_segments(3 * 1024 * 1024 + 7, 3);
        let sum: u64 = segs.iter().map(|s| s.len()).sum();
        assert_eq!(sum, 3 * 1024 * 1024 + 7, "余数必须被最后一段吃掉");
        assert_eq!(segs.last().unwrap().end_byte, 3 * 1024 * 1024 + 6);
    }

    #[test]
    fn server_changed_detects_etag_and_size_drift() {
        let prev = ServerMeta {
            etag: Some("\"v1\"".into()),
            last_modified: None,
            total: Some(100),
            supports_range: true,
        };
        let same = Probe { supports_range: true, total: Some(100), meta: ServerMeta { etag: Some("\"v1\"".into()), total: Some(100), ..Default::default() } };
        assert!(!server_changed(&prev, &same));

        let etag_drift = Probe { supports_range: true, total: Some(100), meta: ServerMeta { etag: Some("\"v2\"".into()), total: Some(100), ..Default::default() } };
        assert!(server_changed(&prev, &etag_drift), "ETag 变了必须判定为变更");

        let size_drift = Probe { supports_range: true, total: Some(200), meta: ServerMeta { etag: Some("\"v1\"".into()), total: Some(200), ..Default::default() } };
        assert!(server_changed(&prev, &size_drift), "长度变了必须判定为变更");
    }

    #[test]
    fn backoff_is_exponential_and_bounded() {
        let a = backoff_delay(1, 0).as_millis();
        let b = backoff_delay(2, 0).as_millis();
        let c = backoff_delay(3, 0).as_millis();
        assert!(a < b && b < c, "退避必须递增");
        assert!(backoff_delay(30, 0).as_millis() <= 20_000, "退避必须有上界");
        // 抖动确定性（便于测试复现）
        assert_eq!(backoff_delay(1, 7), backoff_delay(1, 7));
    }

    #[test]
    fn available_bytes_returns_something_for_tmp() {
        // 不对具体数值断言（环境相关），只要求不 panic 且能取到
        let v = available_bytes("/tmp");
        assert!(v.is_none() || v.unwrap() > 0);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn downloads_multi_segment_and_verifies_sha256() {
        let body: Vec<u8> = (0..(3 * 1024 * 1024u32)).map(|i| (i % 251) as u8).collect();
        let expect = {
            let mut h = Sha256::new();
            h.update(&body);
            hex::encode(h.finalize())
        };
        let url = spawn_range_server(body.clone(), "\"v1\"");
        let dir = tmpdir("ok");
        let dest = dir.join("out.bin").to_string_lossy().to_string();

        let client = reqwest::Client::builder().build().unwrap();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 4,
            expected_sha256: Some(expect.clone()),
            ..Default::default()
        };
        let sink: Arc<dyn ProgressSink> = Arc::new(NoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Completed { total, sha256 } => {
                assert_eq!(total, body.len() as u64);
                assert_eq!(sha256.as_deref(), Some(expect.as_str()));
            }
            other => panic!("应完成，实际 {other:?}"),
        }
        let written = std::fs::read(&dest).unwrap();
        assert_eq!(written, body, "合并后的文件必须与源逐字节相同");
        // 分段残留必须清掉
        assert!(!std::path::Path::new(&format!("{dest}.part0")).exists());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn checksum_mismatch_fails_and_leaves_no_final_file() {
        let body = vec![7u8; 2 * 1024 * 1024];
        let url = spawn_range_server(body, "\"v1\"");
        let dir = tmpdir("bad_sha");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        // 先确保残留不干扰
        let _ = std::fs::remove_file(&dest);

        let client = reqwest::Client::builder().build().unwrap();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 2,
            expected_sha256: Some("deadbeef".into()),
            ..Default::default()
        };
        let sink: Arc<dyn ProgressSink> = Arc::new(NoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::Checksum),
            other => panic!("应校验失败，实际 {other:?}"),
        }
        assert!(!std::path::Path::new(&dest).exists(), "校验失败不得留下最终文件");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn server_changed_aborts_resume_and_cleans_parts() {
        let body = vec![1u8; 2 * 1024 * 1024];
        let url = spawn_range_server(body, "\"v2\"");
        let dir = tmpdir("changed");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        // 造一个"上次下载"的段残留
        std::fs::write(format!("{dest}.part0"), vec![0u8; 1024]).unwrap();

        let client = reqwest::Client::builder().build().unwrap();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 2,
            segments: vec![Segment { index: 0, start_byte: 0, end_byte: 2 * 1024 * 1024 - 1, received: 1024, done: false }],
            prev_meta: ServerMeta { etag: Some("\"v1\"".into()), total: Some(2 * 1024 * 1024), supports_range: true, last_modified: None },
            verify_server_consistency: true,

            segments_out: None,            ..Default::default()
        };
        let sink: Arc<dyn ProgressSink> = Arc::new(NoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::ServerChanged),
            other => panic!("应判定服务端变更，实际 {other:?}"),
        }
        assert!(!std::path::Path::new(&format!("{dest}.part0")).exists(), "变更后必须清理旧段，避免脏拼接");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cancel_stops_download() {
        let body = vec![3u8; 8 * 1024 * 1024];
        let url = spawn_range_server(body, "\"v1\"");
        let dir = tmpdir("cancel");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let cancel = Arc::new(AtomicBool::new(true)); // 一开始就置位

        let client = reqwest::Client::builder().build().unwrap();
        let params = DownloadParams { url, dest: dest.clone(), connections: 2, ..Default::default() };
        let sink: Arc<dyn ProgressSink> = Arc::new(NoopSink);
        let out = run(&client, &params, sink, cancel).await;
        assert!(matches!(out, Outcome::Cancelled), "已取消时应返回 Cancelled");
        assert!(!std::path::Path::new(&dest).exists());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn progress_is_reported_via_ticker_not_per_chunk() {
        let body = vec![9u8; 4096];
        let url = spawn_range_server(body, "\"v1\"");
        let dir = tmpdir("progress");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let sink = Arc::new(CountingSink { calls: AtomicUsize::new(0) });
        let sink_trait: Arc<dyn ProgressSink> = sink.clone();

        let client = reqwest::Client::builder().build().unwrap();
        let params = DownloadParams { url, dest, connections: 1, ..Default::default() };
        let _ = run(&client, &params, sink_trait, Arc::new(AtomicBool::new(false))).await;
        // 4KiB 单段下载远快于 200ms 采样周期 → 进度回调次数应极少（不是每 chunk 一次）
        assert!(
            sink.calls.load(Ordering::Relaxed) <= 4,
            "进度必须节流，不能每个 chunk 都跨 FFI"
        );
    }

    #[test]
    fn speed_sampler_computes_rate_and_eta_with_rolling_window() {
        let t0 = std::time::Instant::now();
        let mut s = SpeedSampler::new(Duration::from_secs(3));

        // 单样本：算不出区间速率
        assert_eq!(s.sample_at(t0, 0, 10_000_000), (0, None));

        // 1 秒收了 1 MB → 1 MB/s；剩 9 MB → ETA 9 秒
        let (sp, eta) = s.sample_at(t0 + Duration::from_secs(1), 1_000_000, 10_000_000);
        assert_eq!(sp, 1_000_000);
        assert_eq!(eta, Some(9));

        // 越过 3s 窗口后窗口滑动：首样本被丢弃，按新窗口首尾重算
        let (sp2, _) = s.sample_at(t0 + Duration::from_secs(4), 3_000_000, 10_000_000);
        assert!(sp2 > 600_000 && sp2 < 700_000, "窗口滑动后速率应约 2MB/3s，实际 {sp2}");

        // 已收满 → 不再给 ETA
        let (_, eta2) = s.sample_at(t0 + Duration::from_secs(5), 10_000_000, 10_000_000);
        assert_eq!(eta2, None);
    }

    #[test]
    fn drain_status_default_sink_helper() {
        // on_status 默认实现不应阻止 sink 使用
        let s = NoopSink;
        s.on_status(TaskStatus::Connecting);
    }
}

#[cfg(test)]
mod probe_regression_tests {
    use super::*;

    /// 起跑进度必须包含「下到一半」的分段。
    ///
    /// 旧实现只累加 `done == true` 的整段，部分下完的段被整段漏算 →
    /// 这个断言在旧实现下**必然失败**（seeded 会是 0）。
    #[test]
    fn seed_progress_counts_partially_downloaded_segments() {
        let dest = std::env::temp_dir().join(format!("seed-{}.bin", std::process::id()));
        let dest = dest.to_string_lossy().to_string();
        let _ = std::fs::remove_file(format!("{dest}.part0"));

        // 预置：第 0 段（区间 0..256K）已落盘 128K，即"下到一半"
        std::fs::write(format!("{dest}.part0"), vec![7u8; 128 * 1024]).unwrap();

        let mut segs = plan_segments(1024 * 1024, 4);
        let seeded = seed_progress(&mut segs, &dest);

        assert_eq!(segs[0].received, 128 * 1024, "应按分段文件长度校正每段进度");
        assert!(!segs[0].done, "只下了一半，不能算完成");
        assert_eq!(seeded, 128 * 1024, "起跑总进度必须含部分段，实际 {seeded}");

        let _ = std::fs::remove_file(format!("{dest}.part0"));
    }
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// 复刻现场 CDN 的非标准行为：
    /// - HEAD → 正确的完整 Content-Length
    /// - 带 Range 的 GET → **200**（不是 206）、**无 Content-Range**、
    ///   Content-Length 只是本次响应的长度
    ///
    /// 旧实现会把那个"本次响应长度"(=1) 当成文件总长 → 整包只下 1 字节。
    #[tokio::test]
    async fn probe_prefers_head_size_when_range_returns_200() {
        const FULL: usize = 65536;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        tokio::spawn(async move {
            loop {
                let (mut sock, _) = match listener.accept().await {
                    Ok(v) => v,
                    Err(_) => break,
                };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let n = match sock.read(&mut buf).await {
                        Ok(n) if n > 0 => n,
                        _ => return,
                    };
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let is_head = req.starts_with("HEAD");
                    let range = req
                        .lines()
                        .find(|l| l.to_ascii_lowercase().starts_with("range:"))
                        .and_then(|l| l.split('=').nth(1))
                        .and_then(|s| {
                            let mut it = s.trim().split('-');
                            let a: usize = it.next()?.trim().parse().ok()?;
                            let b: usize = it.next()?.trim().parse().ok()?;
                            Some((a, b))
                        });

                    // HEAD / 无 Range：声明完整长度但不发 body
                    // 带 Range：只发请求的那一段，状态码仍写 200（关键：不回 206、不带 Content-Range）
                    let (len, body) = match (is_head, range) {
                        (true, _) | (_, None) => (FULL, Vec::new()),
                        (false, Some((a, b))) => (b - a + 1, vec![7u8; b - a + 1]),
                    };

                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {len}\r\nAccept-Ranges: bytes\r\n\r\n"
                    );
                    let _ = sock.write_all(head.as_bytes()).await;
                    if !body.is_empty() {
                        let _ = sock.write_all(&body).await;
                    }
                });
            }
        });

        let client = reqwest::Client::new();
        let p = probe(&client, &format!("http://{addr}/x.apk"), &[])
            .await
            .expect("探测应成功");

        assert_eq!(
            p.total,
            Some(FULL as u64),
            "总长必须取自 HEAD，而不是 200 响应的 Content-Length"
        );
        assert!(
            p.supports_range,
            "实测只回了请求的 1 字节 → 偏移被尊重，应判定支持分段"
        );
    }
}

#[cfg(test)]
mod opt_tests {
    use super::*;
    use crate::model::FailKind;
    use std::sync::atomic::AtomicUsize;

    struct OptNoopSink;
    impl ProgressSink for OptNoopSink {
        fn on_progress(&self, _r: u64, _t: u64, _s: Option<Vec<Segment>>) {}
    }

    fn tmpdir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("dl_opt_{tag}_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&p);
        p
    }

    fn request_is_head(req: &str) -> bool {
        req.starts_with("HEAD ")
    }

    fn request_range(req: &str) -> Option<(u64, Option<u64>)> {
        let line = req
            .lines()
            .find(|l| l.to_ascii_lowercase().starts_with("range:"))?;
        let (_, val) = line.split_once(':')?;
        let val = val.trim();
        let rest = val
            .strip_prefix("bytes=")
            .or_else(|| val.strip_prefix("BYTES="))?;
        let (a, b) = rest.split_once('-')?;
        let start = a.trim().parse::<u64>().ok()?;
        let end = if b.trim().is_empty() {
            None
        } else {
            Some(b.trim().parse::<u64>().ok()?)
        };
        Some((start, end))
    }

    fn http_response(status: &str, headers: &[(&str, String)], body: &[u8]) -> Vec<u8> {
        let mut out = format!("HTTP/1.1 {status}\r\n");
        for (k, v) in headers {
            out.push_str(k);
            out.push_str(": ");
            out.push_str(v);
            out.push_str("\r\n");
        }
        out.push_str(&format!(
            "Content-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        ));
        let mut out = out.into_bytes();
        out.extend_from_slice(body);
        out
    }

    async fn spawn_scripted_server<F>(handler: F) -> String
    where
        F: Fn(&str) -> Vec<u8> + Send + Sync + 'static,
    {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handler = Arc::new(handler);
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let handler = handler.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let n = match sock.read(&mut buf).await {
                        Ok(n) if n > 0 => n,
                        _ => return,
                    };
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    let resp = handler(&req);
                    let _ = sock.write_all(&resp).await;
                    let _ = sock.shutdown().await;
                });
            }
        });
        format!("http://{addr}/file.bin")
    }

    async fn spawn_serving_body(body: Vec<u8>) -> String {
        let total = body.len() as u64;
        spawn_scripted_server(move |req| {
            if request_is_head(req) {
                return format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {total}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                )
                .into_bytes();
            }
            let Some((start, end)) = request_range(req) else {
                let mut out = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {total}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                )
                .into_bytes();
                out.extend_from_slice(&body);
                return out;
            };
            let end = end.unwrap_or(total.saturating_sub(1)).min(total.saturating_sub(1));
            if start > end {
                return b"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec();
            }
            let slice = &body[start as usize..=end as usize];
            let mut out = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nAccept-Ranges: bytes\r\nETag: \"v1\"\r\nConnection: close\r\n\r\n",
                slice.len(), start, end, total
            )
            .into_bytes();
            out.extend_from_slice(slice);
            out
        })
        .await
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn shared_rate_limiter_serializes_and_updates_limit() {
        let limiter = SharedRateLimiter::new(Some(10_000));
        let cancel = AtomicBool::new(false);

        let t0 = Instant::now();
        let (a, b) = tokio::join!(
            limiter.wait(1_000, &cancel),
            limiter.wait(1_000, &cancel)
        );
        let elapsed = t0.elapsed();
        assert!(a && b);
        assert!(
            elapsed >= Duration::from_millis(170),
            "共享令牌桶必须串行化额度：2KB@10KB/s 约 0.2s，实际 {elapsed:?}"
        );
        assert!(elapsed < Duration::from_secs(2), "限速不能异常拖慢：{elapsed:?}");

        limiter.set_limit(None);
        let t1 = Instant::now();
        assert!(limiter.wait(1_000_000, &cancel).await);
        assert!(
            t1.elapsed() < Duration::from_millis(100),
            "set_limit(None) 后应立即放行"
        );

        limiter.set_limit(Some(10_000));
        let t2 = Instant::now();
        assert!(limiter.wait(1_000, &cancel).await);
        assert!(
            t2.elapsed() >= Duration::from_millis(50),
            "set_limit(Some) 后应重新按新上限等待，实际 {:?}",
            t2.elapsed()
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn shared_rate_limiter_wait_is_cancellable_promptly() {
        let limiter = Arc::new(SharedRateLimiter::new(Some(1)));
        let cancel = Arc::new(AtomicBool::new(false));
        let l2 = limiter.clone();
        let c2 = cancel.clone();
        let handle = tokio::spawn(async move { l2.wait(1_000_000, &c2).await });
        tokio::time::sleep(Duration::from_millis(80)).await;
        let t = Instant::now();
        cancel.store(true, Ordering::SeqCst);
        let ok = tokio::time::timeout(Duration::from_millis(500), handle)
            .await
            .expect("取消必须及时唤醒限速等待")
            .unwrap();
        assert!(!ok, "取消的 wait 必须返回 false");
        assert!(
            t.elapsed() < Duration::from_millis(300),
            "取消延迟过大：{:?}",
            t.elapsed()
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn shared_limiter_takes_precedence_over_per_task_limit() {
        let body = vec![5u8; 2048];
        let url = spawn_serving_body(body).await;
        let dir = tmpdir("shared_override");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let shared = Arc::new(SharedRateLimiter::new(None));
        let params = DownloadParams {
            url,
            dest,
            connections: 1,
            speed_limit_bps: Some(1), // 若被误用，2048 字节会耗时 2048s
            shared_limiter: Some(shared),
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = tokio::time::timeout(
            Duration::from_secs(3),
            run(&client, &params, sink, Arc::new(AtomicBool::new(false))),
        )
        .await
        .expect("shared_limiter 必须优先于 speed_limit_bps");
        assert!(matches!(out, Outcome::Completed { .. }), "实际 {out:?}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn probe_range_first_single_rtt_and_identity_encoding() {
        let hits = Arc::new(AtomicUsize::new(0));
        let has_identity = Arc::new(AtomicBool::new(false));
        let hits2 = hits.clone();
        let identity2 = has_identity.clone();
        let url = spawn_scripted_server(move |req| {
            hits2.fetch_add(1, Ordering::SeqCst);
            if req.to_ascii_lowercase().contains("accept-encoding: identity") {
                identity2.store(true, Ordering::SeqCst);
            }
            http_response(
                "206 Partial Content",
                &[
                    ("Content-Range", "bytes 0-0/12345".to_string()),
                    ("Accept-Ranges", "bytes".to_string()),
                    ("ETag", "\"e1\"".to_string()),
                    (
                        "Last-Modified",
                        "Wed, 21 Oct 2015 07:28:00 GMT".to_string(),
                    ),
                ],
                b"X",
            )
        })
        .await;
        let client = reqwest::Client::new();
        let p = probe(&client, &url, &[]).await.expect("探测应成功");
        assert_eq!(p.total, Some(12345));
        assert!(p.supports_range);
        assert_eq!(p.meta.etag.as_deref(), Some("\"e1\""));
        assert_eq!(
            p.meta.last_modified.as_deref(),
            Some("Wed, 21 Oct 2015 07:28:00 GMT")
        );
        assert_eq!(
            hits.load(Ordering::SeqCst),
            1,
            "206 已含 total/ETag/Last-Modified，不应再额外 HEAD（减少 RTT）"
        );
        assert!(
            has_identity.load(Ordering::SeqCst),
            "范围探测必须带 Accept-Encoding: identity"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn zero_byte_file_completes_without_fake_segment() {
        let url = spawn_scripted_server(|req| {
            if !request_is_head(req) && request_range(req).is_some() {
                b"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */0\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec()
            } else {
                b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n".to_vec()
            }
        })
        .await;
        let dir = tmpdir("zero");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let segments_out = Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 4,
            segments_out: Some(segments_out.clone()),
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        let empty_sha = {
            let mut h = Sha256::new();
            h.update(b"");
            hex::encode(h.finalize())
        };
        match out {
            Outcome::Completed { total, sha256 } => {
                assert_eq!(total, 0);
                assert_eq!(sha256.as_deref(), Some(empty_sha.as_str()));
            }
            other => panic!("零字节文件应成功，实际 {other:?}"),
        }
        assert_eq!(std::fs::read(&dest).unwrap().len(), 0);
        assert!(
            segments_out.lock().await.is_empty(),
            "零字节文件不得伪造 1 字节分段"
        );
        assert!(!Path::new(&format!("{dest}.part0")).exists());
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn unknown_total_uses_actual_written_bytes() {
        let body: Vec<u8> = (0..20_000u32).map(|i| (i % 251) as u8).collect();
        let body_for_server = body.clone();
        let url = spawn_scripted_server(move |req| {
            if request_is_head(req) {
                return b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".to_vec();
            }
            let mut out = b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".to_vec();
            for chunk in body_for_server.chunks(4096) {
                out.extend_from_slice(format!("{:X}\r\n", chunk.len()).as_bytes());
                out.extend_from_slice(chunk);
                out.extend_from_slice(b"\r\n");
            }
            out.extend_from_slice(b"0\r\n\r\n");
            out
        })
        .await;
        let dir = tmpdir("unknown");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let segments_out = Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 4,
            segments_out: Some(segments_out.clone()),
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Completed { total, .. } => {
                assert_eq!(total, body.len() as u64, "未知总长必须按实际写入字节数收尾");
            }
            other => panic!("未知总长下载应成功，实际 {other:?}"),
        }
        assert_eq!(std::fs::read(&dest).unwrap(), body);
        let segs = segments_out.lock().await.clone();
        if !segs.is_empty() {
            assert_eq!(segs.len(), 1);
            assert_eq!(segs[0].len(), body.len() as u64);
            assert_eq!(segs[0].end_byte, body.len() as u64 - 1);
        }
        assert!(
            !(segs.len() == 1 && segs[0].len() == 1),
            "未知总长不得伪造 1 字节分段"
        );
    }

    #[test]
    fn content_range_parser_and_validation_are_strict() {
        assert_eq!(
            parse_content_range("bytes 0-0/12345"),
            Some(ContentRange {
                start: 0,
                end: 0,
                total: Some(12345)
            })
        );
        assert_eq!(
            parse_content_range("bytes 10-19/*"),
            Some(ContentRange {
                start: 10,
                end: 19,
                total: None
            })
        );
        assert!(parse_content_range("bytes 10-5/20").is_none());
        assert!(parse_content_range("items 0-0/1").is_none());
        assert!(parse_content_range("bytes 0-0/abc").is_none());
        assert!(parse_content_range("bytes 0-10/10").is_none());

        assert!(validate_segment_content_range(Some("bytes 100-199/1000"), 100, 199, Some(1000)).is_ok());
        assert_eq!(
            validate_segment_content_range(None, 0, 0, Some(10)).unwrap_err().0,
            FailKind::Protocol
        );
        assert_eq!(
            validate_segment_content_range(Some("bytes 1-9/10"), 0, 9, Some(10))
                .unwrap_err()
                .0,
            FailKind::Protocol
        );
        assert_eq!(
            validate_segment_content_range(Some("bytes 0-8/10"), 0, 9, Some(10))
                .unwrap_err()
                .0,
            FailKind::Protocol
        );
        assert_eq!(
            validate_segment_content_range(Some("bytes 0-9/11"), 0, 9, Some(10))
                .unwrap_err()
                .0,
            FailKind::Protocol
        );
        assert_eq!(
            validate_segment_content_range(Some("bytes 0-9/*"), 0, 9, Some(10))
                .unwrap_err()
                .0,
            FailKind::Protocol
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn rejects_mismatched_content_range_without_writing() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let url = spawn_scripted_server(move |req| {
            let Some((start, end)) = request_range(req) else {
                return format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes();
            };
            if start == 0 && end == Some(0) {
                return http_response(
                    "206 Partial Content",
                    &[
                        ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                        ("Accept-Ranges", "bytes".to_string()),
                    ],
                    b"X",
                );
            }
            let end = end.unwrap_or(TOTAL - 1);
            format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: 0\r\nContent-Range: bytes {}-{}/{}\r\nConnection: close\r\n\r\n",
                start + 1,
                end,
                TOTAL
            )
            .into_bytes()
        })
        .await;
        let dir = tmpdir("bad_cr");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let _ = std::fs::remove_file(format!("{dest}.part0"));
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 1,
            max_retries: 0,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::Protocol),
            other => panic!("Content-Range 不符应协议失败，实际 {other:?}"),
        }
        assert!(!Path::new(&dest).exists());
        assert!(!Path::new(&format!("{dest}.part0")).exists(), "校验失败前不得写入");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn rejects_200_in_segmented_download_without_writing() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let url = spawn_scripted_server(move |req| {
            if let Some((start, end)) = request_range(req) {
                if start == 0 && end == Some(0) {
                    return http_response(
                        "206 Partial Content",
                        &[
                            ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                            ("Accept-Ranges", "bytes".to_string()),
                        ],
                        b"X",
                    );
                }
            }
            format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes()
        })
        .await;
        let dir = tmpdir("reject_200_seg");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        for i in 0..2 {
            let _ = std::fs::remove_file(format!("{dest}.part{i}"));
        }
        let _ = std::fs::remove_file(&dest);
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 2,
            max_retries: 0,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::Protocol),
            other => panic!("分段场景收到 200 必须拒绝，实际 {other:?}"),
        }
        assert!(!Path::new(&dest).exists());
        for i in 0..2 {
            assert!(
                !Path::new(&format!("{dest}.part{i}")).exists(),
                "被拒绝的 200 响应不得写入 part{i}"
            );
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn rejects_200_on_nonzero_range_start_and_preserves_part() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let url = spawn_scripted_server(move |req| {
            if let Some((start, end)) = request_range(req) {
                if start == 0 && end == Some(0) {
                    return http_response(
                        "206 Partial Content",
                        &[
                            ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                            ("Accept-Ranges", "bytes".to_string()),
                        ],
                        b"X",
                    );
                }
            }
            format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes()
        })
        .await;
        let dir = tmpdir("reject_200_resume");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let part0 = format!("{dest}.part0");
        std::fs::write(&part0, vec![9u8; 1024]).unwrap();
        let _ = std::fs::remove_file(&dest);
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 1,
            max_retries: 0,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::Protocol),
            other => panic!("start>0 收到 200 必须拒绝，实际 {other:?}"),
        }
        assert!(!Path::new(&dest).exists());
        assert_eq!(
            std::fs::metadata(&part0).unwrap().len(),
            1024,
            "被拒绝的 200 不得覆盖已有分段数据"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn response_body_overflowing_segment_is_rejected() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let body: Vec<u8> = vec![6u8; (TOTAL / 2 + 10) as usize];
        let url = spawn_scripted_server(move |req| {
            let Some((start, end)) = request_range(req) else {
                return format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes();
            };
            if start == 0 && end == Some(0) {
                return http_response(
                    "206 Partial Content",
                    &[
                        ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                        ("Accept-Ranges", "bytes".to_string()),
                    ],
                    b"X",
                );
            }
            let end = end.unwrap_or(TOTAL - 1);
            // 声明正确的 Content-Range，但响应体故意比段长多 10 字节
            let mut out = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {start}-{end}/{TOTAL}\r\nConnection: close\r\n\r\n",
                body.len()
            )
            .into_bytes();
            out.extend_from_slice(&body);
            out
        })
        .await;
        let dir = tmpdir("overflow_seg");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        for i in 0..2 {
            let _ = std::fs::remove_file(format!("{dest}.part{i}"));
        }
        let _ = std::fs::remove_file(&dest);
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 2,
            max_retries: 0,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, .. } => assert_eq!(kind, FailKind::Protocol),
            other => panic!("响应体超过段长必须协议失败，实际 {other:?}"),
        }
        assert!(!Path::new(&dest).exists());
        for i in 0..2 {
            let p = format!("{dest}.part{i}");
            if let Ok(m) = std::fs::metadata(&p) {
                assert!(
                    m.len() <= TOTAL / 2,
                    "part{i} 写入不得超过段长，实际 {}",
                    m.len()
                );
            }
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn truncated_body_error_is_classified_retryable() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let url = spawn_scripted_server(move |req| {
            let Some((start, end)) = request_range(req) else {
                return format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes();
            };
            if start == 0 && end == Some(0) {
                return http_response(
                    "206 Partial Content",
                    &[
                        ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                        ("Accept-Ranges", "bytes".to_string()),
                    ],
                    b"X",
                );
            }
            // 声明完整长度但与 Content-Range 匹配，只发一小段后断开 → body 读取错误
            let mut out = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {TOTAL}\r\nContent-Range: bytes 0-{}/{TOTAL}\r\nETag: \"v1\"\r\nConnection: close\r\n\r\n",
                TOTAL - 1
            )
            .into_bytes();
            out.extend_from_slice(&vec![1u8; 1024]);
            out
        })
        .await;
        let dir = tmpdir("truncated");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let _ = std::fs::remove_file(format!("{dest}.part0"));
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 1,
            max_retries: 0,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        match out {
            Outcome::Failed { kind, message } => {
                assert_ne!(kind, FailKind::Unknown, "body 错误不能落入 Unknown：{message}");
                assert!(
                    matches!(kind, FailKind::Connect | FailKind::Timeout),
                    "body 读取错误应归为可重试的 Connect/Timeout，实际 {kind:?}: {message}"
                );
                assert!(kind.is_retryable());
            }
            other => panic!("截断响应应失败，实际 {other:?}"),
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cancel_during_rate_limit_wait_is_prompt() {
        let body = vec![1u8; 2 * 1024 * 1024];
        let url = spawn_serving_body(body).await;
        let dir = tmpdir("cancel_rl");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel2 = cancel.clone();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 1,
            speed_limit_bps: Some(1024),
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let handle =
            tokio::spawn(async move { run(&client, &params, sink, cancel2).await });
        tokio::time::sleep(Duration::from_millis(150)).await;
        let t = Instant::now();
        cancel.store(true, Ordering::SeqCst);
        let out = tokio::time::timeout(Duration::from_millis(900), handle)
            .await
            .expect("限速等待中的取消必须及时")
            .unwrap();
        assert!(matches!(out, Outcome::Cancelled), "实际 {out:?}");
        assert!(
            t.elapsed() < Duration::from_millis(400),
            "取消延迟过大：{:?}",
            t.elapsed()
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cancel_during_retry_backoff_is_prompt() {
        const TOTAL: u64 = 2 * 1024 * 1024;
        let segment_hits = Arc::new(AtomicUsize::new(0));
        let hits2 = segment_hits.clone();
        let url = spawn_scripted_server(move |req| {
            let Some((start, end)) = request_range(req) else {
                return format!("HTTP/1.1 200 OK\r\nContent-Length: {TOTAL}\r\nConnection: close\r\n\r\n").into_bytes();
            };
            if start == 0 && end == Some(0) {
                return http_response(
                    "206 Partial Content",
                    &[
                        ("Content-Range", format!("bytes 0-0/{TOTAL}")),
                        ("Accept-Ranges", "bytes".to_string()),
                    ],
                    b"X",
                );
            }
            hits2.fetch_add(1, Ordering::SeqCst);
            b"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec()
        })
        .await;
        let dir = tmpdir("cancel_backoff");
        let dest = dir.join("out.bin").to_string_lossy().to_string();
        let _ = std::fs::remove_file(&dest);
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel2 = cancel.clone();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 1,
            max_retries: 4,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let handle =
            tokio::spawn(async move { run(&client, &params, sink, cancel2).await });
        // 等首轮分段请求失败并进入退避
        let deadline = Instant::now() + Duration::from_secs(2);
        while segment_hits.load(Ordering::SeqCst) == 0 && Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert!(segment_hits.load(Ordering::SeqCst) > 0, "应已尝试过分段请求");
        tokio::time::sleep(Duration::from_millis(50)).await;
        let t = Instant::now();
        cancel.store(true, Ordering::SeqCst);
        let out = tokio::time::timeout(Duration::from_millis(500), handle)
            .await
            .expect("退避中的取消必须及时")
            .unwrap();
        assert!(matches!(out, Outcome::Cancelled), "实际 {out:?}");
        assert!(
            t.elapsed() < Duration::from_millis(300),
            "退避取消失效：{:?}",
            t.elapsed()
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn nested_dest_creates_parents_after_ancestor_disk_check() {
        let body = vec![4u8; 2 * 1024 * 1024];
        let url = spawn_serving_body(body.clone()).await;
        let dir = tmpdir("nested");
        let nested_dir = dir.join("a/b/c");
        let _ = std::fs::remove_dir_all(&nested_dir);
        let dest = nested_dir.join("out.bin").to_string_lossy().to_string();
        let params = DownloadParams {
            url,
            dest: dest.clone(),
            connections: 2,
            ..Default::default()
        };
        let client = reqwest::Client::new();
        let sink: Arc<dyn ProgressSink> = Arc::new(OptNoopSink);
        let out = run(&client, &params, sink, Arc::new(AtomicBool::new(false))).await;
        assert!(matches!(out, Outcome::Completed { .. }), "实际 {out:?}");
        assert_eq!(std::fs::read(&dest).unwrap(), body);
    }

    #[test]
    fn disk_requirement_covers_peak_and_rejects_overflow() {
        assert_eq!(
            required_disk_bytes(100),
            Some(100 * 2 + (16 << 20)),
            "峰值预检应按 2x total + 余量"
        );
        assert_eq!(
            required_disk_bytes(0),
            Some(16 << 20)
        );
        assert!(required_disk_bytes(u64::MAX).is_none());
        assert!(required_disk_bytes((1u64 << 63) + 1).is_none());
        assert!(required_disk_bytes(MAX_TOTAL_BYTES + 1).is_none());
        assert!(required_disk_bytes(MAX_TOTAL_BYTES).is_some());

        let dir = tmpdir("ancestor");
        let nested = dir.join("missing/one/two/out.bin");
        let anc = nearest_existing_dir(&nested.to_string_lossy()).unwrap();
        assert!(anc.exists());
        assert!(!anc.ends_with("two"));
        assert!(!anc.ends_with("missing"));

        let err = check_disk_space(&nested.to_string_lossy(), u64::MAX).unwrap_err();
        assert_eq!(err.0, FailKind::Disk);
    }
}
