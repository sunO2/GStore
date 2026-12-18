//! gstore_mod_download：下载内核模块（P0 传输引擎 + P1 任务管理）。
//!
//! ## 与宿主的对接形态
//!
//! 本模块**不走**宿主的 `start_task` 包裹：它自带调度器（队列/并发/优先级），
//! 任务由模块内部按需拉起，而不是"一次 call 跑一个任务"。
//! 因此进度/终态经 `emit_event` 上广播总线，**载荷里带 `taskId`**，
//! Dart 侧按 `taskId` 解复用成每任务流（见 rust-flutter-async.md §七 的「形态 B」）。
//!
//! ## 方法（payload 一律 JSON）
//!
//! | method | 入参 | 出参 |
//! |---|---|---|
//! | `ping` | — | `"pong"`（静态，无需实例）|
//! | `download.start` | `{appId,appName,version,fileName,url,filePath,headers?,expectedSha256?,priority?,connections?}` | `TaskDto` |
//! | `download.list` | `{statuses?:[int]}` | `[TaskDto]` |
//! | `download.get` | `{id}` | `TaskDto` \| `null` |
//! | `download.pause` / `resume` / `cancel` / `retry` / `remove` | `{id}` | `{ok:true}` |
//! | `download.stats` | — | `{active,queued,connecting,downloading,paused,completed,failed,cancelled,maxConcurrent,speedLimitBps,proxyApplied}` |
//! | `download.config` | `{maxConcurrent?,speedLimitBps?,connections?}` | 当前配置（connections 夹到 1..=16，maxConcurrent 夹到 1..=10）|
//!
//! 事件：`download.progress`（节流）/ `download.done`（终态），载荷为 JSON 且含 `taskId`。

mod config;
#[cfg(test)]
mod config_tests;
pub mod dedup;
#[cfg(test)]
mod dedup_tests;
mod engine;
pub mod model;
pub mod scheduler;
pub mod store;

#[cfg(test)]
pub mod test_support;

use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, Once, OnceLock};

use gstore_contract::abi::{
    ABI_ERR_ABI_MISMATCH, ABI_ERR_CONFIG_INVALID, ABI_ERR_DETAIL, ABI_ERR_INTERNAL,
    ABI_ERR_NO_INSTANCE, ABI_ERR_NULL, ABI_ERR_PANIC, ABI_OK, GStoreConfigApiV1, GStoreModuleApi,
    GStoreModuleEntry, GSTORE_MODULE_ABI_VERSION, MIN_HOST_ABI,
};
use gstore_contract::context::ModuleContext;
use gstore_contract::error::ModuleError;

use model::{ProgressEvent, Task, TaskDto, TaskStatus};
use scheduler::{NewTask, Scheduler, SchedulerConfig, TaskEmitter};

/// 事件类型（宿主/Dart 侧按此过滤）
const EVT_PROGRESS: &str = "download.progress";
const EVT_DONE: &str = "download.done";

/// Hard bounds shared by `download.config` writes and the config parser.
const MIN_CONNECTIONS: u32 = 1;
const MAX_CONNECTIONS: u32 = 16;
const MIN_MAX_CONCURRENT: usize = 1;
const MAX_MAX_CONCURRENT: usize = 10;

fn clamp_connections(value: u32) -> u32 {
    value.clamp(MIN_CONNECTIONS, MAX_CONNECTIONS)
}

fn clamp_max_concurrent(value: usize) -> usize {
    value.clamp(MIN_MAX_CONCURRENT, MAX_MAX_CONCURRENT)
}

/// This module consumes the ABI v5 config vtable, so configuration is a hard
/// dependency: a v4 host must reject it at probe time instead of silently
/// loading with `has_config() == false`.
pub const MODULE_MIN_HOST_ABI: u32 = 5;

/// Own-module subscription tokens plus the most recent `network.proxy_url`.
struct ConfigBinding {
    /// Address of the host-owned `GStoreConfigApiV1` (lives for the module's
    /// lifetime; stored as `usize` so the global stays `Send`).
    api_addr: usize,
    tokens: Vec<u64>,
    proxy_url: Option<String>,
}

static CONFIG_BINDING: Mutex<Option<ConfigBinding>> = Mutex::new(None);

/// Serialises "read the authoritative config and apply it to live schedulers"
/// against the subscription callback. This closes the subscribe/read window:
/// a change that commits after our read cannot be overwritten by that read,
/// because the callback applies it after we release this lock.
static CONFIG_APPLY_LOCK: Mutex<()> = Mutex::new(());

fn config_api() -> Option<usize> {
    CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_ref()
        .map(|binding| binding.api_addr)
}

fn config_api_ref(addr: usize) -> &'static GStoreConfigApiV1 {
    // SAFETY: the host owns the vtable for the whole module lifetime and never
    // frees it; `addr` was produced from a live `*const GStoreConfigApiV1` in
    // `bind_config`.
    unsafe { &*(addr as *const GStoreConfigApiV1) }
}

fn remember_proxy(proxy_url: Option<String>) {
    if let Some(binding) = CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_mut()
    {
        binding.proxy_url = proxy_url;
    }
}

fn proxy_configured() -> bool {
    CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .as_ref()
        .and_then(|binding| binding.proxy_url.as_ref())
        .is_some()
}

/// Host → module delivery for the two own-module subscriptions.
///
/// Ignoring foreign modules here is belt-and-braces: the host already filters,
/// but the callback must never apply an `Owner`/`Secret` foreign change if one
/// ever reached this module by mistake.
extern "C" fn on_config_change(_user_ctx: *mut c_void, change_json: *const c_char) -> c_int {
    if change_json.is_null() {
        return ABI_ERR_CONFIG_INVALID;
    }
    // SAFETY: the host passes a NUL-terminated string that is valid only for
    // the duration of this call; we borrow it, never retain it.
    let Ok(text) = unsafe { CStr::from_ptr(change_json) }.to_str() else {
        return ABI_ERR_CONFIG_INVALID;
    };
    let Ok(change) = serde_json::from_str::<serde_json::Value>(text) else {
        return ABI_ERR_CONFIG_INVALID;
    };
    if change.get("module").and_then(|v| v.as_str()) != Some(config::MODULE) {
        return ABI_OK;
    }
    let Some(key) = change.get("key").and_then(|v| v.as_str()) else {
        return ABI_ERR_CONFIG_INVALID;
    };
    let value = change.get("value");

    let _guard = CONFIG_APPLY_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut applied = false;
    for (_, inst) in instances()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
    {
        let mut cfg = inst.scheduler.config();
        if config::apply_key(&mut cfg, key, value) {
            inst.scheduler.set_config(cfg);
            applied = true;
        }
    }
    if applied {
        log_message(1, &format!("download: applied live config change {key}"));
    }
    ABI_OK
}

/// Re-reads the authoritative config and applies it to every live instance.
///
/// Holds [`CONFIG_APPLY_LOCK`] so a callback that commits after this read wins.
fn apply_snapshot_from(addr: usize) {
    let api = config_api_ref(addr);
    let _guard = CONFIG_APPLY_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let snapshot = config::read_snapshot(api);
    if snapshot.proxy_url.is_some() {
        log_message(
            1,
            "download: network.proxy_url is set but not applied (GitHub URL prefix, no engine hook)",
        );
    }
    remember_proxy(snapshot.proxy_url.clone());
    for (_, inst) in instances()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
    {
        inst.scheduler.set_config(snapshot.to_scheduler());
    }
}

/// Writes own-module keys through the bound vtable. The host validates and
/// publishes; the caller re-reads afterwards so it observes the authoritative
/// result even if callbacks are asynchronous.
fn write_own_values(api: usize, writes: &[(&str, serde_json::Value)]) -> Result<(), c_int> {
    let api = config_api_ref(api);
    if !config::can_write(api) {
        return Err(ABI_ERR_CONFIG_INVALID);
    }
    for (key, value) in writes {
        config::set(api, key, value)?;
    }
    Ok(())
}

/// Test-only reset: drops subscriptions and instances so each test starts clean.
#[cfg(test)]
pub fn reset_for_test() {
    if let Some(binding) = CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .take()
    {
        let api = config_api_ref(binding.api_addr);
        for token in binding.tokens {
            let _ = config::unsubscribe(api, token);
        }
    }
    let _guard = CONFIG_APPLY_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let drained: Vec<Arc<DownloadInstance>> = instances()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .drain()
        .map(|(_, inst)| inst)
        .collect();
    for inst in drained {
        inst.scheduler.shutdown();
    }
}

/// Installs the config vtable: subscribes **before** the first read, then stores
/// the binding for `create` to read from.
fn bind_config(entry: &GStoreModuleEntry) {
    if let Some(previous) = CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .take()
    {
        let previous_api = config_api_ref(previous.api_addr);
        for token in previous.tokens {
            let _ = config::unsubscribe(previous_api, token);
        }
    }
    let Some(api_ptr) = entry.config_if_present() else {
        log_message(
            1,
            "download: config vtable absent — falling back to built-in defaults",
        );
        return;
    };
    // SAFETY: `config_if_present` validates `entry_size` and returns a non-null
    // host-owned pointer that outlives the module.
    let api = unsafe { &*api_ptr };
    if !config::is_usable(api) {
        log_message(
            1,
            "download: config vtable lacks GET capability — using built-in defaults",
        );
        return;
    }

    let mut tokens = Vec::new();
    match config::subscribe(api, None, None, on_config_change) {
        Ok(token) => tokens.push(token),
        Err(code) => log_message(3, &format!("download: subscribe(whole module) failed: {code}")),
    }
    match config::subscribe(
        api,
        None,
        Some(config::KEY_MULTI_SEGMENT_ENABLED),
        on_config_change,
    ) {
        Ok(token) => tokens.push(token),
        Err(code) => log_message(3, &format!("download: subscribe(multi_segment) failed: {code}")),
    }

    let installed = tokens.len();
    *CONFIG_BINDING
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(ConfigBinding {
        api_addr: api_ptr as usize,
        tokens,
        proxy_url: None,
    });
    log_message(
        1,
        &format!("download: config vtable bound (abi v5), {installed} subscription(s)"),
    );
}

/// 实例：调度器 + 专用 tokio Runtime（多连接分段下载）。
///
/// Runtime 必须由实例持有：`Scheduler` 用它的 `Handle` 派发任务，
/// Runtime 被 drop 会让在跑任务全部中止。
/// （`ModuleContext` 只在 create 时用于解析任务库路径，之后不再需要，故不驻留。）
pub struct DownloadInstance {
    scheduler: Arc<Scheduler>,
    /// 与调度器共享的任务库连接（`download.stats` 用它做 SQL 聚合）。
    conn: store::SharedConn,
    _runtime: tokio::runtime::Runtime,
}

static INSTANCES: OnceLock<Mutex<HashMap<u64, Arc<DownloadInstance>>>> = OnceLock::new();
static NEXT_INSTANCE: AtomicU64 = AtomicU64::new(1);
static HOST_LOG: OnceLock<extern "C" fn(c_int, *const c_char)> = OnceLock::new();
static HOST_EMIT: OnceLock<extern "C" fn(u64, u64, *const u8, usize)> = OnceLock::new();

fn instances() -> &'static Mutex<HashMap<u64, Arc<DownloadInstance>>> {
    INSTANCES.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 上报模块事件（宿主 `host_emit_event` 的负载约定：前 4 字节为类型长度，小端）。
///
/// 本模块的任务不在宿主 `start_task` 的线程上下文里，因此事件走**广播总线**，
/// 由载荷里的 `taskId` 让 Dart 侧完成解复用。
fn emit_event(instance_id: u64, event_type: &str, payload: &[u8]) {
    let Some(f) = HOST_EMIT.get() else { return };
    let type_bytes = event_type.as_bytes();
    let mut buf = Vec::with_capacity(4 + type_bytes.len() + payload.len());
    buf.extend_from_slice(&(type_bytes.len() as u32).to_le_bytes());
    buf.extend_from_slice(type_bytes);
    buf.extend_from_slice(payload);
    f(0, instance_id, buf.as_ptr(), buf.len());
}

fn log_message(level: c_int, msg: &str) {
    if let Some(f) = HOST_LOG.get() {
        if let Ok(cmsg) = CString::new(msg) {
            f(level, cmsg.as_ptr());
        }
    }
}

/// 静默 panic hook（与 repo 模块同策略：避免 Android 上 backtrace 符号化器把 panic
/// 放大成 SIGSEGV）。
///
/// 只安装一次（`Once`）：每次 C ABI 调用都重新 `set_var`/分配 hook 既浪费，
/// 也可能在并发入口间互相覆盖；首次安装后沿用同一个静默 hook。
fn install_panic_hook() {
    static PANIC_HOOK: Once = Once::new();
    PANIC_HOOK.call_once(|| {
        let _ = std::env::set_var("RUST_BACKTRACE", "0");
        std::panic::set_hook(Box::new(|info| {
            let msg = if let Some(s) = info.payload().downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = info.payload().downcast_ref::<String>() {
                s.clone()
            } else {
                "unknown panic".to_string()
            };
            let loc = info
                .location()
                .map(|l| format!("{}:{}", l.file(), l.line()))
                .unwrap_or_else(|| "?".to_string());
            log_message(3, &format!("download module panic at {loc}: {msg}"));
        }));
    });
}

/// 事件出口实现：把调度器事件桥到 C ABI `emit_event`。
struct HostEmitter {
    instance_id: u64,
}

impl TaskEmitter for HostEmitter {
    fn progress(&self, ev: ProgressEvent) {
        match serde_json::to_vec(&ev) {
            Ok(b) => emit_event(self.instance_id, EVT_PROGRESS, &b),
            Err(e) => log_message(3, &format!("download: 进度序列化失败 {e}")),
        }
    }

    fn terminal(&self, task: &Task) {
        match serde_json::to_vec(&TaskDto::from(task)) {
            Ok(b) => emit_event(self.instance_id, EVT_DONE, &b),
            Err(e) => log_message(3, &format!("download: 终态序列化失败 {e}")),
        }
    }

    fn log(&self, msg: &str) {
        log_message(1, msg);
    }
}

// ==================== 方法实现 ====================

fn create_impl(config: *const u8, config_len: usize) -> Result<u64, c_int> {
    let bytes: &[u8] = if config.is_null() || config_len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(config, config_len) }
    };
    let ctx = ModuleContext::parse(bytes);
    log_message(
        1,
        &format!(
            "download module create: data_dir={} cache_dir={} db_path={} abi={}",
            ctx.data_dir, ctx.cache_dir, ctx.db_path, ctx.abi
        ),
    );

    let db_path = ctx.resolve_db_path("download.db");
    let conn = store::open(&db_path).map_err(|e| {
        log_message(3, &format!("download: 打开任务库失败 {e}"));
        ABI_ERR_INTERNAL
    })?;

    // 崩溃恢复：重启后 downloading/connecting 已无执行者 → 降级为 paused，交用户决定
    match store::recover_after_restart(&conn) {
        Ok((paused, queued)) => log_message(
            1,
            &format!("download: 重启恢复完成 paused={paused} queued={queued}"),
        ),
        Err(e) => log_message(3, &format!("download: 重启恢复失败 {e}")),
    }

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .thread_name("gstore-download")
        .build()
        .map_err(|e| {
            log_message(3, &format!("download: 构建 runtime 失败 {e}"));
            ABI_ERR_INTERNAL
        })?;

    let id = NEXT_INSTANCE.fetch_add(1, Ordering::SeqCst);
    let emitter: Arc<dyn TaskEmitter> = Arc::new(HostEmitter { instance_id: id });
    let stats_conn = conn.clone();
    let scheduler = Scheduler::new(
        conn,
        runtime.handle().clone(),
        SchedulerConfig::default(),
        emitter,
    );

    let inst = Arc::new(DownloadInstance {
        scheduler,
        conn: stats_conn,
        _runtime: runtime,
    });
    instances()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .insert(id, Arc::clone(&inst));

    // Subscriptions were installed at register time, so this read is already
    // "subscribe-before-read": a change committed during the window is either
    // observed here or delivered by the callback after we release the lock.
    if let Some(addr) = config_api() {
        apply_snapshot_from(addr);
    }

    inst.scheduler.start();
    Ok(id)
}

/// 取 payload 字节（空 → 空切片）
fn payload_bytes<'a>(payload: *const u8, len: usize) -> &'a [u8] {
    if payload.is_null() || len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(payload, len) }
    }
}

fn parse_json<T: serde::de::DeserializeOwned>(bytes: &[u8]) -> Result<T, ModuleError> {
    serde_json::from_slice::<T>(bytes).map_err(|e| ModuleError::invalid_arg(format!("参数解析失败: {e}")))
}

/// 把显式 `null` 也当作"未提供"。
///
/// `#[serde(default)]` **只在字段缺失时生效**；跨语言调用里客户端显式发 `null`
/// 很常见，会直接变成 "invalid type: null, expected a map" 把整条请求打回。
/// 这里统一兜住，避免一个空字段废掉整次调用。
fn null_as_default<'de, D, T>(d: D) -> Result<T, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Default + serde::Deserialize<'de>,
{
    Ok(<Option<T> as serde::Deserialize>::deserialize(d)?.unwrap_or_default())
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct StartReq {
    #[serde(default)]
    strict_dedup: bool,
    /// 下载完成后是否自动安装（Dart 侧据此触发安装）
    #[serde(default, deserialize_with = "null_as_default")]
    install_after_download: bool,
    /// 资源类型与标识（通用：下载不只服务应用）；都留空时退回 URL+目标路径 指纹
    #[serde(default, deserialize_with = "null_as_default")]
    kind: String,
    #[serde(default, deserialize_with = "null_as_default")]
    resource_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    resource_version: String,
    /// 调用方显式指定的判重键（最优先）
    #[serde(default, deserialize_with = "null_as_default")]
    dedup_key: Option<String>,
    /// 撞键策略：keep（默认）/ replace / append
    #[serde(default, deserialize_with = "null_as_default")]
    conflict: crate::dedup::ConflictPolicy,
    app_id: String,
    #[serde(default, deserialize_with = "null_as_default")]
    app_name: String,
    #[serde(default, deserialize_with = "null_as_default")]
    version: String,
    file_name: String,
    url: String,
    file_path: String,
    #[serde(default, deserialize_with = "null_as_default")]
    headers: HashMap<String, String>,
    #[serde(default, deserialize_with = "null_as_default")]
    expected_sha256: Option<String>,
    #[serde(default, deserialize_with = "null_as_default")]
    priority: i32,
    #[serde(default, deserialize_with = "null_as_default")]
    connections: Option<u32>,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdReq {
    id: u64,
}

#[derive(serde::Deserialize)]
struct ListReq {
    #[serde(default)]
    statuses: Vec<i32>,
}

#[derive(serde::Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct ConfigReq {
    #[serde(default)]
    max_concurrent: Option<usize>,
    #[serde(default)]
    speed_limit_bps: Option<u64>,
    #[serde(default)]
    connections: Option<u32>,
}

fn scheduler_of(instance_id: u64) -> Result<SchedArc, c_int> {
    let inst = {
        let guard = instances()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.get(&instance_id).cloned()
    };
    inst.map(|i| SchedArc {
        scheduler: i.scheduler.clone(),
        conn: i.conn.clone(),
    })
    .ok_or(ABI_ERR_NO_INSTANCE)
}

/// 调度器的薄包装：`add`/`resume` 需要 `&Arc<Self>`，包一层便于在 `call_impl` 里直接调用。
struct SchedArc {
    scheduler: Arc<Scheduler>,
    conn: store::SharedConn,
}

impl SchedArc {
    fn add(&self, spec: NewTask) -> Result<Task, ModuleError> {
        self.scheduler.add(spec)
    }
    fn resume(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.resume(id)
    }
    fn pause(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.pause(id)
    }
    fn cancel(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.cancel(id)
    }
    fn retry(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.retry(id)
    }
    fn restart(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.restart(id)
    }
    fn remove(&self, id: u64) -> Result<(), ModuleError> {
        self.scheduler.remove(id)
    }
    fn get(&self, id: u64) -> Result<Option<Task>, ModuleError> {
        self.scheduler.get(id)
    }
    fn list(&self, filter: &[TaskStatus]) -> Result<Vec<Task>, ModuleError> {
        self.scheduler.list(filter)
    }
    fn config(&self) -> SchedulerConfig {
        self.scheduler.config()
    }
    fn set_config(&self, cfg: SchedulerConfig) {
        self.scheduler.set_config(cfg)
    }
}

fn call_impl(
    instance_id: u64,
    method: *const c_char,
    payload: *const u8,
    payload_len: usize,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> Result<(), c_int> {
    if method.is_null() {
        return Err(ABI_ERR_NULL);
    }
    let method = unsafe { CStr::from_ptr(method) }.to_string_lossy().into_owned();

    // 静态方法：无需实例
    if method == "ping" {
        return write_out(b"pong".to_vec(), out_data, out_len);
    }

    let bytes = payload_bytes(payload, payload_len);
    let handle = scheduler_of(instance_id)?;

    let result: Result<Vec<u8>, ModuleError> = (|| {
        match method.as_str() {
            "download.start" => {
                let req: StartReq = parse_json(bytes)?;
                let spec = NewTask {
                    kind: req.kind,
                    resource_id: req.resource_id,
                    resource_version: req.resource_version,
                    dedup_key: req.dedup_key,
                    conflict: req.conflict,
            strict_dedup: req.strict_dedup,
                    app_id: req.app_id,
                    app_name: req.app_name,
                    version: req.version,
                    file_name: req.file_name,
                    url: req.url,
                    file_path: req.file_path,
                    headers: req.headers.into_iter().collect(),
                    expected_sha256: req.expected_sha256,
                    priority: req.priority,
                    connections: req.connections,
                    install_after_download: req.install_after_download,
                };
                let task = handle.add(spec)?;
                to_json(&TaskDto::from(&task))
            }
            "download.list" => {
                let req: ListReq = parse_json(bytes)?;
                let filter: Vec<TaskStatus> = req.statuses.iter().map(|i| TaskStatus::from_i32(*i)).collect();
                let list = handle.list(&filter)?;
                to_json(&list.iter().map(TaskDto::from).collect::<Vec<_>>())
            }
            "download.get" => {
                let req: IdReq = parse_json(bytes)?;
                match handle.get(req.id)? {
                    Some(t) => to_json(&TaskDto::from(&t)),
                    None => Ok(b"null".to_vec()),
                }
            }
            "download.pause" => {
                let req: IdReq = parse_json(bytes)?;
                handle.pause(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.resume" => {
                let req: IdReq = parse_json(bytes)?;
                handle.resume(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.cancel" => {
                let req: IdReq = parse_json(bytes)?;
                handle.cancel(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.restart" => {
                let req: IdReq = parse_json(bytes)?;
                handle.restart(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.retry" => {
                let req: IdReq = parse_json(bytes)?;
                handle.retry(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.remove" => {
                let req: IdReq = parse_json(bytes)?;
                handle.remove(req.id)?;
                Ok(br#"{"ok":true}"#.to_vec())
            }
            "download.config" => {
                let req: ConfigReq = parse_json(bytes)?;
                let max_concurrent = req.max_concurrent.map(clamp_max_concurrent);
                let connections = req.connections.map(clamp_connections);
                let speed_limit_bps = req.speed_limit_bps;

                let mut writes: Vec<(&str, serde_json::Value)> = Vec::new();
                if let Some(v) = max_concurrent {
                    writes.push((config::KEY_MAX_CONCURRENT, serde_json::json!(v)));
                }
                if let Some(v) = speed_limit_bps {
                    writes.push((config::KEY_SPEED_LIMIT_BPS, serde_json::json!(v)));
                }
                if let Some(v) = connections {
                    writes.push((config::KEY_DEFAULT_CONNECTIONS, serde_json::json!(v)));
                }

                if let Some(addr) = config_api() {
                    if !writes.is_empty() {
                        write_own_values(addr, &writes).map_err(|code| {
                            ModuleError::invalid_arg(format!(
                                "download.config rejected by config store: {code}"
                            ))
                        })?;
                        apply_snapshot_from(addr);
                    }
                } else if max_concurrent.is_some()
                    || speed_limit_bps.is_some()
                    || connections.is_some()
                {
                    // No host config vtable: preserve the legacy in-memory behaviour.
                    let mut cfg = handle.config();
                    if let Some(v) = max_concurrent {
                        cfg.max_concurrent = v;
                    }
                    if let Some(v) = speed_limit_bps {
                        cfg.speed_limit_bps = if v == 0 { None } else { Some(v) };
                    }
                    if let Some(v) = connections {
                        cfg.default_connections = v;
                    }
                    handle.set_config(cfg);
                }

                let cfg = handle.config();
                to_json(&serde_json::json!({
                    "maxConcurrent": cfg.max_concurrent,
                    "speedLimitBps": cfg.speed_limit_bps,
                    "connections": cfg.default_connections,
                    "multiSegmentEnabled": cfg.multi_segment_enabled,
                    "effectiveConnections": cfg.effective_connections(),
                    "maxRetries": cfg.max_retries,
                }))
            }
            "download.stats" => {
                let counts = store::status_counts(&handle.conn).map_err(ModuleError::internal)?;
                // `active` only counts tasks actually consuming a concurrency slot
                // (connecting/downloading); queued tasks are reported separately.
                let active = counts.connecting + counts.downloading;
                let cfg = handle.config();
                to_json(&serde_json::json!({
                    "active": active,
                    "queued": counts.queued,
                    "connecting": counts.connecting,
                    "downloading": counts.downloading,
                    "paused": counts.paused,
                    "completed": counts.completed,
                    "failed": counts.failed,
                    "cancelled": counts.cancelled,
                    "maxConcurrent": cfg.max_concurrent,
                    "speedLimitBps": cfg.speed_limit_bps,
                    "maxRetries": cfg.max_retries,
                    "multiSegmentEnabled": cfg.multi_segment_enabled,
                    "defaultConnections": cfg.default_connections,
                    "effectiveConnections": cfg.effective_connections(),
                    // Kept for wire compatibility: observes whether network.proxy_url
                    // is set. The download engine does not apply it today, so
                    // `proxyApplied` is explicit and always false.
                    "proxyConfigured": proxy_configured(),
                    "proxyApplied": false,
                }))
            }
            _ => Err(ModuleError::method_not_found(&method)),
        }
    })();

    match result {
        Ok(b) => write_out(b, out_data, out_len),
        Err(e) => write_error_out(e, out_data, out_len),
    }
}

fn to_json<T: serde::Serialize>(v: &T) -> Result<Vec<u8>, ModuleError> {
    serde_json::to_vec(v).map_err(|e| ModuleError::internal(e.to_string()))
}

fn write_out(bytes: Vec<u8>, out_data: *mut *mut u8, out_len: *mut usize) -> Result<(), c_int> {
    let len = bytes.len();
    let ptr = unsafe { libc::malloc(len.max(1)) };
    if ptr.is_null() {
        return Err(ABI_ERR_INTERNAL);
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr as *mut u8, len);
        *out_data = ptr as *mut u8;
        *out_len = len;
    }
    Ok(())
}

fn write_error_out(
    err: ModuleError,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> Result<(), c_int> {
    log_message(3, &format!("download: {err}"));
    let _ = write_out(err.to_payload(), out_data, out_len);
    Err(ABI_ERR_DETAIL)
}

fn destroy_impl(instance_id: u64) -> Result<(), c_int> {
    if let Some(inst) = instances()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .remove(&instance_id)
    {
        inst.scheduler.shutdown();
    }
    log_message(1, &format!("download: instance {instance_id} destroyed"));
    Ok(())
}

/// 取消：`request_id` 为任务 id 的十进制字符串；空 → 取消全部在跑任务。
fn cancel_impl(instance_id: u64, request_id: *const c_char) -> Result<(), c_int> {
    let inst = {
        let guard = instances()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        guard.get(&instance_id).cloned().ok_or(ABI_ERR_NO_INSTANCE)?
    };
    if request_id.is_null() {
        inst.scheduler.shutdown();
        return Ok(());
    }
    let raw = unsafe { CStr::from_ptr(request_id) }.to_string_lossy().into_owned();
    let id: u64 = raw
        .trim()
        .parse()
        .map_err(|_| {
            log_message(3, &format!("download: cancel 参数非法 request_id={raw}"));
            ABI_ERR_INTERNAL
        })?;
    inst.scheduler
        .cancel(id)
        .map_err(|_| ABI_ERR_INTERNAL)?;
    Ok(())
}

/// 宿主下行事件。
///
/// 配置变化**不再**走 `on_event("config.changed")` 广播：本模块通过 ABI v5
/// 的 `config.subscribe` 过滤订阅（见 [`on_config_change`]）接收自己的 key。
/// 这里只记录其他非配置下行事件，保持 ABI `on_event` 槽的兼容性。
fn on_event_impl(
    module_id: u64,
    kind: *const c_char,
    data: *const u8,
    data_len: usize,
) -> Result<(), c_int> {
    let kind_s = if kind.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(kind) }.to_string_lossy().into_owned()
    };
    let payload = payload_bytes(data, data_len);
    log_message(
        1,
        &format!(
            "download: on_event module_id={module_id} kind={kind_s} len={}",
            payload.len()
        ),
    );
    Ok(())
}

// ==================== C ABI 导出 ====================

/// 模块构建时的 ABI 版本探测：宿主 dlsym `gstore_mod_download_abi` 决定按哪个 ABI 握手。
#[no_mangle]
pub extern "C" fn gstore_mod_download_abi() -> u32 {
    GSTORE_MODULE_ABI_VERSION
}

#[no_mangle]
pub extern "C" fn gstore_mod_download_register(
    entry: *const GStoreModuleEntry,
    out: *mut GStoreModuleApi,
) -> c_int {
    install_panic_hook();
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<c_int, c_int> {
        if entry.is_null() || out.is_null() {
            return Err(ABI_ERR_NULL);
        }
        let e = unsafe { &*entry };
        // 接受 ABI 3..=5（旧宿主无 config 槽时走默认值降级）；拒绝更旧/更新的宿主。
        // min_host_abi 声明为 5，宿主在 probe 阶段即拒绝 v4 及更旧宿主。
        if e.abi_version < MIN_HOST_ABI || e.abi_version > GSTORE_MODULE_ABI_VERSION {
            return Err(ABI_ERR_ABI_MISMATCH);
        }
        if let Some(f) = e.log {
            let _ = HOST_LOG.set(f);
        }
        if let Some(f) = e.emit_event {
            let _ = HOST_EMIT.set(f);
        }
        install_panic_hook();
        log_message(
            1,
            &format!(
                "download module register: abi={} size={} built={}",
                e.abi_version,
                e.entry_size,
                env!("CARGO_PKG_VERSION")
            ),
        );
        bind_config(e);
        let api = unsafe { &mut *out };
        api.name = c"download".as_ptr();
        api.version = 1;
        api.min_host_abi = MODULE_MIN_HOST_ABI;
        api.init = Some(init_export);
        api.create = Some(create_export);
        api.call = Some(call_export);
        api.cancel = Some(cancel_export);
        api.destroy = Some(destroy_export);
        api.shutdown = Some(shutdown_export);
        api.alloc = Some(alloc_export);
        api.free = Some(free_export);
        api.on_event = Some(on_event_export);
        Ok(ABI_OK)
    }));
    result.unwrap_or(Err(ABI_ERR_PANIC)).unwrap_or_else(|code| code)
}

#[no_mangle]
pub extern "C" fn init_export() -> c_int {
    install_panic_hook();
    ABI_OK
}

#[no_mangle]
pub extern "C" fn create_export(config: *const u8, config_len: usize, out: *mut u64) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| create_impl(config, config_len))) {
        Ok(Ok(id)) => {
            unsafe { *out = id };
            ABI_OK
        }
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn call_export(
    instance: u64,
    method: *const c_char,
    payload: *const u8,
    payload_len: usize,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| {
        call_impl(instance, method, payload, payload_len, out_data, out_len)
    })) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn destroy_export(instance: u64) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| destroy_impl(instance))) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn cancel_export(instance: u64, request_id: *const c_char) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| cancel_impl(instance, request_id))) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn shutdown_export() -> c_int {
    let drained: Vec<Arc<DownloadInstance>> = {
        let mut guard = instances()
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let drained = guard.values().cloned().collect();
        guard.clear();
        drained
    };
    for inst in drained {
        inst.scheduler.shutdown();
    }
    ABI_OK
}

#[no_mangle]
pub extern "C" fn on_event_export(
    module_id: u64,
    kind: *const c_char,
    data: *const u8,
    data_len: usize,
) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| {
        on_event_impl(module_id, kind, data, data_len)
    })) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn alloc_export(size: usize) -> *mut c_void {
    unsafe { libc::malloc(size.max(1)) }
}

#[no_mangle]
pub extern "C" fn free_export(ptr: *mut c_void) {
    if !ptr.is_null() {
        unsafe { libc::free(ptr) }
    }
}

/// 跨语言参数的健壮性回归：客户端把可选字段发成 `null` 时必须被容忍。
#[cfg(test)]
mod null_tolerance_tests {
    use super::*;

    #[test]
    fn start_req_tolerates_explicit_nulls() {
        // 背景：serde 的 `default` 只在字段**缺失**时生效，显式 `null` 曾让
        // download.start 整条被判 INVALID_ARGUMENT（"expected a map"）。
        let json = br#"{
            "kind": null, "resourceId": null, "resourceVersion": null,
            "dedupKey": null, "conflict": null, "appName": null, "version": null,
            "headers": null, "expectedSha256": null, "priority": null, "connections": null,
            "appId": "com.example", "fileName": "a.apk",
            "url": "https://example.com/a.apk", "filePath": "/tmp/a.apk"
        }"#;
        let req: StartReq = serde_json::from_slice(json).expect("显式 null 必须被容忍");
        assert_eq!(req.app_id, "com.example");
        assert_eq!(req.conflict, crate::dedup::ConflictPolicy::Keep);
        assert!(req.headers.is_empty(), "null headers 应退化为空表");
        assert!(req.connections.is_none());
        assert!(req.dedup_key.is_none());
    }
}

#[cfg(test)]
mod config_argument_tests {
    use super::*;
    use gstore_contract::error::ERR_INVALID_ARGUMENT;

    #[test]
    fn download_config_values_are_hard_clamped() {
        assert_eq!(clamp_connections(0), 1);
        assert_eq!(clamp_connections(8), 8);
        assert_eq!(clamp_connections(16), 16);
        assert_eq!(clamp_connections(99), 16);
        assert_eq!(clamp_max_concurrent(0), 1);
        assert_eq!(clamp_max_concurrent(10), 10);
        assert_eq!(clamp_max_concurrent(99), 10);
    }

    #[test]
    fn invalid_json_arguments_are_rejected_with_invalid_argument() {
        let list_err = parse_json::<ListReq>(b"{not-json")
            .err()
            .expect("malformed list payload must fail");
        assert_eq!(list_err.code, ERR_INVALID_ARGUMENT);
        let config_err = parse_json::<ConfigReq>(b"")
            .err()
            .expect("empty config payload must fail");
        assert_eq!(config_err.code, ERR_INVALID_ARGUMENT);
    }
}

#[cfg(test)]
mod abi_register_tests {
    use super::*;

    fn register_entry(abi_version: u32) -> GStoreModuleEntry {
        GStoreModuleEntry {
            abi_version,
            entry_size: match abi_version {
                3 => GStoreModuleEntry::PLATFORM_OFFSET as u32,
                4 => GStoreModuleEntry::CONFIG_OFFSET as u32,
                _ => std::mem::size_of::<GStoreModuleEntry>() as u32,
            },
            log: None,
            alloc: None,
            free: None,
            emit_event: None,
            context: std::ptr::null_mut(),
            protect_fd: None,
            platform: std::ptr::null(),
            config: std::ptr::null(),
        }
    }

    #[test]
    fn register_declares_min_host_abi_five_and_rejects_v6() {
        let mut api = std::mem::MaybeUninit::<GStoreModuleApi>::uninit();
        let rc = super::gstore_mod_download_register(&register_entry(3), api.as_mut_ptr());
        assert_eq!(rc, ABI_OK, "v3 宿主仍可被模块接受以走默认值降级");
        let api = unsafe { api.assume_init() };
        assert_eq!(api.min_host_abi, MODULE_MIN_HOST_ABI);
        assert_eq!(api.min_host_abi, 5);
        assert!(
            !gstore_contract::abi::host_abi_satisfies(api.min_host_abi, 4),
            "v4 宿主必须在 probe 阶段被拒绝"
        );

        let mut api4 = std::mem::MaybeUninit::<GStoreModuleApi>::uninit();
        assert_eq!(
            super::gstore_mod_download_register(&register_entry(4), api4.as_mut_ptr()),
            ABI_OK,
            "v4 注入表在模块侧仍可握手（无 config 槽 → 默认值）"
        );

        let mut api5 = std::mem::MaybeUninit::<GStoreModuleApi>::uninit();
        assert_eq!(
            super::gstore_mod_download_register(&register_entry(5), api5.as_mut_ptr()),
            ABI_OK,
            "v5 宿主必须被接受"
        );

        let mut api6 = std::mem::MaybeUninit::<GStoreModuleApi>::uninit();
        assert_eq!(
            super::gstore_mod_download_register(&register_entry(6), api6.as_mut_ptr()),
            ABI_ERR_ABI_MISMATCH,
            "v6 宿主必须被拒绝"
        );
    }

    #[test]
    fn abi_probe_reports_build_version() {
        assert_eq!(super::gstore_mod_download_abi(), GSTORE_MODULE_ABI_VERSION);
        assert_eq!(super::gstore_mod_download_abi(), 5);
    }
}
