//! 任务调度与生命周期：并发上限、优先级、防重复、暂停/恢复/取消/重试。
//!
//! 这一层是"任务管理"的归属地，也是**防重复任务**的正确位置：
//! 既有 Dart 实现只在"已完成且文件有效"时短路，任务在跑/排队时再点一次会**再起一个 run**
//! （上一轮排查出的缺口）。这里改为：同键任务处于活动态时**直接返回既有任务**，不新建 run。
//!
//! 并发额度的真源是 DB（`status IN (connecting, downloading)` 计数），
//! 不用内存计数器——避免崩溃恢复/异常路径导致计数漂移。

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use gstore_contract::error::ModuleError;
use tokio::sync::Notify;

use crate::dedup::{self, ConflictPolicy};
use crate::engine::{self, DownloadParams, Outcome, ProgressSink};
use crate::model::{now_ms, FailKind, ProgressEvent, Segment, ServerMeta, Task, TaskStatus};
use crate::store::{self, SharedConn};

/// 单任务连接数硬上限（与配置 schema / lib.rs 的 clamp 保持一致）。
pub const MAX_CONNECTIONS: u32 = 16;
/// 单任务连接数下限。
pub const MIN_CONNECTIONS: u32 = 1;
/// 进度写库/事件的最小间隔。
const PROGRESS_THROTTLE: Duration = Duration::from_millis(500);
/// 活动任务被 restart/retry/remove/replace 取代时等待旧 run 退出的上限。
const RUN_CANCEL_WAIT: Duration = Duration::from_secs(5);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn clamp_connections(c: u32) -> u32 {
    c.clamp(MIN_CONNECTIONS, MAX_CONNECTIONS)
}

/// 在同步回调或 FFI 线程里将阻塞型 DB/文件操作移出 Tokio multi-thread worker，
/// 避免 SQLite 锁等待/磁盘 I/O 卡住网络与定时器任务。若当前不在 Tokio 运行时
/// （例如单元测试直接调用），退化为同步执行。
fn run_blocking<T>(f: impl FnOnce() -> T) -> T {
    match tokio::runtime::Handle::try_current() {
        Ok(handle) if handle.runtime_flavor() == tokio::runtime::RuntimeFlavor::MultiThread => {
            tokio::task::block_in_place(f)
        }
        _ => f(),
    }
}

async fn get_task_blocking(conn: SharedConn, id: u64) -> Result<Option<Task>, String> {
    tokio::task::spawn_blocking(move || store::get_task(&conn, id))
        .await
        .map_err(|e| format!("get_task blocking task failed: {e}"))?
}

/// 解析单任务实际使用的连接数：多段关闭时恒为 1；否则应用 per-task 覆盖并夹到硬上限。
fn resolve_task_connections(cfg: &SchedulerConfig, per_task: Option<u32>) -> u32 {
    if !cfg.multi_segment_enabled {
        return 1;
    }
    clamp_connections(per_task.unwrap_or(cfg.default_connections))
}

/// 一次 run 的控制句柄。
///
/// generation 用于防止旧 run 在新一轮操作（restart/replace/retry/remove）之后
/// 回写 DB/发终态事件；cancel token 与 pause/cancel 意图绑定到该次 run 本身，
/// 不复用共享 map，避免上一轮意图污染新一轮。
struct RunHandle {
    generation: u64,
    cancel: Arc<AtomicBool>,
    pause_requested: AtomicBool,
    cancel_requested: AtomicBool,
    superseded: AtomicBool,
    /// 引擎已返回、进入终态落库阶段：阻止仍在收尾的 ticker 回调回写进度。
    finished: AtomicBool,
}

impl RunHandle {
    fn new(generation: u64) -> Self {
        Self {
            generation,
            cancel: Arc::new(AtomicBool::new(false)),
            pause_requested: AtomicBool::new(false),
            cancel_requested: AtomicBool::new(false),
            superseded: AtomicBool::new(false),
            finished: AtomicBool::new(false),
        }
    }

    fn is_superseded(&self) -> bool {
        self.superseded.load(Ordering::SeqCst)
    }

    fn is_finished(&self) -> bool {
        self.finished.load(Ordering::SeqCst)
    }
}

/// 清理某次 run 留下的注册表项，并唤醒等待旧 run 退出的同步操作。
struct RunCleanupGuard {
    inner: Arc<Inner>,
    id: u64,
    generation: u64,
}

impl Drop for RunCleanupGuard {
    fn drop(&mut self) {
        {
            let mut runs = lock(&self.inner.runs);
            if runs
                .get(&self.id)
                .map_or(false, |h| h.generation == self.generation)
            {
                runs.remove(&self.id);
            }
            self.inner.run_exit.notify_all();
        }
        #[cfg(test)]
        {
            self.inner.running_now.fetch_sub(1, Ordering::SeqCst);
        }
        self.inner.notify.notify_one();
    }
}

/// 调度配置（面板可通过 `set_config` 调整并发/限速）。
///
/// `multi_segment_enabled` 是 ABI v5 `download.multi_segment.enabled` 的投影：
/// 关闭时**有效连接数恒为 1**，`default_connections` 只在开启时生效。
#[derive(Debug, Clone)]
pub struct SchedulerConfig {
    /// 全局并发任务数上限
    pub max_concurrent: usize,
    /// 多段下载开关（关闭 ⇒ 单连接）
    pub multi_segment_enabled: bool,
    /// 单任务默认并发连接数（分段数；仅在多段开启时生效）
    pub default_connections: u32,
    /// 全局限速（None = 不限速）
    pub speed_limit_bps: Option<u64>,
    pub max_retries: u32,
}

impl Default for SchedulerConfig {
    fn default() -> Self {
        Self {
            max_concurrent: 3, // 与既有 Dart 侧 maxConcurrent 默认值一致
            multi_segment_enabled: true,
            default_connections: engine::DEFAULT_CONNECTIONS,
            speed_limit_bps: None,
            max_retries: engine::DEFAULT_MAX_RETRIES,
        }
    }
}

impl SchedulerConfig {
    /// 实际下发给引擎的连接数：多段关闭时强制单连接，并夹到硬上限。
    pub fn effective_connections(&self) -> u32 {
        if self.multi_segment_enabled {
            clamp_connections(self.default_connections)
        } else {
            1
        }
    }
}

/// 事件出口：由 lib.rs 桥接到 `emit_event`；测试注入假实现。
pub trait TaskEmitter: Send + Sync {
    fn progress(&self, ev: ProgressEvent);
    fn terminal(&self, task: &Task);
    fn log(&self, msg: &str);
}

/// 新增任务的输入（来自 `host.native.call('download.start')`）。
/// 默认 User-Agent（客户端级）。
///
/// 必须始终发一个 UA：部分 CDN/Tengine 有 UA ACL，**空 UA 会被直接 403**。
/// 任务自带的 `User-Agent` 优先（请求层覆盖默认值），所以"默认 + 可追加、不覆盖自带"。
pub const DEFAULT_USER_AGENT: &str = "GStore/1.0 (+android)";

#[derive(Debug, Clone, Default)]
pub struct NewTask {
    /// 资源类型：app / model / asset / file …（下载不只服务应用）
    pub kind: String,
    /// 资源在自身类型下的标识（包名、模型仓库名、资源相对路径…）
    pub resource_id: String,
    pub resource_version: String,
    /// 调用方显式指定的判重键；留空则按 [`crate::dedup::derive_dedup_key`] 派生
    pub dedup_key: Option<String>,
    /// 撞键策略（keep / replace / append）
    pub conflict: ConflictPolicy,
    /// 严格判重：键相同但**来源 URL 不同**、且已有任务已完成时，报冲突而不是静默复用。
    ///
    /// 由调用方按来源语义决定：单源渠道（同版本可能存在多个**同名**构建）应开启；
    /// 镜像类源必须关闭——否则"换镜像重下"会被误报成冲突。
    pub strict_dedup: bool,

    /// 以下为**展示/来源**字段：参与展示与请求，**不参与判重**
    pub app_id: String,
    pub app_name: String,
    pub version: String,
    pub file_name: String,
    pub url: String,
    pub file_path: String,
    /// 下载完成后是否自动安装
    pub install_after_download: bool,

    pub headers: Vec<(String, String)>,
    pub expected_sha256: Option<String>,
    pub priority: i32,
    pub connections: Option<u32>,
}

struct Inner {
    conn: SharedConn,
    rt: tokio::runtime::Handle,
    cfg: Mutex<SchedulerConfig>,
    emitter: Mutex<Option<Arc<dyn TaskEmitter>>>,
    /// 串行化调度/状态迁移与 run 注册；持锁时间仅限短暂 DB/内存操作，绝不跨 await。
    state_lock: Arc<Mutex<()>>,
    /// 当前活动 run（每任务至多一个有效 run；旧 run 被取代后由 superseded 失效）。
    runs: Mutex<HashMap<u64, Arc<RunHandle>>>,
    /// 与 `runs` 配对的退出通知：同步重启/删除等操作等待旧 run 真正退出。
    run_exit: Condvar,
    next_generation: AtomicU64,
    /// 单任务运行期偏好：连接数与自定义请求头（DB headers 为空时的兜底）
    task_connections: Mutex<HashMap<u64, u32>>,
    task_headers: Mutex<HashMap<u64, Vec<(String, String)>>>,
    /// 实例级共享 HTTP 客户端（连接池复用）。
    client: reqwest::Client,
    /// 实例级共享限速器（SchedulerConfig 更新时同步 set_limit）。
    rate_limiter: Arc<engine::SharedRateLimiter>,
    notify: Notify,
    shutdown: AtomicBool,
    /// 测试用：记录同时在跑的峰值
    #[cfg(test)]
    peak_concurrent: std::sync::atomic::AtomicUsize,
    #[cfg(test)]
    running_now: std::sync::atomic::AtomicUsize,
}

pub struct Scheduler {
    inner: Arc<Inner>,
}

impl Scheduler {
    pub fn new(
        conn: SharedConn,
        rt: tokio::runtime::Handle,
        cfg: SchedulerConfig,
        emitter: Arc<dyn TaskEmitter>,
    ) -> Arc<Self> {
        let rate_limiter = Arc::new(engine::SharedRateLimiter::new(cfg.speed_limit_bps));
        let client = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(20))
            .user_agent(DEFAULT_USER_AGENT)
            .build()
            .unwrap_or_default();
        Arc::new(Self {
            inner: Arc::new(Inner {
                conn,
                rt,
                cfg: Mutex::new(cfg),
                emitter: Mutex::new(Some(emitter)),
                state_lock: Arc::new(Mutex::new(())),
                runs: Mutex::new(HashMap::new()),
                run_exit: Condvar::new(),
                next_generation: AtomicU64::new(1),
                task_connections: Mutex::new(HashMap::new()),
                task_headers: Mutex::new(HashMap::new()),
                client,
                rate_limiter,
                notify: Notify::new(),
                shutdown: AtomicBool::new(false),
                #[cfg(test)]
                peak_concurrent: std::sync::atomic::AtomicUsize::new(0),
                #[cfg(test)]
                running_now: std::sync::atomic::AtomicUsize::new(0),
            }),
        })
    }

    /// 启动调度循环（实例创建时调用一次）。
    ///
    /// **启动后立即执行一轮调度**：崩溃恢复后保留为 `Queued` 的任务不等 notify
    /// 就能被拾起；之后每轮被唤醒继续调度。
    pub fn start(self: &Arc<Self>) {
        let inner = self.inner.clone();
        let rt = inner.rt.clone();
        rt.spawn(async move {
            loop {
                if inner.shutdown.load(Ordering::SeqCst) {
                    break;
                }
                Self::dispatch_once(&inner).await;
                if inner.shutdown.load(Ordering::SeqCst) {
                    break;
                }
                inner.notify.notified().await;
            }
        });
    }

    pub fn shutdown(&self) {
        self.inner.shutdown.store(true, Ordering::SeqCst);
        // 唤醒并让所有在跑任务尽快收敛
        let handles: Vec<Arc<RunHandle>> = lock(&self.inner.runs).values().cloned().collect();
        for h in handles {
            h.cancel.store(true, Ordering::SeqCst);
        }
        self.inner.notify.notify_waiters();
    }

    pub fn set_config(&self, cfg: SchedulerConfig) {
        let limit = cfg.speed_limit_bps;
        *lock(&self.inner.cfg) = cfg;
        // 同步更新实例级共享限速器：正在跑的任务也立即按新上限生效。
        self.inner.rate_limiter.set_limit(limit);
        self.inner.notify.notify_one();
    }

    pub fn config(&self) -> SchedulerConfig {
        lock(&self.inner.cfg).clone()
    }

    /// 新增下载。
    ///
    /// **防重复**：同 `(app_id, version, file_name)` 已有活动任务 → 直接返回它，
    /// 不再起第二个 run（既有实现缺的正是这一条）。
    /// 已完成且文件仍在 → 也直接复用（不重复下载）。
    pub fn add(self: &Arc<Self>, spec: NewTask) -> Result<Task, ModuleError> {
        if spec.url.trim().is_empty() {
            return Err(ModuleError::invalid_arg("url 不能为空"));
        }
        if spec.file_path.trim().is_empty() {
            return Err(ModuleError::invalid_arg("file_path 不能为空"));
        }

        // ---- 判重：逻辑键 + 调用方策略 ----
        // id 是代理键（DB 自增，Rust 生成并管理）；dedup_key 才是"什么算同一个下载"。
        let base_key = dedup::derive_dedup_key(&dedup::DedupInput {
            explicit_key: spec.dedup_key.clone(),
            kind: spec.kind.clone(),
            resource_id: spec.resource_id.clone(),
            resource_version: spec.resource_version.clone(),
            file_name: spec.file_name.clone(),
            url: spec.url.clone(),
            dest_path: spec.file_path.clone(),
        });

        let now = now_ms();

        loop {
            let state = lock(&self.inner.state_lock);

            // 先把"可能要复用的那条"找出来，再做落盘路径检查 ——
            // 顺序反了会把"自己"算成冲突（同一个任务当然占着自己的目标路径）。
            let mut key = base_key.clone();
            let mut existing = store::find_by_dedup_key(&self.inner.conn, &key)
                .map_err(ModuleError::internal)?;
            let mut reset_progress = false;

            match spec.conflict {
                ConflictPolicy::Keep => {
                    if let Some(prev) = existing.as_ref() {
                        if prev.status.is_active() {
                            // ★ 防重复任务：直接复用，不新建 run
                            self.log(&format!(
                                "download: 任务已存在（id={} status={:?} key={}），复用而不重复创建",
                                prev.id, prev.status, prev.dedup_key
                            ));
                            return Ok(prev.clone());
                        }
                        if prev.status == TaskStatus::Completed
                            && std::path::Path::new(&prev.file_path).exists()
                        {
                            // 严格判重：同名同版本但来源不同 → 可疑碰撞（如两个同名构建）。
                            // 报出来让调用方决定，不静默覆盖。
                            if spec.strict_dedup && !prev.url.is_empty() && prev.url != spec.url {
                                return Err(ModuleError::invalid_arg(&format!(
                                    "已存在同名任务但来源不同（id={}）：已有 {} ，本次 {} 。\
                                     如确认是两个不同的下载，请显式指定 dedupKey，或用 conflict=append 另存一份",
                                    prev.id, prev.url, spec.url
                                )));
                            }
                            self.log(&format!(
                                "download: 任务已完成且文件有效（id={}），跳过",
                                prev.id
                            ));
                            return Ok(prev.clone());
                        }
                    }
                }
                ConflictPolicy::Replace => {
                    if let Some(prev) = existing.as_ref() {
                        // 沿用同一行、同一 id（外部持有的 id 与取消 token 都不作废），只清进度
                        reset_progress = true;
                        self.log(&format!(
                            "download: 按 replace 策略重下（id={}）",
                            prev.id
                        ));
                    }
                }
                ConflictPolicy::Append => {
                    if existing.is_some() {
                        let mut n = 2u32;
                        loop {
                            let cand = dedup::with_suffix(&base_key, n);
                            let taken = store::find_by_dedup_key(&self.inner.conn, &cand)
                                .map_err(ModuleError::internal)?
                                .is_some();
                            if !taken {
                                key = cand;
                                existing = None;
                                break;
                            }
                            n += 1;
                            if n > 999 {
                                return Err(ModuleError::internal("append 唯一后缀已达上限"));
                            }
                        }
                        self.log(&format!(
                            "download: 按 append 策略另建任务（key={}）",
                            key
                        ));
                    }
                }
            }

            // 正确性兜底：同一落盘路径不允许两个**活动**任务（两个 writer 必然互相破坏）。
            // schema 层有 `ux_download_task_active_dest` 兜底，这里是为了给出可读错误。
            // 注意排除"将要复用的自身"。
            if let Some(other) = store::find_active_by_dest(
                &self.inner.conn,
                &spec.file_path,
                existing.as_ref().map(|t| t.id),
            )
            .map_err(ModuleError::internal)?
            {
                return Err(ModuleError::invalid_arg(&format!(
                    "目标路径已被活动任务占用（id={}，key={}）：{}",
                    other.id, other.dedup_key, spec.file_path
                )));
            }

            // 若将复用/替换的行仍有活动 run（例如 replace 命中正在下载的任务），
            // 先使其失效并等旧 run 退出，避免两个 writer 同时动同一文件/DB。
            let prev_id = existing.as_ref().map(|t| t.id);
            if let Some(prev) = existing.as_ref() {
                if let Some(gen) = Self::mark_superseded_locked(&self.inner, prev.id) {
                    drop(state);
                    self.wait_for_run_generation(prev.id, gen, RUN_CANCEL_WAIT);
                    continue;
                }
            }

            let keep = existing.as_ref();

            // 把「最终生效的 UA」并入任务 headers 再落库。
            //
            // 默认 UA 是 client 级设置（reqwest 自动附加），原本不进任务记录，
            // 于是面板看不到"这次到底发了什么 UA"——而它恰恰常是关键
            // （ModelScope 那类 CDN 有 UA ACL，空 UA 直接 403）。
            // 调用方自带 UA（如 Vivo）时**保留其值**，不覆盖。
            let mut headers = spec.headers.clone();
            if !headers.iter().any(|(k, _)| k.eq_ignore_ascii_case("user-agent")) {
                headers.push(("User-Agent".to_string(), DEFAULT_USER_AGENT.to_string()));
            }

            if reset_progress {
                if let Some(prev) = existing.as_ref() {
                    remove_disk_artifacts(&prev.file_path, &prev.segments);
                    store::clear_segments(&self.inner.conn, prev.id)
                        .map_err(ModuleError::internal)?;
                }
            }

            let task = Task {
                id: 0,
                dedup_key: key.clone(),
                headers,
                install_after_download: spec.install_after_download,
                last_started_at: now,
                kind: spec.kind.clone(),
                resource_id: spec.resource_id.clone(),
                resource_version: spec.resource_version.clone(),
                app_id: spec.app_id.clone(),
                app_name: spec.app_name.clone(),
                version: spec.version.clone(),
                file_name: spec.file_name.clone(),
                url: spec.url.clone(),
                file_path: spec.file_path.clone(),
                total: if reset_progress { 0 } else { keep.map(|t| t.total).unwrap_or(0) },
                received: if reset_progress { 0 } else { keep.map(|t| t.received).unwrap_or(0) },
                status: TaskStatus::Queued,
                speed_bps: 0,
                eta_sec: None,
                error: None,
                fail_kind: None,
                retries: 0,
                segments: if reset_progress {
                    Vec::new()
                } else {
                    keep.map(|t| t.segments.clone()).unwrap_or_default()
                },
                server_meta: if reset_progress {
                    Default::default()
                } else {
                    keep.map(|t| t.server_meta.clone()).unwrap_or_default()
                },
                expected_sha256: spec.expected_sha256.clone(),
                actual_sha256: None,
                priority: spec.priority,
                queue_reason: None,
                created_at: keep.map(|t| t.created_at).unwrap_or(now),
                updated_at: now,
            };

            let id =
                store::upsert_task(&self.inner.conn, &task).map_err(ModuleError::internal)?;
            // 单任务连接数等 per-task 配置随 extras 传给运行时（存 DB 无意义，属运行时偏好）
            if let Some(c) = spec.connections {
                lock(&self.inner.task_connections).insert(id, clamp_connections(c));
            } else {
                lock(&self.inner.task_connections).remove(&id);
            }
            if !spec.headers.is_empty() {
                lock(&self.inner.task_headers).insert(id, spec.headers.clone());
            } else {
                lock(&self.inner.task_headers).remove(&id);
            }
            if reset_progress {
                // 替换后旧的 per-task 覆盖已失效（上面已按新 spec 重设）
                if let Some(pid) = prev_id {
                    if pid != id {
                        lock(&self.inner.task_connections).remove(&pid);
                        lock(&self.inner.task_headers).remove(&pid);
                    }
                }
            }

            let saved = store::get_task(&self.inner.conn, id)
                .map_err(ModuleError::internal)?
                .ok_or_else(|| ModuleError::internal("任务写入后读取失败"))?;
            drop(state);
            self.inner.notify.notify_one();
            return Ok(saved);
        }
    }

    pub fn pause(&self, id: u64) -> Result<(), ModuleError> {
        let state = lock(&self.inner.state_lock);
        let t = self.require(id)?;
        if t.status.is_terminal() || t.status == TaskStatus::Paused {
            return Ok(()); // 终态/已暂停无需处理
        }

        if let Some(h) = lock(&self.inner.runs).get(&id).cloned() {
            // 活动 run：只发暂停意图 + 取消引擎，不提前改 DB 状态
            //（提前改 Paused 会让 active_count 掉下来，并发额度被提前释放）。
            if !h.cancel_requested.load(Ordering::SeqCst)
                && !h.superseded.load(Ordering::SeqCst)
            {
                h.pause_requested.store(true, Ordering::SeqCst);
                h.cancel.store(true, Ordering::SeqCst);
            }
            if t.status.is_active() {
                return Ok(());
            }
        }

        // 还在排队没开跑 → 原子落暂停态（否则调度器会把它捞起来）
        let ok = match t.status {
            TaskStatus::Queued => transition_status(
                &self.inner.conn,
                id,
                &[TaskStatus::Queued],
                TaskStatus::Paused,
                Some("已暂停"),
                false,
                true,
            )
            .map_err(ModuleError::internal)?,
            TaskStatus::Connecting | TaskStatus::Downloading => transition_status(
                &self.inner.conn,
                id,
                &[TaskStatus::Connecting, TaskStatus::Downloading],
                TaskStatus::Paused,
                Some("已暂停"),
                false,
                true,
            )
            .map_err(ModuleError::internal)?,
            _ => false,
        };
        drop(state);
        if ok {
            self.inner.notify.notify_one();
        }
        Ok(())
    }

    pub fn resume(self: &Arc<Self>, id: u64) -> Result<(), ModuleError> {
        loop {
            let state = lock(&self.inner.state_lock);
            let t = self.require(id)?;
            if !matches!(
                t.status,
                TaskStatus::Paused | TaskStatus::Failed | TaskStatus::Cancelled
            ) {
                return Ok(());
            }
            // 若该行还有旧 run 在退出途中，先失效并等它结束，避免与新 run 重叠。
            if let Some(gen) = Self::mark_superseded_locked(&self.inner, id) {
                drop(state);
                self.wait_for_run_generation(id, gen, RUN_CANCEL_WAIT);
                continue;
            }
            let bad_segments = t.status == TaskStatus::Failed
                && matches!(
                    t.fail_kind,
                    Some(FailKind::ServerChanged | FailKind::Checksum)
                );
            if bad_segments {
                // ServerChanged/Checksum 失败后的旧分段不可复用：resume 与 retry 同样
                // 清理落盘临时文件、DB 分段与 server_meta，按全新下载重新开始。
                remove_disk_artifacts(&t.file_path, &t.segments);
                store::clear_segments(&self.inner.conn, id).map_err(ModuleError::internal)?;
                let now = now_ms();
                let mut updated = t;
                updated.segments = Vec::new();
                updated.received = 0;
                updated.total = 0;
                updated.speed_bps = 0;
                updated.eta_sec = None;
                updated.error = None;
                updated.fail_kind = None;
                updated.server_meta = ServerMeta::default();
                updated.actual_sha256 = None;
                updated.status = TaskStatus::Queued;
                updated.queue_reason = None;
                updated.last_started_at = now;
                updated.updated_at = now;
                let ok = reset_requeued_row(&self.inner.conn, &updated)
                    .map_err(ModuleError::internal)?;
                drop(state);
                if !ok {
                    return Err(ModuleError::instance_not_found(id));
                }
                self.inner.notify.notify_one();
                return Ok(());
            }
            let ok = transition_status(
                &self.inner.conn,
                id,
                &[TaskStatus::Paused, TaskStatus::Failed, TaskStatus::Cancelled],
                TaskStatus::Queued,
                None,
                true,
                true,
            )
            .map_err(ModuleError::internal)?;
            drop(state);
            if ok {
                self.inner.notify.notify_one();
            }
            return Ok(());
        }
    }

    /// 取消：不保留"可续传"语义（用户明确不要了），但**不删已下载数据**，
    /// 由 UI 决定是否同时清理文件（`remove` 才删）。
    ///
    /// 注意：对**活动任务**只设置取消 token，不直接写终态——必须等 run 真正退出后
    /// 才由 run_task 落 Cancelled，否则并发额度会被提前释放导致超并发。
    /// 终态（Completed/Failed/Cancelled）不可被 cancel 覆盖。
    pub fn cancel(&self, id: u64) -> Result<(), ModuleError> {
        let state = lock(&self.inner.state_lock);
        let t = self.require(id)?;
        if t.status.is_terminal() {
            return Ok(());
        }

        if let Some(h) = lock(&self.inner.runs).get(&id).cloned() {
            h.pause_requested.store(false, Ordering::SeqCst);
            h.cancel_requested.store(true, Ordering::SeqCst);
            h.cancel.store(true, Ordering::SeqCst);
        }

        let ok = match t.status {
            TaskStatus::Queued => transition_status(
                &self.inner.conn,
                id,
                &[TaskStatus::Queued],
                TaskStatus::Cancelled,
                Some("已取消"),
                false,
                true,
            )
            .map_err(ModuleError::internal)?,
            TaskStatus::Paused => transition_status(
                &self.inner.conn,
                id,
                &[TaskStatus::Paused],
                TaskStatus::Cancelled,
                Some("已取消"),
                false,
                true,
            )
            .map_err(ModuleError::internal)?,
            TaskStatus::Connecting | TaskStatus::Downloading => {
                // 正常路径：活动 run 持有 token，等它退出后落 Cancelled。
                // 只有进程内根本没有该 run（例如异常残留行）才直接收尾释放额度。
                if lock(&self.inner.runs).contains_key(&id) {
                    false
                } else {
                    transition_status(
                        &self.inner.conn,
                        id,
                        &[TaskStatus::Connecting, TaskStatus::Downloading],
                        TaskStatus::Cancelled,
                        Some("已取消"),
                        false,
                        true,
                    )
                    .map_err(ModuleError::internal)?
                }
            }
            _ => false,
        };
        drop(state);
        if ok {
            self.inner.notify.notify_one();
        }
        Ok(())
    }

    /// 「重新下载」：清掉落盘分段与进度，**从 0 开始**。
    ///
    /// Replace/Retry/Restart 统一清理 `.part*`/`.merge`/DB 分段/`server_meta`。
    pub fn restart(self: &Arc<Self>, id: u64) -> Result<(), ModuleError> {
        self.requeue_after_cleanup(id, "重新下载")
    }

    /// 重试：同样统一清理落盘分段与 `server_meta`，避免复用坏分段（例如
    /// ServerChanged / Checksum 失败后）导致死循环或拼接损坏。
    pub fn retry(self: &Arc<Self>, id: u64) -> Result<(), ModuleError> {
        self.requeue_after_cleanup(id, "重试")
    }

    fn requeue_after_cleanup(&self, id: u64, label: &str) -> Result<(), ModuleError> {
        loop {
            let state = lock(&self.inner.state_lock);
            let t = store::get_task(&self.inner.conn, id)
                .map_err(ModuleError::internal)?
                .ok_or_else(|| ModuleError::instance_not_found(id))?;
            // 活动任务先失效并等待旧 run 退出，否则旧 run 可能继续写 part 文件。
            if let Some(gen) = Self::mark_superseded_locked(&self.inner, id) {
                drop(state);
                self.wait_for_run_generation(id, gen, RUN_CANCEL_WAIT);
                continue;
            }
            remove_disk_artifacts(&t.file_path, &t.segments);
            store::clear_segments(&self.inner.conn, id).map_err(ModuleError::internal)?;

            let now = now_ms();
            let mut updated = t;
            updated.segments = Vec::new();
            updated.received = 0;
            updated.total = 0;
            updated.speed_bps = 0;
            updated.eta_sec = None;
            updated.error = None;
            updated.fail_kind = None;
            updated.server_meta = ServerMeta::default();
            updated.actual_sha256 = None;
            updated.status = TaskStatus::Queued;
            updated.queue_reason = None;
            updated.last_started_at = now;
            updated.updated_at = now;

            let ok = reset_requeued_row(&self.inner.conn, &updated)
                .map_err(ModuleError::internal)?;
            drop(state);
            if !ok {
                return Err(ModuleError::instance_not_found(id));
            }
            self.log(&format!(
                "download: {label}（已清分段/落盘临时文件/server_meta）id={id}"
            ));
            self.inner.notify.notify_one();
            return Ok(());
        }
    }

    /// 删除任务（含分段与已下载的临时文件）。
    pub fn remove(&self, id: u64) -> Result<(), ModuleError> {
        loop {
            let state = lock(&self.inner.state_lock);
            if let Some(gen) = Self::mark_superseded_locked(&self.inner, id) {
                drop(state);
                self.wait_for_run_generation(id, gen, RUN_CANCEL_WAIT);
                continue;
            }
            if let Some(t) = store::get_task(&self.inner.conn, id).map_err(ModuleError::internal)? {
                // 同步清理：删除是用户显式动作，允许阻塞
                remove_disk_artifacts(&t.file_path, &t.segments);
                let _ = store::clear_segments(&self.inner.conn, id);
            }
            lock(&self.inner.task_headers).remove(&id);
            lock(&self.inner.task_connections).remove(&id);
            let res = store::delete_task(&self.inner.conn, id).map_err(ModuleError::internal);
            drop(state);
            self.inner.notify.notify_one();
            return res;
        }
    }

    /// 标记某任务当前 run 为 superseded 并返回其 generation（调用方需已持 state_lock）。
    ///
    /// 已经 superseded 的 run 返回 `None`：调用方等待过一次超时后可以继续清理/迁移，
    /// 由 superseded 标志保证旧 run 不再回写 DB/事件，同时避免无限等待循环。
    fn mark_superseded_locked(inner: &Arc<Inner>, id: u64) -> Option<u64> {
        let runs = lock(&inner.runs);
        let h = runs.get(&id)?;
        if h.superseded.load(Ordering::SeqCst) {
            return None;
        }
        h.superseded.store(true, Ordering::SeqCst);
        h.cancel.store(true, Ordering::SeqCst);
        Some(h.generation)
    }

    /// 等待指定 generation 的 run 退出（最多 `timeout`，超时后 generation 仍已失效，
    /// 旧 run 的 DB/事件回写会被忽略）。
    fn wait_for_run_generation(&self, id: u64, generation: u64, timeout: Duration) -> bool {
        let mut runs = lock(&self.inner.runs);
        let deadline = Instant::now() + timeout;
        loop {
            match runs.get(&id) {
                Some(h) if h.generation == generation => {}
                _ => return true,
            }
            let now = Instant::now();
            if now >= deadline {
                return false;
            }
            let (guard, wait_res) = self
                .inner
                .run_exit
                .wait_timeout(runs, deadline - now)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            runs = guard;
            if wait_res.timed_out() {
                // 再检查一次条件，避免刚超时但恰好退出。
                if !matches!(runs.get(&id), Some(h) if h.generation == generation) {
                    return true;
                }
                return false;
            }
        }
    }

    pub fn get(&self, id: u64) -> Result<Option<Task>, ModuleError> {
        store::get_task(&self.inner.conn, id).map_err(ModuleError::internal)
    }

    pub fn list(&self, filter: &[TaskStatus]) -> Result<Vec<Task>, ModuleError> {
        store::list_tasks(&self.inner.conn, filter).map_err(ModuleError::internal)
    }

    /// 调度一轮：按优先级取排队任务，直到并发额度用满。
    async fn dispatch_once(inner: &Arc<Inner>) {
        loop {
            // 持有 state_lock 完成"检查额度 → 取任务 → 注册 run → 原子迁移 Connecting"，
            // 与 cancel/pause/resume/restart/replace 串行，避免状态检查与迁移之间的 ABA。
            let state = lock(&inner.state_lock);
            let max = lock(&inner.cfg).max_concurrent.max(1);
            let active = Self::active_count(&inner.conn);
            if active >= max {
                // 排队中的任务标注"为什么还没开始"，面板可直接展示
                let _ = Self::mark_waiting(&inner.conn, active, max);
                drop(state);
                return;
            }
            let next = match Self::pick_next(&inner.conn) {
                Ok(Some(t)) => t,
                Ok(None) => {
                    drop(state);
                    return;
                }
                Err(e) => {
                    drop(state);
                    Self::log_inner(inner, &format!("dispatch 查询失败: {e}"));
                    return;
                }
            };
            let id = next.id;

            // 先注册 run 控制句柄（含 generation/cancel token），再迁移 DB 状态；
            // 这样一旦状态变为 Connecting，cancel/pause 一定能找到 token。
            let handle = {
                let mut runs = lock(&inner.runs);
                if let Some(existing) = runs.get(&id) {
                    if !existing.is_superseded() {
                        // 异常残留的活动 run：本轮不重复拉起，等它退出后再调度。
                        drop(runs);
                        drop(state);
                        return;
                    }
                }
                let generation = inner.next_generation.fetch_add(1, Ordering::SeqCst);
                let h = Arc::new(RunHandle::new(generation));
                runs.insert(id, h.clone());
                h
            };

            let claimed = transition_status(
                &inner.conn,
                id,
                &[TaskStatus::Queued],
                TaskStatus::Connecting,
                None,
                false,
                true,
            )
            .unwrap_or(false);
            if !claimed {
                let mut runs = lock(&inner.runs);
                if runs
                    .get(&id)
                    .map_or(false, |h| h.generation == handle.generation)
                {
                    runs.remove(&id);
                }
                drop(runs);
                drop(state);
                continue;
            }
            drop(state);
            let inner2 = inner.clone();
            inner.rt.spawn(async move {
                Self::run_task(inner2, id, handle).await;
            });
        }
    }

    /// 并发额度真源：DB 里处于 connecting/downloading 的行数。
    fn active_count(conn: &SharedConn) -> usize {
        let Ok(c) = conn.lock() else { return 0 };
        c.query_row(
            "SELECT COUNT(*) FROM download_task WHERE status IN (?1, ?2)",
            rusqlite::params![
                TaskStatus::Connecting.as_i32(),
                TaskStatus::Downloading.as_i32()
            ],
            |r| r.get::<_, i64>(0),
        )
        .unwrap_or(0) as usize
    }

    /// 取下一个待调度任务：优先级降序，同优先级按创建顺序（FIFO，避免饿死）。
    fn pick_next(conn: &SharedConn) -> Result<Option<Task>, String> {
        let id: Option<i64> = {
            let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
            c.query_row(
                "SELECT id FROM download_task WHERE status=?1 ORDER BY priority DESC, id ASC LIMIT 1",
                rusqlite::params![TaskStatus::Queued.as_i32()],
                |r| r.get(0),
            )
            .ok()
        };
        match id {
            Some(id) => store::get_task(conn, id as u64),
            None => Ok(None),
        }
    }

    fn mark_waiting(conn: &SharedConn, active: usize, max: usize) -> Result<(), String> {
        let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        c.execute(
            "UPDATE download_task SET queue_reason=?1 WHERE status=?2",
            rusqlite::params![
                format!("等待并发额度（{active}/{max} 进行中）"),
                TaskStatus::Queued.as_i32()
            ],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    fn require(&self, id: u64) -> Result<Task, ModuleError> {
        store::get_task(&self.inner.conn, id)
            .map_err(ModuleError::internal)?
            .ok_or_else(|| ModuleError::instance_not_found(id))
    }

    fn log(&self, msg: &str) {
        Self::log_inner(&self.inner, msg);
    }

    fn log_inner(inner: &Arc<Inner>, msg: &str) {
        if let Some(e) = lock(&inner.emitter).as_ref() {
            e.log(msg);
        }
    }

    /// 真正执行一个任务：建参数 → 跑引擎 → 落终态 → 释放额度。
    async fn run_task(inner: Arc<Inner>, id: u64, handle: Arc<RunHandle>) {
        #[cfg(test)]
        {
            let n = inner.running_now.fetch_add(1, Ordering::SeqCst) + 1;
            inner.peak_concurrent.fetch_max(n, Ordering::SeqCst);
        }
        // 无论从哪条路径返回：移除本 generation 的注册表项、唤醒等待者、
        // 递减测试计数并通知调度器继续。
        let _guard = RunCleanupGuard {
            inner: inner.clone(),
            id,
            generation: handle.generation,
        };

        let task = match get_task_blocking(inner.conn.clone(), id).await {
            Ok(Some(t)) => t,
            _ => return,
        };
        if handle.is_superseded() {
            return;
        }

        let cfg = lock(&inner.cfg).clone();
        // 优先使用 DB 中持久化的 task.headers（修复进程重启后内存 task_headers 丢失）；
        // 仅对历史空 headers 行回退到内存兜底。
        let mut headers = task.headers.clone();
        if headers.is_empty() {
            headers = lock(&inner.task_headers)
                .get(&id)
                .cloned()
                .unwrap_or_default();
        }
        let per_task_connections = lock(&inner.task_connections).get(&id).copied();
        let connections = resolve_task_connections(&cfg, per_task_connections);

        // 分段容器交给引擎复用；run 结束后据此按“变化才落库”做最终 flush。
        let shared_segments: Arc<tokio::sync::Mutex<Vec<Segment>>> =
            Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let last_saved_segments: Arc<Mutex<Vec<Segment>>> =
            Arc::new(Mutex::new(task.segments.clone()));

        let outcome = if handle.cancel.load(Ordering::SeqCst) {
            // Connecting 阶段就被取消/暂停，或实例 shutdown：不进入引擎。
            Outcome::Cancelled
        } else {
            let params = DownloadParams {
                url: task.url.clone(),
                dest: task.file_path.clone(),
                headers,
                connections,
                expected_sha256: task.expected_sha256.clone(),
                max_retries: cfg.max_retries,
                // 保留任务级字段兼容；真正限速由实例级共享限速器统一生效。
                speed_limit_bps: cfg.speed_limit_bps,
                shared_limiter: Some(inner.rate_limiter.clone()),
                segments: task.segments.clone(),
                prev_meta: task.server_meta.clone(),
                // 有历史分段才需要一致性校验（全新下载无需比对）
                verify_server_consistency: !task.segments.is_empty(),
                segments_out: Some(shared_segments.clone()),
            };

            let sink: Arc<dyn ProgressSink> = Arc::new(SchedulerSink {
                conn: inner.conn.clone(),
                emitter: lock(&inner.emitter).clone(),
                task_id: id,
                last_segments: last_saved_segments.clone(),
                run: Some(handle.clone()),
                state_lock: Some(inner.state_lock.clone()),
                progress: Mutex::new(ProgressState::default()),
                min_interval: PROGRESS_THROTTLE,
            });

            engine::run(&inner.client, &params, sink, handle.cancel.clone()).await
        };

        let final_snapshot = shared_segments.lock().await.clone();
        let cleanup_bad_segments = matches!(
            &outcome,
            Outcome::Failed { kind, .. }
                if matches!(kind, FailKind::ServerChanged | FailKind::Checksum)
        );

        let finalized_task: Option<Task> = {
            let finalize_inner = inner.clone();
            let finalize_handle = handle.clone();
            let finalize_last_segments = last_saved_segments.clone();
            let final_snapshot_for_db = final_snapshot.clone();
            match tokio::task::spawn_blocking(move || {
                let _state = lock(&finalize_inner.state_lock);
                finalize_handle.finished.store(true, Ordering::SeqCst);
                if finalize_handle.is_superseded() {
                    None
                } else {
                    // 正常场景：最终分段快照只在变化时落库（幂等最终 flush）。
                    if !cleanup_bad_segments && !final_snapshot_for_db.is_empty() {
                        let mut last = lock(&finalize_last_segments);
                        if *last != final_snapshot_for_db {
                            let _ = store::save_segments(
                                &finalize_inner.conn,
                                id,
                                &final_snapshot_for_db,
                            );
                            *last = final_snapshot_for_db.clone();
                        }
                    }
                    match store::get_task(&finalize_inner.conn, id) {
                        Ok(Some(mut t)) => {
                            let paused = finalize_handle.pause_requested.load(Ordering::SeqCst)
                                && !finalize_handle.cancel_requested.load(Ordering::SeqCst);
                            match outcome {
                                Outcome::Completed { total, sha256 } => {
                                    t.status = TaskStatus::Completed;
                                    t.total = total.max(t.total);
                                    t.received = t.total;
                                    t.speed_bps = 0;
                                    t.eta_sec = None;
                                    t.error = None;
                                    t.fail_kind = None;
                                    t.actual_sha256 = sha256;
                                    t.queue_reason = None;
                                }
                                Outcome::Cancelled => {
                                    if paused {
                                        t.status = TaskStatus::Paused;
                                        t.queue_reason =
                                            Some("已暂停（分段已保留，可继续）".into());
                                    } else {
                                        t.status = TaskStatus::Cancelled;
                                        t.queue_reason = Some("已取消".into());
                                    }
                                    t.speed_bps = 0;
                                    t.eta_sec = None;
                                }
                                Outcome::Failed { kind, message } => {
                                    if paused {
                                        // 暂停过程中恰好失败，按暂停处理更贴近用户预期
                                        t.status = TaskStatus::Paused;
                                        t.queue_reason =
                                            Some("已暂停（分段已保留，可继续）".into());
                                    } else {
                                        t.status = TaskStatus::Failed;
                                        t.error = Some(message);
                                        t.fail_kind = Some(kind);
                                    }
                                    t.speed_bps = 0;
                                    t.eta_sec = None;
                                }
                            }

                            if cleanup_bad_segments {
                                // ServerChanged / Checksum 失败后旧分段/元数据已不可信：
                                // 统一清磁盘临时文件、DB 分段与 server_meta，避免重试复用坏分段。
                                let mut all_segs = t.segments.clone();
                                all_segs.extend(final_snapshot_for_db.iter().cloned());
                                remove_disk_artifacts(&t.file_path, &all_segs);
                                let _ = store::clear_segments(&finalize_inner.conn, id);
                                t.segments.clear();
                                t.server_meta = ServerMeta::default();
                                t.actual_sha256 = None;
                                lock(&finalize_last_segments).clear();
                            } else if paused {
                                // 暂停保留分段：按磁盘实际长度校正已下进度
                                let adjusted = adjust_segments_from_disk(&t);
                                if adjusted != t.segments {
                                    let _ = store::save_segments(
                                        &finalize_inner.conn,
                                        id,
                                        &adjusted,
                                    );
                                    *lock(&finalize_last_segments) = adjusted.clone();
                                    t.segments = adjusted;
                                }
                            }

                            t.updated_at = now_ms();
                            let ok = finalize_task_row(
                                &finalize_inner.conn,
                                &t,
                                &[TaskStatus::Connecting, TaskStatus::Downloading],
                            )
                            .unwrap_or(false);
                            if ok {
                                Some(t)
                            } else {
                                None
                            }
                        }
                        _ => None,
                    }
                }
            })
            .await
            {
                Ok(task) => task,
                Err(error) => {
                    Scheduler::log_inner(
                        &inner,
                        &format!("download: finalize blocking task failed: {error}"),
                    );
                    None
                }
            }
        };

        if let Some(t) = finalized_task {
            if let Some(e) = lock(&inner.emitter).as_ref() {
                e.terminal(&t);
            }
        }
    }
}

/// 条件状态迁移（`WHERE status IN (...)` + `rows_affected` 校验）。
///
/// 返回 Ok(true) 表示恰好一行被迁移；Ok(false) 表示源状态不匹配（被并发操作抢先）。
fn transition_status(
    conn: &SharedConn,
    id: u64,
    from: &[TaskStatus],
    to: TaskStatus,
    reason: Option<&str>,
    clear_error: bool,
    reset_speed: bool,
) -> Result<bool, String> {
    if from.is_empty() {
        return Ok(false);
    }
    let from_sql = from
        .iter()
        .map(|s| s.as_i32().to_string())
        .collect::<Vec<_>>()
        .join(",");
    let mut sets = vec![
        "status=?2".to_string(),
        "queue_reason=?3".to_string(),
        "updated_at=?4".to_string(),
    ];
    if clear_error {
        sets.push("error=NULL".to_string());
        sets.push("fail_kind=NULL".to_string());
    }
    if reset_speed {
        sets.push("speed_bps=0".to_string());
        sets.push("eta_sec=NULL".to_string());
    }
    let sql = format!(
        "UPDATE download_task SET {} WHERE id=?1 AND status IN ({from_sql})",
        sets.join(", ")
    );
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let n = c
        .execute(
            &sql,
            rusqlite::params![id as i64, to.as_i32(), reason, now_ms()],
        )
        .map_err(|e| e.to_string())?;
    check_rows_affected(n)
}

fn check_rows_affected(n: usize) -> Result<bool, String> {
    match n {
        0 => Ok(false),
        1 => Ok(true),
        other => Err(format!("unexpected rows_affected={other}")),
    }
}

fn fail_kind_json(kind: &Option<FailKind>) -> Option<String> {
    kind.as_ref().map(|k| serde_json::to_string(k).unwrap_or_default())
}

/// 终态/状态落库：整行关键字段条件更新，仅允许从活动状态迁移，
/// 防止旧 run 覆盖已经进入终态/新状态的任务。
fn finalize_task_row(
    conn: &SharedConn,
    t: &Task,
    allowed_from: &[TaskStatus],
) -> Result<bool, String> {
    if allowed_from.is_empty() {
        return Ok(false);
    }
    let allowed_sql = allowed_from
        .iter()
        .map(|s| s.as_i32().to_string())
        .collect::<Vec<_>>()
        .join(",");
    let fail_kind = fail_kind_json(&t.fail_kind);
    let server_meta = serde_json::to_string(&t.server_meta).unwrap_or_default();
    let sql = format!(
        "UPDATE download_task SET
            total=?2, received=?3, status=?4, speed_bps=?5, eta_sec=?6,
            error=?7, fail_kind=?8, retries=?9, server_meta=?10,
            actual_sha256=?11, queue_reason=?12, updated_at=?13
         WHERE id=?1 AND status IN ({allowed_sql})"
    );
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let n = c
        .execute(
            &sql,
            rusqlite::params![
                t.id as i64,
                t.total as i64,
                t.received as i64,
                t.status.as_i32(),
                t.speed_bps as i64,
                t.eta_sec.map(|v| v as i64),
                t.error,
                fail_kind,
                t.retries as i64,
                server_meta,
                t.actual_sha256,
                t.queue_reason,
                t.updated_at,
            ],
        )
        .map_err(|e| e.to_string())?;
    check_rows_affected(n)
}

/// retry/restart 的整行重置：回 Queued、清进度/错误/server_meta/actual hash，
/// 并用 `rows_affected` 校验行仍存在。
fn reset_requeued_row(conn: &SharedConn, t: &Task) -> Result<bool, String> {
    let server_meta = serde_json::to_string(&ServerMeta::default()).unwrap_or_default();
    let c = conn.lock().map_err(|_| "db lock poisoned".to_string())?;
    let n = c
        .execute(
            "UPDATE download_task SET
                total=0, received=0, status=?2, speed_bps=0, eta_sec=NULL,
                error=NULL, fail_kind=NULL, server_meta=?3, actual_sha256=NULL,
                queue_reason=NULL, last_started_at=?4, updated_at=?4
             WHERE id=?1",
            rusqlite::params![
                t.id as i64,
                TaskStatus::Queued.as_i32(),
                server_meta,
                t.updated_at,
            ],
        )
        .map_err(|e| e.to_string())?;
    check_rows_affected(n)
}

/// 清理任务对应的落盘临时文件：`.merge`、所有实际分段索引的 `.part{i}`，
/// 以及同目录下 `<dest>.part<digits>` 形式的孤儿分段文件。
fn remove_disk_artifacts(file_path: &str, segments: &[Segment]) {
    let _ = std::fs::remove_file(format!("{file_path}.merge"));
    let mut seen = HashSet::new();
    for s in segments {
        if seen.insert(s.index) {
            let _ = std::fs::remove_file(format!("{file_path}.part{}", s.index));
        }
    }
    let path = Path::new(file_path);
    let Some(file_name) = path.file_name().and_then(|s| s.to_str()) else {
        return;
    };
    let prefix = format!("{file_name}.part");
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if let Ok(entries) = std::fs::read_dir(parent) {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            if let Some(suffix) = name.strip_prefix(&prefix) {
                if !suffix.is_empty() && suffix.chars().all(|c| c.is_ascii_digit()) {
                    let _ = std::fs::remove_file(entry.path());
                }
            }
        }
    }
}

/// 暂停后按磁盘 `.part{i}` 实际长度校正分段进度。
fn adjust_segments_from_disk(task: &Task) -> Vec<Segment> {
    let mut out = task.segments.clone();
    for s in out.iter_mut() {
        let p = format!("{}.part{}", task.file_path, s.index);
        if let Ok(m) = std::fs::metadata(&p) {
            s.received = m.len().min(s.len());
            s.done = s.received == s.len();
        }
    }
    out
}

/// 进度出口节流状态（DB 写入与事件各自按变化 + 500ms 间隔节流）。
#[derive(Default)]
struct ProgressState {
    last_db: Option<(u64, u64, u64, Option<u64>)>,
    last_event: Option<(u64, u64, u64, Option<u64>)>,
    last_db_at: Option<Instant>,
    last_event_at: Option<Instant>,
    /// 节流窗口内发生变化的段快照：留到下一次事件一起下发。
    pending_segments: Option<Vec<Segment>>,
}

/// 进度出口：窄更新 DB（节流）+ 分段变化即增量落库 + 节流上报事件。
struct SchedulerSink {
    conn: SharedConn,
    emitter: Option<Arc<dyn TaskEmitter>>,
    task_id: u64,
    last_segments: Arc<Mutex<Vec<Segment>>>,
    run: Option<Arc<RunHandle>>,
    state_lock: Option<Arc<Mutex<()>>>,
    progress: Mutex<ProgressState>,
    min_interval: Duration,
}

impl ProgressSink for SchedulerSink {
    fn on_progress(&self, received: u64, total: u64, segments: Option<Vec<Segment>>) {
        self.on_progress_ex(received, total, segments, 0, None);
    }

    fn on_progress_ex(
        &self,
        received: u64,
        total: u64,
        segments: Option<Vec<Segment>>,
        speed_bps: u64,
        eta_sec: Option<u64>,
    ) {
        let _state_guard = self.state_lock.as_ref().map(|m| lock(m));
        if let Some(run) = &self.run {
            if run.is_superseded() || run.is_finished() {
                return;
            }
        }
        let now = Instant::now();
        let values = (received, total, speed_bps, eta_sec);

        // 分段快照只在变化时立即落库（store::save_segments 内部做增量 diff）。
        let mut changed_segments: Option<Vec<Segment>> = None;
        if let Some(segs) = segments {
            let mut last = lock(&self.last_segments);
            if *last != segs {
                *last = segs.clone();
                let conn = self.conn.clone();
                let task_id = self.task_id;
                let snapshot = segs.clone();
                run_blocking(move || {
                    let _ = store::save_segments(&conn, task_id, &snapshot);
                });
                changed_segments = Some(segs);
            }
        }

        let mut state = lock(&self.progress);
        let due_db = state
            .last_db_at
            .map_or(true, |t| now.duration_since(t) >= self.min_interval);
        if state.last_db != Some(values) && due_db {
            let conn = self.conn.clone();
            let task_id = self.task_id;
            let updated_at = now_ms();
            run_blocking(move || {
                let _ = store::update_progress(
                    &conn,
                    task_id,
                    received,
                    total,
                    speed_bps,
                    eta_sec,
                    TaskStatus::Downloading,
                    updated_at,
                );
            });
            state.last_db = Some(values);
            state.last_db_at = Some(now);
        }
        if let Some(segs) = changed_segments {
            state.pending_segments = Some(segs);
        }

        let due_event = state
            .last_event_at
            .map_or(true, |t| now.duration_since(t) >= self.min_interval);
        let event_changed = state.last_event != Some(values) || state.pending_segments.is_some();
        if due_event && event_changed {
            state.last_event = Some(values);
            state.last_event_at = Some(now);
            let segs_dto = state.pending_segments.take().map(|segs| {
                segs.iter()
                    .map(|s| crate::model::SegmentDto {
                        index: s.index as i32,
                        start_byte: s.start_byte as i64,
                        end_byte: s.end_byte as i64,
                        received: s.received as i64,
                    })
                    .collect()
            });
            drop(state);
            if let Some(e) = self.emitter.as_ref() {
                e.progress(ProgressEvent {
                    task_id: self.task_id as i64,
                    status: TaskStatus::Downloading.as_i32(),
                    total: total as i64,
                    received: received as i64,
                    speed_bps: speed_bps as i64,
                    eta_sec: eta_sec.map(|v| v as i64),
                    segments: segs_dto,
                    error: None,
                    fail_kind: None,
                });
            }
        }
    }

    fn on_status(&self, status: TaskStatus) {
        let _state_guard = self.state_lock.as_ref().map(|m| lock(m));
        if let Some(run) = &self.run {
            if run.is_superseded() || run.is_finished() {
                return;
            }
        }
        if !matches!(status, TaskStatus::Connecting | TaskStatus::Downloading) {
            return;
        }
        let conn = self.conn.clone();
        let task_id = self.task_id;
        run_blocking(move || {
            let _ = transition_status(
                &conn,
                task_id,
                &[TaskStatus::Connecting, TaskStatus::Downloading],
                status,
                None,
                false,
                false,
            );
        });
    }
}

/// 便捷：把失败分类转成面板文案（lib.rs 组装响应时用）。
pub fn fail_label(k: &FailKind) -> String {
    k.label()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store;
    use crate::test_support::*;
    use std::sync::atomic::AtomicUsize;
    use std::time::Duration;

    /// 严格判重：同键但来源 URL 不同、且已有任务已完成 → 报冲突，不静默覆盖。
    /// 非严格（镜像类源）→ 仍复用，保证"换镜像不产生重复任务"。
    #[test]
    fn strict_dedup_reports_conflict_instead_of_overwriting() {
        let h = harness(SchedulerConfig::default());
        h.rt.block_on(async {
            let mut first = spec("https://src-a/app.apk", "/tmp/sd/app.apk", "sd", 0);
            first.dedup_key = Some("app:sd:1.0".into());
            let t1 = h.sched.add(first).unwrap();

            // 造一条「已完成」且文件存在的同键任务
            let mut done = store::get_task(&h.conn, t1.id).unwrap().unwrap();
            done.status = TaskStatus::Completed;
            store::upsert_task(&h.conn, &done).unwrap();
            std::fs::create_dir_all(std::path::Path::new(&done.file_path).parent().unwrap()).ok();
            std::fs::write(&done.file_path, b"payload").unwrap();

            // 非严格：来源 URL 不同也复用（镜像场景）
            let mut lenient = spec("https://src-b/app.apk", "/tmp/sd/app.apk", "sd", 0);
            lenient.dedup_key = Some("app:sd:1.0".into());
            lenient.strict_dedup = false;
            let t2 = h.sched.add(lenient).unwrap();
            assert_eq!(t2.id, t1.id, "非严格模式应复用同一行");

            // 严格：必须报冲突
            let mut strict = spec("https://src-b/app.apk", "/tmp/sd/app.apk", "sd", 0);
            strict.dedup_key = Some("app:sd:1.0".into());
            strict.strict_dedup = true;
            let err = h.sched.add(strict).unwrap_err();
            let msg = format!("{err:?}");
            assert!(msg.contains("同名"), "严格模式应报同名冲突，实际：{msg}");
        });
    }

    struct Recorder {
        progress: AtomicUsize,
        done: AtomicUsize,
    }

    impl TaskEmitter for Recorder {
        fn progress(&self, _ev: ProgressEvent) {
            self.progress.fetch_add(1, Ordering::Relaxed);
        }
        fn terminal(&self, _t: &Task) {
            self.done.fetch_add(1, Ordering::Relaxed);
        }
        fn log(&self, _m: &str) {}
    }

    struct Harness {
        sched: Arc<Scheduler>,
        conn: SharedConn,
        rec: Arc<Recorder>,
        rt: tokio::runtime::Runtime,
    }

    fn harness(cfg: SchedulerConfig) -> Harness {
        let conn = store::open(":memory:").unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let rec = Arc::new(Recorder {
            progress: AtomicUsize::new(0),
            done: AtomicUsize::new(0),
        });
        let sched = Scheduler::new(conn.clone(), rt.handle().clone(), cfg, rec.clone());
        sched.start();
        Harness { sched, conn, rec, rt }
    }

    fn spec(url: &str, dest: &str, key: &str, priority: i32) -> NewTask {
        NewTask {
            app_id: format!("app.{key}"),
            app_name: key.into(),
            version: "1.0".into(),
            file_name: format!("{key}.bin"),
            url: url.into(),
            file_path: dest.into(),
            priority,
            ..Default::default()
        }
    }

    /// 轮询等待任务到达期望状态（超时返回最后一次快照，便于断言时看到真实状态）。
    async fn wait_status(conn: &SharedConn, id: u64, want: TaskStatus, ms: u64) -> Task {
        let deadline = std::time::Instant::now() + Duration::from_millis(ms);
        loop {
            let t = store::get_task(conn, id).unwrap().unwrap();
            if t.status == want || std::time::Instant::now() > deadline {
                return t;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }

    /// ★ 防重复任务：任务在跑时再点一次，必须复用同一任务、不新建 run。
    ///
    /// 这正是既有 Dart 实现缺失的一条（只在"已完成且文件有效"时短路，
    /// 活动态会再起一个 run，导致同一文件两个并发 writer）。
    #[test]
    fn duplicate_add_reuses_active_task_and_starts_no_second_run() {
        let h = harness(SchedulerConfig { max_concurrent: 1, ..Default::default() });
        let url = spawn_range_server_delayed(make_body(512 * 1024), "\"v1\"", 300);
        let dir = tmpdir("dedup");
        let dest = dir.join("dup.bin").to_string_lossy().to_string();

        h.rt.block_on(async {
            let a = h.sched.add(spec(&url, &dest, "dup", 0)).unwrap();
            // 第一次 add 后任务应已进入活动态
            let active = wait_status(&h.conn, a.id, TaskStatus::Downloading, 2000).await;
            assert!(active.status.is_active(), "任务应处于活动态，实际 {:?}", active.status);

            // 再点一次（完全相同的 key）
            let b = h.sched.add(spec(&url, &dest, "dup", 0)).unwrap();
            assert_eq!(a.id, b.id, "同键任务必须复用同一行，而不是新建");
            assert!(
                b.status.is_active(),
                "第二次 add 不得把活动任务重置为排队（那会再起一个 run），实际 {:?}",
                b.status
            );

            let done = wait_status(&h.conn, a.id, TaskStatus::Completed, 5000).await;
            assert_eq!(done.status, TaskStatus::Completed, "应正常完成");
            assert_eq!(
                h.rec.done.load(Ordering::Relaxed),
                1,
                "只能有一个终态事件——第二个 run 会再发一次"
            );
            assert_eq!(h.sched.list(&[]).unwrap().len(), 1, "库里只能有一条任务");
            #[cfg(test)]
            assert_eq!(
                h.sched.inner.peak_concurrent.load(Ordering::SeqCst),
                1,
                "峰值并发应为 1"
            );
            assert!(std::path::Path::new(&dest).exists());
        });
    }

    #[test]
    fn concurrency_limit_serializes_tasks() {
        let h = harness(SchedulerConfig { max_concurrent: 1, ..Default::default() });
        let url = spawn_range_server_delayed(make_body(256 * 1024), "\"v1\"", 200);

        h.rt.block_on(async {
            let a = h.sched.add(spec(&url, &tmp(&"a"), "a", 0)).unwrap();
            let b = h.sched.add(spec(&url, &tmp(&"b"), "b", 0)).unwrap();

            // b 必须排队，并且能看到"为什么在排队"
            tokio::time::sleep(Duration::from_millis(120)).await;
            let bt = store::get_task(&h.conn, b.id).unwrap().unwrap();
            assert_eq!(bt.status, TaskStatus::Queued);
            assert!(
                bt.queue_reason.as_deref().unwrap_or("").contains("并发额度"),
                "排队原因应说明额度不足，实际 {:?}",
                bt.queue_reason
            );

            wait_status(&h.conn, a.id, TaskStatus::Completed, 5000).await;
            wait_status(&h.conn, b.id, TaskStatus::Completed, 5000).await;
            assert_eq!(h.sched.inner.peak_concurrent.load(Ordering::SeqCst), 1);
        });
    }

    #[test]
    fn completes_with_sha256_verification() {
        let h = harness(SchedulerConfig { max_concurrent: 2, ..Default::default() });
        let body = make_body(1024 * 1024);
        let expect = sha256_of(&body);
        let url = spawn_range_server(body, "\"v1\"");
        let dir = tmpdir("sha");
        let dest = dir.join("x.bin").to_string_lossy().to_string();

        h.rt.block_on(async {
            let mut s = spec(&url, &dest, "sha", 0);
            s.expected_sha256 = Some(expect.clone());
            let t = h.sched.add(s).unwrap();
            let done = wait_status(&h.conn, t.id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(done.actual_sha256.as_deref(), Some(expect.as_str()));
            assert_eq!(done.received, done.total);
            assert!(!done.segments.is_empty(), "完成后应保留分段记录（面板回看用）");
        });
    }

    #[test]
    fn pause_queued_then_resume_keeps_going() {
        let h = harness(SchedulerConfig { max_concurrent: 1, ..Default::default() });
        let url = spawn_range_server_delayed(make_body(256 * 1024), "\"v1\"", 250);

        h.rt.block_on(async {
            let _a = h.sched.add(spec(&url, &tmp(&"pa"), "pa", 0)).unwrap();
            let b = h.sched.add(spec(&url, &tmp(&"pb"), "pb", 0)).unwrap();
            tokio::time::sleep(Duration::from_millis(80)).await;

            h.sched.pause(b.id).unwrap();
            let p = wait_status(&h.conn, b.id, TaskStatus::Paused, 2000).await;
            assert_eq!(p.status, TaskStatus::Paused);

            // 暂停态不应被调度器偷偷捞起来
            tokio::time::sleep(Duration::from_millis(150)).await;
            assert_eq!(
                store::get_task(&h.conn, b.id).unwrap().unwrap().status,
                TaskStatus::Paused
            );

            h.sched.resume(b.id).unwrap();
            let done = wait_status(&h.conn, b.id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
        });
    }

    #[test]
    fn cancel_queued_marks_cancelled() {
        let h = harness(SchedulerConfig { max_concurrent: 1, ..Default::default() });
        let url = spawn_range_server_delayed(make_body(256 * 1024), "\"v1\"", 300);

        h.rt.block_on(async {
            let _a = h.sched.add(spec(&url, &tmp(&"ca"), "ca", 0)).unwrap();
            let b = h.sched.add(spec(&url, &tmp(&"cb"), "cb", 0)).unwrap();
            tokio::time::sleep(Duration::from_millis(80)).await;

            h.sched.cancel(b.id).unwrap();
            let c = wait_status(&h.conn, b.id, TaskStatus::Cancelled, 2000).await;
            assert_eq!(c.status, TaskStatus::Cancelled);

            // 取消后不得再被调度执行
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert_eq!(
                store::get_task(&h.conn, b.id).unwrap().unwrap().status,
                TaskStatus::Cancelled
            );
        });
    }

    #[test]
    fn higher_priority_dispatched_first() {
        let h = harness(SchedulerConfig { max_concurrent: 1, ..Default::default() });
        let url = spawn_range_server_delayed(make_body(128 * 1024), "\"v1\"", 150);

        h.rt.block_on(async {
            // 先占住唯一的额度
            let _blocker = h.sched.add(spec(&url, &tmp(&"blk"), "blk", 0)).unwrap();
            tokio::time::sleep(Duration::from_millis(60)).await;

            let low = h.sched.add(spec(&url, &tmp(&"low"), "low", 1)).unwrap();
            let high = h.sched.add(spec(&url, &tmp(&"high"), "high", 9)).unwrap();

            // 等 blocker 让出额度后，应先跑 high
            let _ = wait_status(&h.conn, high.id, TaskStatus::Completed, 8000).await;
            let lh = store::get_task(&h.conn, low.id).unwrap().unwrap();
            assert!(
                lh.status != TaskStatus::Completed,
                "低优先级不应先完成（高优先级必须被优先调度）"
            );
        });
    }

    #[test]
    fn recover_after_restart_pauses_stale_active_tasks() {
        let conn = store::open(":memory:").unwrap();
        let mut t = Task {
            id: 0,
            app_id: "a".into(),
            app_name: "a".into(),
            version: "1".into(),
            file_name: "a.bin".into(),
            url: "http://x/y".into(),
            file_path: "/tmp/a.bin".into(),
            total: 100,
            received: 50,
            status: TaskStatus::Downloading,
            speed_bps: 999,
            eta_sec: Some(3),
            error: None,
            fail_kind: None,
            retries: 0,
            segments: vec![],
            server_meta: Default::default(),
            expected_sha256: None,
            actual_sha256: None,
            priority: 0,
            queue_reason: None,
            created_at: now_ms(),
            updated_at: now_ms(),
            ..Default::default()
        };
        let id = store::upsert_task(&conn, &t).unwrap();
        let (paused, _) = store::recover_after_restart(&conn).unwrap();
        assert_eq!(paused, 1, "重启时在途任务应被降级为暂停");
        t = store::get_task(&conn, id).unwrap().unwrap();
        assert_eq!(t.status, TaskStatus::Paused);
        assert!(
            t.queue_reason.as_deref().unwrap_or("").contains("暂停"),
            "应说明为什么变成暂停，实际 {:?}",
            t.queue_reason
        );
    }

    /// 造一条落库的任务行，让 `download_segment` 的外键目标存在。
    fn seed_task(conn: &SharedConn, key: &str) -> u64 {
        let t = Task {
            id: 0,
            dedup_key: key.into(),
            app_id: format!("app.{key}"),
            app_name: key.into(),
            version: "1.0".into(),
            file_name: format!("{key}.bin"),
            url: "http://x/y.bin".into(),
            file_path: format!("/tmp/{key}.bin"),
            total: 1000,
            received: 0,
            status: TaskStatus::Downloading,
            ..Default::default()
        };
        store::upsert_task(conn, &t).unwrap()
    }

    /// 直接造一个进度出口，绕开引擎（本组测试只验证"变化即落库"）。
    fn sink_for(conn: &SharedConn, id: u64) -> SchedulerSink {
        SchedulerSink {
            conn: conn.clone(),
            emitter: None,
            task_id: id,
            last_segments: Arc::new(Mutex::new(Vec::new())),
            run: None,
            state_lock: None,
            progress: Mutex::new(ProgressState::default()),
            min_interval: PROGRESS_THROTTLE,
        }
    }

    /// ★ THE GAP（Plan-Todo 10）：运行期分段快照必须在**变化的那一刻**落库。
    ///
    /// 修复前 `download_segment` 整段运行都是空的，宿主的 reconcile 只能等到
    /// `engine::run` 返回后的那次补写才拿到分段——于是详情弹层在下载期间看不到
    /// 任何分段块。此断言在修复前必然失败（0 行）。
    #[test]
    fn on_progress_ex_persists_changed_segment_snapshot_immediately() {
        let conn = store::open(":memory:").unwrap();
        let id = seed_task(&conn, "live");
        let sink = sink_for(&conn, id);

        let segs = vec![
            Segment { index: 0, start_byte: 0, end_byte: 499, received: 500, done: true },
            Segment { index: 1, start_byte: 500, end_byte: 999, received: 120, done: false },
        ];
        sink.on_progress_ex(620, 1000, Some(segs), 0, None);

        // 经由宿主 fold 读的同一张表回读。
        let got = store::get_task(&conn, id).unwrap().unwrap();
        assert_eq!(
            got.segments.len(),
            2,
            "变化的快照必须在运行期就落库，而不是等引擎返回后才补写"
        );
        assert!(got.segments[0].done, "已完成块必须原样回读");
        assert_eq!(got.segments[1].received, 120, "未完成块的部分进度必须原样回读");
    }

    /// 未变化的快照不得重写（`changed` 闸门仍然生效）：
    /// 背地里种下的哨兵值必须活过一次 no-op 调用。
    #[test]
    fn on_progress_ex_does_not_rewrite_unchanged_snapshot() {
        let conn = store::open(":memory:").unwrap();
        let id = seed_task(&conn, "same");
        let sink = sink_for(&conn, id);

        let segs = vec![Segment { index: 0, start_byte: 0, end_byte: 999, received: 999, done: false }];
        sink.on_progress_ex(999, 1000, Some(segs.clone()), 0, None);

        // 绕过 sink，直接往表里种一个哨兵值。
        {
            let c = conn.lock().unwrap();
            c.execute(
                "UPDATE download_segment SET received=7 WHERE task_id=?1 AND idx=0",
                rusqlite::params![id as i64],
            )
            .unwrap();
        }

        // 再报一次**相同**快照 → changed == false → 必须完全不动表。
        sink.on_progress_ex(999, 1000, Some(segs), 0, None);

        let got = store::get_task(&conn, id).unwrap().unwrap();
        assert_eq!(got.segments.len(), 1);
        assert_eq!(
            got.segments[0].received, 7,
            "未变化的快照不得被重写（避免无谓的 DELETE+INSERT）"
        );
    }

    /// 最终快照仍必须落地：连续变化以最新为准，`run_task` 的收尾补写是幂等 no-op。
    #[test]
    fn on_progress_ex_keeps_the_final_snapshot() {
        let conn = store::open(":memory:").unwrap();
        let id = seed_task(&conn, "final");
        let sink = sink_for(&conn, id);

        let mid = vec![
            Segment { index: 0, start_byte: 0, end_byte: 499, received: 500, done: true },
            Segment { index: 1, start_byte: 500, end_byte: 999, received: 0, done: false },
        ];
        sink.on_progress_ex(500, 1000, Some(mid), 0, None);

        let done = vec![
            Segment { index: 0, start_byte: 0, end_byte: 499, received: 500, done: true },
            Segment { index: 1, start_byte: 500, end_byte: 999, received: 500, done: true },
        ];
        sink.on_progress_ex(1000, 1000, Some(done.clone()), 0, None);

        // 引擎返回后 `run_task` 还会再补写一次同一快照——必须幂等，不能丢最终态。
        store::save_segments(&conn, id, &done).unwrap();

        let got = store::get_task(&conn, id).unwrap().unwrap();
        assert_eq!(got.segments.len(), 2);
        assert!(
            got.segments.iter().all(|s| s.done),
            "落库的必须是最新的（最终）快照"
        );
        assert!(got.segments.iter().all(|s| s.received == s.len()));
    }

    /// 轮询等待任务进入活动态（connecting/downloading）。
    async fn wait_active(conn: &SharedConn, id: u64, ms: u64) -> Task {
        let deadline = std::time::Instant::now() + Duration::from_millis(ms);
        loop {
            let t = store::get_task(conn, id).unwrap().unwrap();
            if t.status.is_active() && t.status != TaskStatus::Queued {
                return t;
            }
            if std::time::Instant::now() > deadline {
                return t;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }

    /// 不启动调度循环的 harness：用于确定性地检查 add/retry/restart/remove 的清理语义。
    fn harness_idle(cfg: SchedulerConfig) -> Harness {
        let conn = store::open(":memory:").unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let rec = Arc::new(Recorder {
            progress: AtomicUsize::new(0),
            done: AtomicUsize::new(0),
        });
        let sched = Scheduler::new(conn.clone(), rt.handle().clone(), cfg, rec.clone());
        Harness { sched, conn, rec, rt }
    }

    #[allow(clippy::too_many_arguments)]
    fn seed_task_with(
        conn: &SharedConn,
        key: &str,
        url: &str,
        dest: &str,
        status: TaskStatus,
        segments: Vec<Segment>,
        meta: ServerMeta,
        expected_sha256: Option<String>,
        headers: Vec<(String, String)>,
    ) -> u64 {
        let now = now_ms();
        let t = Task {
            id: 0,
            dedup_key: key.into(),
            kind: "file".into(),
            resource_id: String::new(),
            resource_version: String::new(),
            app_id: format!("app.{key}"),
            app_name: key.into(),
            version: "1.0".into(),
            file_name: format!("{key}.bin"),
            url: url.into(),
            file_path: dest.into(),
            total: 0,
            received: 0,
            status,
            speed_bps: 0,
            eta_sec: None,
            error: None,
            fail_kind: None,
            retries: 0,
            segments: segments.clone(),
            server_meta: meta,
            expected_sha256,
            actual_sha256: None,
            priority: 0,
            queue_reason: None,
            created_at: now,
            updated_at: now,
            headers,
            install_after_download: false,
            last_started_at: now,
        };
        let id = store::upsert_task(conn, &t).unwrap();
        if !segments.is_empty() {
            store::save_segments(conn, id, &segments).unwrap();
        }
        id
    }

    fn segment_count(conn: &SharedConn, id: u64) -> i64 {
        let c = conn.lock().unwrap();
        c.query_row(
            "SELECT COUNT(*) FROM download_segment WHERE task_id=?1",
            rusqlite::params![id as i64],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn assert_no_part_files(dest: &str) {
        let path = Path::new(dest);
        let file_name = path.file_name().unwrap().to_str().unwrap().to_string();
        let prefix = format!("{file_name}.part");
        let parent = path.parent().unwrap();
        if let Ok(entries) = std::fs::read_dir(parent) {
            for e in entries.flatten() {
                let name = e.file_name();
                let name = name.to_str().unwrap_or("");
                assert!(
                    !name.starts_with(&prefix),
                    "不应残留分段临时文件: {name}"
                );
            }
        }
        assert!(
            !Path::new(&format!("{dest}.merge")).exists(),
            "不应残留 .merge 临时文件"
        );
    }

    /// 要求请求携带指定 Header（否则 403）的 Range 测试服务器。
    fn spawn_header_required_server(required_substring: &'static str, body: Vec<u8>) -> String {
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
                    if n == 0 {
                        return;
                    }
                    let req = String::from_utf8_lossy(&buf[..n]).to_string();
                    if !req.to_ascii_lowercase().contains(required_substring) {
                        let _ = sock.write_all(
                            b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                        );
                        return;
                    }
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
                                b.parse().unwrap_or(body.len().saturating_sub(1))
                            };
                            let end = end.min(body.len().saturating_sub(1));
                            if start > end || start >= body.len() {
                                let _ = sock.write_all(
                                    b"HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                                );
                                return;
                            }
                            let slice = &body[start..=end];
                            let head = format!(
                                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nAccept-Ranges: bytes\r\nETag: \"hdr\"\r\nConnection: close\r\n\r\n",
                                slice.len(), start, end, body.len()
                            );
                            let _ = sock.write_all(head.as_bytes());
                            let _ = sock.write_all(slice);
                        }
                        None => {
                            let head = format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nETag: \"hdr\"\r\nConnection: close\r\n\r\n",
                                body.len()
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

    /// 启动恢复：DB 中已存在的 Queued 任务不等任何 notify，start() 后立即被调度。
    #[test]
    fn start_immediately_dispatches_recovered_queued_task() {
        let conn = store::open(":memory:").unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let rec = Arc::new(Recorder {
            progress: AtomicUsize::new(0),
            done: AtomicUsize::new(0),
        });
        let body = make_body(256 * 1024);
        let expected = body.clone();
        let url = spawn_range_server(body, "\"v1\"");
        let dest = tmp("recovered");
        let id = seed_task_with(
            &conn,
            "recovered",
            &url,
            &dest,
            TaskStatus::Queued,
            vec![],
            ServerMeta::default(),
            None,
            vec![],
        );
        let sched = Scheduler::new(
            conn.clone(),
            rt.handle().clone(),
            SchedulerConfig::default(),
            rec.clone(),
        );
        sched.start();
        let done = rt.block_on(wait_status(&conn, id, TaskStatus::Completed, 5000));
        assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
        assert_eq!(std::fs::read(&dest).unwrap(), expected);
        sched.shutdown();
    }

    /// 重启后 Header 丢失修复：run_task 必须优先使用 DB 中持久化的 task.headers。
    #[test]
    fn run_task_uses_persisted_db_headers_after_restart() {
        let conn = store::open(":memory:").unwrap();
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let rec = Arc::new(Recorder {
            progress: AtomicUsize::new(0),
            done: AtomicUsize::new(0),
        });
        let body = make_body(128 * 1024);
        let expected = body.clone();
        let url = spawn_header_required_server("x-api-token: secret", body);
        let dest = tmp("hdr");
        let id = seed_task_with(
            &conn,
            "hdr",
            &url,
            &dest,
            TaskStatus::Queued,
            vec![],
            ServerMeta::default(),
            None,
            vec![("X-Api-Token".into(), "secret".into())],
        );
        let sched = Scheduler::new(
            conn.clone(),
            rt.handle().clone(),
            SchedulerConfig::default(),
            rec.clone(),
        );
        // 模拟重启：内存 task_headers 为空，只有 DB 行里有 Header。
        sched.start();
        let done = rt.block_on(wait_status(&conn, id, TaskStatus::Completed, 5000));
        assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
        assert_eq!(std::fs::read(&dest).unwrap(), expected);
        sched.shutdown();
    }

    /// 取消活动任务不能提前释放并发额度：DB 仍保持活动态，终态由 run_task 落库。
    #[test]
    fn cancel_active_keeps_slot_and_terminal_status_not_overwritten() {
        let h = harness_idle(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let dest = tmp("fake_active");
        let id = seed_task_with(
            &h.conn,
            "fake_active",
            "http://127.0.0.1:1/file.bin",
            &dest,
            TaskStatus::Queued,
            vec![],
            ServerMeta::default(),
            None,
            vec![],
        );
        {
            let c = h.conn.lock().unwrap();
            c.execute(
                "UPDATE download_task SET status=?2 WHERE id=?1",
                rusqlite::params![id as i64, TaskStatus::Downloading.as_i32()],
            )
            .unwrap();
        }
        let handle = Arc::new(RunHandle::new(1));
        h.sched
            .inner
            .runs
            .lock()
            .unwrap()
            .insert(id, handle.clone());

        h.sched.cancel(id).unwrap();
        assert!(handle.cancel.load(Ordering::SeqCst));
        assert!(handle.cancel_requested.load(Ordering::SeqCst));
        let still_active = store::get_task(&h.conn, id).unwrap().unwrap();
        assert_eq!(
            still_active.status,
            TaskStatus::Downloading,
            "活动任务取消后必须等 run 退出才落 Cancelled，不能提前释放额度"
        );
        assert_eq!(Scheduler::active_count(&h.conn), 1);

        // 另一个排队任务因额度未释放不得被调度
        let bdest = tmp("fake_wait");
        let bid = seed_task_with(
            &h.conn,
            "fake_wait",
            "http://127.0.0.1:1/b.bin",
            &bdest,
            TaskStatus::Queued,
            vec![],
            ServerMeta::default(),
            None,
            vec![],
        );
        h.rt.block_on(Scheduler::dispatch_once(&h.sched.inner));
        let b = store::get_task(&h.conn, bid).unwrap().unwrap();
        assert_eq!(b.status, TaskStatus::Queued, "取消未收尾前不得超并发启动新任务");
        assert!(b.queue_reason.unwrap_or_default().contains("并发额度"));

        // 清理测试用假 run
        h.sched.inner.runs.lock().unwrap().remove(&id);

        // 终态不可被 cancel 覆盖
        let done_dest = tmp("done_cancel");
        let done_id = seed_task_with(
            &h.conn,
            "done_cancel",
            "http://127.0.0.1:1/d.bin",
            &done_dest,
            TaskStatus::Completed,
            vec![],
            ServerMeta::default(),
            None,
            vec![],
        );
        h.sched.cancel(done_id).unwrap();
        assert_eq!(
            store::get_task(&h.conn, done_id).unwrap().unwrap().status,
            TaskStatus::Completed,
            "Completed 终态不得被 cancel 覆盖"
        );
        let fail_dest = tmp("fail_cancel");
        let fail_id = seed_task_with(
            &h.conn,
            "fail_cancel",
            "http://127.0.0.1:1/f.bin",
            &fail_dest,
            TaskStatus::Failed,
            vec![],
            ServerMeta::default(),
            None,
            vec![],
        );
        h.sched.cancel(fail_id).unwrap();
        assert_eq!(
            store::get_task(&h.conn, fail_id).unwrap().unwrap().status,
            TaskStatus::Failed,
            "Failed 终态不得被 cancel 覆盖"
        );
    }

    #[test]
    fn pause_active_then_resume_completes() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(512 * 1024);
        let expected = body.clone();
        let url = spawn_range_server_delayed(body, "\"v1\"", 100);
        let dest = tmp("pause_active");
        h.rt.block_on(async {
            let t = h.sched.add(spec(&url, &dest, "pause_active", 0)).unwrap();
            let active = wait_active(&h.conn, t.id, 2000).await;
            assert!(active.status.is_active(), "应进入活动态: {:?}", active.status);
            h.sched.pause(t.id).unwrap();
            let paused = wait_status(&h.conn, t.id, TaskStatus::Paused, 5000).await;
            assert_eq!(paused.status, TaskStatus::Paused, "err={:?}", paused.error);
            h.sched.resume(t.id).unwrap();
            let done = wait_status(&h.conn, t.id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(std::fs::read(&dest).unwrap(), expected);
        });
    }

    #[test]
    fn restart_active_supersedes_old_run_and_completes() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(256 * 1024);
        let expected = body.clone();
        let url = spawn_range_server_delayed(body, "\"v1\"", 120);
        let dest = tmp("restart_active");
        h.rt.block_on(async {
            let t = h.sched.add(spec(&url, &dest, "restart_active", 0)).unwrap();
            let _ = wait_active(&h.conn, t.id, 2000).await;
            h.sched.restart(t.id).unwrap();
            let done = wait_status(&h.conn, t.id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(std::fs::read(&dest).unwrap(), expected);
        });
    }

    #[test]
    fn remove_active_supersedes_old_run_and_deletes_row() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(256 * 1024);
        let url = spawn_range_server_delayed(body, "\"v1\"", 120);
        let dest = tmp("remove_active");
        h.rt.block_on(async {
            let t = h.sched.add(spec(&url, &dest, "remove_active", 0)).unwrap();
            let _ = wait_active(&h.conn, t.id, 2000).await;
            h.sched.remove(t.id).unwrap();
            assert!(store::get_task(&h.conn, t.id).unwrap().is_none());
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert!(
                store::get_task(&h.conn, t.id).unwrap().is_none(),
                "被取代的旧 run 不得回写已删除任务"
            );
        });
    }

    /// Replace 统一清理 `.part*`（含超过 128 的索引）/`.merge`/DB 分段/server_meta。
    #[test]
    fn replace_cleans_all_artifacts_segments_and_server_meta() {
        let h = harness_idle(SchedulerConfig::default());
        let dir = tmpdir("replace_clean");
        let dest = dir.join("r.bin").to_string_lossy().to_string();
        let segs = vec![Segment {
            index: 200,
            start_byte: 0,
            end_byte: 999,
            received: 500,
            done: false,
        }];
        let meta = ServerMeta {
            etag: Some("\"old\"".into()),
            last_modified: Some("Mon".into()),
            total: Some(1000),
            supports_range: true,
        };
        let id = seed_task_with(
            &h.conn,
            "replace-key",
            "https://example.com/r.bin",
            &dest,
            TaskStatus::Failed,
            segs,
            meta,
            Some("old-sha".into()),
            vec![],
        );
        {
            let c = h.conn.lock().unwrap();
            c.execute(
                "UPDATE download_task SET total=1000, received=500, error='boom' WHERE id=?1",
                rusqlite::params![id as i64],
            )
            .unwrap();
        }
        std::fs::write(format!("{dest}.part200"), b"old").unwrap();
        std::fs::write(format!("{dest}.part0"), b"orphan").unwrap();
        std::fs::write(format!("{dest}.merge"), b"merge").unwrap();

        let mut s = spec("https://example.com/r.bin", &dest, "replace", 0);
        s.dedup_key = Some("replace-key".into());
        s.conflict = ConflictPolicy::Replace;
        s.connections = Some(999);
        s.headers = vec![("X-New".into(), "1".into())];
        let out = h.sched.add(s).unwrap();
        assert_eq!(out.id, id, "Replace 应复用同一行");
        assert_eq!(out.status, TaskStatus::Queued);
        assert_eq!(out.total, 0);
        assert_eq!(out.received, 0);
        assert!(out.segments.is_empty());
        assert_eq!(out.server_meta, ServerMeta::default());
        assert_no_part_files(&dest);
        assert_eq!(segment_count(&h.conn, id), 0);
        let got = store::get_task(&h.conn, id).unwrap().unwrap();
        assert_eq!(got.server_meta, ServerMeta::default());
        assert!(got.segments.is_empty());
        assert!(got
            .headers
            .iter()
            .any(|(k, v)| k.eq_ignore_ascii_case("x-new") && v == "1"));
        assert_eq!(
            h.sched
                .inner
                .task_connections
                .lock()
                .unwrap()
                .get(&id)
                .copied(),
            Some(16),
            "connections 应 clamp 到硬上限"
        );
    }

    #[test]
    fn retry_cleans_parts_segments_and_server_meta() {
        let h = harness_idle(SchedulerConfig::default());
        let dir = tmpdir("retry_clean");
        let dest = dir.join("retry.bin").to_string_lossy().to_string();
        let segs = vec![Segment {
            index: 200,
            start_byte: 0,
            end_byte: 999,
            received: 800,
            done: false,
        }];
        let meta = ServerMeta {
            etag: Some("\"old\"".into()),
            last_modified: None,
            total: Some(1000),
            supports_range: true,
        };
        let id = seed_task_with(
            &h.conn,
            "retry-clean",
            "https://example.com/retry.bin",
            &dest,
            TaskStatus::Failed,
            segs,
            meta,
            None,
            vec![],
        );
        {
            let c = h.conn.lock().unwrap();
            c.execute(
                "UPDATE download_task SET total=1000, received=800, fail_kind='\"checksum\"', error='bad' WHERE id=?1",
                rusqlite::params![id as i64],
            )
            .unwrap();
        }
        std::fs::write(format!("{dest}.part200"), b"old").unwrap();
        std::fs::write(format!("{dest}.part0"), b"orphan").unwrap();
        std::fs::write(format!("{dest}.merge"), b"merge").unwrap();

        h.sched.retry(id).unwrap();
        let got = store::get_task(&h.conn, id).unwrap().unwrap();
        assert_eq!(got.status, TaskStatus::Queued);
        assert_eq!(got.total, 0);
        assert_eq!(got.received, 0);
        assert!(got.segments.is_empty());
        assert_eq!(got.server_meta, ServerMeta::default());
        assert!(got.error.is_none());
        assert!(got.fail_kind.is_none());
        assert_no_part_files(&dest);
        assert_eq!(segment_count(&h.conn, id), 0);
    }

    #[test]
    fn restart_cleans_parts_segments_and_server_meta() {
        let h = harness_idle(SchedulerConfig::default());
        let dir = tmpdir("restart_clean");
        let dest = dir.join("restart.bin").to_string_lossy().to_string();
        let segs = vec![Segment {
            index: 300,
            start_byte: 0,
            end_byte: 999,
            received: 100,
            done: false,
        }];
        let meta = ServerMeta {
            etag: Some("\"old\"".into()),
            last_modified: None,
            total: Some(1000),
            supports_range: true,
        };
        let id = seed_task_with(
            &h.conn,
            "restart-clean",
            "https://example.com/restart.bin",
            &dest,
            TaskStatus::Downloading,
            segs,
            meta,
            None,
            vec![],
        );
        std::fs::write(format!("{dest}.part300"), b"old").unwrap();
        std::fs::write(format!("{dest}.merge"), b"merge").unwrap();

        h.sched.restart(id).unwrap();
        let got = store::get_task(&h.conn, id).unwrap().unwrap();
        assert_eq!(got.status, TaskStatus::Queued);
        assert_eq!(got.total, 0);
        assert_eq!(got.received, 0);
        assert!(got.segments.is_empty());
        assert_eq!(got.server_meta, ServerMeta::default());
        assert_no_part_files(&dest);
        assert_eq!(segment_count(&h.conn, id), 0);
    }

    #[test]
    fn remove_cleans_parts_and_segments() {
        let h = harness_idle(SchedulerConfig::default());
        let dir = tmpdir("remove_clean");
        let dest = dir.join("remove.bin").to_string_lossy().to_string();
        let segs = vec![
            Segment {
                index: 7,
                start_byte: 0,
                end_byte: 99,
                received: 50,
                done: false,
            },
            Segment {
                index: 200,
                start_byte: 100,
                end_byte: 199,
                received: 0,
                done: false,
            },
        ];
        let id = seed_task_with(
            &h.conn,
            "remove-clean",
            "https://example.com/remove.bin",
            &dest,
            TaskStatus::Paused,
            segs,
            ServerMeta::default(),
            None,
            vec![],
        );
        std::fs::write(format!("{dest}.part7"), b"x").unwrap();
        std::fs::write(format!("{dest}.part200"), b"y").unwrap();
        std::fs::write(format!("{dest}.merge"), b"m").unwrap();

        h.sched.remove(id).unwrap();
        assert!(store::get_task(&h.conn, id).unwrap().is_none());
        assert_no_part_files(&dest);
        assert_eq!(segment_count(&h.conn, id), 0);
    }

    /// ServerChanged 失败后：清理旧分段/server_meta/落盘 part，retry 能重新完整下载。
    #[test]
    fn server_changed_failure_cleans_bad_segments_then_retry_succeeds() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(256 * 1024);
        let expected = body.clone();
        let len = body.len() as u64;
        let url = spawn_range_server(body, "\"v2\"");
        let dir = tmpdir("server_changed");
        let dest = dir.join("sc.bin").to_string_lossy().to_string();
        let segs = vec![Segment {
            index: 0,
            start_byte: 0,
            end_byte: len - 1,
            received: 1024,
            done: false,
        }];
        let meta = ServerMeta {
            etag: Some("\"v1\"".into()),
            last_modified: None,
            total: Some(len),
            supports_range: true,
        };
        std::fs::write(format!("{dest}.part0"), vec![0u8; 1024]).unwrap();
        std::fs::write(format!("{dest}.merge"), b"junk").unwrap();
        let id = seed_task_with(
            &h.conn,
            "server_changed",
            &url,
            &dest,
            TaskStatus::Queued,
            segs,
            meta,
            None,
            vec![],
        );
        h.sched.start();
        h.rt.block_on(async {
            let failed = wait_status(&h.conn, id, TaskStatus::Failed, 5000).await;
            assert_eq!(failed.status, TaskStatus::Failed, "err={:?}", failed.error);
            assert_eq!(failed.fail_kind, Some(FailKind::ServerChanged));
            assert!(failed.segments.is_empty(), "坏分段必须从 DB 清掉");
            assert_eq!(failed.server_meta, ServerMeta::default());
            assert_no_part_files(&dest);
            assert_eq!(segment_count(&h.conn, id), 0);

            h.sched.retry(id).unwrap();
            let done = wait_status(&h.conn, id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(std::fs::read(&dest).unwrap(), expected);
        });
    }

    /// Checksum 失败后：清理分段与 `.part*`/`.merge`，修正期望后 retry 不复用坏分段。
    #[test]
    fn checksum_failure_cleans_bad_segments_and_retry_redownloads() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(128 * 1024);
        let expected = body.clone();
        let good_sha = sha256_of(&expected);
        let url = spawn_range_server(body, "\"v1\"");
        let dir = tmpdir("checksum_clean");
        let dest = dir.join("cs.bin").to_string_lossy().to_string();
        let id = seed_task_with(
            &h.conn,
            "checksum_clean",
            &url,
            &dest,
            TaskStatus::Queued,
            vec![],
            ServerMeta::default(),
            Some("deadbeef".into()),
            vec![],
        );
        h.sched.start();
        h.rt.block_on(async {
            let failed = wait_status(&h.conn, id, TaskStatus::Failed, 8000).await;
            assert_eq!(failed.status, TaskStatus::Failed, "err={:?}", failed.error);
            assert_eq!(failed.fail_kind, Some(FailKind::Checksum));
            assert!(failed.segments.is_empty(), "校验失败后分段必须清掉");
            assert_eq!(failed.server_meta, ServerMeta::default());
            assert_no_part_files(&dest);
            assert_eq!(segment_count(&h.conn, id), 0);
            assert!(!Path::new(&dest).exists(), "校验失败不得落最终文件");

            {
                let c = h.conn.lock().unwrap();
                c.execute(
                    "UPDATE download_task SET expected_sha256=?2 WHERE id=?1",
                    rusqlite::params![id as i64, good_sha],
                )
                .unwrap();
            }
            h.sched.retry(id).unwrap();
            let done = wait_status(&h.conn, id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(done.actual_sha256.as_deref(), Some(good_sha.as_str()));
            assert_eq!(std::fs::read(&dest).unwrap(), expected);
        });
    }

    #[test]
    fn connections_are_clamped_to_hard_limit() {
        let cfg = SchedulerConfig {
            multi_segment_enabled: true,
            default_connections: 999,
            ..Default::default()
        };
        assert_eq!(cfg.effective_connections(), MAX_CONNECTIONS);
        assert_eq!(resolve_task_connections(&cfg, None), MAX_CONNECTIONS);
        assert_eq!(resolve_task_connections(&cfg, Some(0)), MIN_CONNECTIONS);
        assert_eq!(resolve_task_connections(&cfg, Some(5)), 5);
        assert_eq!(resolve_task_connections(&cfg, Some(100)), MAX_CONNECTIONS);

        let single = SchedulerConfig {
            multi_segment_enabled: false,
            default_connections: 8,
            ..Default::default()
        };
        assert_eq!(single.effective_connections(), 1);
        assert_eq!(resolve_task_connections(&single, Some(8)), 1);
    }

    #[test]
    fn set_config_updates_shared_rate_limiter_limit() {
        let h = harness_idle(SchedulerConfig::default());
        let before = format!("{:?}", h.sched.inner.rate_limiter);
        assert!(before.contains("None"), "默认不限速：{before}");
        h.sched.set_config(SchedulerConfig {
            speed_limit_bps: Some(2048),
            ..Default::default()
        });
        assert_eq!(h.sched.config().speed_limit_bps, Some(2048));
        let after = format!("{:?}", h.sched.inner.rate_limiter);
        assert!(
            after.contains("2048"),
            "SchedulerConfig 更新必须同步更新共享限速器上限：{after}"
        );
        h.sched.set_config(SchedulerConfig {
            speed_limit_bps: None,
            ..Default::default()
        });
        let cleared = format!("{:?}", h.sched.inner.rate_limiter);
        assert!(cleared.contains("None"), "清除限速应同步生效：{cleared}");
    }

    #[test]
    fn progress_writes_and_events_are_change_driven_and_throttled() {
        let conn = store::open(":memory:").unwrap();
        let id = seed_task(&conn, "throttle");
        let rec = Arc::new(Recorder {
            progress: AtomicUsize::new(0),
            done: AtomicUsize::new(0),
        });
        let sink = SchedulerSink {
            conn: conn.clone(),
            emitter: Some(rec.clone()),
            task_id: id,
            last_segments: Arc::new(Mutex::new(Vec::new())),
            run: None,
            state_lock: None,
            progress: Mutex::new(ProgressState::default()),
            min_interval: PROGRESS_THROTTLE,
        };

        let segs1 = vec![Segment {
            index: 0,
            start_byte: 0,
            end_byte: 999,
            received: 100,
            done: false,
        }];
        sink.on_progress_ex(100, 1000, Some(segs1), 10, None);
        assert_eq!(rec.progress.load(Ordering::Relaxed), 1);
        assert_eq!(store::get_task(&conn, id).unwrap().unwrap().received, 100);

        // 无变化：不得重写 DB，也不得再发事件
        {
            let c = conn.lock().unwrap();
            c.execute(
                "UPDATE download_task SET received=777 WHERE id=?1",
                rusqlite::params![id as i64],
            )
            .unwrap();
        }
        sink.on_progress_ex(100, 1000, None, 10, None);
        assert_eq!(rec.progress.load(Ordering::Relaxed), 1, "无变化不得发事件");
        assert_eq!(
            store::get_task(&conn, id).unwrap().unwrap().received,
            777,
            "无变化不得写库"
        );

        // 500ms 窗口内：分段变化仍立即落库；进度 DB/事件被节流
        let segs2 = vec![Segment {
            index: 0,
            start_byte: 0,
            end_byte: 999,
            received: 300,
            done: false,
        }];
        sink.on_progress_ex(300, 1000, Some(segs2), 30, None);
        assert_eq!(rec.progress.load(Ordering::Relaxed), 1, "节流窗口内不重复发事件");
        let mid = store::get_task(&conn, id).unwrap().unwrap();
        assert_eq!(mid.received, 777, "节流窗口内进度写库应被合并");
        assert_eq!(mid.segments[0].received, 300, "分段变化必须立即落库");

        std::thread::sleep(Duration::from_millis(520));
        sink.on_progress_ex(400, 1000, None, 40, None);
        assert_eq!(rec.progress.load(Ordering::Relaxed), 2);
        assert_eq!(store::get_task(&conn, id).unwrap().unwrap().received, 400);
    }

    /// Replace 命中活动任务：必须先失效并等待旧 run 退出，再清理重下，不能双 writer。
    #[test]
    fn replace_active_supersedes_old_run_and_completes() {
        let h = harness(SchedulerConfig {
            max_concurrent: 1,
            ..Default::default()
        });
        let body = make_body(256 * 1024);
        let expected = body.clone();
        let url = spawn_range_server_delayed(body, "\"v1\"", 120);
        let dest = tmp("replace_active");
        h.rt.block_on(async {
            let first = h
                .sched
                .add(spec(&url, &dest, "replace_active", 0))
                .unwrap();
            let _ = wait_active(&h.conn, first.id, 2000).await;
            let mut s = spec(&url, &dest, "replace_active", 0);
            s.conflict = ConflictPolicy::Replace;
            let replaced = h.sched.add(s).unwrap();
            assert_eq!(replaced.id, first.id);
            let done = wait_status(&h.conn, first.id, TaskStatus::Completed, 8000).await;
            assert_eq!(done.status, TaskStatus::Completed, "err={:?}", done.error);
            assert_eq!(std::fs::read(&dest).unwrap(), expected);
        });
    }

    /// 直接 resume 一个历史上 Failed(ServerChanged) 且带旧分段的行也不能复用坏分段。
    #[test]
    fn resume_after_server_changed_failure_cleans_bad_segments() {
        let h = harness_idle(SchedulerConfig::default());
        let dir = tmpdir("resume_bad");
        let dest = dir.join("rb.bin").to_string_lossy().to_string();
        let segs = vec![Segment {
            index: 200,
            start_byte: 0,
            end_byte: 999,
            received: 100,
            done: false,
        }];
        let meta = ServerMeta {
            etag: Some("\"old\"".into()),
            last_modified: None,
            total: Some(1000),
            supports_range: true,
        };
        let id = seed_task_with(
            &h.conn,
            "resume_bad",
            "https://example.com/rb.bin",
            &dest,
            TaskStatus::Failed,
            segs,
            meta,
            None,
            vec![],
        );
        {
            let c = h.conn.lock().unwrap();
            c.execute(
                "UPDATE download_task SET fail_kind=?2, error='changed' WHERE id=?1",
                rusqlite::params![
                    id as i64,
                    serde_json::to_string(&FailKind::ServerChanged).unwrap()
                ],
            )
            .unwrap();
        }
        std::fs::write(format!("{dest}.part200"), b"old").unwrap();
        std::fs::write(format!("{dest}.merge"), b"merge").unwrap();

        h.sched.resume(id).unwrap();
        let got = store::get_task(&h.conn, id).unwrap().unwrap();
        assert_eq!(got.status, TaskStatus::Queued);
        assert!(got.segments.is_empty());
        assert_eq!(got.server_meta, ServerMeta::default());
        assert!(got.error.is_none());
        assert!(got.fail_kind.is_none());
        assert_eq!(got.total, 0);
        assert_eq!(got.received, 0);
        assert_no_part_files(&dest);
        assert_eq!(segment_count(&h.conn, id), 0);
    }

    /// 测试用目标路径
    fn tmp(key: &str) -> String {
        let d = tmpdir(&format!("sched_{key}"));
        d.join(format!("{key}.bin")).to_string_lossy().to_string()
    }
}
