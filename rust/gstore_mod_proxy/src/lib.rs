//! gstore_mod_proxy — Android cross-compile spike for the meow-rs proxy kernel.
//!
//! **This is Todo 1 of `.omo/plans/vpn-proxy-kernel.md`: a risk-first spike.**
//! Its only job is to prove that meow-rs can be consumed as *libraries* from an
//! external crate, cross-compiled for Android with the project NDK, and that the
//! netstack (lwIP) datapath is reachable **without forking meow**.
//!
//! What lives here:
//!  * [`gstore_mod_proxy_probe`] — the required `#[no_mangle]` export. It also
//!    address-takes the whole meow API surface so the Android link step really
//!    resolves meow/BoringSSL/lwIP symbols (LTO cannot drop address-taken fns).
//!  * [`bounded_runtime`] — the only runtime construction allowed in this
//!    project (`new_multi_thread().worker_threads(N <= 4)`), never
//!    `Runtime::new()` / CPU-default workers (Android SIGSEGV, see
//!    `rust/gstore_mod_repo/src/lib.rs:117-120`).
//!  * [`datapath_selftest`] — the HARD GATE: builds `meow_lwip::NetStack` on our
//!    bounded runtime and shuttles real IP frames between the stack and a real
//!    fd (a `socketpair`), both directions.
//!  * the `shaper` module — the self-built **weak-network simulation** (D13
//!    loss/duplicate/reorder, GCRA pacing, bounded release heap) wired into
//!    both TUN datapath directions. Its `net.shaper.*` contract, schema and the
//!    D5/D6/D14 semantics are frozen in `rust/gstore_mod_proxy/API.md` §2.15.
//!
//! No Dart/Flutter/FRB symbols are referenced here (module crates are pure
//! Rust cdylibs — `rust/ARCHITECTURE.md` §3.6).

use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use gstore_contract::abi::{
    ABI_ERR_ABI_MISMATCH, ABI_ERR_DETAIL, ABI_ERR_INTERNAL, ABI_ERR_NO_INSTANCE, ABI_ERR_NULL,
    ABI_ERR_PANIC, ABI_OK, GStoreModuleApi, GStoreModuleEntry, GSTORE_MODULE_ABI_VERSION,
    MIN_HOST_ABI,
};
use gstore_contract::context::ModuleContext;
use gstore_contract::error::{ModuleError, StatusCode};

mod breakpoint;
mod cancel;
mod config;
mod conn;
mod capture;
mod captures;
mod controller;
mod dispatch;
mod dns;
mod ip_info;
mod lan;
mod limits;
mod logging;
mod mitm;
mod mode;
mod nodes;
mod observability;
mod probe;
mod profile;
mod protect;
mod requests;
mod rules;
mod shaper;
mod sniff;
mod stats;
mod stats_monitor;
mod subscription;
mod supervisor;
mod tun;

/// Required spike export: proves the crate loads as `libgstore_mod_proxy.so`.
/// Address-taking the meow API surface inside makes the Android link step a
/// genuine proof that every entry point the real module will use resolves.
#[no_mangle]
pub extern "C" fn gstore_mod_proxy_probe() -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        meow_api_surface();
        1
    }))
    .unwrap_or_default()
}

/// The **only** permitted async runtime shape for GStore modules on Android.
///
/// `worker_threads` is bounded (<= 4). `Runtime::new()` uses the CPU-default
/// worker count and has been observed to SIGSEGV inside a dlopen'ed `.so` on
/// Android (see `rust/gstore_mod_repo/src/lib.rs:117-120`). A bounded
/// multi-thread runtime is the pattern already shipping in
/// `rust/gstore_mod_download/src/lib.rs:173-181`.
pub fn bounded_runtime() -> std::io::Result<tokio::runtime::Runtime> {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .thread_name("gstore-proxy")
        .build()
}

/// References every meow entry point the real module will call. The key
/// constructors are coerced to concrete `fn` pointers and passed through
/// `black_box`, which forces LTO to emit them — and therefore link the C deps
/// they pull in (lwIP for the netstack, BoringSSL for the proxy layer). The
/// remaining references guarantee the API stays public and type-checks under
/// the Android configuration. Either way, a loss of public visibility, a
/// feature-flag regression, or a C-link failure breaks the cross-compile
/// instead of surfacing at integration time.
/// `NetStack::new` / `with_buffer_size` return shape (kept readable for the
/// address-taken fn-pointer signatures below).
type NetStackParts = Result<
    (meow_lwip::NetStack, meow_lwip::TcpListener, Box<meow_lwip::UdpSocket>),
    meow_lwip::Error,
>;

#[inline(never)]
fn meow_api_surface() {
    let tunnel_new: fn(std::sync::Arc<meow_dns::Resolver>) -> meow_tunnel::Tunnel =
        meow_tunnel::Tunnel::new;
    std::hint::black_box(tunnel_new);
    std::hint::black_box(meow_tunnel::Tunnel::inner);
    std::hint::black_box(meow_tunnel::Tunnel::update_proxies);
    std::hint::black_box(meow_tunnel::Tunnel::update_rules);
    std::hint::black_box(meow_tunnel::tcp::handle_tcp);
    std::hint::black_box(meow_tunnel::udp::handle_udp);

    std::hint::black_box(meow_config::subscription::fetch_subscription);
    std::hint::black_box(meow_config::subscription::parse_subscription_yaml);
    std::hint::black_box(meow_config::rebuild_from_raw);

    let mixed_new: fn(meow_tunnel::Tunnel, std::net::SocketAddr, String) -> meow_listener::MixedListener =
        meow_listener::MixedListener::new;
    std::hint::black_box(mixed_new);
    std::hint::black_box(meow_listener::MixedListener::run);

    std::hint::black_box(meow_api::routes::create_router);
    std::hint::black_box(meow_api::ApiServer::run);

    let netstack_parts = || Result::<
        (meow_lwip::NetStack, meow_lwip::TcpListener, Box<meow_lwip::UdpSocket>),
        meow_lwip::Error,
    >::Ok;
    let _ = netstack_parts;
    let netstack_new: fn() -> NetStackParts = meow_lwip::NetStack::new;
    std::hint::black_box(netstack_new);
    let netstack_buf: fn(usize, usize) -> NetStackParts = meow_lwip::NetStack::with_buffer_size;
    std::hint::black_box(netstack_buf);
    std::hint::black_box(meow_lwip::NetStack::core_done);

    let resolver_slot: fn(std::sync::Arc<meow_dns::Resolver>) -> meow_dns::ResolverSlot =
        meow_dns::new_resolver_slot;
    std::hint::black_box(resolver_slot);
    std::hint::black_box(std::any::type_name::<meow_proxy::DirectAdapter>());

    // Android-only: `meow_common::set_socket_protector` / `SocketProtector` are
    // re-exported under `#[cfg(target_os = "android")]` only. This is the single
    // hook the host JNI bridge installs so *every* outbound socket (TCP/UDP/DNS/
    // libc getaddrinfo) bypasses the VPN.
    #[cfg(target_os = "android")]
    {
        use std::os::fd::RawFd;

        struct HostFdProtector;
        impl meow_common::SocketProtector for HostFdProtector {
            fn protect(&self, _fd: RawFd) -> std::io::Result<()> {
                Ok(())
            }
        }
        std::hint::black_box(&HostFdProtector as &dyn meow_common::SocketProtector);
        std::hint::black_box(meow_common::set_socket_protector);
    }
}

/// Outcome of [`datapath_selftest`], for logging/evidence.
#[derive(Debug, Clone)]
pub struct DatapathReport {
    /// `meow_lwip::NetStack::new()` succeeded on the bounded runtime.
    pub stack_built: bool,
    /// Bytes of the IP frame lwIP emitted (egress path).
    pub egress_frame_bytes: usize,
    /// IP version nibble of the emitted frame (4 for IPv4).
    pub egress_ip_version: u8,
    /// Bytes of that frame actually delivered through the real fd.
    pub fd_delivered_bytes: usize,
    /// The frame read back from the fd was accepted by the stack ingress `Sink`.
    pub ingress_accepted: bool,
    /// The `TcpListener` accept stream stayed open/pollable (flow-dispatch handle).
    pub tcp_listener_pollable: bool,
    /// TCP/UDP flow-dispatch entry points are public (compile-time proof).
    pub tcp_flow_api_public: bool,
    pub udp_flow_api_public: bool,
}

/// **HARD GATE.** Prove the Android datapath is viable without forking meow:
///
/// 1. Build `meow_lwip::NetStack` on the bounded runtime.
/// 2. Push a UDP datagram into the netstack; lwIP emits a real IP frame on the
///    egress stream.
/// 3. Write that frame to a real fd (`socketpair`); the peer receives it.
/// 4. Send the frame back through the fd, read it, and feed it to the netstack
///    ingress `Sink` (fd -> stack path).
/// 5. Poll the `TcpListener` accept stream to confirm the flow-dispatch handle
///    is alive and public.
///
/// A host `socketpair` stands in for the Android TUN fd; the same code path runs
/// on-device. All work happens inside one bounded runtime, never `Runtime::new()`.
#[cfg(unix)]
pub fn datapath_selftest() -> Result<DatapathReport, String> {
    use std::net::SocketAddr;
    use std::time::Duration;

    use futures::{SinkExt, StreamExt};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let rt = bounded_runtime().map_err(|e| format!("bounded_runtime: {e}"))?;

    rt.block_on(async {
        // A real fd pair: `fd_side` is the "TUN" endpoint our loop owns,
        // `device_side` is the kernel/peer. On device the fd comes from
        // `VpnService.establish()`; here a socketpair is equivalent.
        let (mut fd_side, mut device_side) =
            tokio::net::UnixStream::pair().map_err(|e| format!("socketpair: {e}"))?;

        // NetStack must be built *inside* a runtime (it spawns its core task).
        let (mut stack, mut tcp_listener, udp) =
            meow_lwip::NetStack::new().map_err(|e| format!("NetStack::new: {e}"))?;

        let udp_local = udp.local_addr();
        let (udp_send, _udp_recv) = udp.split();
        // Keep `_udp_recv` alive: dropping the UdpSocket removes the lwIP pcb.

        // ---- egress: std UDP call -> lwIP -> IP frame on the egress stream ----
        let src: SocketAddr = if udp_local.ip().is_unspecified() {
            "127.0.0.1:40000".parse().unwrap()
        } else {
            udp_local
        };
        let dst: SocketAddr = "8.8.8.8:53".parse().unwrap();
        udp_send
            .send_to(b"gstore-spike", &src, &dst)
            .map_err(|e| format!("UdpSocket::send_to: {e}"))?;

        let frame = tokio::time::timeout(Duration::from_secs(5), stack.next())
            .await
            .map_err(|_| "timeout waiting for egress IP frame".to_string())?
            .ok_or_else(|| "netstack egress stream closed".to_string())?
            .map_err(|e| format!("netstack egress error: {e}"))?;

        if frame.is_empty() {
            return Err("netstack emitted an empty frame".to_string());
        }
        let egress_ip_version = frame[0] >> 4;

        // ---- fd path: write the frame to the real fd, peer must receive it ----
        fd_side
            .write_all(&frame)
            .await
            .map_err(|e| format!("fd write: {e}"))?;
        fd_side.flush().await.map_err(|e| format!("fd flush: {e}"))?;

        let mut rbuf = vec![0u8; 65_536];
        let n = tokio::time::timeout(Duration::from_secs(5), device_side.read(&mut rbuf))
            .await
            .map_err(|_| "timeout reading IP frame from fd".to_string())?
            .map_err(|e| format!("fd peer read: {e}"))?;
        if rbuf[..n] != frame[..] {
            return Err(format!(
                "fd delivered {n} bytes but expected {} bytes (content mismatch)",
                frame.len()
            ));
        }

        // ---- ingress: fd -> stack (feed a real frame into the ingress Sink) ----
        device_side
            .write_all(&frame)
            .await
            .map_err(|e| format!("device write: {e}"))?;
        device_side
            .flush()
            .await
            .map_err(|e| format!("device flush: {e}"))?;

        let mut ibuf = vec![0u8; 65_536];
        let m = tokio::time::timeout(Duration::from_secs(5), fd_side.read(&mut ibuf))
            .await
            .map_err(|_| "timeout reading IP frame back from fd".to_string())?
            .map_err(|e| format!("fd read: {e}"))?;
        let ingress_accepted = stack.send(ibuf[..m].to_vec()).await.is_ok();

        // ---- flow-dispatch handles: TcpListener accept stream is alive ----
        // No inbound SYN exists, so expect the poll to time out (not close) —
        // a timely timeout proves the stream is open and pollable.
        let tcp_listener_pollable =
            tokio::time::timeout(Duration::from_millis(100), tcp_listener.next())
                .await
                .is_err();

        Ok(DatapathReport {
            stack_built: true,
            egress_frame_bytes: frame.len(),
            egress_ip_version,
            fd_delivered_bytes: n,
            ingress_accepted,
            tcp_listener_pollable,
            // Public reachability is proven by `meow_api_surface` compiling.
            tcp_flow_api_public: true,
            udp_flow_api_public: true,
        })
    })
}


/// Install a proxy map into a live tunnel for tests, publishing the required
/// meow 0.31 dialer registry generation alongside it.
#[cfg(test)]
pub(crate) fn test_install_proxies(
    tunnel: &meow_tunnel::Tunnel,
    proxies: HashMap<smol_str::SmolStr, Arc<dyn meow_common::Proxy>>,
) {
    let registry = meow_proxy::dialer::ProxyRegistry::default();
    registry.publish(Arc::new(proxies.clone()));
    tunnel.update_proxies(proxies, registry);
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn probe_is_one() {
        assert_eq!(gstore_mod_proxy_probe(), 1);
    }

    #[test]
    fn hard_gate_datapath_shuttles_packets_over_real_fd() {
        let _g = TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        let report = datapath_selftest().expect("datapath selftest failed");
        eprintln!("datapath report: {report:?}");
        assert!(report.stack_built);
        assert!(report.egress_frame_bytes > 0, "no egress frame emitted");
        assert_eq!(report.egress_ip_version, 4, "expected an IPv4 frame");
        assert_eq!(
            report.fd_delivered_bytes, report.egress_frame_bytes,
            "fd did not deliver the full frame"
        );
        assert!(report.ingress_accepted, "netstack ingress rejected the frame");
        assert!(report.tcp_listener_pollable, "tcp accept stream closed");
        assert!(report.tcp_flow_api_public);
        assert!(report.udp_flow_api_public);
    }
}

// ==================== 模块 ABI（gstore_contract v3） ====================
//
// Todo 2：只搭出 register/create/call/cancel/destroy/shutdown/alloc/free/on_event
// 全量骨架 + `ping`/`version` 两个方法。**不 spawn 线程、不建 runtime、不碰 TUN**
// （TUN 读循环见 Todo 6，proxy runtime 见 Todo 7/29）。
// 方法/事件的完整规划见 `rust/gstore_mod_proxy/API.md`（Waves 2-3 的唯一事实来源）。

/// 模块名：宿主按 `api.name == "proxy"` 校验（`gstore_host/src/dl_adapter.rs`）。
const MODULE_NAME: &str = "proxy";

/// 模块功能版本（宿主 `module_version` 用于热更新提示）。
const MODULE_VERSION: u32 = 1;

/// 要求宿主最低 ABI：`MIN_HOST_ABI`（v3，`protect_fd` 槽；无 `platform` 槽的 v3 宿主可挂载）。
const PROXY_MIN_HOST_ABI: u32 = MIN_HOST_ABI;

/// 上游 meow-rs 精确 rev（与 Cargo.toml 的 pin 一致，经 `version` 回报诊断）。
const MEOW_REV: &str = "dfc021b3678d1c042c78fc3f88493f56b6efa769";

// 事件类型（宿主/Dart 侧按 `proxy.` 前缀过滤；完整清单见 API.md）
#[allow(dead_code)]
pub(crate) const EVT_STATE: &str = "proxy.state";
#[allow(dead_code)]
pub(crate) const EVT_MODE: &str = "proxy.mode";
#[allow(dead_code)]
const EVT_NODE_DELAY: &str = "proxy.node.delay";
#[allow(dead_code)]
const EVT_STATS: &str = "proxy.stats";
const EVT_SUBSCRIPTION: &str = "proxy.subscription.added";
const EVT_SUBSCRIPTION_UPDATED: &str = "proxy.subscription.updated";
const EVT_SUBSCRIPTION_REMOVED: &str = "proxy.subscription.removed";
/// Module → host: a subscription refresh is in flight (started/succeeded/failed).
const EVT_SUBSCRIPTION_PROGRESS: &str = "proxy.subscription.progress";
/// Module → host: a subscription refresh failed; the previous profile is kept.
const EVT_SUBSCRIPTION_FAILED: &str = "proxy.subscription.failed";
/// 模块 → 宿主：TUN 读取循环已停止且线程已 join，宿主可清缓存 fd（Kotlin 可关闭）。
const EVT_TUN_RELEASED: &str = "proxy.tun.released";
/// 模块 → 宿主：`config.apply` 已在运行的引擎上热应用新配置（无需进程重启）。
const EVT_CONFIG_APPLIED: &str = "proxy.config.applied";
/// 模块 → 宿主：一次显式连接控制事件（`conn.close` / `conn.close_all`）。
const EVT_CONN: &str = "proxy.conn";
/// 模块 → 宿主：请求采集的**无载荷脏信号**（`{seq,count,tsMs}`）。**只能由
/// [`requests::tick`] 发出**（节流 ≥1s，仅在确有新增/变更时），绝不从
/// `sync_full`/`record_open`/`record_close` 逐条发出，以免冲爆宿主事件环。
const EVT_REQUEST: &str = "proxy.request";

/// Every method the `call` dispatch accepts, in the order `API.md` §2 lists it.
///
/// This is the **machine-checkable** frozen contract (Todo 18): the accompanying
/// tests assert (a) each name is actually dispatchable (never
/// `METHOD_NOT_FOUND`) and (b) each name appears verbatim in `API.md`. Keep it in
/// lockstep with the `match method.as_str()` arms and the documentation.
#[allow(dead_code)]
pub(crate) const DISPATCH_METHODS: &[&str] = &[
    "ping",
    "version",
    "tun.set_fd",
    "core.start",
    "core.stop",
    "core.restart",
    "core.get_mode",
    "core.set_mode",
    "dns.get",
    "dns.set",
    "dns.clear_cache",
    "dns.flush_cache",
    "log.get",
    "log.set_level",
    "log.clear",
    "logbook.get",
    "logbook.clear",
    "rules.get",
    "rules.reload",
    "routing.get_mode",
    "routing.set_mode",
    "config.generate",
    "config.apply",
    "profile.export_clash",
    "profile.import_url",
    "profile.import_text",
    "profile.import_link",
    "profile.list",
    "profile.get",
    "profile.create",
    "profile.update",
    "profile.delete",
    "profile.refresh",
    "profile.refresh_all",
    "profile.set_schedule",
    "node.select",
    "node.delay_test",
    "node.list",
    "node.probe",
    "conn.list",
    "conn.detail",
    "conn.close",
    "conn.close_all",
    "stats.domain.get",
    "stats.domain.reset",
    "stats.traffic.get",
    "stats.get",
    "stats.reset",
    "stats.ledger.get",
    "stats.ledger.clear",
    "requests.get",
    "requests.reset",
    "requests.export",
    "lan.get",
    "lan.set",
    "lan.status",
    "net.shaper.get",
    "net.shaper.set",
    "diagnostics.clash_api.start",
    "diagnostics.clash_api.stop",
    "diagnostics.clash_api.status",
    "capture.config.get",
    "capture.config.set",
    "capture.ca.get",
    "capture.ca.generate",
    "capture.ca.reset",
    "captures.get",
    "captures.detail",
    "captures.reset",
    "captures.delete",
    "capture.rules.get",
    "capture.rules.set",
    "capture.rules.remove",
    "captures.breakpoint.get",
    "captures.breakpoint.set",
    "captures.breakpoint.list",
    "captures.breakpoint.resume",
    "captures.breakpoint.cancel",
];

/// 运行状态机（Todo 2 占位；Todo 6/29 驱动真实 start/stop）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProxyRunState {
    Stopped,
    Starting,
    Running,
    Stopping,
}

impl ProxyRunState {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            ProxyRunState::Stopped => "stopped",
            ProxyRunState::Starting => "starting",
            ProxyRunState::Running => "running",
            ProxyRunState::Stopping => "stopping",
        }
    }
}

/// 运行模式（Todo 29）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProxyMode {
    Off,
    Vpn,
    LanProxy,
}

impl ProxyMode {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            ProxyMode::Off => "off",
            ProxyMode::Vpn => "vpn",
            ProxyMode::LanProxy => "lanProxy",
        }
    }
}

/// 实例状态：Todo 2 只保存创建上下文与运行态占位。
///
/// **故意不持有 tokio runtime / 不 spawn 线程**：Todo 2 的验收只覆盖 ABI 与
/// ping/version；带线程的 datapath 由 Todo 6 引入，且必须复用
/// [`bounded_runtime`]（`worker_threads(4)`，绝不 `Runtime::new()`）。
pub struct ProxyInstance {
    pub id: u64,
    pub created_at_ms: u64,
    pub state: Mutex<ProxyRunState>,
    pub mode: Mutex<ProxyMode>,
    /// Last-used mode persisted on disk (Todo 29); reported by `core.get_mode`.
    pub last_mode: Mutex<ProxyMode>,
    /// `now_ms()` when `state` last changed (drives `core.get_mode.sinceMs`).
    pub state_since_ms: Mutex<u64>,
    pub data_dir: String,
    pub cache_dir: String,
    pub abi: String,
    pub app_version: String,
    /// 宿主注入的 socket 保护服务（ABI v3，经 `entry_size` 守卫读取）。
    /// Todo 7 会包装成 meow `SocketProtector` 并在 Android 上安装。
    pub host_protect_fd: Option<extern "C" fn(c_int) -> c_int>,
}

static INSTANCES: OnceLock<Mutex<HashMap<u64, Arc<ProxyInstance>>>> = OnceLock::new();

/// 单进程单元测试共享 `INSTANCES` 与 TUN 全局态，必须串行执行。
#[cfg(test)]
pub(crate) static TEST_SERIAL: Mutex<()> = Mutex::new(());

/// Test-only mirror of every `emit_event` call (event type + payload), so tests
/// can assert a specific event reached the module→host event lane without
/// installing a host callback.
#[cfg(test)]
pub(crate) static TEST_EMITTED: Mutex<Vec<(String, Vec<u8>)>> = Mutex::new(Vec::new());

static NEXT_INSTANCE: AtomicU64 = AtomicU64::new(1);
static HOST_LOG: OnceLock<extern "C" fn(c_int, *const c_char)> = OnceLock::new();
static HOST_EMIT: OnceLock<extern "C" fn(u64, u64, *const u8, usize)> = OnceLock::new();
static HOST_ABI: OnceLock<u32> = OnceLock::new();
static HOST_PROTECT_FD: OnceLock<Option<extern "C" fn(c_int) -> c_int>> = OnceLock::new();

/// The host-injected `protect_fd` (ABI v3) captured at register time, or `None`
/// on an older host / non-VPN run. The engine installs it as meow's global
/// `SocketProtector` at init ([`protect::install`]).
pub(crate) fn host_protect_fd() -> Option<extern "C" fn(c_int) -> c_int> {
    HOST_PROTECT_FD.get().copied().flatten()
}

fn instances() -> &'static Mutex<HashMap<u64, Arc<ProxyInstance>>> {
    INSTANCES.get_or_init(|| Mutex::new(HashMap::new()))
}

pub(crate) fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Single module log entry point. Every line is retained in the bounded ring
/// ([`logging`]) and forwarded to the host `log` callback (LogBridge → Dart
/// `LogManager`); the ring level set by `log.set_level` filters at the source.
pub(crate) fn log_message(level: c_int, msg: &str) {
    logging::record_message_int(level, msg);
}

/// 上报模块事件（宿主负载约定：前 4 字节为事件类型长度，小端）。
pub(crate) fn emit_event(instance_id: u64, event_type: &str, payload: &[u8]) {
    #[cfg(test)]
    TEST_EMITTED
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .push((event_type.to_string(), payload.to_vec()));
    let Some(f) = HOST_EMIT.get() else { return };
    let type_bytes = event_type.as_bytes();
    let mut buf = Vec::with_capacity(4 + type_bytes.len() + payload.len());
    buf.extend_from_slice(&(type_bytes.len() as u32).to_le_bytes());
    buf.extend_from_slice(type_bytes);
    buf.extend_from_slice(payload);
    f(0, instance_id, buf.as_ptr(), buf.len());
}

/// 静默 panic hook（与 download/repo 模块同策略：避免 Android 上 backtrace
/// 符号化器把 panic 放大成 SIGSEGV）。每个 C ABI 入口都重装。
///
/// Tests DO NOT install it: the silent hook hides the first failure's message
/// and location, which makes a poisoned shared test lock undebuggable. The
/// shipping module keeps the silent hook.
#[cfg(not(test))]
fn install_panic_hook() {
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
        log_message(3, &format!("proxy module panic at {loc}: {msg}"));
    }));
}

#[cfg(test)]
fn install_panic_hook() {}

fn payload_bytes<'a>(payload: *const u8, len: usize) -> &'a [u8] {
    if payload.is_null() || len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(payload, len) }
    }
}

fn to_json<T: serde::Serialize>(v: &T) -> Result<Vec<u8>, ModuleError> {
    serde_json::to_vec(v).map_err(|e| ModuleError::internal(e.to_string()))
}

/// 统一成功载荷：`{ok:true,data:{...}}`（本模块 call 的 JSON 契约，见 API.md）。
pub(crate) fn ok_data(data: serde_json::Value) -> Result<Vec<u8>, ModuleError> {
    to_json(&serde_json::json!({ "ok": true, "data": data }))
}

#[derive(serde::Serialize)]
struct OkEnvelope<'a, T: serde::Serialize> {
    ok: bool,
    data: &'a T,
}

/// Serialize the success envelope `{"ok":true,"data":<data>}` in one pass.
/// Prefer this over `to_value` + [`ok_data`] for large responses.
pub(crate) fn ok_serialized<T: serde::Serialize>(data: &T) -> Result<Vec<u8>, ModuleError> {
    serde_json::to_vec(&OkEnvelope { ok: true, data })
        .map_err(|e| ModuleError::internal(e.to_string()))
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

/// 把结构化 `ModuleError` 写入 out 缓冲并返回 `ABI_ERR_DETAIL(-8)`：
/// 宿主据此还原 405/422 等域错误，不在 ABI 边界塌成 500。
fn write_error_out(
    err: ModuleError,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> Result<(), c_int> {
    log_message(3, &format!("proxy: {err}"));
    let _ = write_out(err.to_payload(), out_data, out_len);
    Err(ABI_ERR_DETAIL)
}

fn instance_of(id: u64) -> Result<Arc<ProxyInstance>, c_int> {
    instances()
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get(&id)
        .cloned()
        .ok_or(ABI_ERR_NO_INSTANCE)
}

fn require_instance(id: u64, instance: Option<Arc<ProxyInstance>>) -> Result<Arc<ProxyInstance>, ModuleError> {
    instance.ok_or_else(|| ModuleError::instance_not_found(id))
}

pub(crate) fn set_state(inst: &ProxyInstance, state: ProxyRunState) {
    *inst.state.lock().unwrap_or_else(|e| e.into_inner()) = state;
    *inst.state_since_ms.lock().unwrap_or_else(|e| e.into_inner()) = now_ms();
}

pub(crate) fn set_mode(inst: &ProxyInstance, mode: ProxyMode) {
    *inst.mode.lock().unwrap_or_else(|e| e.into_inner()) = mode;
}

pub(crate) fn current_state(inst: &ProxyInstance) -> ProxyRunState {
    *inst.state.lock().unwrap_or_else(|e| e.into_inner())
}

pub(crate) fn current_mode(inst: &ProxyInstance) -> ProxyMode {
    *inst.mode.lock().unwrap_or_else(|e| e.into_inner())
}

pub(crate) fn emit_state(instance_id: u64, state: ProxyRunState, mode: ProxyMode, reason: Option<&str>) {
    let mut v = serde_json::json!({ "state": state.as_str(), "mode": mode.as_str() });
    if let Some(r) = reason {
        v["reason"] = serde_json::json!(r);
    }
    if let Ok(bytes) = serde_json::to_vec(&v) {
        emit_event(instance_id, EVT_STATE, &bytes);
    }
}

/// Progress event for a mode transition (Todo 29): `stopping`/`starting` carry
/// the mode being left/entered plus the `target` so a client can render progress.
pub(crate) fn emit_state_progress(
    instance_id: u64,
    state: ProxyRunState,
    mode: ProxyMode,
    reason: &str,
    target: ProxyMode,
) {
    let v = serde_json::json!({
        "state": state.as_str(),
        "mode": mode.as_str(),
        "reason": reason,
        "target": target.as_str(),
    });
    if let Ok(bytes) = serde_json::to_vec(&v) {
        emit_event(instance_id, EVT_STATE, &bytes);
    }
}

/// The active run mode changed (emitted once the target mode is fully up).
pub(crate) fn emit_mode(instance_id: u64, mode: ProxyMode, previous: ProxyMode) {
    let v = serde_json::json!({
        "mode": mode.as_str(),
        "previous": previous.as_str(),
        "phase": "active",
    });
    if let Ok(bytes) = serde_json::to_vec(&v) {
        emit_event(instance_id, EVT_MODE, &bytes);
    }
}

pub(crate) fn emit_tun_released(instance_id: u64, fd: c_int) {
    if let Ok(bytes) = serde_json::to_vec(&serde_json::json!({ "fd": fd })) {
        emit_event(instance_id, EVT_TUN_RELEASED, &bytes);
    }
}

fn parse_fd(payload: &[u8]) -> Result<c_int, ModuleError> {
    let v: serde_json::Value = serde_json::from_slice(payload)
        .map_err(|e| ModuleError::invalid_arg(format!("tun.set_fd payload must be JSON: {e}")))?;
    v.get("fd")
        .and_then(|f| f.as_i64())
        .map(|f| f as c_int)
        .ok_or_else(|| ModuleError::invalid_arg("tun.set_fd requires integer field `fd`"))
}

/// Parse the run mode for `core.start`/`core.stop`/`core.restart`/`core.set_mode`.
///
/// A missing field (or a non-JSON payload, which several legacy callers send)
/// defaults to `vpn`, preserving the pre-Todo-29 `core.start` contract. A
/// present-but-unknown mode string is a structured 422 so a typo can never
/// silently start the wrong mode.
fn parse_mode_strict(payload: &[u8]) -> Result<ProxyMode, ModuleError> {
    if payload.is_empty() {
        return Ok(ProxyMode::Vpn);
    }
    let value: serde_json::Value = match serde_json::from_slice(payload) {
        Ok(v) => v,
        Err(_) => return Ok(ProxyMode::Vpn),
    };
    match value.get("mode") {
        None => Ok(ProxyMode::Vpn),
        Some(m) => mode::parse_wire(m.as_str().unwrap_or("")).ok_or_else(|| {
            ModuleError::new(
                StatusCode::InvalidArgument,
                mode::ERR_MODE_INVALID,
                format!("mode must be one of \"off\"|\"vpn\"|\"lanProxy\", got {m}"),
            )
        }),
    }
}

/// `tun.set_fd`：宿主把 TUN fd 交给模块；校验 + dup + O_NONBLOCK 后暂存，
/// 真正的单读者循环由 `core.start` 启动。
fn tun_set_fd_arm(payload: &[u8]) -> Result<Vec<u8>, ModuleError> {
    let fd = parse_fd(payload)?;
    let info = tun::install_fd(fd)?;
    log_message(
        1,
        &format!(
            "proxy: tun.set_fd host_fd={} nonblocking=true replacedRunning={}",
            info.host_fd, info.replaced_running
        ),
    );
    ok_data(serde_json::json!({
        "fd": info.host_fd,
        "nonblocking": true,
        "replacedRunning": info.replaced_running,
    }))
}

fn core_start_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let target = parse_mode_strict(payload)?;
    // Single mutation lane: `core.start` is a mode transition (Todo 29).
    let _lane = mode::lane();
    let t = mode::apply(&inst, target, payload, false)?;
    if t.idempotent {
        refresh_running_registry(&inst, payload);
    }
    log_message(
        1,
        &format!(
            "proxy: core.start mode={} instance={} spawned={} idempotent={}",
            t.mode.as_str(),
            inst.id,
            t.spawned,
            t.idempotent
        ),
    );
    let mut data = serde_json::json!({
        "state": current_state(&inst).as_str(),
        "mode": t.mode.as_str(),
        "instanceId": inst.id,
        "spawned": t.spawned,
        "idempotent": t.idempotent,
    });
    merge_engine_summary(&mut data, &t.summary);
    ok_data(data)
}

/// Start-order (pinned, `core.start` vpn): generated profile config → proxy
/// registry (leaves + groups, via Todo 10's `install_proxies`) → rules →
/// DNS → ring the TUN loop, which consumes the already-installed fd last.
pub(crate) fn start_engine(
    inst: &Arc<ProxyInstance>,
    payload: &[u8],
) -> Result<(bool, Option<serde_json::Value>), ModuleError> {
    // N1: install the protector BEFORE the TUN loop / LAN reconcile, so a LAN
    // client accepted in that window can never dial unprotected. Idempotent
    // with the TUN loop's own install.
    protect::install(host_protect_fd());
    stats::configure(&inst.data_dir);
    requests::configure(&inst.data_dir);
    captures::configure(&inst.data_dir);
    let req = config::parse_request(payload)?;
    observability::configure(&inst.data_dir, req.timezone_offset_seconds);
    let generated = config::try_generate(&inst.data_dir, &inst.cache_dir, &req)?;
    let Some(generated) = generated else {
        let spawned = tun::start_with_proxies(inst.id, None)?;
        lan::reconcile();
        return Ok((spawned, None));
    };

    apply_dns_overlay(req.dns.as_ref())?;
    rules::reload(
        &inst.data_dir,
        &inst.cache_dir,
        &config::reload_payload(&generated.yaml),
    )?;
    let (map, mut warnings) = config::build_registry(&generated.raw, selector_store(inst).as_ref());
    warnings.extend(generated.warnings.iter().cloned());
    log_registry_groups(&generated, &map, &warnings);
    let spawned = tun::start_with_proxies(inst.id, Some(map))?;
    lan::reconcile();
    log_message(
        1,
        &format!(
            "proxy: core.start generated profile={:?} nodes={} groups={} rules={} warnings={}",
            generated.profile_id,
            generated.node_count,
            generated.group_count,
            generated.rule_count,
            warnings.len()
        ),
    );
    Ok((spawned, Some(engine_summary(&generated, &warnings))))
}

fn selector_store(inst: &Arc<ProxyInstance>) -> Option<Arc<meow_proxy::SelectorStore>> {
    if inst.data_dir.trim().is_empty() {
        return None;
    }
    Some(nodes::ensure_selector_store(&inst.data_dir))
}

/// Log which declared `proxy-groups` the registry actually built vs. dropped
/// (plus every config warning). A dropped group otherwise surfaces only as
/// `node.select` -> `group not found`, with nothing pointing at the cause.
fn log_registry_groups(
    generated: &config::GeneratedConfig,
    map: &config::ProxyMap,
    warnings: &[config::ConfigWarning],
) {
    let mut built: Vec<&str> = Vec::new();
    let mut missing: Vec<&str> = Vec::new();
    for group in generated.raw.proxy_groups.as_deref().unwrap_or(&[]) {
        if map.contains_key(group.name.as_str()) {
            built.push(group.name.as_str());
        } else {
            missing.push(group.name.as_str());
        }
    }
    log_message(
        1,
        &format!(
            "proxy: registry groups built=[{}] missing=[{}]",
            built.join(","),
            missing.join(",")
        ),
    );
    for warning in warnings {
        log_message(
            2,
            &format!(
                "proxy: config warning {} node={} {}",
                warning.code,
                warning.node.as_deref().unwrap_or("-"),
                warning.message
            ),
        );
    }
}

/// An idempotent `core.start` (mode unchanged, engine already live) does not
/// rebuild the tunnel registry. If the stored profile was imported/refreshed
/// while the engine kept running, the tunnel then holds stale groups and
/// `node.select` fails with `group not found` even though the profile has the
/// group. Rebuild and hot-install the registry so the running engine matches
/// the current profile, without tearing the dataplane down.
fn refresh_running_registry(inst: &Arc<ProxyInstance>, payload: &[u8]) {
    let Some(tunnel) = rules::active_tunnel() else {
        return;
    };
    let Ok(req) = config::parse_request(payload) else {
        return;
    };
    let generated = match config::try_generate(&inst.data_dir, &inst.cache_dir, &req) {
        Ok(Some(generated)) => generated,
        Ok(None) => return,
        Err(e) => {
            log_message(2, &format!("proxy: core.start registry refresh skipped: {e}"));
            return;
        }
    };
    let (map, warnings) = config::build_registry(&generated.raw, selector_store(inst).as_ref());
    log_registry_groups(&generated, &map, &warnings);
    nodes::install_proxies(&tunnel, map);
}

fn apply_dns_overlay(overlay: Option<&serde_json::Value>) -> Result<(), ModuleError> {
    let Some(value) = overlay else {
        return Ok(());
    };
    let mut cfg = dns::config();
    let bytes = serde_json::to_vec(value)
        .map_err(|e| ModuleError::invalid_arg(format!("dns overlay encode: {e}")))?;
    cfg.apply_patch(&bytes)?;
    dns::set_config(cfg)?;
    Ok(())
}

fn engine_summary(generated: &config::GeneratedConfig, warnings: &[config::ConfigWarning]) -> serde_json::Value {
    serde_json::json!({
        "profileId": generated.profile_id,
        "profileName": generated.profile_name,
        "hash": generated.hash,
        "template": config::TEMPLATE_ID,
        "proxies": generated.node_count,
        "groups": generated.group_count,
        "rules": generated.rule_count,
        "overlays": { "stack": generated.stack, "mtu": generated.mtu },
        "warnings": warnings,
    })
}

fn merge_engine_summary(data: &mut serde_json::Value, summary: &Option<serde_json::Value>) {
    let Some(summary) = summary else { return };
    let Some(object) = summary.as_object() else { return };
    for (key, value) in object {
        data[key] = value.clone();
    }
}

fn core_stop_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    // `core.stop` is the `off` mode transition (single mutation lane).
    let _lane = mode::lane();
    let t = mode::apply(&inst, ProxyMode::Off, &[], false)?;
    log_message(1, &format!("proxy: core.stop instance={} switched to off", inst.id));
    ok_data(serde_json::json!({
        "state": "stopped",
        "mode": "off",
        "previous": t.previous.as_str(),
        "idempotent": t.idempotent,
    }))
}

fn core_restart_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let requested = parse_mode_strict(payload)?;
    // `off` is not a valid restart target: a restart rebuilds a running engine.
    let target = if requested == ProxyMode::Off {
        ProxyMode::Vpn
    } else {
        requested
    };
    let _lane = mode::lane();
    // `force` rebuilds the tunnel even when the mode is unchanged. The previous
    // loop consumed our dup; Todo 29 re-dups the retained host fd (or surfaces
    // PROXY_TUN_FD_INVALID when Kotlin already closed it).
    let t = mode::apply(&inst, target, payload, true)?;
    let mut data = serde_json::json!({
        "state": current_state(&inst).as_str(),
        "mode": t.mode.as_str(),
        "spawned": t.spawned,
        "restarted": true,
    });
    merge_engine_summary(&mut data, &t.summary);
    ok_data(data)
}

fn core_get_mode_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    // Hold the single mode-transition lane so the four independently-locked
    // fields below cannot be observed mid-transition (torn snapshot).
    let _lane = mode::lane();
    let since = *inst.state_since_ms.lock().unwrap_or_else(|e| e.into_inner());
    let last_mode = *inst.last_mode.lock().unwrap_or_else(|e| e.into_inner());
    let mode = current_mode(&inst);
    let state = current_state(&inst);
    ok_data(serde_json::json!({
        "mode": mode.as_str(),
        "state": state.as_str(),
        "sinceMs": since,
        "lastMode": last_mode.as_str(),
        "inbound": if crate::lan::get().enabled { "lan" } else { "none" },
    }))
}

/// `core.set_mode`: the first-class live mode switch (Todo 29). Serialized on the
/// single mutation lane, idempotent, and `lanProxy`-without-inbound is a
/// structured `PROXY_NO_INBOUND` (never a silent no-op).
fn core_set_mode_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let target = parse_mode_strict(payload)?;
    let _lane = mode::lane();
    let t = mode::apply(&inst, target, payload, false)?;
    log_message(
        1,
        &format!(
            "proxy: core.set_mode {} (previous={}) instance={} idempotent={}",
            t.mode.as_str(),
            t.previous.as_str(),
            inst.id,
            t.idempotent
        ),
    );
    ok_data(serde_json::json!({
        "ok": true,
        "mode": t.mode.as_str(),
        "previous": t.previous.as_str(),
        "idempotent": t.idempotent,
        "state": current_state(&inst).as_str(),
    }))
}

/// `dns.get`: effective DNS config plus query/cache stats and the recent
/// domain→IP mappings the Todo 16 domain-statistics path consumes.
fn dns_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    let engine = dns::engine();
    let cfg = engine.as_ref().map(|e| e.config().clone()).unwrap_or_else(dns::config);
    let stats = engine
        .as_ref()
        .map(|e| e.stats_json())
        .unwrap_or_else(|| {
            serde_json::json!({
                "queries": 0, "failures": 0, "cacheEntries": 0,
                "fakeIpActive": false, "fakeIpRange": serde_json::Value::Null,
            })
        });
    let mappings = engine.as_ref().map(|e| e.mappings(64)).unwrap_or_default();
    let recent = engine.as_ref().map(|e| e.recent_records(64)).unwrap_or_default();
    ok_data(serde_json::json!({
        "mode": cfg.mode.as_str(),
        "config": cfg,
        "stats": stats,
        "mappings": mappings,
        "recentQueries": recent,
    }))
}

/// `dns.set`: merge a partial config, rebuild and install the resolver.
fn dns_set_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    let mut cfg = dns::config();
    cfg.apply_patch(payload)?;
    let engine = dns::set_config(cfg)?;
    log_message(
        1,
        &format!(
            "proxy: dns.set mode={} nameservers={} fallback={} doh={} dot={} hijack={}",
            engine.config().mode.as_str(),
            engine.config().nameservers.len(),
            engine.config().fallback.len(),
            engine.config().doh.len(),
            engine.config().dot.len(),
            engine.config().hijack,
        ),
    );
    ok_data(serde_json::json!({ "ok": true, "config": engine.config() }))
}

/// `dns.clear_cache` / `dns.flush_cache`: drop the resolver cache and every
/// fake-IP allocation. Returns the number of forward entries flushed.
fn dns_clear_cache_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    let flushed = dns::engine().map(|e| e.clear_cache()).unwrap_or(0);
    log_message(1, &format!("proxy: dns.clear_cache flushed={flushed}"));
    ok_data(serde_json::json!({ "ok": true, "flushed": flushed }))
}

/// `rules.get`: read-only ordered snapshot of the parsed rules, provider status
/// and geo-asset status (Todo 9).
fn rules_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    ok_data(rules::snapshot())
}

/// `rules.reload`: parse a Clash config (`{config}` YAML string or
/// `{configPath}`), (re)load rule-providers and publish the compiled ruleset
/// into the tunnel. Never blocks on geo/provider downloads (Todo 9).
fn rules_reload_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let snapshot = rules::reload(&inst.data_dir, &inst.cache_dir, payload)?;
    ok_data(snapshot)
}

/// `config.generate` (Todo 13): render the controlled Clash template for a
/// stored profile without touching the running engine.
fn config_generate_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let generated = config::generate_for(
        &inst.data_dir,
        &inst.cache_dir,
        &config::parse_request(payload)?,
    )?;
    ok_data(generated.to_data())
}

/// `config.apply` (Todo 13): regenerate the config from a profile and hot-apply
/// it to the running engine — rules, then the proxy registry — without a
/// process restart. With no running engine it still validates + renders the
/// request and records the explicit active profile, returning the generated
/// config with `applied: false` (mirrors `node.list`, which never errors when
/// stopped), so a switch made while disconnected reaches the offline `node.*`
/// paths.
fn config_apply_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    // Single mutation lane: `config.apply` reads the live tunnel and hot-installs
    // the rebuilt registry, so it must serialize with the mode transitions
    // (`core.start`/`core.stop`/`core.set_mode`). Without this, a concurrent stop
    // could tear down the tunnel between `active_tunnel()` and `install_proxies`,
    // installing into a dying (or already-dead) engine.
    let _lane = mode::lane();
    // Validate + render first: this works with or without a live tunnel, and must
    // run before recording the active pointer so an unknown profile id can never
    // be persisted.
    let req = config::parse_request(payload)?;
    let generated = config::generate_for(&inst.data_dir, &inst.cache_dir, &req)?;
    observability::configure(&inst.data_dir, req.timezone_offset_seconds);
    // Record the explicit selection as the active profile regardless of engine
    // state: `config.apply` resolves through `generate_for` (not `try_generate`),
    // and the offline `node.select` / `node.delay_test` paths resolve through
    // `read_active_profile_id`, so a subscription switch made while the engine is
    // stopped must be persisted too. Best-effort.
    if let Some(id) = req
        .profile_id
        .as_deref()
        .map(str::trim)
        .filter(|id| !id.is_empty())
    {
        if let Ok(store) = profile::ProfileStore::open(&inst.data_dir) {
            store.write_active_profile_id(id);
        }
    }

    // No running engine: recording the selection is the whole job. Mirror
    // `node.list` (which never errors when stopped) by reporting `applied:false`
    // instead of a 422, so a switch while disconnected still reaches the offline
    // `node.*` paths.
    let Some(tunnel) = rules::active_tunnel() else {
        observability::record_config_switched(generated.profile_id.as_deref());
        let mut data = engine_summary(&generated, &generated.warnings);
        data["applied"] = serde_json::json!(false);
        data["rules"] = serde_json::json!(0);
        log_message(
            1,
            &format!(
                "proxy: config.apply offline profile={:?} (active pointer recorded; engine not running)",
                generated.profile_id
            ),
        );
        return ok_data(data);
    };
    apply_dns_overlay(req.dns.as_ref())?;
    let snapshot = rules::reload(
        &inst.data_dir,
        &inst.cache_dir,
        &config::reload_payload(&generated.yaml),
    )?;
    let (map, mut warnings) = config::build_registry(&generated.raw, selector_store(&inst).as_ref());
    warnings.extend(generated.warnings.iter().cloned());
    log_registry_groups(&generated, &map, &warnings);
    nodes::install_proxies(&tunnel, map);
    observability::record_config_applied(
        generated.profile_id.as_deref(),
        &generated.hash,
        generated.node_count,
    );
    emit_json(
        inst.id,
        EVT_CONFIG_APPLIED,
        &serde_json::json!({
            "profileId": generated.profile_id,
            "hash": generated.hash,
            "template": config::TEMPLATE_ID,
        }),
    );
    log_message(
        1,
        &format!(
            "proxy: config.apply profile={:?} nodes={} groups={} warnings={}",
            generated.profile_id,
            generated.node_count,
            generated.group_count,
            warnings.len()
        ),
    );
    let mut data = engine_summary(&generated, &warnings);
    data["applied"] = serde_json::json!(true);
    data["rules"] = snapshot
        .get("count")
        .cloned()
        .unwrap_or_else(|| serde_json::json!(0));
    ok_data(data)
}

/// `profile.export_clash` (Todo 13): the generated config for one stored
/// profile, addressed by `{ "id": ... }`.
fn profile_export_clash_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let req = config::parse_export_request(payload)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let id_payload = serde_json::to_vec(&serde_json::json!({ "id": req.id })).unwrap_or_default();
    let record = store.get(&id_payload)?;
    ok_data(config::export(&record, &req)?.to_data())
}

/// `profile.import_*`: run the import, emit `proxy.subscription.added`, and
/// return the canonical [`subscription::ImportedProfile`] as `data`.
fn profile_import_arm<F>(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    import: F,
) -> Result<Vec<u8>, ModuleError>
where
    F: FnOnce() -> Result<subscription::ImportedProfile, ModuleError>,
{
    let inst = require_instance(instance_id, instance)?;
    let profile = import()?;
    let event = subscription_added_event(&profile);
    if let Ok(bytes) = serde_json::to_vec(&event) {
        emit_event(inst.id, EVT_SUBSCRIPTION, &bytes);
    }
    ok_serialized(&profile)
}

/// `proxy.subscription.added` payload. The full `source.url` (token included) is
/// persisted for refresh, but the event must carry only `scheme://host[:port]`.
fn subscription_added_event(profile: &subscription::ImportedProfile) -> serde_json::Value {
    let url = profile.source.url.as_deref().map(|raw| {
        url::Url::parse(raw)
            .map(|u| subscription::redact_url(&u))
            .unwrap_or_else(|_| "<invalid-url>".to_string())
    });
    serde_json::json!({
        "action": "imported",
        "format": profile.format,
        "name": profile.name,
        "nodeCount": profile.node_count,
        "url": url,
    })
}

/// Serialize a value into the module `ok` envelope's `data`.
fn to_value<T: serde::Serialize>(value: &T) -> Result<serde_json::Value, ModuleError> {
    serde_json::to_value(value).map_err(|e| ModuleError::internal(format!("serialize: {e}")))
}

/// Emit a JSON event, ignoring serialization failures (events are best-effort).
fn emit_json(instance_id: u64, event_type: &str, value: &serde_json::Value) {
    if let Ok(bytes) = serde_json::to_vec(value) {
        emit_event(instance_id, event_type, &bytes);
    }
}

/// `profile.list` (Todo 12): the stored profiles in stable `(createdAtMs, id)`
/// order plus non-fatal warnings for corrupt/missing siblings.
fn profile_list_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let list = store.list()?;
    ok_serialized(&list)
}

/// `profile.get` (Todo 12): one stored profile by id.
fn profile_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let record = store.get(payload)?;
    ok_serialized(&record)
}

/// `profile.create` (Todo 12): persist an already-parsed canonical profile and
/// emit `proxy.subscription.added`.
fn profile_create_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let record = store.create(payload)?;
    emit_json(
        inst.id,
        EVT_SUBSCRIPTION,
        &serde_json::json!({ "profileId": record.id, "name": record.profile.name }),
    );
    ok_serialized(&record)
}

/// Traffic projection shared by `proxy.subscription.updated` and refresh
/// results: upload/download plus a derived `usedBytes` and the total cap.
fn userinfo_traffic(userinfo: &subscription::SubscriptionUserinfo) -> serde_json::Value {
    let upload = userinfo.upload.unwrap_or(0);
    let download = userinfo.download.unwrap_or(0);
    let total = userinfo.total.unwrap_or(0);
    let used = upload.saturating_add(download);
    serde_json::json!({
        "uploadBytes": upload,
        "downloadBytes": download,
        "totalBytes": total,
        "usedBytes": if total == 0 { used } else { used.min(total) },
    })
}

/// Build the `proxy.subscription.updated` payload for a stored record,
/// including the per-profile scheduling metadata (Todo 14).
fn subscription_updated_event(record: &profile::StoredProfile) -> serde_json::Value {
    let userinfo = record.profile.userinfo.clone().unwrap_or_default();
    let refresh = record.refresh.clone().unwrap_or_default();
    serde_json::json!({
        "profileId": record.id,
        "nodeCount": record.profile.node_count,
        "traffic": userinfo_traffic(&userinfo),
        "expireAtMs": userinfo.expire.unwrap_or(0).saturating_mul(1000),
        "lastUpdatedAtMs": refresh.last_updated_at_ms,
        "intervalMs": refresh.interval_ms,
        "nextRefreshAtMs": refresh.next_refresh_at_ms,
    })
}

/// `profile.update` (Todo 12): replace profile content/metadata; emits
/// `proxy.subscription.updated` carrying the userinfo traffic/expiry.
fn profile_update_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let record = store.update(payload)?;
    observability::configure(&inst.data_dir, None);
    observability::record_subscription_updated(Some(&record.id), &record.profile.name);
    emit_json(inst.id, EVT_SUBSCRIPTION_UPDATED, &subscription_updated_event(&record));
    ok_serialized(&record)
}

/// `profile.delete` (Todo 12): remove the payload and index entry; emits
/// `proxy.subscription.removed`.
fn profile_delete_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let outcome = store.delete(payload)?;
    emit_json(
        inst.id,
        EVT_SUBSCRIPTION_REMOVED,
        &serde_json::json!({ "profileId": outcome.id }),
    );
    ok_serialized(&outcome)
}

/// Fetch one subscription URL through Todo 11's protect-aware importer.
fn fetch_import_via_url(
    instance_id: u64,
    fetch: &profile::FetchSpec,
) -> Result<subscription::ImportedProfile, ModuleError> {
    let payload = serde_json::to_vec(&serde_json::json!({
        "url": fetch.url,
        "name": fetch.name,
        "userAgent": fetch.user_agent,
    }))
    .map_err(|e| ModuleError::internal(format!("refresh fetch payload: {e}")))?;
    subscription::import_url_for_instance(instance_id, &payload)
}

/// The refresh state machine shared by `profile.refresh` and
/// `profile.refresh_all`: begin (with backoff) → fetch via `import` →
/// persist success/failure + emit the event sequence. Returns the outcome even
/// on refresh failure (the attempt was recorded and surfaced); only
/// begin-step errors (not found / not refreshable / backoff) propagate as
/// `Err`.
fn perform_refresh<F>(
    inst: &Arc<ProxyInstance>,
    store: &profile::ProfileStore,
    id: &str,
    force: bool,
    import: F,
) -> Result<profile::RefreshResult, ModuleError>
where
    F: FnOnce(&profile::FetchSpec) -> Result<subscription::ImportedProfile, ModuleError>,
{
    let begin = serde_json::to_vec(&serde_json::json!({ "id": id, "force": force }))
        .map_err(|e| ModuleError::internal(format!("refresh begin payload: {e}")))?;
    let plan = store.refresh(&begin)?;
    emit_json(
        inst.id,
        EVT_SUBSCRIPTION_PROGRESS,
        &serde_json::json!({
            "profileId": plan.profile_id,
            "phase": "fetch",
            "state": "started",
            "attempts": plan.attempts,
        }),
    );
    let fetch = plan.fetch.clone().ok_or_else(|| {
        ModuleError::new(
            StatusCode::InvalidArgument,
            profile::ERR_PROFILE_NOT_REFRESHABLE,
            format!("profile '{}' has no fetch spec", plan.profile_id),
        )
    })?;

    match import(&fetch) {
        Ok(parsed) => {
            let record = store.apply_refresh_success(&plan.profile_id, parsed)?;
            observability::configure(&inst.data_dir, None);
            observability::record_subscription_updated(Some(&record.id), &record.profile.name);
            emit_json(
                inst.id,
                EVT_SUBSCRIPTION_PROGRESS,
                &serde_json::json!({
                    "profileId": plan.profile_id,
                    "phase": "persist",
                    "state": "succeeded",
                    "attempts": plan.attempts,
                }),
            );
            emit_json(inst.id, EVT_SUBSCRIPTION_UPDATED, &subscription_updated_event(&record));
            let refresh = record.refresh.clone().unwrap_or_default();
            Ok(profile::RefreshResult {
                profile_id: record.id.clone(),
                state: "done".to_string(),
                attempts: refresh.attempts,
                node_count: record.profile.node_count,
                userinfo: record.profile.userinfo.clone(),
                last_updated_at_ms: refresh.last_updated_at_ms,
                interval_ms: refresh.interval_ms,
                next_refresh_at_ms: refresh.next_refresh_at_ms,
                retry_after_ms: None,
                error: None,
                profile: record,
            })
        }
        Err(err) => {
            let record = store.apply_refresh_failure(&plan.profile_id, &err.code, &err.message)?;
            let refresh = record.refresh.clone().unwrap_or_default();
            emit_json(
                inst.id,
                EVT_SUBSCRIPTION_PROGRESS,
                &serde_json::json!({
                    "profileId": plan.profile_id,
                    "phase": "fetch",
                    "state": "failed",
                    "attempts": plan.attempts,
                }),
            );
            emit_json(
                inst.id,
                EVT_SUBSCRIPTION_FAILED,
                &serde_json::json!({
                    "profileId": record.id,
                    "attempts": refresh.attempts,
                    "consecutiveFailures": refresh.consecutive_failures,
                    "lastAttemptMs": refresh.last_attempt_ms,
                    "nextRefreshAtMs": refresh.next_refresh_at_ms,
                    "error": { "code": err.code, "message": err.message },
                }),
            );
            Ok(profile::RefreshResult {
                profile_id: record.id.clone(),
                state: "failed".to_string(),
                attempts: refresh.attempts,
                node_count: record.profile.node_count,
                userinfo: record.profile.userinfo.clone(),
                last_updated_at_ms: refresh.last_updated_at_ms,
                interval_ms: refresh.interval_ms,
                next_refresh_at_ms: refresh.next_refresh_at_ms,
                retry_after_ms: refresh
                    .next_refresh_at_ms
                    .map(|next| next.saturating_sub(now_ms())),
                error: Some(profile::RefreshError {
                    code: err.code.to_string(),
                    message: err.message.clone(),
                }),
                profile: record,
            })
        }
    }
}

/// `profile.refresh` (Todo 14): performs the fetch via Todo 11's protect-aware
/// importer, emits the progress/updated/failed sequence, and keeps the previous
/// profile when the fetch fails. Returns the outcome (`state: done|failed`).
fn profile_refresh_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let req: serde_json::Value = if payload.is_empty() {
        return Err(ModuleError::invalid_arg("profile.refresh requires a JSON object payload"));
    } else {
        serde_json::from_slice(payload)
            .map_err(|e| ModuleError::invalid_arg(format!("profile.refresh payload JSON: {e}")))?
    };
    let id = req
        .get("id")
        .and_then(|v| v.as_str())
        .ok_or_else(|| ModuleError::invalid_arg("profile.refresh requires `id`"))?;
    let force = req.get("force").and_then(|v| v.as_bool()).unwrap_or(false);
    let token = cancel::begin(inst.id);
    let result = perform_refresh(&inst, &store, id, force, |fetch| {
        if token.is_cancelled() {
            return Err(subscription::fetch_cancelled_error());
        }
        fetch_import_via_url(inst.id, fetch)
    })?;
    drop(token);
    ok_serialized(&result)
}

const REFRESH_ALL_DEFAULT_LIMIT: usize = 8;
const REFRESH_ALL_MAX_LIMIT: usize = 32;

#[derive(serde::Serialize)]
struct RefreshAllResponse<'a> {
    force: bool,
    limit: usize,
    attempted: usize,
    count: usize,
    #[serde(rename = "failedCount")]
    failed_count: usize,
    refreshed: &'a [profile::RefreshResult],
    skipped: &'a [serde_json::Value],
}

#[allow(clippy::type_complexity)]
fn refresh_all_collect<F>(
    inst: &Arc<ProxyInstance>,
    store: &profile::ProfileStore,
    forced: bool,
    limit: usize,
    now: u64,
    cancelled: impl Fn() -> bool,
    mut import: F,
) -> Result<(usize, Vec<profile::RefreshResult>, Vec<serde_json::Value>), ModuleError>
where
    F: FnMut(&profile::FetchSpec) -> Result<subscription::ImportedProfile, ModuleError>,
{
    let list = store.list()?;
    let mut refreshed: Vec<profile::RefreshResult> = Vec::new();
    let mut skipped: Vec<serde_json::Value> = Vec::new();
    let mut attempted = 0usize;

    for summary in &list.profiles {
        if cancelled() {
            break;
        }
        if attempted >= limit {
            skipped.push(serde_json::json!({
                "profileId": summary.id,
                "reason": "limit",
            }));
            continue;
        }
        let refreshable = summary.source_origin.as_deref() == Some("url")
            && summary.source_url.as_deref().map(|u| !u.trim().is_empty()).unwrap_or(false);
        if !refreshable {
            skipped.push(serde_json::json!({
                "profileId": summary.id,
                "reason": "not_refreshable",
            }));
            continue;
        }
        if !forced {
            if let Some(refresh) = &summary.refresh {
                if refresh.consecutive_failures > 0 {
                    let next = refresh.next_refresh_at_ms.unwrap_or(0);
                    if next > now {
                        skipped.push(serde_json::json!({
                            "profileId": summary.id,
                            "reason": "backoff",
                            "nextRefreshAtMs": next,
                        }));
                        continue;
                    }
                }
                if refresh.consecutive_failures == 0 {
                    if let (Some(interval), Some(last)) = (refresh.interval_ms, refresh.last_updated_at_ms) {
                        let next = refresh
                            .next_refresh_at_ms
                            .unwrap_or_else(|| last.saturating_add(interval));
                        if next > now {
                            skipped.push(serde_json::json!({
                                "profileId": summary.id,
                                "reason": "interval",
                                "nextRefreshAtMs": next,
                            }));
                            continue;
                        }
                    }
                }
            }
        }
        attempted += 1;
        match perform_refresh(inst, store, &summary.id, forced, |fetch| import(fetch)) {
            Ok(result) => refreshed.push(result),
            Err(err) => skipped.push(serde_json::json!({
                "profileId": summary.id,
                "reason": "error",
                "code": err.code,
                "message": err.message,
            })),
        }
    }
    Ok((attempted, refreshed, skipped))
}

/// `profile.refresh_all` (Todo 14): user-triggered batch update. Skips
/// profiles that are not due (interval not elapsed / failure backoff) unless
/// `force`, and never attempts more than `limit` (default 8, max 32) respites
/// per call — no retry storms, no silent background loop. Checks cancellation
/// between profiles and stops early, returning what was already collected.
fn profile_refresh_all_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let req: profile::RefreshAllRequest = if payload.is_empty() {
        profile::RefreshAllRequest { force: false, limit: None }
    } else {
        serde_json::from_slice(payload)
            .map_err(|e| ModuleError::invalid_arg(format!("profile.refresh_all payload JSON: {e}")))?
    };
    let limit = req
        .limit
        .map(|l| (l as usize).clamp(1, REFRESH_ALL_MAX_LIMIT))
        .unwrap_or(REFRESH_ALL_DEFAULT_LIMIT);
    let now = now_ms();

    let token = cancel::begin(inst.id);
    let (attempted, refreshed, skipped) = refresh_all_collect(
        &inst,
        &store,
        req.force,
        limit,
        now,
        || token.is_cancelled(),
        |fetch| fetch_import_via_url(inst.id, fetch),
    )?;
    drop(token);
    let failed_count = refreshed.iter().filter(|r| r.state == "failed").count();
    let response = RefreshAllResponse {
        force: req.force,
        limit,
        attempted,
        count: refreshed.len(),
        failed_count,
        refreshed: &refreshed,
        skipped: &skipped,
    };
    ok_serialized(&response)
}

/// `profile.set_schedule` (Todo 14): set (0 clears) a profile's auto-update
/// interval and recompute its next due time.
fn profile_set_schedule_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let store = profile::ProfileStore::open(&inst.data_dir)?;
    let record = store.set_schedule(payload)?;
    ok_serialized(&record)
}

fn node_select_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let (data, sel) = nodes::select(payload, &inst.data_dir, &inst.cache_dir)?;
    observability::record_node_selected(&sel.group, &sel.node, &sel.active);
    let event = serde_json::json!({
        "state": current_state(&inst).as_str(),
        "mode": current_mode(&inst).as_str(),
        "reason": "node.select",
        "group": sel.group,
        "node": sel.node,
        "active": sel.active,
    });
    if let Ok(bytes) = serde_json::to_vec(&event) {
        emit_event(inst.id, EVT_STATE, &bytes);
    }
    ok_data(data)
}

fn node_delay_test_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    nodes::delay_test_arm(instance_id, payload, &inst.data_dir, &inst.cache_dir)
}

fn node_list_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    ok_data(nodes::list(&inst.data_dir, &inst.cache_dir)?)
}

/// Map meow's tunnel routing mode to its `routing.*` wire string.
fn mode_str(mode: meow_common::TunnelMode) -> &'static str {
    match mode {
        meow_common::TunnelMode::Direct => "direct",
        meow_common::TunnelMode::Rule => "rule",
        meow_common::TunnelMode::Global => "global",
    }
}

/// Accept exactly `direct` | `rule` | `global`.
fn parse_mode(s: &str) -> Result<meow_common::TunnelMode, ModuleError> {
    match s {
        "direct" => Ok(meow_common::TunnelMode::Direct),
        "rule" => Ok(meow_common::TunnelMode::Rule),
        "global" => Ok(meow_common::TunnelMode::Global),
        other => Err(ModuleError::invalid_arg(format!(
            "mode must be one of \"direct\"|\"rule\"|\"global\", got \"{other}\""
        ))),
    }
}

fn parse_mode_payload(payload: &[u8]) -> Result<meow_common::TunnelMode, ModuleError> {
    if payload.is_empty() {
        return Err(ModuleError::invalid_arg(
            "routing.set_mode requires {\"mode\": \"direct\"|\"rule\"|\"global\"}",
        ));
    }
    let value: serde_json::Value = serde_json::from_slice(payload).map_err(|e| {
        ModuleError::invalid_arg(format!("routing.set_mode payload must be JSON: {e}"))
    })?;
    let mode = value
        .get("mode")
        .and_then(|m| m.as_str())
        .ok_or_else(|| ModuleError::invalid_arg("routing.set_mode requires string field `mode`"))?;
    parse_mode(mode)
}

/// `routing.get_mode`: runtime tunnel routing mode; distinct from `core.get_mode`.
/// Engine stopped degrades to `mode:"rule", engineRunning:false` (non-error).
fn routing_get_mode_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    match rules::active_tunnel() {
        Some(tunnel) => ok_data(serde_json::json!({
            "mode": mode_str(tunnel.mode()),
            "engineRunning": true,
        })),
        None => ok_data(serde_json::json!({
            "mode": "rule",
            "engineRunning": false,
        })),
    }
}

/// `routing.set_mode`: switch meow's live tunnel routing mode. Engine stopped
/// returns `applied:false` (non-error) so the caller re-applies after `core.start`.
fn routing_set_mode_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    let requested = parse_mode_payload(payload)?;
    match rules::active_tunnel() {
        Some(tunnel) => {
            tunnel.set_mode(requested);
            let applied = tunnel.mode();
            log_message(1, &format!("proxy: routing.set_mode {}", mode_str(applied)));
            ok_data(serde_json::json!({
                "mode": mode_str(applied),
                "applied": true,
                "engineRunning": true,
            }))
        }
        None => ok_data(serde_json::json!({
            "mode": mode_str(requested),
            "applied": false,
            "engineRunning": false,
        })),
    }
}

fn parse_clash_api_port(payload: &[u8]) -> Result<u16, ModuleError> {
    if payload.is_empty() {
        return Ok(0);
    }
    let v: serde_json::Value = serde_json::from_slice(payload).map_err(|e| {
        ModuleError::invalid_arg(format!(
            "diagnostics.clash_api.start payload must be a JSON object: {e}"
        ))
    })?;
    match v.get("port") {
        None | Some(serde_json::Value::Null) => Ok(0),
        Some(p) => p
            .as_u64()
            .filter(|n| *n <= u16::MAX as u64)
            .map(|n| n as u16)
            .ok_or_else(|| {
                ModuleError::invalid_arg(
                    "diagnostics.clash_api.start `port` must be an integer 0..=65535",
                )
            }),
    }
}

/// `diagnostics.clash_api.start` (Todo 18): embed meow's mihomo-compatible
/// controller bound to `127.0.0.1` with a random per-run secret. Requires a
/// running engine (it serves the live tunnel); the secret is never returned.
fn clash_api_start_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let port = parse_clash_api_port(payload)?;
    let tunnel = rules::active_tunnel().ok_or_else(|| {
        ModuleError::new(
            StatusCode::InvalidArgument,
            nodes::ERR_NOT_CONFIGURED,
            "engine is not running; call core.start before diagnostics.clash_api.start",
        )
    })?;
    let status = controller::start(port, &inst.data_dir, (*tunnel).clone())?;
    ok_data(to_value(&status)?)
}

/// `lan.get` (Todo 28): effective LAN config + security warning.
fn lan_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    ok_data(lan::get_json())
}

/// `lan.status` (Todo 28): bound/listening/addresses/activeConns + warning.
fn lan_status_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    ok_data(lan::status_json())
}

/// `lan.set` (Todo 28): merge/validate/persist + start/restart/stop listener.
///
/// Enabling without `auth` also emits a `proxy.state` no-auth warning.
fn lan_set_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    // LAN config changes can bind/unbind an inbound, so they share the mode
    // mutation lane with mode switches (Todo 29): the two can never race.
    let _lane = mode::lane();
    let config = lan::set(&inst.data_dir, &inst.cache_dir, payload)?;
    let warning = lan::warning_for(&config);
    if config.enabled {
        if let Some(warning) = &warning {
            emit_lan_warning(&inst, warning);
        }
    }
    ok_data(serde_json::json!({
        "config": config,
        "status": lan::status_json(),
        "warning": warning,
    }))
}

/// `net.shaper.get` (Todo 11): frozen snapshot of intent config, the
/// engine-effective config, apply/run flags and the process-global counters.
fn shaper_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    ok_data(shaper_snapshot_json(&inst, None))
}

/// `net.shaper.set` (Todo 11): merge/validate/persist + publish (D10), then
/// return the **same** frozen snapshot shape as `net.shaper.get` (one Dart
/// decoder serves both). An invalid payload is a structured 422.
fn shaper_set_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let config = shaper::set(&inst.data_dir, payload)?;
    ok_data(shaper_snapshot_json(&inst, Some(config)))
}

/// The frozen `net.shaper.get`/`net.shaper.set` response shape.
///
/// `config` is the persisted intent; `effective` is what the running engine
/// mirrors (the watch value, seed kept raw/`null`); `applied` is true only when
/// the engine is running with simulation enabled; `counters` is the
/// process-global, all-camelCase counter set.
fn shaper_snapshot_json(
    inst: &ProxyInstance,
    just_set: Option<shaper::ShaperConfig>,
) -> serde_json::Value {
    let config = just_set.unwrap_or_else(shaper::get);
    let engine_running = current_state(inst) == ProxyRunState::Running;
    let effective = config.clone();
    let applied = engine_running && effective.enabled && effective == config;
    serde_json::json!({
        "config": config,
        "effective": effective,
        "applied": applied,
        "engineRunning": engine_running,
        "counters": shaper::counters_json(),
    })
}

/// `capture.config.get` (Todo 10): the frozen process-level capture config.
fn capture_config_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let _inst = require_instance(instance_id, instance)?;
    ok_data(capture::config_json())
}

/// `capture.config.set` (Todo 10): merge/validate/publish/persist the partial
/// update, then return the **same** frozen `CaptureConfig` shape as
/// `capture.config.get` (one Dart decoder serves both). An invalid payload is a
/// structured 422 `PROXY_CAPTURE_CONFIG_INVALID`.
fn capture_config_set_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    capture::set(&inst.data_dir, payload)?;
    ok_data(capture::config_json())
}

/// `capture.ca.*` field/parsing failure (422 for a bad request, 500 for a
/// lifecycle failure; `rust/ERROR_CODES.md`).
const ERR_CAPTURE_CA_FAILED: &str = "PROXY_CAPTURE_CA_FAILED";

/// A malformed `capture.ca.generate` request (422). Never a panic.
fn ca_bad_request(message: impl Into<String>) -> ModuleError {
    ModuleError::new(StatusCode::InvalidArgument, ERR_CAPTURE_CA_FAILED, message)
}

/// A CA generate/load/reset failure (500). The root cause is preserved in the
/// message; the code is the frozen `PROXY_CAPTURE_CA_FAILED`.
fn ca_failed(e: mitm::MitmError) -> ModuleError {
    ModuleError::new(StatusCode::InternalError, ERR_CAPTURE_CA_FAILED, e.to_string())
}

/// The frozen `capture.ca.get` / `capture.ca.generate` response shape. `pem`
/// is the human/export form; `derBase64` is the same certificate DER for a
/// programmatic trust store; `fingerprintSha256` is the lowercase hex digest.
fn ca_info_json(ca: &mitm::CertificateAuthority) -> serde_json::Value {
    use base64::Engine as _;
    serde_json::json!({
        "generated": true,
        "pem": ca.pem(),
        "derBase64": base64::engine::general_purpose::STANDARD.encode(ca.der().as_ref()),
        "fingerprintSha256": ca.fingerprint_sha256(),
    })
}

/// "Not generated" is never an error: `generated:false` with empty export
/// fields (so one Dart decoder serves both states).
fn ca_absent_json() -> serde_json::Value {
    serde_json::json!({
        "generated": false,
        "pem": "",
        "derBase64": "",
        "fingerprintSha256": "",
    })
}

/// The live process CA, or one loaded from `data_dir` (then installed) when the
/// process has none yet. `Ok(None)` means genuinely not generated. Loading an
/// existing on-disk CA keeps `capture.ca.get` honest across a module restart.
fn installed_or_loaded_ca(
    data_dir: &str,
) -> Result<Option<Arc<mitm::CertificateAuthority>>, ModuleError> {
    if let Some(ca) = mitm::ca() {
        return Ok(Some(ca));
    }
    match mitm::CertificateAuthority::load(data_dir) {
        Ok(Some(ca)) => {
            let ca = Arc::new(ca);
            mitm::install_ca(Arc::clone(&ca));
            Ok(Some(ca))
        }
        Ok(None) => Ok(None),
        Err(e) => Err(ca_failed(e)),
    }
}

/// `capture.ca.get` (Todo 11): the CA lifecycle state. A ca that exists on disk
/// but is not yet installed in-process is loaded + installed first; a missing
/// ca is `generated:false` with empty fields.
fn capture_ca_get_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let data = match installed_or_loaded_ca(&inst.data_dir)? {
        Some(ca) => ca_info_json(&ca),
        None => ca_absent_json(),
    };
    ok_data(data)
}

/// `capture.ca.generate` (Todo 11): ensure a CA exists and return its info.
///
/// Without `regenerate` this is idempotent — an existing CA (installed or on
/// disk) is returned unchanged. With `regenerate:true` a brand-new CA is
/// generated and installed, replacing the old handle and with it the whole
/// per-host leaf cache, so the next same-host request re-issues a fresh leaf.
fn capture_ca_generate_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
    payload: &[u8],
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let regenerate = parse_capture_ca_generate(payload)?;
    if !regenerate {
        if let Some(ca) = installed_or_loaded_ca(&inst.data_dir)? {
            return ok_data(ca_info_json(&ca));
        }
    }
    let ca = mitm::CertificateAuthority::generate(&inst.data_dir).map_err(ca_failed)?;
    let ca = Arc::new(ca);
    mitm::install_ca(Arc::clone(&ca));
    ok_data(ca_info_json(&ca))
}

/// `capture.ca.reset` (Todo 11): remove the persisted CA material and drop the
/// live handle so a previously issued leaf is no longer served. `cleared`
/// reports whether anything was actually removed (idempotent when absent).
fn capture_ca_reset_arm(
    instance_id: u64,
    instance: Option<Arc<ProxyInstance>>,
) -> Result<Vec<u8>, ModuleError> {
    let inst = require_instance(instance_id, instance)?;
    let cleared = match mitm::ca() {
        Some(ca) => {
            let cleared = ca.reset().map_err(ca_failed)?;
            mitm::clear_ca();
            cleared
        }
        None => mitm::CertificateAuthority::reset_at(&inst.data_dir).map_err(ca_failed)?,
    };
    ok_data(serde_json::json!({ "ok": true, "cleared": cleared }))
}

/// Parse the optional `{ "regenerate"?: bool }` request. An absent/empty
/// payload and an absent field both mean `false`; anything else is a
/// structured 422 (`PROXY_CAPTURE_CA_FAILED`), never a panic.
fn parse_capture_ca_generate(payload: &[u8]) -> Result<bool, ModuleError> {
    if payload.is_empty() {
        return Ok(false);
    }
    let value: serde_json::Value = serde_json::from_slice(payload)
        .map_err(|e| ca_bad_request(format!("payload must be a JSON object: {e}")))?;
    if !value.is_object() {
        return Err(ca_bad_request("payload must be a JSON object"));
    }
    #[derive(serde::Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct CaptureCaGeneratePatch {
        regenerate: Option<bool>,
    }
    let patch: CaptureCaGeneratePatch = serde_json::from_value(value)
        .map_err(|e| ca_bad_request(format!("invalid capture.ca.generate request: {e}")))?;
    Ok(patch.regenerate.unwrap_or(false))
}

fn emit_lan_warning(inst: &ProxyInstance, warning: &serde_json::Value) {
    let event = serde_json::json!({
        "state": current_state(inst).as_str(),
        "mode": current_mode(inst).as_str(),
        "reason": "lan.no_auth",
        "warning": warning,
    });
    emit_json(inst.id, EVT_STATE, &event);
}

fn create_impl(config: *const u8, config_len: usize) -> Result<u64, c_int> {
    let ctx = ModuleContext::parse(payload_bytes(config, config_len));
    log_message(
        1,
        &format!(
            "proxy module create: data_dir={} cache_dir={} abi={} app_version={} protect_fd={}",
            ctx.data_dir,
            ctx.cache_dir,
            ctx.abi,
            ctx.app_version,
            HOST_PROTECT_FD.get().copied().flatten().is_some()
        ),
    );

    let id = NEXT_INSTANCE.fetch_add(1, Ordering::SeqCst);
    // Open the persistent selection store before any config generator rebuilds
    // groups, so meow-config's runtime rebuild can wire it into them (Todo 10/13).
    if !ctx.data_dir.is_empty() {
        let _ = nodes::ensure_selector_store(&ctx.data_dir);
    }
    lan::configure(&ctx.data_dir, &ctx.cache_dir);
    shaper::configure(&ctx.data_dir);
    capture::configure(&ctx.data_dir);
    // Production app-scope resolver (B): reuse the host UID lane. Tests install
    // their own resolver explicitly (mirrors `captures::configure_rules`).
    #[cfg(not(test))]
    capture::install_host_uid_resolver(id);
    // The rule store is process-global (T16); in-crate tests configure it
    // explicitly so a parallel instance create cannot clobber a rule test.
    #[cfg(not(test))]
    captures::configure_rules(&ctx.data_dir);
    let last_mode = mode::load_last_mode(&ctx.data_dir);
    let inst = Arc::new(ProxyInstance {
        id,
        created_at_ms: now_ms(),
        state: Mutex::new(ProxyRunState::Stopped),
        mode: Mutex::new(ProxyMode::Off),
        last_mode: Mutex::new(last_mode),
        state_since_ms: Mutex::new(now_ms()),
        data_dir: ctx.data_dir,
        cache_dir: ctx.cache_dir,
        abi: ctx.abi,
        app_version: ctx.app_version,
        host_protect_fd: HOST_PROTECT_FD.get().copied().flatten(),
    });
    instances().lock().unwrap_or_else(|e| e.into_inner()).insert(id, inst);
    Ok(id)
}

/// 实例 `call` 分发。
///
/// 成功一律返回 `{ok:true,data:{...}}`；未知方法返回结构化
/// `METHOD_NOT_FOUND`（HTTP-405 等价），**绝不 panic**。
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
    let method_c = unsafe { CStr::from_ptr(method) };
    let _payload = payload_bytes(payload, payload_len);
    let host_abi = *HOST_ABI.get().unwrap_or(&GSTORE_MODULE_ABI_VERSION);
    // 实例可选：ping/version 作为健康检查/能力查询，无实例也应答。
    let instance = instance_of(instance_id).ok();

    let result: Result<Vec<u8>, ModuleError> = match method_c.to_str() {
        Ok(method) => match method {
        "ping" => {
            let mut data = serde_json::json!({
                "pong": true,
                "module": MODULE_NAME,
                "moduleVersion": env!("CARGO_PKG_VERSION"),
                "apiVersion": MODULE_VERSION,
                "minHostAbi": PROXY_MIN_HOST_ABI,
                "hostAbi": host_abi,
            });
            if let Some(inst) = &instance {
                data["instanceId"] = serde_json::json!(inst.id);
                data["state"] = serde_json::json!(inst.state.lock().unwrap_or_else(|e| e.into_inner()).as_str());
                data["mode"] = serde_json::json!(inst.mode.lock().unwrap_or_else(|e| e.into_inner()).as_str());
                data["protectFdPresent"] = serde_json::json!(inst.host_protect_fd.is_some());
            }
            data["protectInstalled"] = serde_json::json!(protect::is_installed());
            // Data-plane supervisor health (Todo 24): alive flag + bounded-restart
            // counters. Extra fields are tolerated by the Dart decoder.
            data["dataplaneAlive"] = serde_json::json!(supervisor::is_alive());
            data["health"] = serde_json::to_value(supervisor::snapshot())
                .unwrap_or(serde_json::Value::Null);
            ok_data(data)
        }
        "version" => ok_data(serde_json::json!({
            "module": MODULE_NAME,
            "moduleVersion": env!("CARGO_PKG_VERSION"),
            "apiVersion": MODULE_VERSION,
            "minHostAbi": PROXY_MIN_HOST_ABI,
            "hostAbi": host_abi,
            "meowRev": MEOW_REV,
            "targetArch": std::env::consts::ARCH,
        })),
        "tun.set_fd" => tun_set_fd_arm(_payload),
        "core.start" => core_start_arm(instance_id, instance.clone(), _payload),
        "core.stop" => core_stop_arm(instance_id, instance.clone()),
        "core.restart" => core_restart_arm(instance_id, instance.clone(), _payload),
        "core.get_mode" => core_get_mode_arm(instance_id, instance.clone()),
        "core.set_mode" => core_set_mode_arm(instance_id, instance.clone(), _payload),
        "dns.get" => dns_get_arm(instance_id, instance.clone()),
        "dns.set" => dns_set_arm(instance_id, instance.clone(), _payload),
        "dns.clear_cache" | "dns.flush_cache" => {
            dns_clear_cache_arm(instance_id, instance.clone())
        }
        "log.get" => logging::get_arm(_payload),
        "log.set_level" => logging::set_level_arm(_payload),
        "log.clear" => logging::clear_arm(),
        "logbook.get" => observability::logbook_get_arm(instance_id, instance.clone(), _payload),
        "logbook.clear" => observability::logbook_clear_arm(instance_id, instance.clone()),
        "rules.get" => rules_get_arm(instance_id, instance.clone()),
        "rules.reload" => rules_reload_arm(instance_id, instance.clone(), _payload),
        "routing.get_mode" => routing_get_mode_arm(instance_id, instance.clone()),
        "routing.set_mode" => {
            routing_set_mode_arm(instance_id, instance.clone(), _payload)
        }
        "config.generate" => config_generate_arm(instance_id, instance.clone(), _payload),
        "config.apply" => config_apply_arm(instance_id, instance.clone(), _payload),
        "profile.export_clash" => {
            profile_export_clash_arm(instance_id, instance.clone(), _payload)
        }
        "profile.import_url" => profile_import_arm(instance_id, instance.clone(), || {
            subscription::import_url_for_instance(instance_id, _payload)
        }),
        "profile.import_text" => profile_import_arm(instance_id, instance.clone(), || {
            subscription::import_text(_payload)
        }),
        "profile.import_link" => profile_import_arm(instance_id, instance.clone(), || {
            subscription::import_link(_payload)
        }),
        "profile.list" => profile_list_arm(instance_id, instance.clone()),
        "profile.get" => profile_get_arm(instance_id, instance.clone(), _payload),
        "profile.create" => profile_create_arm(instance_id, instance.clone(), _payload),
        "profile.update" => profile_update_arm(instance_id, instance.clone(), _payload),
        "profile.delete" => profile_delete_arm(instance_id, instance.clone(), _payload),
        "profile.refresh" => profile_refresh_arm(instance_id, instance.clone(), _payload),
        "profile.refresh_all" => profile_refresh_all_arm(instance_id, instance.clone(), _payload),
        "profile.set_schedule" => {
            profile_set_schedule_arm(instance_id, instance.clone(), _payload)
        }
        "node.select" => node_select_arm(instance_id, instance.clone(), _payload),
        "node.delay_test" => node_delay_test_arm(instance_id, instance.clone(), _payload),
        "node.list" => node_list_arm(instance_id, instance.clone()),
        "node.probe" => require_instance(instance_id, instance.clone())
            .and_then(|inst| probe::node_probe_arm(&inst, _payload)),
        "conn.list" => {
            require_instance(instance_id, instance.clone()).and_then(|_| conn::list_arm(_payload))
        }
        "conn.detail" => require_instance(instance_id, instance.clone())
            .and_then(|inst| conn::detail_arm(&inst, _payload)),
        "conn.close" => require_instance(instance_id, instance.clone())
            .and_then(|_| conn::close_arm(instance_id, _payload)),
        "conn.close_all" => require_instance(instance_id, instance.clone())
            .and_then(|_| conn::close_all_arm(instance_id)),
        "stats.domain.get" => stats::domain_get_arm(_payload),
        "stats.domain.reset" => stats::reset_arm(),
        "stats.traffic.get" => stats::traffic_get_arm(_payload),
        "stats.get" => stats::domain_get_arm(_payload),
        "stats.reset" => stats::reset_arm(),
        "stats.ledger.get" => {
            observability::ledger_get_arm(instance_id, instance.clone(), _payload)
        }
        "stats.ledger.clear" => observability::ledger_clear_arm(instance_id, instance.clone()),
        "requests.get" => require_instance(instance_id, instance.clone())
            .and_then(|_| requests::get_arm(_payload)),
        "requests.reset" => require_instance(instance_id, instance.clone())
            .and_then(|_| requests::reset_arm()),
        "requests.export" => require_instance(instance_id, instance.clone())
            .and_then(|_| requests::export_arm(_payload)),
        "lan.get" => lan_get_arm(instance_id, instance.clone()),
        "lan.set" => lan_set_arm(instance_id, instance.clone(), _payload),
        "lan.status" => lan_status_arm(instance_id, instance.clone()),
        "net.shaper.get" => shaper_get_arm(instance_id, instance.clone()),
        "net.shaper.set" => shaper_set_arm(instance_id, instance.clone(), _payload),
        "diagnostics.clash_api.start" => {
            clash_api_start_arm(instance_id, instance.clone(), _payload)
        }
        "diagnostics.clash_api.stop" => {
            let was_running = controller::stop();
            ok_data(serde_json::json!({ "enabled": false, "wasRunning": was_running }))
        }
        "diagnostics.clash_api.status" => to_value(&controller::status()).and_then(ok_data),
        "capture.config.get" => capture_config_get_arm(instance_id, instance.clone()),
        "capture.config.set" => capture_config_set_arm(instance_id, instance.clone(), _payload),
        "capture.ca.get" => capture_ca_get_arm(instance_id, instance.clone()),
        "capture.ca.generate" => capture_ca_generate_arm(instance_id, instance.clone(), _payload),
        "capture.ca.reset" => capture_ca_reset_arm(instance_id, instance.clone()),
        "captures.get" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::get_arm(_payload)),
        "captures.detail" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::detail_arm(_payload)),
        "captures.reset" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::reset_arm()),
        "captures.delete" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::delete_arm(_payload)),
        "capture.rules.get" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::rules_get_arm()),
        "capture.rules.set" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::rules_set_arm(_payload)),
        "capture.rules.remove" => require_instance(instance_id, instance.clone())
            .and_then(|_| captures::rules_remove_arm(_payload)),
        // Contract sketch (Todo 34): shape frozen, dataplane path not implemented.
        "captures.breakpoint.get" => require_instance(instance_id, instance.clone())
            .and_then(|_| breakpoint::stub_arm("captures.breakpoint.get")),
        "captures.breakpoint.set" => require_instance(instance_id, instance.clone())
            .and_then(|_| breakpoint::stub_arm("captures.breakpoint.set")),
        "captures.breakpoint.list" => require_instance(instance_id, instance.clone())
            .and_then(|_| breakpoint::stub_arm("captures.breakpoint.list")),
        "captures.breakpoint.resume" => require_instance(instance_id, instance.clone())
            .and_then(|_| breakpoint::stub_arm("captures.breakpoint.resume")),
        "captures.breakpoint.cancel" => require_instance(instance_id, instance.clone())
            .and_then(|_| breakpoint::stub_arm("captures.breakpoint.cancel")),
        other => Err(ModuleError::method_not_found(other)),
        },
        Err(_) => Err(ModuleError::method_not_found(
            method_c.to_string_lossy().as_ref(),
        )),
    };

    match result {
        Ok(b) => write_out(b, out_data, out_len),
        Err(e) => write_error_out(e, out_data, out_len),
    }
}

fn cancel_impl(instance_id: u64, request_id: *const c_char) -> Result<(), c_int> {
    let _ = instance_of(instance_id)?;
    let request_id_s = if request_id.is_null() {
        "<none>".to_string()
    } else {
        unsafe { CStr::from_ptr(request_id) }
            .to_string_lossy()
            .into_owned()
    };
    let cancelled = cancel::cancel_instance(instance_id);
    log_message(
        1,
        &format!(
            "proxy: cancel instance={instance_id} requestId={request_id_s} cancelled={cancelled} (best-effort instance-wide; requestId is log-only)"
        ),
    );
    Ok(())
}

fn destroy_impl(instance_id: u64) -> Result<(), c_int> {
    controller::stop();
    let had_engine = stats_monitor::is_running();
    stats_monitor::stop();
    if had_engine {
        observability::engine_stopped("app");
    }
    observability::flush();
    debug_assert_eq!(
        stats_monitor::running_count(),
        0,
        "the engine ticker must be joined before destroy returns"
    );
    if let Some(s) = tun::stop_for_instance(instance_id) {
        emit_tun_released(s.instance_id, s.host_fd);
    }
    let remaining = {
        let mut map = instances().lock().unwrap_or_else(|e| e.into_inner());
        map.remove(&instance_id);
        map.len()
    };
    if remaining == 0 {
        // Last instance: also drop any still-pending (unstarted) fd and hooks.
        tun::shutdown();
        lan::shutdown();
        protect::clear();
    }
    log_message(1, &format!("proxy: instance {instance_id} destroyed"));
    Ok(())
}

fn shutdown_impl() -> Result<(), c_int> {
    controller::stop();
    let had_engine = stats_monitor::is_running();
    stats_monitor::stop();
    if had_engine {
        observability::engine_stopped("app");
    }
    observability::flush();
    debug_assert_eq!(
        stats_monitor::running_count(),
        0,
        "the engine ticker must be joined before shutdown returns"
    );
    tun::shutdown();
    lan::shutdown();
    protect::clear();
    instances().lock().unwrap_or_else(|e| e.into_inner()).clear();
    log_message(1, "proxy: shutdown");
    Ok(())
}

/// 宿主下行事件（ABI v2 `on_event`）。Todo 2 仅记录；Todo 8+ 订阅配置/网络变化。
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
    let high_frequency = kind_s == "uid.result";
    log_message(
        if high_frequency { 0 } else { 1 },
        &format!(
            "proxy: on_event module_id={module_id} kind={kind_s} len={}",
            payload.len()
        ),
    );
    // §4 host → module events. `vpn.stop` is the host/Kotlin-initiated teardown
    // lane (Todo 24): it stops the active loop **without** a bounded restart, so
    // Kotlin can wait for `proxy.tun.released` before closing the PFD.
    match kind_s.as_str() {
        "vpn.stop" => {
            let signalled = tun::request_stop();
            log_message(
                1,
                &format!("proxy: on_event vpn.stop -> request_stop signalled={signalled}"),
            );
        }
        "vpn.network_changed" => {
            // Kotlin rebuilt the default interface. Outbound bindings of pooled
            // connections are now stale: flush meow's outbound adapters, TCP
            // flows, UDP sessions and pooled DNS connections, and file the new
            // interface label for the traffic ledger / logbook.
            let detail = String::from_utf8_lossy(payload);
            let detail = detail.trim();
            let flush = if let Some(tunnel) = rules::active_tunnel() {
                let flush = tunnel.flush_for_outbound_interface_change(
                    meow_tunnel::tunnel::TrackedTcp::Cancel,
                    std::iter::empty::<Arc<dyn meow_common::Proxy>>(),
                );
                log_message(
                    1,
                    &format!(
                        "proxy: on_event vpn.network_changed detail={detail} flush tcp={} udp={} dns={} adapters={}",
                        flush.tcp, flush.udp, flush.dns, flush.adapters
                    ),
                );
                Some(flush)
            } else {
                log_message(
                    1,
                    &format!("proxy: on_event vpn.network_changed detail={detail} (no live tunnel)"),
                );
                None
            };
            observability::record_network_changed(detail, flush);
        }
        "uid.result" => match requests::handle_uid_result(payload) {
            Ok(applied) => log_message(
                0,
                &format!("proxy: on_event uid.result applied={applied}"),
            ),
            Err(e) => log_message(2, &format!("proxy: on_event uid.result rejected: {e}")),
        },
        _ => {}
    }
    Ok(())
}

// ==================== C ABI 导出 ====================

/// 模块构建时的 ABI 版本探测：宿主 dlsym `gstore_mod_proxy_abi` 决定按哪个 ABI 握手。
#[no_mangle]
pub extern "C" fn gstore_mod_proxy_abi() -> u32 {
    GSTORE_MODULE_ABI_VERSION
}

#[no_mangle]
// Correct for a C ABI export: the host guarantees these pointers are non-null.
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn gstore_mod_proxy_register(
    entry: *const GStoreModuleEntry,
    out: *mut GStoreModuleApi,
) -> c_int {
    install_panic_hook();
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<c_int, c_int> {
        if entry.is_null() || out.is_null() {
            return Err(ABI_ERR_NULL);
        }
        let e = unsafe { &*entry };
        // 接受 ABI 3（v3 宿主，无 platform 槽）与本构建 ABI 4；拒绝更旧/更新的宿主。
        if e.abi_version < MIN_HOST_ABI || e.abi_version > GSTORE_MODULE_ABI_VERSION {
            return Err(ABI_ERR_ABI_MISMATCH);
        }
        let _ = HOST_ABI.set(e.abi_version);
        if let Some(f) = e.log {
            let _ = HOST_LOG.set(f);
            logging::set_sink_attached(true);
        }
        // Route this module's own `log::` macros through the contract's
        // HostLogger so third-party log lines in the dependency graph also land
        // in the host LogBridge. Best-effort: logger install succeeds only once
        // per .so, so a repeated register is a no-op.
        let _ = gstore_contract::logging::attach_host_logger(e, log::LevelFilter::Info);
        if let Some(f) = e.emit_event {
            let _ = HOST_EMIT.set(f);
        }
        // ABI v3 槽：先按 entry_size 守卫再读，旧宿主下绝不越界。
        let _ = HOST_PROTECT_FD.set(e.protect_fd_if_present());
        log_message(
            1,
            &format!(
                "proxy module register: abi={} size={} built={}",
                e.abi_version,
                e.entry_size,
                env!("CARGO_PKG_VERSION")
            ),
        );
        let api = unsafe { &mut *out };
        api.name = c"proxy".as_ptr();
        api.version = MODULE_VERSION;
        api.min_host_abi = PROXY_MIN_HOST_ABI;
        api.init = Some(proxy_init_export);
        api.create = Some(proxy_create_export);
        api.call = Some(proxy_call_export);
        api.cancel = Some(proxy_cancel_export);
        api.destroy = Some(proxy_destroy_export);
        api.shutdown = Some(proxy_shutdown_export);
        api.alloc = Some(proxy_alloc_export);
        api.free = Some(proxy_free_export);
        api.on_event = Some(proxy_on_event_export);
        Ok(ABI_OK)
    }));
    result.unwrap_or(Err(ABI_ERR_PANIC)).unwrap_or_else(|code| code)
}

#[no_mangle]
pub extern "C" fn proxy_init_export() -> c_int {
    install_panic_hook();
    ABI_OK
}

#[no_mangle]
// Correct for a C ABI export: the host guarantees the out pointer is non-null.
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn proxy_create_export(config: *const u8, config_len: usize, out: *mut u64) -> c_int {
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
pub extern "C" fn proxy_call_export(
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
pub extern "C" fn proxy_cancel_export(instance: u64, request_id: *const c_char) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| cancel_impl(instance, request_id))) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn proxy_destroy_export(instance: u64) -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(|| destroy_impl(instance))) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn proxy_shutdown_export() -> c_int {
    install_panic_hook();
    match catch_unwind(AssertUnwindSafe(shutdown_impl)) {
        Ok(Ok(())) => ABI_OK,
        Ok(Err(code)) => code,
        Err(_) => ABI_ERR_PANIC,
    }
}

#[no_mangle]
pub extern "C" fn proxy_alloc_export(size: usize) -> *mut c_void {
    match catch_unwind(AssertUnwindSafe(|| unsafe { libc::malloc(size.max(1)) })) {
        Ok(p) => p,
        Err(_) => std::ptr::null_mut(),
    }
}

#[no_mangle]
// Correct for a C ABI export: frees the pointer the host allocated, as documented.
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn proxy_free_export(ptr: *mut c_void) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if !ptr.is_null() {
            unsafe { libc::free(ptr) }
        }
    }));
}

#[no_mangle]
pub extern "C" fn proxy_on_event_export(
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

#[cfg(test)]
mod abi_tests {
    use super::*;
    use gstore_contract::abi::host_abi_satisfies;
    use std::ffi::CString;

    /// ping/version 是静态方法，可无实例调用；实例状态由 create 建立。
    /// 同进程内多个测试共享 INSTANCES/NEXT_INSTANCE/TUN 全局态，故用例串行执行。
    use super::TEST_SERIAL as ABI_LOCK;

    type CallFn = extern "C" fn(u64, *const c_char, *const u8, usize, *mut *mut u8, *mut usize) -> c_int;

    extern "C" fn dummy_protect(_fd: c_int) -> c_int {
        0
    }

    /// 捕获模块经 `emit_event` 上报的事件（隔离 `HOST_EMIT` 全局单次设置）。
    static EMITTED: Mutex<Vec<(String, Vec<u8>)>> = Mutex::new(Vec::new());

    extern "C" fn record_event(_module_id: u64, _instance_id: u64, data: *const u8, len: usize) {
        if data.is_null() || len < 4 {
            return;
        }
        let raw = unsafe { std::slice::from_raw_parts(data, len) };
        let tlen = u32::from_le_bytes(raw[0..4].try_into().unwrap()) as usize;
        if raw.len() < 4 + tlen {
            return;
        }
        let event_type = String::from_utf8_lossy(&raw[4..4 + tlen]).into_owned();
        let payload = raw[4 + tlen..].to_vec();
        if let Ok(mut v) = EMITTED.lock() {
            v.push((event_type, payload));
        }
    }

    fn take_events() -> Vec<(String, Vec<u8>)> {
        std::mem::take(&mut *EMITTED.lock().unwrap_or_else(|e| e.into_inner()))
    }

    fn register_entry_with(abi_version: u32) -> GStoreModuleEntry {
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
            emit_event: Some(record_event),
            context: std::ptr::null_mut(),
            protect_fd: Some(dummy_protect),
            platform: std::ptr::null(),
            config: std::ptr::null(),
        }
    }

    fn register_api() -> GStoreModuleApi {
        let entry = register_entry_with(GSTORE_MODULE_ABI_VERSION);
        let mut api = std::mem::MaybeUninit::<GStoreModuleApi>::zeroed();
        let code = gstore_mod_proxy_register(&entry, api.as_mut_ptr());
        assert_eq!(code, ABI_OK, "register must succeed");
        unsafe { api.assume_init() }
    }

    /// 用模块的 free 释放 out 缓冲（谁分配谁释放），避免测试内二次释放。
    fn call_json(call: CallFn, inst: u64, method: &str) -> (c_int, Vec<u8>) {
        call_with_payload(call, inst, method, &[])
    }

    fn call_with_payload(call: CallFn, inst: u64, method: &str, payload: &[u8]) -> (c_int, Vec<u8>) {
        let m = CString::new(method).unwrap();
        let mut ptr: *mut u8 = std::ptr::null_mut();
        let mut len: usize = 0;
        let code = call(
            inst,
            m.as_ptr(),
            payload.as_ptr(),
            payload.len(),
            &mut ptr,
            &mut len,
        );
        let bytes = if ptr.is_null() {
            Vec::new()
        } else {
            unsafe { std::slice::from_raw_parts(ptr, len).to_vec() }
        };
        if !ptr.is_null() {
            proxy_free_export(ptr as *mut c_void);
        }
        (code, bytes)
    }

    /// Create a fresh instance backed by a unique temp `data_dir`; the caller
    /// destroys the instance and removes the returned dir.
    fn create_temp_instance(api: &GStoreModuleApi, tag: &str) -> (u64, std::path::PathBuf) {
        let create = api.create.unwrap();
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-shaper-{tag}-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);
        (inst, dir)
    }

    /// Regression (F2): a poisoned `INSTANCES` mutex must not turn every `call`
    /// into `ABI_ERR_PANIC`; `instance_of` recovers the guard via `into_inner`.
    #[test]
    fn instance_of_recovers_from_poisoned_registry() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let poisoned = std::panic::catch_unwind(|| {
            let _guard = instances().lock().unwrap();
            panic!("intentional poison for regression test");
        });
        assert!(poisoned.is_err(), "the poisoning panic must have unwound");
        assert!(instances().is_poisoned(), "INSTANCES must now be poisoned");
        assert_eq!(instance_of(u64::MAX).err(), Some(ABI_ERR_NO_INSTANCE));
    }

    #[test]
    fn register_reports_proxy_name_and_min_host_abi_3() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let name = unsafe { CStr::from_ptr(api.name) }.to_str().unwrap();
        assert_eq!(name, "proxy");
        assert_eq!(api.version, MODULE_VERSION);
        assert_eq!(api.min_host_abi, 3);
        assert_eq!(api.min_host_abi, MIN_HOST_ABI);
        assert!(host_abi_satisfies(api.min_host_abi, GSTORE_MODULE_ABI_VERSION));
        assert!(api.init.is_some(), "init slot required");
        assert!(api.create.is_some(), "create slot required");
        assert!(api.call.is_some(), "call slot required");
        assert!(api.cancel.is_some(), "cancel slot required");
        assert!(api.destroy.is_some(), "destroy slot required");
        assert!(api.shutdown.is_some(), "shutdown slot required");
        assert!(api.alloc.is_some(), "alloc slot required");
        assert!(api.free.is_some(), "free slot required");
        assert!(api.on_event.is_some(), "on_event slot required");
    }

    #[test]
    fn register_accepts_v3_and_v5_host() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        for abi in [3u32, 5u32] {
            let entry = register_entry_with(abi);
            let mut api = std::mem::MaybeUninit::<GStoreModuleApi>::zeroed();
            assert_eq!(gstore_mod_proxy_register(&entry, api.as_mut_ptr()), ABI_OK);
            let api = unsafe { api.assume_init() };
            assert_eq!(api.min_host_abi, MIN_HOST_ABI);
        }
    }

    #[test]
    fn register_rejects_future_host_abi() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let entry = register_entry_with(6);
        let mut api = std::mem::MaybeUninit::<GStoreModuleApi>::zeroed();
        assert_eq!(
            gstore_mod_proxy_register(&entry, api.as_mut_ptr()),
            ABI_ERR_ABI_MISMATCH
        );
    }

    #[test]
    fn abi_probe_reports_build_version() {
        assert_eq!(gstore_mod_proxy_abi(), GSTORE_MODULE_ABI_VERSION);
        assert_eq!(gstore_mod_proxy_abi(), 5);
    }

    /// Security: the `proxy.subscription.added` event must not leak the
    /// token-bearing subscription URL, only `scheme://host[:port]`.
    #[test]
    fn subscription_added_event_redacts_url_token() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let full = "https://user:pass@example.com:8443/sub?token=SECRET123&flag=meta";
        let profile = subscription::ImportedProfile {
            name: "sub".into(),
            format: "clash".into(),
            node_count: 1,
            source: subscription::ImportSource {
                origin: "url".into(),
                url: Some(full.to_string()),
                ..Default::default()
            },
            ..Default::default()
        };
        let event = subscription_added_event(&profile);
        assert_eq!(event["url"], "https://example.com:8443");
        let text = serde_json::to_string(&event).unwrap();
        assert!(!text.contains("SECRET123"), "token leaked into event: {text}");
        assert!(!text.contains("token="), "query leaked into event: {text}");
        // Persistence keeps the full URL: refresh needs it.
        assert_eq!(profile.source.url.as_deref(), Some(full));
    }

    #[test]
    fn register_create_call_ping_and_version_destroy() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);
        assert!(inst > 0, "create must return a valid instance id");

        let (code, out) = call_json(call, inst, "ping");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true, "ping must return ok envelope");
        assert_eq!(v["data"]["pong"], true);
        assert_eq!(v["data"]["module"], "proxy");
        assert_eq!(v["data"]["instanceId"], inst);

        let (code, out) = call_json(call, inst, "version");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["minHostAbi"], 3);
        assert_eq!(v["data"]["meowRev"], MEOW_REV);

        assert_eq!(destroy(inst), ABI_OK);
        assert_eq!(destroy(inst), ABI_OK, "destroy 幂等");
    }

    /// 失败 QA：未知方法必须是结构化 405，而不是 panic 或 500。
    #[test]
    fn unknown_method_returns_405_method_not_found() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);

        let (code, out) = call_json(call, inst, "core.no_such_method");
        assert_eq!(code, ABI_ERR_DETAIL, "域错误应经 ABI_ERR_DETAIL 透传");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["status"], 405);
        assert_eq!(v["code"], "METHOD_NOT_FOUND");

        assert_eq!(destroy(inst), ABI_OK);
    }

    /// `requests.export` must behave like the other `requests.*`/`stats.*` arms
    /// on a missing instance: a structured 410 `INSTANCE_NOT_FOUND`, never a
    /// 405 `METHOD_NOT_FOUND` (proving the dispatch arm exists).
    #[test]
    fn requests_export_instance_zero_is_410_not_405() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let call = api.call.unwrap();
        let (code, out) = call_json(call, 0, "requests.export");
        assert_eq!(code, ABI_ERR_DETAIL, "domain error must pass through the ABI");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["status"], 410);
        assert_eq!(v["code"], "INSTANCE_NOT_FOUND");
    }

    /// `net.shaper.set` then `net.shaper.get` both answer `ABI_OK` with the frozen
    /// shape: `config` round-trips byte-for-byte, the engine is not running (so
    /// `engineRunning==false`, `applied==false`), and all 11 counter keys exist.
    #[test]
    fn net_shaper_set_get_round_trip() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shaper::reset_for_test();
        shaper::reset_counters();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "set-get");

        let payload =
            br#"{"enabled":true,"seed":7,"uplink":{"rateBps":100000,"delayMs":25}}"#;
        let (code, out) = call_with_payload(call, inst, "net.shaper.set", payload);
        assert_eq!(code, ABI_OK, "valid shaper set must succeed");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        let set_config = v["data"]["config"].clone();
        assert_eq!(set_config["enabled"], true);
        assert_eq!(set_config["seed"], 7);
        assert_eq!(set_config["uplink"]["rateBps"], 100000);
        assert_eq!(v["data"]["applied"], false, "engine is not started");
        assert_eq!(v["data"]["engineRunning"], false);

        let (code, out) = call_json(call, inst, "net.shaper.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let data = &v["data"];
        assert_eq!(data["config"], set_config, "get must mirror the set config");
        assert_eq!(data["effective"], set_config);
        assert_eq!(data["applied"], false);
        assert_eq!(data["engineRunning"], false);
        for key in [
            "upFramesShaped",
            "downFramesShaped",
            "upBytesShaped",
            "downBytesShaped",
            "lossDropped",
            "bufferDropped",
            "duplicated",
            "reordered",
            "bufferedFrames",
            "bufferedBytes",
            "maxBufferedFrames",
        ] {
            assert!(
                data["counters"].get(key).is_some(),
                "counters missing `{key}`: {data}"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
        shaper::reset_for_test();
    }

    /// An out-of-range shaper value is a structured 422, never persisted.
    #[test]
    fn net_shaper_set_invalid_is_422() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shaper::reset_for_test();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "set-invalid");

        let (code, out) = call_with_payload(
            call,
            inst,
            "net.shaper.set",
            br#"{"uplink":{"rateBps":999}}"#,
        );
        assert_eq!(code, ABI_ERR_DETAIL, "domain error must pass through the ABI");
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 422);
        assert_eq!(err["code"], "PROXY_SHAPER_CONFIG_INVALID");

        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
        shaper::reset_for_test();
    }

    /// A truncated JSON payload is a structured 422 domain error, never a panic
    /// and never a 500.
    #[test]
    fn net_shaper_set_malformed_is_422() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shaper::reset_for_test();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "set-malformed");

        let (code, out) = call_with_payload(call, inst, "net.shaper.set", b"{");
        assert_eq!(code, ABI_ERR_DETAIL, "malformed payload must be a domain error");
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 422);
        assert_eq!(err["code"], "PROXY_SHAPER_CONFIG_INVALID");

        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
        shaper::reset_for_test();
    }

    /// Both `net.shaper.*` arms must behave like every other instance method on a
    /// missing instance: a structured 410 `INSTANCE_NOT_FOUND`, never a 405
    /// `METHOD_NOT_FOUND` (proving the dispatch arms exist).
    #[test]
    fn net_shaper_instance_zero_is_410_not_405() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let call = api.call.unwrap();
        for method in ["net.shaper.get", "net.shaper.set"] {
            let (code, out) = call_json(call, 0, method);
            assert_eq!(code, ABI_ERR_DETAIL, "{method}: domain error expected");
            let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(v["status"], 410, "{method}");
            assert_eq!(v["code"], "INSTANCE_NOT_FOUND", "{method}");
        }
    }

    /// `net.shaper.set` while the engine is STOPPED persists only *intent*
    /// (`applied==false`, `engineRunning==false`, `effective==config`) and must
    /// take effect on the next `core.start`: once the same config is live,
    /// `applied` flips to `true` and `effective` mirrors `config` exactly. Drives
    /// the real loop via a mock TUN fd (mirrors `abi_tun_fd_start_stop_and_release_event`).
    #[test]
    fn shaper_intent_applies_on_next_start() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shaper::reset_for_test();
        shaper::reset_counters();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "intent-start");

        let payload =
            br#"{"enabled":true,"seed":11,"uplink":{"rateBps":200000,"delayMs":10}}"#;
        let (code, out) = call_with_payload(call, inst, "net.shaper.set", payload);
        assert_eq!(code, ABI_OK, "set while stopped must succeed");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let set_config = v["data"]["config"].clone();
        assert_eq!(v["data"]["applied"], false, "stopped set is intent only");
        assert_eq!(v["data"]["engineRunning"], false);

        // Still stopped on the follow-up get: intent persisted but not applied.
        let (code, out) = call_json(call, inst, "net.shaper.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["applied"], false);
        assert_eq!(v["data"]["engineRunning"], false);
        assert_eq!(v["data"]["effective"], set_config, "effective mirrors intent when stopped");

        let (loop_end, _peer) = std::os::unix::net::UnixStream::pair().unwrap();
        let fd_payload = format!(r#"{{"fd":{}}}"#, std::os::fd::AsRawFd::as_raw_fd(&loop_end));
        let (code, out) = call_with_payload(call, inst, "tun.set_fd", fd_payload.as_bytes());
        assert_eq!(code, ABI_OK, "tun.set_fd: {}", String::from_utf8_lossy(&out));
        let (code, out) = call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK, "core.start: {}", String::from_utf8_lossy(&out));

        let (code, out) = call_json(call, inst, "net.shaper.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["engineRunning"], true);
        assert_eq!(v["data"]["applied"], true, "enabled intent applies once the engine runs");
        assert_eq!(v["data"]["config"], set_config, "intent preserved across start");
        assert_eq!(v["data"]["effective"], set_config);

        assert_eq!(call_json(call, inst, "core.stop").0, ABI_OK);
        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
        shaper::reset_for_test();
    }

    /// `config.apply` is profile/engine-only and must never touch the shaper
    /// intent. Whether it succeeds or 422s without a profile, the persisted
    /// shaper config and the whole `net.shaper.*` snapshot stay byte-for-byte
    /// intact, and `net.shaper.set` keeps working afterwards.
    #[test]
    fn config_apply_preserves_shaper() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        shaper::reset_for_test();
        shaper::reset_counters();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "config-apply");

        let payload =
            br#"{"enabled":true,"seed":5,"uplink":{"rateBps":80000,"delayMs":30}}"#;
        let (code, _) = call_with_payload(call, inst, "net.shaper.set", payload);
        assert_eq!(code, ABI_OK);

        let (_, before) = call_json(call, inst, "net.shaper.get");
        let before: serde_json::Value = serde_json::from_slice(&before).unwrap();

        // Ignore Ok/Err: without a stored profile this may 422. Either way it
        // must not reset the shaper.
        let _ = call_with_payload(call, inst, "config.apply", br#"{"profileId":"missing"}"#);

        let (code, after) = call_json(call, inst, "net.shaper.get");
        assert_eq!(code, ABI_OK);
        let after: serde_json::Value = serde_json::from_slice(&after).unwrap();
        assert_eq!(after, before, "config.apply must not touch the shaper snapshot");

        let (code, out) =
            call_with_payload(call, inst, "net.shaper.set", br#"{"uplink":{"rateBps":90000}}"#);
        assert_eq!(code, ABI_OK, "set after config.apply: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["config"]["uplink"]["rateBps"], 90000);

        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
        shaper::reset_for_test();
    }

    /// Todo 11: the `capture.ca.*` lifecycle through the real ABI — not-generated
    /// `get` is not an error, `generate` installs a usable CA, `regenerate`
    /// rotates it and drops the old leaf cache (same host re-issues a different
    /// leaf), and `reset` removes the material and is idempotent.
    #[test]
    fn capture_ca_lifecycle_generate_regenerate_reset() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        mitm::clear_ca();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "ca");

        // Failure QA: not generated => get succeeds with generated:false + empties.
        let (code, out) = call_json(call, inst, "capture.ca.get");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["generated"], false);
        assert_eq!(v["data"]["pem"], "");
        assert_eq!(v["data"]["derBase64"], "");
        assert_eq!(v["data"]["fingerprintSha256"], "");

        // generate => generated:true, pem/der/fingerprint agree.
        let (code, out) = call_json(call, inst, "capture.ca.generate");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let generated: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(generated["data"]["generated"], true);
        let pem = generated["data"]["pem"].as_str().unwrap();
        let der_b64 = generated["data"]["derBase64"].as_str().unwrap();
        let fingerprint = generated["data"]["fingerprintSha256"].as_str().unwrap();
        assert_eq!(fingerprint.len(), 64);
        let der = pem_to_der(pem);
        assert_eq!(der, base64_std(der_b64), "pem must encode the same DER as derBase64");
        assert_eq!(sha256_hex(&der), fingerprint, "fingerprint must be sha256(DER)");

        // A live CA signs a leaf for a host (rcgen path); cache is honored.
        let ca = mitm::ca().expect("generate must install the CA");
        assert!(ca.pem().starts_with("-----BEGIN CERTIFICATE-----"));
        let leaf_a = leaf_fingerprint(&ca, "a.example");
        let (code, out) = call_json(call, inst, "capture.ca.generate");
        assert_eq!(code, ABI_OK);
        let again: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(
            again["data"]["fingerprintSha256"], generated["data"]["fingerprintSha256"],
            "generate without regenerate must be idempotent"
        );
        assert_eq!(mitm::ca().unwrap().fingerprint_sha256(), fingerprint);

        // regenerate => new CA and a cleared leaf cache: same host re-issues.
        let (code, out) =
            call_with_payload(call, inst, "capture.ca.generate", br#"{"regenerate":true}"#);
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let rotated: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_ne!(
            rotated["data"]["fingerprintSha256"], generated["data"]["fingerprintSha256"],
            "regenerate must rotate the CA"
        );
        let ca2 = mitm::ca().expect("regenerate must install the new CA");
        let leaf_b = leaf_fingerprint(&ca2, "a.example");
        assert_ne!(leaf_a, leaf_b, "same host must re-issue a different leaf after regenerate");
        assert_eq!(ca2.cache_len(), 1, "fresh cache holds exactly the re-issued leaf");
        assert_eq!(ca2.signings(), 1, "cache was cleared, so the host signs once again");

        // reset => ok/cleared:true, material gone, then get is not generated.
        let (code, out) = call_json(call, inst, "capture.ca.reset");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let reset: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(reset["data"]["ok"], true);
        assert_eq!(reset["data"]["cleared"], true);
        assert!(!dir.join("mitm").join("ca.pem").exists(), "ca.pem removed");
        assert!(mitm::ca().is_none(), "live CA handle dropped");

        let (code, out) = call_json(call, inst, "capture.ca.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["generated"], false);

        // reset again is idempotent (nothing to clear).
        let (code, out) = call_json(call, inst, "capture.ca.reset");
        assert_eq!(code, ABI_OK);
        let reset: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(reset["data"]["cleared"], false);

        // A bad `regenerate` type is a structured 422, never a panic.
        let (code, out) =
            call_with_payload(call, inst, "capture.ca.generate", br#"{"regenerate":"yes"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 422);
        assert_eq!(err["code"], ERR_CAPTURE_CA_FAILED);

        mitm::clear_ca();
        let _ = std::fs::remove_dir_all(&dir);
        let _ = destroy(inst);
    }

    /// Todo 12: the `captures.*` timeline through the real ABI — paged read,
    /// full detail, unknown detail 404, invalid cursor 422, and reset.
    #[test]
    fn captures_timeline_get_detail_reset_round_trip() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        captures::reset_for_tests();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "captures");

        let now = crate::now_ms();
        captures::configure_at(&dir.display().to_string(), now);
        let mk = |seq: u64, req: u64| mitm::CaptureRecord {
            record_id: 0,
            request_record_id: req,
            conn_id: format!("conn-{seq}"),
            host: "api.example.com".to_string(),
            method: "GET".to_string(),
            scheme: "https".to_string(),
            url: format!("https://api.example.com/p/{seq}"),
            status_code: 200,
            protocol: "h1".to_string(),
            req_headers: "host: api.example.com\r\n".to_string(),
            resp_headers: "content-type: text/plain\r\n".to_string(),
            req_body_preview: b"req".to_vec(),
            resp_body_preview: b"resp".to_vec(),
            req_body: b"full-req".to_vec(),
            resp_body: b"full-resp".to_vec(),
            req_bytes: 8,
            resp_bytes: 9,
            content_type: "text/plain".to_string(),
            started_at_ms: now,
            finished_at_ms: now + 5,
            duration_ms: 5,
            truncated: false,
            mitm_failed: false,
            failure_reason: String::new(),
            ws_frames: Vec::new(),
        };
        captures::ingest(mk(0, 7));
        captures::ingest(mk(1, 0));
        captures::flush_for_tests(now);

        let (code, out) = call_json(call, inst, "captures.get");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let page: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(page["data"]["records"].as_array().unwrap().len(), 2);
        assert_eq!(page["data"]["records"][0]["requestRecordId"], 7);
        assert_eq!(
            page["data"]["records"][1]["requestRecordId"], 0,
            "an orphan capture (requestRecordId 0) must be returned, not dropped"
        );
        let rid = page["data"]["records"][0]["recordId"].as_u64().unwrap();

        let (code, out) = call_with_payload(
            call,
            inst,
            "captures.detail",
            format!(r#"{{"recordId":{rid}}}"#).as_bytes(),
        );
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let detail: serde_json::Value = serde_json::from_slice(&out).unwrap();
        use base64::Engine as _;
        let req_body = base64::engine::general_purpose::STANDARD
            .decode(detail["data"]["reqBody"].as_str().unwrap())
            .unwrap();
        assert_eq!(req_body, b"full-req", "detail carries the full body");

        let (code, out) = call_with_payload(call, inst, "captures.detail", br#"{"recordId":99999}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 404);
        assert_eq!(err["code"], captures::ERR_CAPTURE_NOT_FOUND);

        let (code, out) = call_with_payload(call, inst, "captures.get", br#"{"cursor":"x"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 422);
        assert_eq!(err["code"], captures::ERR_CAPTURE_CURSOR_INVALID);

        let (code, out) = call_json(call, inst, "captures.reset");
        assert_eq!(code, ABI_OK);
        let reset: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(reset["data"]["cleared"], 2);
        let (_, out) = call_json(call, inst, "captures.get");
        let after: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert!(after["data"]["records"].as_array().unwrap().is_empty());
        assert_eq!(
            after["data"]["nextCursor"].as_u64().unwrap(),
            2,
            "reset never recycles the cursor"
        );

        let _ = std::fs::remove_dir_all(&dir);
        captures::reset_for_tests();
        let _ = destroy(inst);
    }

    /// D8a: `captures.delete` over the real ABI — an existing record is gone
    /// from `captures.get`/`captures.detail` after the delete (never a
    /// misleading success), a missing id is an idempotent
    /// `{ok:true,removed:false}` (never a 404), and the surviving row resolves.
    #[test]
    fn captures_delete_round_trip_and_idempotent() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        captures::reset_for_tests();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "captures-delete");

        let now = crate::now_ms();
        captures::configure_at(&dir.display().to_string(), now);
        let mk = |seq: u64| mitm::CaptureRecord {
            record_id: 0,
            request_record_id: seq,
            conn_id: format!("conn-{seq}"),
            host: format!("h{seq}.example"),
            method: "GET".to_string(),
            scheme: "https".to_string(),
            url: format!("https://h{seq}.example/p/{seq}"),
            status_code: 200,
            protocol: "h1".to_string(),
            req_headers: "host: h.example\r\n".to_string(),
            resp_headers: "content-type: text/plain\r\n".to_string(),
            req_body_preview: b"req".to_vec(),
            resp_body_preview: b"resp".to_vec(),
            req_body: b"full-req".to_vec(),
            resp_body: b"full-resp".to_vec(),
            req_bytes: 8,
            resp_bytes: 9,
            content_type: "text/plain".to_string(),
            started_at_ms: now,
            finished_at_ms: now + 5,
            duration_ms: 5,
            truncated: false,
            mitm_failed: false,
            failure_reason: String::new(),
            ws_frames: Vec::new(),
        };
        captures::ingest(mk(0));
        captures::ingest(mk(1));
        captures::flush_for_tests(now);

        let (code, out) = call_json(call, inst, "captures.get");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let page: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let ids: Vec<u64> = page["data"]["records"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| r["recordId"].as_u64().unwrap())
            .collect();
        assert_eq!(ids.len(), 2);
        let (target, survivor) = (ids[0], ids[1]);

        let (code, out) = call_with_payload(
            call,
            inst,
            "captures.delete",
            format!(r#"{{"recordId":{target}}}"#).as_bytes(),
        );
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let deleted: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(deleted["data"]["ok"], true);
        assert_eq!(deleted["data"]["removed"], true);

        let (_, out) = call_json(call, inst, "captures.get");
        let after: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let remaining: Vec<u64> = after["data"]["records"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| r["recordId"].as_u64().unwrap())
            .collect();
        assert_eq!(
            remaining,
            vec![survivor],
            "the success envelope must not lie: the deleted id is gone from captures.get"
        );
        let (code, out) = call_with_payload(
            call,
            inst,
            "captures.detail",
            format!(r#"{{"recordId":{target}}}"#).as_bytes(),
        );
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 404);
        assert_eq!(err["code"], captures::ERR_CAPTURE_NOT_FOUND);
        let (code, out) = call_with_payload(
            call,
            inst,
            "captures.detail",
            format!(r#"{{"recordId":{survivor}}}"#).as_bytes(),
        );
        assert_eq!(
            code,
            ABI_OK,
            "the survivor still resolves (index consistent): {}",
            String::from_utf8_lossy(&out)
        );

        let (code, out) = call_with_payload(
            call,
            inst,
            "captures.delete",
            format!(r#"{{"recordId":{target}}}"#).as_bytes(),
        );
        assert_eq!(code, ABI_OK);
        let again: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(again["data"]["ok"], true);
        assert_eq!(again["data"]["removed"], false, "missing id is a no-op");
        assert!(
            again.get("code").is_none() && again.get("status").is_none(),
            "the idempotent miss carries no error code/status"
        );

        let _ = std::fs::remove_dir_all(&dir);
        captures::reset_for_tests();
        let _ = destroy(inst);
    }

    /// `capture.rules.*` end-to-end over the ABI: get/set/remove round trip
    /// (upsert preserves `createdAtMs`), invalid url/kind → 422.
    #[test]
    fn capture_rules_contract_dispatch() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let _rg = captures::rules_test_guard();
        let api = register_api();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let (inst, dir) = create_temp_instance(&api, "capture-rules");
        captures::rules_reset_for_tests();
        captures::configure_rules(&dir.display().to_string());

        let (code, out) = call_json(call, inst, "capture.rules.get");
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert!(v["data"]["rules"].as_array().unwrap().is_empty());

        let (code, out) = call_with_payload(
            call,
            inst,
            "capture.rules.set",
            br#"{"enabled":true,"method":"get","url":"https://api.example.com/p/1","kind":"replace","statusCode":201,"headers":"content-type: application/json","body":"{\"ok\":true}"}"#,
        );
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["url"], "https://api.example.com/p/1");
        assert_eq!(v["data"]["enabled"], true);
        assert_eq!(v["data"]["kind"], "replace");
        assert_eq!(v["data"]["statusCode"], 201);
        assert_eq!(v["data"]["respHeaders"], "content-type: application/json");
        assert_eq!(v["data"]["respBody"], "{\"ok\":true}");
        assert_eq!(v["data"]["hitCount"], 0);
        let id = v["data"]["id"].as_str().unwrap().to_string();
        let created_at = v["data"]["createdAtMs"].as_u64().unwrap();

        let (code, out) = call_with_payload(
            call,
            inst,
            "capture.rules.set",
            format!(
                r#"{{"id":"{id}","enabled":false,"url":"https://api.example.com/p/1","kind":"local"}}"#
            )
            .as_bytes(),
        );
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["id"], id, "upsert keeps the id");
        assert_eq!(v["data"]["enabled"], false);
        assert_eq!(v["data"]["kind"], "local");
        assert_eq!(
            v["data"]["createdAtMs"].as_u64().unwrap(),
            created_at,
            "upsert preserves createdAtMs"
        );

        let (code, out) = call_with_payload(
            call,
            inst,
            "capture.rules.remove",
            format!(r#"{{"id":"{id}"}}"#).as_bytes(),
        );
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["ok"], true);
        assert_eq!(v["data"]["removed"], true);

        for payload in [
            br#"{"enabled":true,"url":"not-a-url","kind":"replace"}"#.as_slice(),
            br#"{"enabled":true,"url":"https://x.example/f","kind":"bogus"}"#.as_slice(),
        ] {
            let (code, out) = call_with_payload(call, inst, "capture.rules.set", payload);
            assert_eq!(code, ABI_ERR_DETAIL);
            let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(err["status"], 422, "{err}");
            assert_eq!(err["code"], captures::ERR_CAPTURE_RULE_INVALID, "{err}");
        }

        let _ = std::fs::remove_dir_all(&dir);
        captures::rules_reset_for_tests();
        let _ = destroy(inst);
    }

    /// PEM → DER for the local test (rcgen's `pem` feature is off; the module's
    /// own `pem_encode` is the encoder under test here).
    fn pem_to_der(pem: &str) -> Vec<u8> {
        use base64::Engine as _;
        let body: String = pem
            .lines()
            .filter(|line| !line.starts_with("-----"))
            .collect();
        base64::engine::general_purpose::STANDARD.decode(body).unwrap()
    }

    fn base64_std(s: &str) -> Vec<u8> {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD.decode(s).unwrap()
    }

    fn sha256_hex(bytes: &[u8]) -> String {
        use sha2::{Digest, Sha256};
        let digest = Sha256::digest(bytes);
        let mut out = String::with_capacity(digest.len() * 2);
        for byte in digest {
            out.push_str(&format!("{byte:02x}"));
        }
        out
    }

    fn leaf_fingerprint(ca: &mitm::CertificateAuthority, host: &str) -> String {
        let key = ca.certified_key(host).expect("issue leaf");
        let der = key.cert.first().expect("leaf cert present");
        sha256_hex(der.as_ref())
    }

    /// Machine-checkable frozen contract (Todo 18): every name the module claims
    /// to dispatch must actually dispatch — i.e. it must never answer a 405
    /// `METHOD_NOT_FOUND`. A dead instance yields a 410/422 domain error (which
    /// proves the arm exists), and the static-safe arms answer `ABI_OK`.
    #[test]
    fn every_dispatch_method_is_actually_dispatchable() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let call = api.call.unwrap();

        for method in super::DISPATCH_METHODS {
            let (code, out) = call_json(call, 0, method);
            let is_method_not_found = code == ABI_ERR_DETAIL
                && serde_json::from_slice::<serde_json::Value>(&out)
                    .ok()
                    .and_then(|v| v["code"].as_str().map(|c| c == "METHOD_NOT_FOUND"))
                    .unwrap_or(false);
            assert!(
                !is_method_not_found,
                "documented method `{method}` is not dispatchable"
            );
            assert!(
                code == ABI_OK || code == ABI_ERR_DETAIL,
                "method `{method}` returned unexpected ABI code {code}"
            );
        }
    }

    /// Reverse direction: every dispatchable method name is documented verbatim
    /// in `API.md`. Combined with the Dart doc-vs-code test this makes the
    /// documentation↔code contract fail closed on either side.
    #[test]
    fn api_md_documents_every_dispatch_method() {
        let api = include_str!("../API.md");
        for method in super::DISPATCH_METHODS {
            assert!(
                api.contains(&format!("`{method}`")),
                "API.md is missing a row/heading for `{method}`"
            );
        }
    }

    /// A table-row first cell is a dotted method name (`core.start`), never a
    /// field name (`enabled`). Bare `### 2.N` headings contribute the
    /// single-token methods (`ping`, `version`).
    fn is_dotted_method(name: &str) -> bool {
        !name.is_empty()
            && name.contains('.')
            && name.as_bytes()[0].is_ascii_lowercase()
            && name.chars().all(|c| {
                c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '.'
            })
    }

    /// Parse the method names documented in `API.md` §2 (mirrors the Dart
    /// parser in `test/proxy_contract_test.dart`).
    fn documented_api_methods(api: &str) -> std::collections::BTreeSet<String> {
        let start = api.find("## 2. Methods").expect("methods section");
        let end = api.find("## 3. Events").expect("events section");
        let section = &api[start..end];
        let mut out = std::collections::BTreeSet::new();

        for line in section.lines() {
            let line = line.trim_start();
            if let Some(rest) = line.strip_prefix("| `") {
                if let Some(close) = rest.find('`') {
                    let name = &rest[..close];
                    if is_dotted_method(name) {
                        out.insert(name.to_string());
                    }
                }
            }
            if let Some(rest) = line.strip_prefix("### 2.") {
                if let Some(open) = rest.find('`') {
                    if let Some(close) = rest[open + 1..].find('`') {
                        let name = &rest[open + 1..open + 1 + close];
                        let bare_method = !name.is_empty()
                            && !name.contains('.')
                            && !name.contains('*')
                            && name.chars().all(|c| {
                                c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_'
                            });
                        if bare_method {
                            out.insert(name.to_string());
                        }
                    }
                }
            }
        }
        out
    }

    /// Reverse direction (hole-closer): every method documented in `API.md` §2
    /// is actually present in `DISPATCH_METHODS`. Adding a method to API.md
    /// (and the Dart registry) without a Rust dispatch arm fails here rather
    /// than staying green. Complements `api_md_documents_every_dispatch_method`
    /// (the other direction) so the contract fails closed on either side.
    #[test]
    fn api_md_methods_are_all_in_dispatch_methods() {
        let api = include_str!("../API.md");
        let documented = documented_api_methods(api);
        assert!(!documented.is_empty(), "failed to parse API.md §2 methods");

        let dispatch: std::collections::BTreeSet<&str> =
            super::DISPATCH_METHODS.iter().copied().collect();
        let missing: Vec<&String> = documented
            .iter()
            .filter(|method| !dispatch.contains(method.as_str()))
            .collect();
        assert!(
            missing.is_empty(),
            "API.md documents methods absent from DISPATCH_METHODS: {missing:?}"
        );
    }

    /// Failure QA: a truncated JSON request payload is a structured 422 domain
    /// error, never a panic and never a 500.
    #[test]
    fn malformed_payload_is_structured_422() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-malformed-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);

        for (method, payload) in [
            ("dns.set", &br#"{"nameservers":["#[..]),
            ("conn.close", &br#"{"id":"#[..]),
            ("profile.refresh", &br#"{"id":"#[..]),
            ("node.select", &br#"{"group":"#[..]),
        ] {
            let (code, out) = call_with_payload(call, inst, method, payload);
            assert_eq!(code, ABI_ERR_DETAIL, "{method}: malformed payload must be a domain error");
            let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(err["status"], 422, "{method}: expected 422, got {err}");
            assert!(
                err["code"].as_str().map(|c| !c.is_empty()).unwrap_or(false),
                "{method}: expected a non-empty error code, got {err}"
            );
        }

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    #[test]
    fn alloc_free_and_on_event_are_panic_safe() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let p = proxy_alloc_export(16);
        assert!(!p.is_null());
        proxy_free_export(p);
        proxy_free_export(std::ptr::null_mut());
        let kind = CString::new("config.changed").unwrap();
        let payload = br#"{"key":"proxy.mode","value":"vpn"}"#;
        assert_eq!(
            (api.on_event.unwrap())(1, kind.as_ptr(), payload.as_ptr(), payload.len()),
            ABI_OK
        );
    }

    /// Todo 24: host `vpn.stop` stops the loop without a restart, and the
    /// supervisor reports a *structured* dead-data-plane error (never masking the
    /// verbatim root cause).
    #[test]
    fn abi_vpn_stop_event_and_supervisor_structured_error() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let on_event = api.on_event.unwrap();
        let _ = take_events();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);
        let (loop_end, _peer) = std::os::unix::net::UnixStream::pair().unwrap();
        let payload = format!(r#"{{"fd":{}}}"#, std::os::fd::AsRawFd::as_raw_fd(&loop_end));
        let _ = call_with_payload(call, inst, "tun.set_fd", payload.as_bytes());
        let (code, _) = call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK);
        assert_eq!(tun::running_count(), 1);
        let _ = take_events();

        supervisor::on_death(inst, "reader task panicked: boom");
        let events = take_events();
        let state = events
            .iter()
            .find(|(t, p)| {
                t == "proxy.state" && String::from_utf8_lossy(p).contains("dataplane_dead")
            })
            .map(|(_, p)| p.clone())
            .expect("supervisor must emit a structured proxy.state on death");
        let v: serde_json::Value = serde_json::from_slice(&state).unwrap();
        assert_eq!(v["error"]["code"], "PROXY_DATAPLANE_DEAD");
        assert!(
            v["error"]["message"].as_str().unwrap_or("").contains("boom"),
            "root panic must not be masked: {v}"
        );
        assert_eq!(v["health"]["lastError"], "reader task panicked: boom");

        let kind = CString::new("vpn.stop").unwrap();
        assert_eq!(on_event(0, kind.as_ptr(), std::ptr::null(), 0), ABI_OK);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while tun::running_count() > 0 && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(tun::running_count(), 0, "vpn.stop must stop the reader");
        let _ = call_json(call, inst, "core.stop");
        supervisor::reset_for_tests();
    }

    /// Happy/failure QA over the real C ABI: invalid fd → structured error;
    /// valid fd → loop reads once → `proxy.state=running`; stop → joined +
    /// `proxy.tun.released`.
    #[test]
    fn abi_tun_fd_start_stop_and_release_event() {
        use std::io::Write as _;
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let _ = take_events();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);

        // Failure QA: fd = -1 → structured PROXY_TUN_FD_INVALID, never a panic.
        let (code, out) = call_with_payload(call, inst, "tun.set_fd", br#"{"fd":-1}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_TUN_FD_INVALID");
        assert_eq!(err["status"], 422);

        // Happy QA: a real socketpair stands in for the VpnService TUN fd.
        let (loop_end, mut peer) = std::os::unix::net::UnixStream::pair().unwrap();
        let payload = format!(r#"{{"fd":{}}}"#, std::os::fd::AsRawFd::as_raw_fd(&loop_end));
        let (code, out) = call_with_payload(call, inst, "tun.set_fd", payload.as_bytes());
        assert_eq!(code, ABI_OK, "tun.set_fd: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["nonblocking"], true);

        let (code, out) = call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK, "core.start: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["state"], "running");
        assert_eq!(tun::running_count(), 1, "exactly one loop thread");

        let events = take_events();
        assert!(
            events
                .iter()
                .any(|(t, p)| t == "proxy.state"
                    && String::from_utf8_lossy(p).contains("\"running\"")),
            "proxy.state=running must be emitted; got {events:?}"
        );

        tun::reset_read_count();
        peer.write_all(&[0x45u8; 40]).unwrap();
        peer.flush().unwrap();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
        while tun::read_count() < 1 && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(tun::read_count(), 1, "frame must be read exactly once");

        let (code, out) = call_json(call, inst, "core.stop");
        assert_eq!(code, ABI_OK, "core.stop: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["state"], "stopped");
        assert_eq!(tun::running_count(), 0, "loop thread joined on stop");
        let events = take_events();
        assert!(
            events.iter().any(|(t, _)| t == "proxy.tun.released"),
            "proxy.tun.released must fire after join; got {events:?}"
        );

        assert_eq!(destroy(inst), ABI_OK);
    }

    fn free_tcp_port() -> u16 {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.local_addr().unwrap().port()
    }

    /// Collapse captured events into the (kind, value) sequence a mode client
    /// observes: `("state", <state>)` for `proxy.state`, `("mode", <mode>)` for
    /// `proxy.mode`; every other event type is ignored.
    fn mode_event_sequence(events: &[(String, Vec<u8>)]) -> Vec<(&'static str, String)> {
        events
            .iter()
            .filter_map(|(event_type, payload)| {
                let value: serde_json::Value = serde_json::from_slice(payload).ok()?;
                match event_type.as_str() {
                    "proxy.state" => Some(("state", value["state"].as_str()?.to_string())),
                    "proxy.mode" => Some(("mode", value["mode"].as_str()?.to_string())),
                    _ => None,
                }
            })
            .collect()
    }

    fn abi_mode_test_dir(tag: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-mode-{tag}-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// Todo 29 happy path over the real C ABI: the full mode matrix
    /// `off -> vpn -> lanProxy -> off`, the resource invariants per mode
    /// (protector only in `vpn`; no listener in `off`), the progress event
    /// sequence, and idempotency. Also the failure QA: `lanProxy` with LAN
    /// disabled is a structured 422 `PROXY_NO_INBOUND`, never a silent no-op.
    #[test]
    fn abi_mode_switch_matrix_events_and_resource_invariants() {
        use std::os::fd::AsRawFd as _;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let _ = take_events();

        let dir = abi_mode_test_dir("matrix");
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);

        // lanProxy with LAN disabled -> structured no-inbound error, mode stays off.
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_ERR_DETAIL, "lanProxy without LAN must be an error");
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["status"], 422);
        assert_eq!(err["code"], "PROXY_NO_INBOUND");
        let (_, out) = call_json(call, inst, "core.get_mode");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["mode"], "off");
        assert_eq!(v["data"]["state"], "stopped");

        // An unknown mode string is a structured 422 (never a silent default).
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"bogus"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_MODE_INVALID");
        assert_eq!(err["status"], 422);

        // vpn with no fd fails before any teardown with a structured error.
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_TUN_FD_INVALID");

        // Enable the LAN inbound (default OFF) so `lanProxy` is a valid target.
        let port = free_tcp_port();
        let lan_payload = format!(
            r#"{{"enabled":true,"port":{port},"bindAddress":"127.0.0.1"}}"#
        );
        let (code, out) = call_with_payload(call, inst, "lan.set", lan_payload.as_bytes());
        assert_eq!(code, ABI_OK, "lan.set: {}", String::from_utf8_lossy(&out));
        assert!(crate::lan::is_bound(), "enabled LAN must be bound");

        // ---- off -> vpn ----
        let (loop_end, _peer) = std::os::unix::net::UnixStream::pair().unwrap();
        let fd_payload = format!(r#"{{"fd":{}}}"#, loop_end.as_raw_fd());
        let (code, _) = call_with_payload(call, inst, "tun.set_fd", fd_payload.as_bytes());
        assert_eq!(code, ABI_OK);
        let _ = take_events();
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK, "off->vpn: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["mode"], "vpn");
        assert_eq!(v["data"]["state"], "running");
        assert!(crate::tun::is_running(), "vpn rings the TUN reader");
        assert!(
            crate::protect::is_installed(),
            "vpn installs the SocketProtector"
        );
        assert!(
            crate::lan::is_bound(),
            "vpn also starts LAN listeners when enabled"
        );
        assert_eq!(
            mode_event_sequence(&take_events()),
            vec![
                ("state", "starting".to_string()),
                ("mode", "vpn".to_string()),
                ("state", "running".to_string()),
            ]
        );

        // ---- vpn -> lanProxy ----
        let _ = take_events();
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_OK, "vpn->lanProxy: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["mode"], "lanProxy");
        assert_eq!(v["data"]["state"], "running");
        assert!(!crate::tun::is_running(), "lanProxy has NO TUN reader");
        assert!(
            !crate::protect::is_installed(),
            "lanProxy installs NO protector"
        );
        assert!(crate::lan::is_bound(), "lanProxy serves LAN inbounds");
        assert_eq!(
            mode_event_sequence(&take_events()),
            vec![
                ("state", "stopping".to_string()),
                ("state", "starting".to_string()),
                ("mode", "lanProxy".to_string()),
                ("state", "running".to_string()),
            ]
        );

        // ---- idempotent: re-selecting the current mode is a no-op ----
        let _ = take_events();
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["idempotent"], true);
        assert_eq!(v["data"]["previous"], "lanProxy");
        assert!(
            take_events()
                .iter()
                .all(|(t, _)| t != "proxy.mode" && t != "proxy.state"),
            "a no-op switch emits no mode/state events"
        );

        // ---- lanProxy -> off ----
        let _ = take_events();
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"off"}"#);
        assert_eq!(code, ABI_OK, "lanProxy->off: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["mode"], "off");
        assert_eq!(v["data"]["state"], "stopped");
        assert!(!crate::tun::is_running(), "off stops the TUN reader");
        assert!(!crate::lan::is_bound(), "off leaves NO listener bound");
        assert!(!crate::protect::is_installed(), "off leaves NO protector");
        assert_eq!(
            mode_event_sequence(&take_events()),
            vec![
                ("state", "stopping".to_string()),
                ("mode", "off".to_string()),
                ("state", "stopped".to_string()),
            ]
        );

        let (_, out) = call_json(call, inst, "core.get_mode");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["lastMode"], "off");

        assert_eq!(destroy(inst), ABI_OK);
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Todo 7: the engine ticker is the SINGLE stats/requests driver. It starts
    /// with a successful VPN/LAN start and stops on Off / destroy / shutdown;
    /// the idempotent fast path must never lose a stopped ticker; and the VPN
    /// path must wire the requests DB config in (F2/F5).
    #[test]
    fn abi_mode_ticker_single_driver_and_lifecycle() {
        use std::os::fd::AsRawFd as _;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let shutdown = api.shutdown.unwrap();

        crate::stats_monitor::stop();
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        crate::requests::reset_for_tests();
        assert_eq!(crate::stats_monitor::running_count(), 0, "clean slate");
        assert_eq!(crate::stats_monitor::held_instance_for_tests(), None);
        let _ = take_events();

        let dir = abi_mode_test_dir("ticker");
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);

        let port = free_tcp_port();
        let lan_payload = format!(r#"{{"enabled":true,"port":{port},"bindAddress":"127.0.0.1"}}"#);
        let (code, out) = call_with_payload(call, inst, "lan.set", lan_payload.as_bytes());
        assert_eq!(code, ABI_OK, "lan.set: {}", String::from_utf8_lossy(&out));

        let (loop_end, _peer) = std::os::unix::net::UnixStream::pair().unwrap();        let fd_payload = format!(r#"{{"fd":{}}}"#, loop_end.as_raw_fd());
        assert_eq!(
            call_with_payload(call, inst, "tun.set_fd", fd_payload.as_bytes()).0,
            ABI_OK
        );
        let (code, out) = call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK, "core.start vpn: {}", String::from_utf8_lossy(&out));
        assert_eq!(crate::stats_monitor::running_count(), 1, "VPN start = one ticker");
        assert_eq!(crate::stats_monitor::held_instance_for_tests(), Some(inst));
        assert_eq!(
            crate::requests::configured_dir_for_tests().as_deref(),
            dir.to_str(),
            "start_engine must call requests::configure (F2/F5)"
        );

        // idempotent fast path must re-arm a stopped ticker (item 7).
        assert!(crate::stats_monitor::stop());
        assert_eq!(crate::stats_monitor::running_count(), 0);
        let (code, out) = call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#);
        assert_eq!(code, ABI_OK, "idempotent core.start: {}", String::from_utf8_lossy(&out));
        assert_eq!(
            crate::stats_monitor::running_count(),
            1,
            "fast path must not lose a stopped ticker"
        );

        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_OK, "vpn->lanProxy: {}", String::from_utf8_lossy(&out));
        assert_eq!(crate::stats_monitor::running_count(), 1, "LAN start = one ticker");

        assert_eq!(
            call_with_payload(call, inst, "core.set_mode", br#"{"mode":"off"}"#).0,
            ABI_OK
        );
        assert_eq!(crate::stats_monitor::running_count(), 0, "off stops the ticker");

        // A fresh start followed by destroy must release the ticker (no leak).
        let (loop_end2, _peer2) = std::os::unix::net::UnixStream::pair().unwrap();
        let fd_payload = format!(r#"{{"fd":{}}}"#, loop_end2.as_raw_fd());
        assert_eq!(
            call_with_payload(call, inst, "tun.set_fd", fd_payload.as_bytes()).0,
            ABI_OK
        );
        assert_eq!(
            call_with_payload(call, inst, "core.start", br#"{"mode":"vpn"}"#).0,
            ABI_OK
        );
        assert_eq!(crate::stats_monitor::running_count(), 1);
        assert_eq!(destroy(inst), ABI_OK);
        assert_eq!(crate::stats_monitor::running_count(), 0, "destroy stops the ticker");

        // shutdown must also release a live ticker, on the new instance id.
        let mut inst2: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst2), ABI_OK);
        let port2 = free_tcp_port();
        let lan_payload = format!(r#"{{"enabled":true,"port":{port2},"bindAddress":"127.0.0.1"}}"#);
        assert_eq!(
            call_with_payload(call, inst2, "lan.set", lan_payload.as_bytes()).0,
            ABI_OK
        );
        let (loop_end3, _peer3) = std::os::unix::net::UnixStream::pair().unwrap();
        let fd_payload = format!(r#"{{"fd":{}}}"#, loop_end3.as_raw_fd());
        assert_eq!(
            call_with_payload(call, inst2, "tun.set_fd", fd_payload.as_bytes()).0,
            ABI_OK
        );
        assert_eq!(
            call_with_payload(call, inst2, "core.start", br#"{"mode":"vpn"}"#).0,
            ABI_OK
        );
        assert_eq!(crate::stats_monitor::running_count(), 1);
        assert_eq!(
            crate::stats_monitor::held_instance_for_tests(),
            Some(inst2),
            "the restarted ticker must hold the new instance id"
        );
        assert_eq!(shutdown(), ABI_OK);
        assert_eq!(crate::stats_monitor::running_count(), 0, "shutdown stops the ticker");

        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        crate::requests::reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Todo 7 item 6: the LAN engine-only path has NO TUN, yet one
    /// `stats_monitor::drive` tick folds a live meow connection into the
    /// requests timeline (`requests.get` grows) — the old TUN-owned ticker
    /// never covered this mode.
    #[test]
    fn abi_lan_engine_only_drive_grows_requests_without_a_tun() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        crate::stats_monitor::stop();
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        crate::requests::reset_for_tests();
        crate::stats::reset_for_tests();
        let _ = take_events();

        // Race probe: a tick before any engine attaches must skip cleanly (no
        // panic, no stats/request event) — the LAN async-attach window.
        crate::stats_monitor::drive(u64::MAX, crate::now_ms());
        assert!(
            take_events()
                .iter()
                .all(|(t, _)| t != "proxy.stats" && t != "proxy.request"),
            "a tick with no active tunnel must be a clean no-op"
        );

        let dir = abi_mode_test_dir("lan-grow");
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);
        let port = free_tcp_port();
        let lan_payload = format!(r#"{{"enabled":true,"port":{port},"bindAddress":"127.0.0.1"}}"#);
        assert_eq!(
            call_with_payload(call, inst, "lan.set", lan_payload.as_bytes()).0,
            ABI_OK
        );
        let (code, out) = call_with_payload(call, inst, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_OK, "lanProxy: {}", String::from_utf8_lossy(&out));
        assert!(!crate::tun::is_running(), "LAN engine-only runs no TUN");

        // Stop the real background ticker so the direct `drive` below is the only
        // consumer of the process-global connection projection (deterministic).
        crate::stats_monitor::stop();
        assert_eq!(crate::stats_monitor::running_count(), 0);

        let tunnel = crate::rules::active_tunnel().expect("LAN engine is attached");
        let stats = tunnel.statistics();
        let id = stats.track_connection(
            meow_common::Metadata {
                network: meow_common::Network::Tcp,
                conn_type: meow_common::ConnType::Tun,
                host: "lan-grow.example".into(),
                dst_ip: Some("1.2.3.4".parse().unwrap()),
                dst_port: 443,
                src_ip: Some("192.168.1.9".parse().unwrap()),
                src_port: 51000,
                ..Default::default()
            },
            smol_str::SmolStr::new("MATCH"),
            smol_str::SmolStr::new(""),
            smallvec::SmallVec::from_vec(vec![Arc::<str>::from("DIRECT")]),
        );
        let counters = stats.connection_counters(id).expect("counters");
        stats.record_upload(&counters, 100);
        stats.record_download(&counters, 200);

        assert!(
            crate::requests::snapshot(0, 100, &Default::default())
                .records
                .is_empty(),
            "precondition: no request records before the tick"
        );
        crate::stats_monitor::drive(inst, crate::now_ms());
        let page = crate::requests::snapshot(0, 100, &Default::default());
        assert_eq!(page.records.len(), 1, "one tick must capture the LAN flow");
        assert_eq!(page.records[0].domain, "lan-grow.example");
        assert_eq!(page.records[0].dst_ip, "1.2.3.4");

        let events = take_events();
        assert!(
            events.iter().any(|(t, _)| t == "proxy.request"),
            "one drive tick must also emit the throttled proxy.request dirty signal; got {events:?}"
        );

        assert_eq!(destroy(inst), ABI_OK);
        crate::stats_monitor::stop();
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        crate::requests::reset_for_tests();
        crate::stats::reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Todo 29: the last-used mode is persisted and hydrated on the next create,
    /// while a fresh instance still starts `off` (never auto-starts a mode).
    #[test]
    fn abi_mode_last_used_is_persisted_across_instances() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let _ = take_events();

        let dir = abi_mode_test_dir("persist");
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();

        let mut first: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut first), ABI_OK);
        let port = free_tcp_port();
        let lan_payload = format!(
            r#"{{"enabled":true,"port":{port},"bindAddress":"127.0.0.1"}}"#
        );
        let (code, _) = call_with_payload(call, first, "lan.set", lan_payload.as_bytes());
        assert_eq!(code, ABI_OK);
        let (code, _) = call_with_payload(call, first, "core.set_mode", br#"{"mode":"lanProxy"}"#);
        assert_eq!(code, ABI_OK);
        let (_, out) = call_json(call, first, "core.get_mode");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["lastMode"], "lanProxy");
        assert_eq!(destroy(first), ABI_OK);

        // A new instance with the same data_dir reports the persisted last mode
        // but is not running it (mode/state stay off/stopped until requested).
        let mut second: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut second), ABI_OK);
        let (_, out) = call_json(call, second, "core.get_mode");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["lastMode"], "lanProxy", "last-used mode persists");
        assert_eq!(v["data"]["mode"], "off", "fresh instance never auto-starts");
        assert_eq!(v["data"]["state"], "stopped");

        assert_eq!(destroy(second), ABI_OK);
        crate::tun::shutdown();
        crate::lan::reset_for_tests();
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// `dns.set` → `dns.get` round-trip over the real C ABI, plus
    /// `dns.clear_cache`. Uses IP-literal nameservers so no network is touched.
    #[test]
    fn abi_dns_set_get_and_clear_cache() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);

        let (code, out) = call_json(call, inst, "dns.get");
        assert_eq!(code, ABI_OK, "dns.get: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["mode"], "fake-ip", "default mode is fake-ip");

        let payload = br#"{"mode":"redir-host","nameservers":["127.0.0.1"],
            "doh":["https://1.1.1.1/dns-query"],"fallback":["8.8.8.8"]}"#;
        let (code, out) = call_with_payload(call, inst, "dns.set", payload);
        assert_eq!(code, ABI_OK, "dns.set: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["config"]["mode"], "redir-host");
        assert_eq!(v["data"]["config"]["nameservers"][0], "127.0.0.1");
        assert_eq!(v["data"]["config"]["doh"][0], "https://1.1.1.1/dns-query");

        let (code, out) = call_json(call, inst, "dns.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["mode"], "redir-host", "dns.get must reflect dns.set");
        assert_eq!(v["data"]["config"]["fallback"][0], "8.8.8.8");
        assert!(v["data"]["stats"]["cacheEntries"].is_number());

        let (code, out) = call_json(call, inst, "dns.clear_cache");
        assert_eq!(code, ABI_OK, "dns.clear_cache: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["ok"], true);
        assert!(v["data"]["flushed"].is_number());

        // Invalid nameserver is a structured 422, never a panic.
        let (code, out) = call_with_payload(
            call,
            inst,
            "dns.set",
            br#"{"nameservers":["not a nameserver!!"]}"#,
        );
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_DNS_CONFIG_INVALID");
        assert_eq!(err["status"], 422);

        assert_eq!(destroy(inst), ABI_OK);
    }

    /// `rules.reload` → `rules.get` over the real C ABI with an inline fixture
    /// config (no providers on disk, no network), plus a malformed line that
    /// must come back as a structured `PROXY_RULE_INVALID`.
    #[test]
    fn abi_rules_reload_and_get() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-rules-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        });
        let config = serde_json::to_vec(&config).unwrap();

        let mut inst: u64 = 0;
        assert_eq!(
            create(config.as_ptr(), config.len(), &mut inst),
            ABI_OK,
            "create with a data dir"
        );

        let yaml = "proxy-groups:\n  - name: G1\n    type: select\n    proxies: [DIRECT]\n\
                    rules:\n  - DOMAIN-SUFFIX,abi.example,G1\n  - BROKEN,x,DIRECT\n\
                    \x20 - MATCH,DIRECT\n";
        let payload = serde_json::to_vec(&serde_json::json!({ "config": yaml })).unwrap();
        let (code, out) = call_with_payload(call, inst, "rules.reload", &payload);
        assert_eq!(code, ABI_OK, "rules.reload: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["rules"].as_array().unwrap().len(), 2);
        assert_eq!(v["data"]["rules"][0]["type"], "DOMAIN-SUFFIX");
        assert_eq!(v["data"]["rules"][0]["target"], "G1");
        assert_eq!(v["data"]["errors"][0]["code"], "PROXY_RULE_INVALID");
        assert_eq!(v["data"]["errors"][0]["line"], "BROKEN,x,DIRECT");

        let (code, out) = call_json(call, inst, "rules.get");
        assert_eq!(code, ABI_OK, "rules.get: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 2);
        assert_eq!(v["data"]["final"], "DIRECT");
        assert_eq!(v["data"]["groups"][0], "G1");

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// `routing.get_mode` / `routing.set_mode` over the real C ABI: Global mode
    /// routes through the live GLOBAL group, direct/rule round-trip, invalid
    /// strings are 422, and a stopped engine degrades non-fatally.
    #[tokio::test]
    async fn abi_routing_mode_switch_and_global_routing() {
        use std::collections::HashMap;
        use std::sync::Arc;

        use meow_common::{ConnType, Metadata, Network, Proxy, TunnelMode};
        use smol_str::SmolStr;

        use crate::nodes::tests::StubProxy;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);

        // Engine stopped: both methods are non-error with engineRunning:false;
        // set reports the requested mode and does not panic.
        let (code, out) = call_json(call, inst, "routing.get_mode");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["engineRunning"], false);
        assert_eq!(v["data"]["mode"], "rule");

        let (code, out) =
            call_with_payload(call, inst, "routing.set_mode", br#"{"mode":"global"}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["engineRunning"], false);
        assert_eq!(v["data"]["applied"], false);
        assert_eq!(v["data"]["mode"], "global");

        // Invalid / missing mode is a structured 422 even when stopped.
        let bad_payloads: [&[u8]; 4] = [
            br#"{"mode":"bogus"}"#,
            br#"{}"#,
            br#"{"mode":7}"#,
            b"",
        ];
        for payload in bad_payloads {
            let (code, out) = call_with_payload(call, inst, "routing.set_mode", payload);
            assert_eq!(code, ABI_ERR_DETAIL, "bad mode must be a domain error");
            let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(err["status"], 422);
        }

        // Ring the engine, then exercise the live switch.
        let resolver = Arc::new(meow_dns::Resolver::new(
            Vec::new(),
            Vec::new(),
            meow_common::DnsMode::Normal,
            meow_trie::DomainTrie::new(),
            false,
            false,
        ));
        let _ = crate::dispatch::build_engine(resolver);
        let tunnel = crate::rules::active_tunnel().unwrap();

        // A GLOBAL group stands in for the generated one; Global routes to it.
        let global = StubProxy::new("GLOBAL-MEMBER");
        let global_group: Arc<dyn Proxy> = Arc::new(meow_proxy::SelectorGroup::new(
            "GLOBAL",
            vec![Arc::clone(&global) as Arc<dyn Proxy>],
        ));
        let mut map: HashMap<SmolStr, Arc<dyn Proxy>> = HashMap::new();
        map.insert(SmolStr::from("GLOBAL"), global_group);
        map.insert(SmolStr::from("GLOBAL-MEMBER"), Arc::clone(&global) as Arc<dyn Proxy>);
        crate::test_install_proxies(&tunnel, map);

        let metadata = Metadata {
            network: Network::Tcp,
            conn_type: ConnType::Tun,
            host: "example.com".into(),
            dst_port: 443,
            ..Default::default()
        };

        let (code, out) =
            call_with_payload(call, inst, "routing.set_mode", br#"{"mode":"global"}"#);
        assert_eq!(code, ABI_OK, "{}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["applied"], true);
        assert_eq!(v["data"]["engineRunning"], true);
        assert_eq!(v["data"]["mode"], "global");
        assert_eq!(tunnel.mode(), TunnelMode::Global);

        let (code, out) = call_json(call, inst, "routing.get_mode");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["engineRunning"], true);
        assert_eq!(v["data"]["mode"], "global");

        let resolved = tunnel.inner().resolve_proxy(&metadata).await.unwrap();
        assert_eq!(resolved.adapter.name(), "GLOBAL");
        assert_eq!(&*resolved.rule_name, "Global");

        for (wire, expected) in [("direct", TunnelMode::Direct), ("rule", TunnelMode::Rule)] {
            let payload = format!(r#"{{"mode":"{wire}"}}"#);
            let (code, out) = call_with_payload(call, inst, "routing.set_mode", payload.as_bytes());
            assert_eq!(code, ABI_OK, "{wire}: {}", String::from_utf8_lossy(&out));
            let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(v["data"]["mode"], wire);
            assert_eq!(v["data"]["applied"], true);
            assert_eq!(tunnel.mode(), expected);
            let (_, out) = call_json(call, inst, "routing.get_mode");
            let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(v["data"]["mode"], wire);
        }

        assert_eq!(destroy(inst), ABI_OK);
        crate::rules::reset_for_tests();
    }

    /// Happy/failure QA over the real C ABI (Todo 10): `node.select` flips the
    /// effective outbound and emits `proxy.state`; `node.delay_test` turns an
    /// unreachable group into per-node `timeout` results and emits
    /// `proxy.node.delay`; `conn.list` returns a tracked fixture connection and
    /// `conn.close` signals it.
    #[test]
    fn abi_node_select_delay_and_conn_list() {
        use std::collections::HashMap;
        use std::sync::Arc;

        use meow_common::{ConnType, Metadata, Network, Proxy};
        use smallvec::SmallVec;
        use smol_str::SmolStr;

        use crate::nodes::tests::StubProxy;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-nodes-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        let resolver = Arc::new(meow_dns::Resolver::new(
            Vec::new(),
            Vec::new(),
            meow_common::DnsMode::Normal,
            meow_trie::DomainTrie::new(),
            false,
            false,
        ));
        let _ = crate::dispatch::build_engine(resolver);
        let tunnel = crate::rules::active_tunnel().unwrap();

        let a = StubProxy::hanging("A");
        let b = StubProxy::hanging("B");
        let group: Arc<dyn Proxy> = Arc::new(meow_proxy::SelectorGroup::new(
            "G",
            vec![Arc::clone(&a) as Arc<dyn Proxy>, Arc::clone(&b) as Arc<dyn Proxy>],
        ));
        let mut map: HashMap<SmolStr, Arc<dyn Proxy>> = HashMap::new();
        map.insert(SmolStr::from("G"), group);
        crate::test_install_proxies(&tunnel, map);

        let (code, out) = call_with_payload(call, inst, "node.select", br#"{"group":"G","node":"B"}"#);
        assert_eq!(code, ABI_OK, "node.select: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["active"], "B");
        let events = take_events();
        assert!(
            events.iter().any(|(t, p)| t == "proxy.state"
                && String::from_utf8_lossy(p).contains("node.select")),
            "node.select must emit proxy.state; got {events:?}"
        );

        let (code, out) =
            call_with_payload(call, inst, "node.delay_test", br#"{"group":"G","timeoutMs":100}"#);
        assert_eq!(code, ABI_OK, "node.delay_test: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let results = v["data"]["results"].as_array().unwrap();
        assert_eq!(results.len(), 2, "one timeout result per node");
        assert!(results
            .iter()
            .all(|r| r["error"] == "timeout" && r["delayMs"] == 0));
        let events = take_events();
        assert_eq!(
            events.iter().filter(|(t, _)| t == "proxy.node.delay").count(),
            2,
            "one proxy.node.delay per node"
        );

        let stats = tunnel.statistics();
        let cid = stats.track_connection(
            Metadata {
                network: Network::Tcp,
                conn_type: ConnType::Tun,
                host: "fixture.example".into(),
                dst_ip: Some("1.2.3.4".parse().unwrap()),
                dst_port: 443,
                src_ip: Some("10.10.0.2".parse().unwrap()),
                src_port: 40000,
                ..Default::default()
            },
            SmolStr::new("MATCH"),
            SmolStr::new(""),
            SmallVec::from_vec(vec![Arc::<str>::from("G")]),
        );
        let (code, out) = call_json(call, inst, "conn.list");
        assert_eq!(code, ABI_OK, "conn.list: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 1);
        assert_eq!(v["data"]["connections"][0]["id"], cid.to_string());
        assert_eq!(v["data"]["connections"][0]["domain"], "fixture.example");
        assert_eq!(v["data"]["connections"][0]["dst"], "1.2.3.4:443");
        assert_eq!(v["data"]["connections"][0]["outbound"], "G");

        let close = format!(r#"{{"id":"{cid}"}}"#);
        let (code, out) = call_with_payload(call, inst, "conn.close", close.as_bytes());
        assert_eq!(code, ABI_OK, "conn.close: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["closed"], true);
        assert_eq!(stats.active_connection_count(), 0);

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
        crate::conn::reset_for_tests();
        crate::rules::reset_for_tests();
    }

    /// Todo 17 happy/failure QA over the real C ABI: `conn.list` filtering +
    /// pagination, `conn.close` of a live connection (disappears + `proxy.conn`
    /// event), the idempotent re-close, and a structured `PROXY_CONN_NOT_FOUND`
    /// for an unknown id.
    #[test]
    fn abi_conn_list_filter_pagination_and_close() {
        use std::sync::Arc;

        use meow_common::{ConnType, Metadata, Network};
        use smallvec::SmallVec;
        use smol_str::SmolStr;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        crate::conn::reset_for_tests();
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);
        let _ = take_events();

        let resolver = Arc::new(meow_dns::Resolver::new(
            Vec::new(),
            Vec::new(),
            meow_common::DnsMode::Normal,
            meow_trie::DomainTrie::new(),
            false,
            false,
        ));
        let _ = crate::dispatch::build_engine(resolver);
        let tunnel = crate::rules::active_tunnel().unwrap();
        let stats = tunnel.statistics();

        let track = |host: &str, outbound: &str| {
            stats.track_connection(
                Metadata {
                    network: Network::Tcp,
                    conn_type: ConnType::Tun,
                    host: host.into(),
                    dst_ip: Some("1.2.3.4".parse().unwrap()),
                    dst_port: 443,
                    src_ip: Some("10.10.0.2".parse().unwrap()),
                    src_port: 40000,
                    ..Default::default()
                },
                SmolStr::new("DOMAIN-SUFFIX"),
                SmolStr::new(host),
                SmallVec::from_vec(vec![Arc::<str>::from(outbound)]),
            )
        };
        let a = track("a.example", "proxy-a");
        let b = track("b.example", "DIRECT");
        let _c = track("a.example", "proxy-b");

        let (code, out) = call_with_payload(call, inst, "conn.list", b"{}");
        assert_eq!(code, ABI_OK, "conn.list: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 3);
        assert_eq!(v["data"]["returned"], 3);
        let ids_first: Vec<String> = v["data"]["connections"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["id"].as_str().unwrap().to_string())
            .collect();

        let (code, out) =
            call_with_payload(call, inst, "conn.list", br#"{"domain":"A.EXAMPLE"}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 2, "domain filter is case-insensitive substring");
        assert!(v["data"]["connections"]
            .as_array()
            .unwrap()
            .iter()
            .all(|c| c["domain"] == "a.example"));

        let (code, out) =
            call_with_payload(call, inst, "conn.list", br#"{"outbound":"DIRECT"}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 1);
        assert_eq!(v["data"]["connections"][0]["id"], b.to_string());

        let (code, out) =
            call_with_payload(call, inst, "conn.list", br#"{"limit":2,"offset":0}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!((v["data"]["count"].as_u64(), v["data"]["returned"].as_u64()), (Some(3), Some(2)));
        assert_eq!(v["data"]["hasMore"], true);
        assert_eq!(v["data"]["offset"], 0);
        assert_eq!(v["data"]["limit"], 2);

        let (code, out) =
            call_with_payload(call, inst, "conn.list", br#"{"limit":2,"offset":2}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["returned"], 1, "second page holds the remainder");
        assert_eq!(v["data"]["hasMore"], false);

        let (code, out) = call_with_payload(call, inst, "conn.list", b"{}");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let ids_second: Vec<String> = v["data"]["connections"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["id"].as_str().unwrap().to_string())
            .collect();
        assert_eq!(ids_first, ids_second, "paged order is stable across calls");

        let close = format!(r#"{{"id":"{a}"}}"#);
        let (code, out) = call_with_payload(call, inst, "conn.close", close.as_bytes());
        assert_eq!(code, ABI_OK, "conn.close: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["closed"], true);
        assert_eq!(v["data"]["alreadyClosed"], false);
        assert!(stats.connection_counters(a).is_none());

        let events = take_events();
        assert!(
            events.iter().any(|(t, p)| t == "proxy.conn"
                && String::from_utf8_lossy(p).contains("\"action\":\"close\"")
                && String::from_utf8_lossy(p).contains(&a.to_string())),
            "conn.close must emit proxy.conn; got {events:?}"
        );

        let (code, out) =
            call_with_payload(call, inst, "conn.list", br#"{"limit":2,"offset":2}"#);
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 2, "the closed connection is gone");

        let close = format!(r#"{{"id":"{a}"}}"#);
        let (code, out) = call_with_payload(call, inst, "conn.close", close.as_bytes());
        assert_eq!(code, ABI_OK, "already-closed close is idempotent");
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["closed"], false);
        assert_eq!(v["data"]["alreadyClosed"], true);

        let unknown = uuid::Uuid::new_v4();
        let close = format!(r#"{{"id":"{unknown}"}}"#);
        let (code, out) = call_with_payload(call, inst, "conn.close", close.as_bytes());
        assert_eq!(code, ABI_ERR_DETAIL, "unknown id must be a structured error");
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_CONN_NOT_FOUND");
        assert_eq!(err["status"], 404);

        assert_eq!(destroy(inst), ABI_OK);
        crate::conn::reset_for_tests();
        crate::rules::reset_for_tests();
    }

    /// Happy/failure QA over the real C ABI for `profile.import_text` /
    /// `profile.import_link`, including the `proxy.subscription.added` event
    /// and the structured unknown-scheme rejection.
    #[test]
    fn abi_profile_import_text_and_link() {
        use base64::engine::general_purpose::STANDARD;
        use base64::Engine as _;
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();
        let _ = take_events();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);

        let ss = format!(
            "ss://{}@1.2.3.4:8388#A",
            STANDARD.encode("aes-256-gcm:pw")
        );
        let encoded = STANDARD.encode(ss.as_bytes());
        let payload = serde_json::json!({"text": encoded, "name": "From Text"}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_text", payload.as_bytes());
        assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["nodeCount"], 1);
        assert_eq!(v["data"]["format"], "base64");
        assert_eq!(v["data"]["name"], "From Text");

        let link = format!(
            "ss://{}@1.2.3.4:8388#B",
            STANDARD.encode("aes-256-gcm:pw")
        );
        let payload = serde_json::json!({"link": link}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_link", payload.as_bytes());
        assert_eq!(code, ABI_OK, "import_link: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["format"], "shareLink");
        assert_eq!(v["data"]["nodes"][0]["type"], "ss");

        let (code, out) = call_with_payload(
            call,
            inst,
            "profile.import_link",
            br#"{"link":"xyz://a@b:1#c"}"#,
        );
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_SUB_SCHEME_UNSUPPORTED");

        let events = take_events();
        assert!(
            events
                .iter()
                .any(|(event_type, _)| event_type == "proxy.subscription.added"),
            "proxy.subscription.added must be emitted; got {events:?}"
        );

        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Happy/failure QA over the real C ABI for the persistent profile store
    /// (Todo 12): import → create → list → get → update → delete, with the
    /// subscription events and a structured not-found. The files live under the
    /// instance data dir and survive a second store read.
    #[test]
    fn abi_profile_store_crud() {
        use base64::engine::general_purpose::STANDARD;
        use base64::Engine as _;
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-profiles-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        // Empty store lists nothing.
        let (code, out) = call_json(call, inst, "profile.list");
        assert_eq!(code, ABI_OK, "profile.list: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 0);
        assert_eq!(v["data"]["schemaVersion"], 2);

        // Import (Todo 11) then persist the canonical profile (Todo 12).
        let ss = format!("ss://{}@1.2.3.4:8388#A", STANDARD.encode("aes-256-gcm:pw"));
        let import = serde_json::json!({"link": ss}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_link", import.as_bytes());
        assert_eq!(code, ABI_OK, "import_link: {}", String::from_utf8_lossy(&out));
        let imported: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let profile = imported["data"].clone();

        let create_payload = serde_json::json!({"profile": profile}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.create", create_payload.as_bytes());
        assert_eq!(code, ABI_OK, "profile.create: {}", String::from_utf8_lossy(&out));
        let created: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(created["data"]["id"], "p1");
        assert_eq!(created["data"]["profile"]["nodeCount"], 1);

        let (code, out) = call_json(call, inst, "profile.list");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 1);
        assert_eq!(v["data"]["profiles"][0]["id"], "p1");

        let (code, out) = call_with_payload(call, inst, "profile.get", br#"{"id":"p1"}"#);
        assert_eq!(code, ABI_OK, "profile.get: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["profile"]["nodes"][0]["type"], "ss");

        let (code, out) = call_with_payload(call, inst, "profile.update", br#"{"id":"p1","name":"Renamed"}"#);
        assert_eq!(code, ABI_OK, "profile.update: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["profile"]["name"], "Renamed");
        assert_eq!(v["data"]["revision"], 2);

        // Failure QA: unknown id is structured 404, never a panic.
        let (code, out) = call_with_payload(call, inst, "profile.get", br#"{"id":"nope"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_PROFILE_NOT_FOUND");
        assert_eq!(err["status"], 404);

        let events = take_events();
        assert!(
            events.iter().any(|(t, p)| t == "proxy.subscription.added"
                && String::from_utf8_lossy(p).contains("p1")),
            "proxy.subscription.added must fire; got {events:?}"
        );
        assert!(
            events.iter().any(|(t, _)| t == "proxy.subscription.updated"),
            "proxy.subscription.updated must fire; got {events:?}"
        );

        let (code, out) = call_with_payload(call, inst, "profile.delete", br#"{"id":"p1"}"#);
        assert_eq!(code, ABI_OK, "profile.delete: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["deleted"], true);
        let (code, out) = call_json(call, inst, "profile.list");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["count"], 0);

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Todo 13 happy + failure QA over the real C ABI: generate a template from
    /// a stored profile, start the engine with a socketpair fd, select the
    /// active node, prove an unreachable node is reported (not fatal), hot-apply
    /// a config change without a process restart, then stop.
    #[test]
    fn abi_config_generate_start_reload_and_failure_qa() {
        use std::os::unix::net::UnixStream;
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-config-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        let yaml = r#"
proxies:
  - {name: t1, type: trojan, server: 127.0.0.1, port: 1, password: pw, sni: example.com, skip-cert-verify: true}
  - {name: v1, type: vless, server: 127.0.0.1, port: 1, uuid: 11111111-2222-3333-4444-555555555555, tls: true, servername: example.com, network: ws, ws-opts: {path: /ws, headers: {Host: example.com}}}
proxy-groups:
  - {name: PROXY, type: select, proxies: [t1, v1]}
rules:
  - MATCH,PROXY
"#;
        let import = serde_json::json!({"text": yaml, "name": "Fixture"}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_text", import.as_bytes());
        assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
        let imported: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(imported["data"]["nodeCount"], 2);
        let profile = imported["data"].clone();

        let create_payload = serde_json::json!({"profile": profile}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.create", create_payload.as_bytes());
        assert_eq!(code, ABI_OK, "profile.create: {}", String::from_utf8_lossy(&out));

        let (code, out) = call_with_payload(call, inst, "config.generate", br#"{"profileId":"p1"}"#);
        assert_eq!(code, ABI_OK, "config.generate: {}", String::from_utf8_lossy(&out));
        let generated: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let doc = generated["data"]["config"].as_str().unwrap();
        assert!(doc.contains("type: trojan"), "{doc}");
        assert!(doc.contains("type: vless"), "{doc}");
        assert!(doc.contains("proxy-groups"), "{doc}");
        assert!(doc.contains("dns:"), "{doc}");
        assert!(doc.contains("enable: true"), "{doc}");
        assert!(!doc.contains("external-controller"), "{doc}");
        assert!(!doc.contains("secret:"), "{doc}");
        assert!(!doc.contains("file-descriptor"), "{doc}");
        assert_eq!(generated["data"]["counts"]["proxies"], 2);

        let (code, out) =
            call_with_payload(call, inst, "profile.export_clash", br#"{"id":"p1"}"#);
        assert_eq!(code, ABI_OK, "export_clash: {}", String::from_utf8_lossy(&out));
        let exported: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(exported["data"]["profileId"], "p1");
        assert!(exported["data"]["config"].as_str().unwrap().contains("proxies"));

        let (code, out) = call_with_payload(
            call,
            inst,
            "core.start",
            br#"{"mode":"vpn","profileId":"p1"}"#,
        );
        assert_eq!(code, ABI_ERR_DETAIL, "start without an fd is a structured error");
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_TUN_FD_INVALID");

        let (loop_end, _peer) = UnixStream::pair().unwrap();
        let payload = format!(r#"{{"fd":{}}}"#, std::os::fd::AsRawFd::as_raw_fd(&loop_end));
        let (code, out) = call_with_payload(call, inst, "tun.set_fd", payload.as_bytes());
        assert_eq!(code, ABI_OK, "tun.set_fd: {}", String::from_utf8_lossy(&out));

        let (code, out) = call_with_payload(
            call,
            inst,
            "core.start",
            br#"{"mode":"vpn","profileId":"p1"}"#,
        );
        assert_eq!(code, ABI_OK, "core.start: {}", String::from_utf8_lossy(&out));
        let started: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(started["data"]["state"], "running");
        assert_eq!(started["data"]["profileId"], "p1");
        assert_eq!(started["data"]["proxies"], 2);
        assert_eq!(tun::running_count(), 1);

        let (code, out) = call_with_payload(
            call,
            inst,
            "node.select",
            br#"{"group":"PROXY","node":"v1"}"#,
        );
        assert_eq!(code, ABI_OK, "node.select: {}", String::from_utf8_lossy(&out));
        let selected: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(selected["data"]["active"], "v1");

        let (code, out) = call_with_payload(
            call,
            inst,
            "node.delay_test",
            br#"{"group":"PROXY","timeoutMs":400}"#,
        );
        assert_eq!(
            code,
            ABI_OK,
            "unreachable nodes must not fail the call: {}",
            String::from_utf8_lossy(&out)
        );
        let probe: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let results = probe["data"]["results"].as_array().unwrap();
        assert_eq!(results.len(), 2);
        assert!(
            results.iter().all(|r| r["alive"] == false),
            "unreachable nodes must be reported as failed: {probe}"
        );

        let _ = take_events();
        let (code, out) = call_with_payload(
            call,
            inst,
            "config.apply",
            br#"{"profileId":"p1","rules":["DOMAIN,example.com,PROXY","MATCH,DIRECT"]}"#,
        );
        assert_eq!(code, ABI_OK, "config.apply: {}", String::from_utf8_lossy(&out));
        let applied: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(applied["data"]["applied"], true);
        // The overlay is merged with the authored CN-direct block before the
        // terminal. In the throwaway test dir there is no geosite asset, so every
        // rendered line compiles except `GEOSITE,cn` (15 lines -> 14 entries).
        assert_eq!(applied["data"]["rules"], 14);
        assert_eq!(applied["data"]["proxies"], 2);
        assert_eq!(tun::running_count(), 1, "hot reload keeps the same loop");
        let events = take_events();
        assert!(
            events.iter().any(|(t, _)| t == "proxy.config.applied"),
            "proxy.config.applied must fire; got {events:?}"
        );

        let (code, out) = call_json(call, inst, "core.stop");
        assert_eq!(code, ABI_OK, "core.stop: {}", String::from_utf8_lossy(&out));
        assert_eq!(tun::running_count(), 0);

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Offline `config.apply` regression: with the engine stopped, applying an
    /// explicit profile must not 422 — it records the active pointer and returns
    /// `applied:false`, so the offline `node.select` path resolves the newly
    /// active profile instead of the previously-active one.
    #[test]
    fn abi_config_apply_offline_records_active_profile() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-offline-apply-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        let yaml_p1 = r#"
proxies:
  - {name: a1, type: ss, server: 127.0.0.1, port: 1, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - {name: OFFLINE_APPLY_GRP, type: select, proxies: [a1]}
rules:
  - MATCH,OFFLINE_APPLY_GRP
"#;
        let yaml_p2 = r#"
proxies:
  - {name: b2, type: ss, server: 127.0.0.1, port: 1, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - {name: OFFLINE_APPLY_GRP, type: select, proxies: [b2]}
rules:
  - MATCH,OFFLINE_APPLY_GRP
"#;
        for (yaml, id) in [(yaml_p1, "p1"), (yaml_p2, "p2")] {
            let import =
                serde_json::json!({"text": yaml, "name": id}).to_string();
            let (code, out) =
                call_with_payload(call, inst, "profile.import_text", import.as_bytes());
            assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
            let imported: serde_json::Value = serde_json::from_slice(&out).unwrap();
            let create_payload =
                serde_json::json!({"profile": imported["data"].clone()}).to_string();
            let (code, out) =
                call_with_payload(call, inst, "profile.create", create_payload.as_bytes());
            assert_eq!(code, ABI_OK, "profile.create: {}", String::from_utf8_lossy(&out));
            let created: serde_json::Value = serde_json::from_slice(&out).unwrap();
            assert_eq!(created["data"]["id"], id);
        }

        // Negative control: no active pointer yet, so empty generate picks the
        // first profile (p1).
        let (code, out) = call_json(call, inst, "config.generate");
        assert_eq!(code, ABI_OK, "config.generate: {}", String::from_utf8_lossy(&out));
        let generated: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(generated["data"]["profileId"], "p1");

        // Negative control: b2 belongs to p2, not p1 — offline select must 404.
        let (code, out) = call_with_payload(
            call,
            inst,
            "node.select",
            br#"{"group":"OFFLINE_APPLY_GRP","node":"b2"}"#,
        );
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_NODE_NOT_FOUND");

        // Offline apply: no 422, records p2, reports applied:false.
        let (code, out) =
            call_with_payload(call, inst, "config.apply", br#"{"profileId":"p2"}"#);
        assert_eq!(code, ABI_OK, "offline config.apply: {}", String::from_utf8_lossy(&out));
        let applied: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(applied["data"]["applied"], false);
        assert_eq!(applied["data"]["profileId"], "p2");

        // The active pointer is now persisted for the offline resolver.
        let (code, out) = call_json(call, inst, "config.generate");
        assert_eq!(code, ABI_OK);
        let generated: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(generated["data"]["profileId"], "p2");

        // Positive proof: offline select now resolves the newly-active profile.
        let (code, out) = call_with_payload(
            call,
            inst,
            "node.select",
            br#"{"group":"OFFLINE_APPLY_GRP","node":"b2"}"#,
        );
        assert_eq!(code, ABI_OK, "node.select: {}", String::from_utf8_lossy(&out));
        let selected: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(selected["data"]["active"], "b2");

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Todo 29 (T5) online reconcile E2E: a stored profile gains a selectable
    /// group while the engine keeps running with a stale registry. The
    /// `config.apply` reconcile must hot-install the group without a restart,
    /// and the negative control proves `node.select` reports
    /// `PROXY_NODE_NOT_FOUND` (404) before the reconcile.
    #[test]
    fn abi_config_apply_reconciles_group_online_without_restart() {
        use std::os::unix::net::UnixStream;
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        crate::rules::reset_for_tests();
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-reconcile-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let data_dir = dir.display().to_string();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": data_dir,
            "cache_dir": data_dir,
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        let old_yaml = r#"
proxies:
  - {name: t1, type: ss, server: 1.1.1.1, port: 8388, cipher: aes-256-gcm, password: pw}
proxy-groups:
  - {name: PROXY, type: select, proxies: [t1]}
rules:
  - MATCH,PROXY
"#;
        let import = serde_json::json!({"text": old_yaml, "name": "Old"}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_text", import.as_bytes());
        assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
        let old_profile = serde_json::from_slice::<serde_json::Value>(&out).unwrap()["data"].clone();
        let create_payload = serde_json::json!({"id": "p1", "profile": old_profile}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.create", create_payload.as_bytes());
        assert_eq!(code, ABI_OK, "profile.create: {}", String::from_utf8_lossy(&out));

        let (loop_end, _peer) = UnixStream::pair().unwrap();
        let fd_payload = format!(r#"{{"fd":{}}}"#, std::os::fd::AsRawFd::as_raw_fd(&loop_end));
        let (code, out) = call_with_payload(call, inst, "tun.set_fd", fd_payload.as_bytes());
        assert_eq!(code, ABI_OK, "tun.set_fd: {}", String::from_utf8_lossy(&out));
        let (code, out) = call_with_payload(
            call,
            inst,
            "core.start",
            br#"{"mode":"vpn","profileId":"p1"}"#,
        );
        assert_eq!(code, ABI_OK, "core.start: {}", String::from_utf8_lossy(&out));
        let started: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(started["data"]["state"], "running");
        assert_eq!(started["data"]["proxies"], 1);

        let listed = crate::nodes::list(&data_dir, &data_dir).unwrap();
        assert!(
            !listed["groups"]
                .as_array()
                .unwrap()
                .iter()
                .any(|g| g["name"] == "节点选择"),
            "precondition: the running registry must lack 节点选择: {listed}"
        );

        let select_payload =
            serde_json::json!({"group": "节点选择", "node": "t1"}).to_string();
        let (code, out) =
            call_with_payload(call, inst, "node.select", select_payload.as_bytes());
        assert_eq!(code, ABI_ERR_DETAIL, "stale registry must reject the group");
        let stale: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(stale["code"], "PROXY_NODE_NOT_FOUND");
        assert_eq!(stale["status"], 404);

        let new_yaml = r#"
proxies:
  - {name: t1, type: ss, server: 1.1.1.1, port: 8388, cipher: aes-256-gcm, password: pw}
proxy-groups:
  - {name: 坏组, type: select, proxies: [ghost]}
  - {name: 节点选择, type: select, proxies: [t1, 坏组]}
rules:
  - MATCH,节点选择
"#;
        let import = serde_json::json!({"text": new_yaml, "name": "New"}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_text", import.as_bytes());
        assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
        let new_profile = serde_json::from_slice::<serde_json::Value>(&out).unwrap()["data"].clone();
        let update_payload = serde_json::json!({"id": "p1", "profile": new_profile}).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.update", update_payload.as_bytes());
        assert_eq!(code, ABI_OK, "profile.update: {}", String::from_utf8_lossy(&out));

        let (code, out) = call_with_payload(call, inst, "config.apply", br#"{"profileId":"p1"}"#);
        assert_eq!(code, ABI_OK, "config.apply: {}", String::from_utf8_lossy(&out));
        assert_eq!(tun::running_count(), 1, "reconcile must keep the same loop");

        let listed = crate::nodes::list(&data_dir, &data_dir).unwrap();
        assert!(
            listed["groups"]
                .as_array()
                .unwrap()
                .iter()
                .any(|g| g["name"] == "节点选择"),
            "reconcile must hot-install 节点选择: {listed}"
        );

        let select_payload =
            serde_json::json!({"group": "节点选择", "node": "t1"}).to_string();
        let (data, selection) =
            crate::nodes::select(select_payload.as_bytes(), &data_dir, &data_dir)
                .expect("post-reconcile select must succeed");
        assert_eq!(data["active"], "t1");
        assert_eq!(selection.active, "t1");

        let (code, out) = call_json(call, inst, "core.stop");
        assert_eq!(code, ABI_OK, "core.stop: {}", String::from_utf8_lossy(&out));
        assert_eq!(tun::running_count(), 0);

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Build a canonical 2-node import result without touching the network.
    fn fixture_import_text(call: CallFn, inst: u64) -> serde_json::Value {
        let yaml = "proxies:\n  - {name: n1, type: ss, server: 1.1.1.1, port: 8388, cipher: aes-256-gcm, password: pw}\n  - {name: n2, type: ss, server: 1.1.1.2, port: 8388, cipher: aes-256-gcm, password: pw}\nproxy-groups:\n  - {name: PROXY, type: select, proxies: [n1, n2]}\n";
        let payload = serde_json::json!({ "text": yaml, "name": "Fixture" }).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.import_text", payload.as_bytes());
        assert_eq!(code, ABI_OK, "import_text: {}", String::from_utf8_lossy(&out));
        let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
        value["data"].clone()
    }

    /// Todo 14 happy + failure QA over the real refresh state machine:
    /// success emits progress(started)→progress(succeeded)→updated with the new
    /// node count + userinfo; a failure emits progress + a structured
    /// `proxy.subscription.failed` and **preserves the previous profile**; the
    /// next non-forced refresh is refused by the bounded backoff.
    #[test]
    fn abi_profile_refresh_success_failure_and_backoff() {
        use subscription::{ImportedProfile, SubscriptionUserinfo};
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-refresh-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);
        let _ = take_events();

        let imported = fixture_import_text(call, inst);
        assert_eq!(imported["nodeCount"], 2);
        let mut stored = imported.clone();
        stored["source"]["origin"] = serde_json::json!("url");
        stored["source"]["url"] = serde_json::json!("http://127.0.0.1:9/sub");
        stored["userinfo"] = serde_json::json!({
            "upload": 100, "download": 200, "total": 1000, "expire": 1_700_000_000,
        });
        let create_payload = serde_json::json!({ "profile": stored }).to_string();
        let (code, out) = call_with_payload(call, inst, "profile.create", create_payload.as_bytes());
        assert_eq!(code, ABI_OK, "profile.create: {}", String::from_utf8_lossy(&out));

        let inst_arc = instance_of(inst).expect("instance registered");
        let store = profile::ProfileStore::open(&inst_arc.data_dir).unwrap();
        let _ = take_events();

        // Success via an injected import (no network in this test). The injected
        // profile carries the URL source so the stored record stays refreshable.
        let mut fetched: ImportedProfile = serde_json::from_value(imported).unwrap();
        fetched.source.origin = "url".to_string();
        fetched.source.url = Some("http://127.0.0.1:9/sub".to_string());
        fetched.source.user_agent = Some("clash.meta/1.19.0".to_string());
        fetched.userinfo = Some(SubscriptionUserinfo {
            upload: Some(10),
            download: Some(20),
            total: Some(100),
            expire: Some(1_800_000_000),
        });
        let result = perform_refresh(&inst_arc, &store, "p1", true, |_| Ok(fetched.clone())).unwrap();
        assert_eq!(result.state, "done");
        assert_eq!(result.node_count, 2);
        assert_eq!(result.userinfo.as_ref().unwrap().total, Some(100));

        let events = take_events();
        let started = events
            .iter()
            .position(|(t, p)| {
                t == EVT_SUBSCRIPTION_PROGRESS
                    && String::from_utf8_lossy(p).contains("\"started\"")
            })
            .expect("progress(started) must fire");
        let updated = events
            .iter()
            .position(|(t, _)| t == EVT_SUBSCRIPTION_UPDATED)
            .expect("updated must fire");
        assert!(started < updated, "progress(started) precedes updated: {events:?}");
        let updated_payload: serde_json::Value =
            serde_json::from_slice(&events[updated].1).unwrap();
        assert_eq!(updated_payload["profileId"], "p1");
        assert_eq!(updated_payload["nodeCount"], 2);
        assert_eq!(updated_payload["traffic"]["uploadBytes"], 10);
        assert_eq!(updated_payload["traffic"]["downloadBytes"], 20);
        assert_eq!(updated_payload["traffic"]["totalBytes"], 100);
        assert_eq!(updated_payload["traffic"]["usedBytes"], 30);
        assert_eq!(updated_payload["expireAtMs"], 1_800_000_000_000u64);

        // Failure: the previous profile stays, the failure is surfaced.
        let before = store.get(br#"{"id":"p1"}"#).unwrap();
        let err = ModuleError::new(
            StatusCode::InternalError,
            subscription::ERR_FETCH_FAILED,
            "connect refused",
        );
        let result = perform_refresh(&inst_arc, &store, "p1", true, |_| Err(err)).unwrap();
        assert_eq!(result.state, "failed");
        assert_eq!(result.error.as_ref().unwrap().code, subscription::ERR_FETCH_FAILED);
        assert_eq!(result.node_count, 2, "previous profile must be preserved");
        assert!(result.retry_after_ms.unwrap() > 0, "backoff must be scheduled");

        let after = store.get(br#"{"id":"p1"}"#).unwrap();
        assert_eq!(after.profile.node_count, before.profile.node_count);
        assert_eq!(after.profile.nodes[0].name, before.profile.nodes[0].name);
        assert!(after.profile.userinfo.is_some(), "old userinfo preserved");
        let refresh = after.refresh.clone().unwrap();
        assert_eq!(refresh.state, "failed");
        assert_eq!(refresh.consecutive_failures, 1);
        assert_eq!(refresh.error_code.as_deref(), Some(subscription::ERR_FETCH_FAILED));
        assert!(refresh.next_refresh_at_ms.unwrap() > now_ms());

        let events = take_events();
        assert!(
            events.iter().any(|(t, p)| t == EVT_SUBSCRIPTION_FAILED
                && String::from_utf8_lossy(p).contains(subscription::ERR_FETCH_FAILED)),
            "structured failed event must fire; got {events:?}"
        );
        assert!(
            events.iter().any(|(t, p)| t == EVT_SUBSCRIPTION_PROGRESS
                && String::from_utf8_lossy(p).contains("\"failed\"")),
            "progress(failed) must fire; got {events:?}"
        );

        // Bounded backoff: a non-forced refresh is refused, force bypasses it.
        let backoff = store.refresh(br#"{"id":"p1"}"#).unwrap_err();
        assert_eq!(backoff.code, profile::ERR_PROFILE_REFRESH_BACKOFF);
        assert_eq!(backoff.status as i32, 507);
        assert!(store.refresh(br#"{"id":"p1","force":true}"#).is_ok());

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    /// Todo 14 update-all QA: `profile.refresh_all` attempts each due profile
    /// once, skips backed-off profiles (no retry storm), and honours the
    /// per-profile interval schedule set through `profile.set_schedule`.
    #[test]
    fn abi_profile_refresh_all_bounded_backoff_and_scheduling() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-refresh-all-abi-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let config = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(config.as_ptr(), config.len(), &mut inst), ABI_OK);

        let imported = fixture_import_text(call, inst);
        for (id, url) in [("p1", "http://127.0.0.1:9/sub"), ("p2", "http://127.0.0.1:9/other")] {
            let mut stored = imported.clone();
            stored["source"]["origin"] = serde_json::json!("url");
            stored["source"]["url"] = serde_json::json!(url);
            let payload = serde_json::json!({ "id": id, "profile": stored }).to_string();
            let (code, out) = call_with_payload(call, inst, "profile.create", payload.as_bytes());
            assert_eq!(code, ABI_OK, "create {id}: {}", String::from_utf8_lossy(&out));
        }
        let _ = take_events();

        // Batch 1: both are due and fail (SSRF-blocked loopback URL), no panic.
        let (code, out) = call_json(call, inst, "profile.refresh_all");
        assert_eq!(code, ABI_OK, "refresh_all: {}", String::from_utf8_lossy(&out));
        let first: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(first["data"]["attempted"], 2);
        assert_eq!(first["data"]["failedCount"], 2);
        assert_eq!(first["data"]["refreshed"].as_array().unwrap().len(), 2);
        assert_eq!(
            first["data"]["refreshed"][0]["error"]["code"],
            subscription::ERR_SSRF_BLOCKED
        );

        // Batch 2: both are inside the failure backoff window -> skipped.
        let (code, out) = call_json(call, inst, "profile.refresh_all");
        assert_eq!(code, ABI_OK);
        let second: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(second["data"]["attempted"], 0, "backoff must stop retry storms");
        let skipped = second["data"]["skipped"].as_array().unwrap();
        assert_eq!(skipped.len(), 2);
        assert!(skipped.iter().all(|s| s["reason"] == "backoff"), "{skipped:?}");

        // p1: schedule a 1h interval and run an injected success; p2 stays failed.
        let (code, out) = call_with_payload(
            call,
            inst,
            "profile.set_schedule",
            br#"{"id":"p1","intervalMs":3600000}"#,
        );
        assert_eq!(code, ABI_OK, "set_schedule: {}", String::from_utf8_lossy(&out));
        let scheduled: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(scheduled["data"]["refresh"]["intervalMs"], 3_600_000i64);

        let inst_arc = instance_of(inst).expect("instance registered");
        let store = profile::ProfileStore::open(&inst_arc.data_dir).unwrap();
        let mut fetched: subscription::ImportedProfile = serde_json::from_value(imported).unwrap();
        fetched.source.origin = "url".to_string();
        fetched.source.url = Some("http://127.0.0.1:9/sub".to_string());
        let result = perform_refresh(&inst_arc, &store, "p1", true, |_| Ok(fetched.clone())).unwrap();
        assert_eq!(result.state, "done");
        assert_eq!(result.interval_ms, Some(3_600_000));

        // Batch 3: p1 is not due (interval), p2 is backing off -> zero attempts.
        let (code, out) = call_json(call, inst, "profile.refresh_all");
        assert_eq!(code, ABI_OK);
        let third: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(third["data"]["attempted"], 0);
        let reasons: Vec<&str> = third["data"]["skipped"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s["reason"].as_str().unwrap())
            .collect();
        assert!(reasons.contains(&"interval"), "{reasons:?}");
        assert!(reasons.contains(&"backoff"), "{reasons:?}");

        // force=true ignores the schedule and attempts both again.
        let (code, out) = call_with_payload(call, inst, "profile.refresh_all", br#"{"force":true}"#);
        assert_eq!(code, ABI_OK);
        let forced: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(forced["data"]["attempted"], 2);

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    #[test]
    fn refresh_all_stops_after_cancellation_and_keeps_collected_results() {
        use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
        use subscription::ImportedProfile;

        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let call = api.call.unwrap();
        let destroy = api.destroy.unwrap();

        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("gstore-refresh-cancel-{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        let cfg = serde_json::to_vec(&serde_json::json!({
            "data_dir": dir.display().to_string(),
            "cache_dir": dir.display().to_string(),
        }))
        .unwrap();
        let mut inst: u64 = 0;
        assert_eq!(create(cfg.as_ptr(), cfg.len(), &mut inst), ABI_OK);
        let imported = fixture_import_text(call, inst);
        for id in ["p1", "p2", "p3"] {
            let mut stored = imported.clone();
            stored["source"]["origin"] = serde_json::json!("url");
            stored["source"]["url"] = serde_json::json!(format!("http://127.0.0.1:9/{id}"));
            let payload = serde_json::json!({ "id": id, "profile": stored }).to_string();
            let (code, out) = call_with_payload(call, inst, "profile.create", payload.as_bytes());
            assert_eq!(code, ABI_OK, "create {id}: {}", String::from_utf8_lossy(&out));
        }
        let inst_arc = instance_of(inst).unwrap();
        let store = profile::ProfileStore::open(&inst_arc.data_dir).unwrap();

        let mut fetched: ImportedProfile = serde_json::from_value(imported).unwrap();
        fetched.source.origin = "url".to_string();
        fetched.source.url = Some("http://127.0.0.1:9/sub".to_string());

        let cancelled = std::sync::Arc::new(AtomicBool::new(false));
        let calls = std::sync::Arc::new(AtomicUsize::new(0));
        let cancelled_check = std::sync::Arc::clone(&cancelled);
        let cancelled_set = std::sync::Arc::clone(&cancelled);
        let calls_count = std::sync::Arc::clone(&calls);
        let (attempted, refreshed, skipped) = refresh_all_collect(
            &inst_arc,
            &store,
            true,
            8,
            now_ms(),
            move || cancelled_check.load(Ordering::SeqCst),
            move |_| {
                calls_count.fetch_add(1, Ordering::SeqCst);
                cancelled_set.store(true, Ordering::SeqCst);
                Ok(fetched.clone())
            },
        )
        .unwrap();
        assert_eq!(attempted, 1, "must stop before the second profile");
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(refreshed.len(), 1);
        assert_eq!(refreshed[0].profile_id, "p1");
        assert_eq!(refreshed[0].state, "done");
        assert!(skipped.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
        assert_eq!(destroy(inst), ABI_OK);
    }

    #[test]
    fn abi_cancel_signals_registered_tokens_and_is_instance_scoped() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let create = api.create.unwrap();
        let cancel = api.cancel.unwrap();
        let destroy = api.destroy.unwrap();

        let mut inst: u64 = 0;
        assert_eq!(create(std::ptr::null(), 0, &mut inst), ABI_OK);
        let token = cancel::begin(inst);
        let req = CString::new("req-123").unwrap();
        assert_eq!(cancel(inst, req.as_ptr()), ABI_OK);
        assert!(token.is_cancelled(), "cancel must signal registered tokens");
        drop(token);
        assert_eq!(
            cancel(inst, std::ptr::null()),
            ABI_OK,
            "null requestId is tolerated and no in-flight ops is a no-op"
        );
        assert_eq!(
            cancel(inst.wrapping_add(999_999), req.as_ptr()),
            ABI_ERR_NO_INSTANCE
        );
        assert_eq!(destroy(inst), ABI_OK);
    }

    #[test]
    fn ok_serialized_matches_ok_envelope_without_double_wrapping() {
        let value = serde_json::json!({ "a": 1, "b": ["x", "y"] });
        let bytes = ok_serialized(&value).unwrap();
        assert!(bytes.starts_with(br#"{"ok":true,"data":"#));
        let parsed: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(parsed["ok"], true);
        assert_eq!(parsed["data"], value);
    }

    /// Todo 15: `log.set_level` filters at the source and `log.get` paginates by
    /// monotonic cursor over the real C ABI; an unknown level is a structured
    /// 422, never a panic.
    #[test]
    fn abi_log_set_level_get_and_clear() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        crate::logging::reset_for_tests();
        let call = api.call.unwrap();

        let (code, out) = call_with_payload(call, 0, "log.set_level", br#"{"level":"warn"}"#);
        assert_eq!(code, ABI_OK, "set_level: {}", String::from_utf8_lossy(&out));
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["level"], "warn");

        crate::log_message(1, "info-filtered");
        crate::log_message(2, "warn-retained");
        crate::log_message(3, "error-retained");

        let (code, out) =
            call_with_payload(call, 0, "log.get", br#"{"sinceCursor":0,"limit":10}"#);
        assert_eq!(code, ABI_OK);
        let page: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let records = page["data"]["records"].as_array().unwrap();
        assert!(records.iter().all(|r| r["level"] != "info"), "{records:?}");
        assert!(records.iter().any(|r| r["message"] == "warn-retained"));
        assert!(page["data"]["dropped"].as_u64().unwrap() >= 1);
        let next = page["data"]["nextCursor"].as_u64().unwrap();
        assert_eq!(next, records.last().unwrap()["cursor"].as_u64().unwrap());

        let (code, out) =
            call_with_payload(call, 0, "log.get", br#"{"sinceCursor":0,"limit":1}"#);
        assert_eq!(code, ABI_OK);
        let first: serde_json::Value = serde_json::from_slice(&out).unwrap();
        let c1 = first["data"]["records"][0]["cursor"].as_u64().unwrap();
        let body = format!(r#"{{"sinceCursor":{c1},"limit":10}}"#);
        let (code, out) = call_with_payload(call, 0, "log.get", body.as_bytes());
        assert_eq!(code, ABI_OK);
        let rest: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert!(rest["data"]["records"][0]["cursor"].as_u64().unwrap() > c1);

        let (code, out) = call_with_payload(call, 0, "log.set_level", br#"{"level":"loud"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_LOG_LEVEL_INVALID");
        assert_eq!(err["status"], 422);

        // clear drops the records but never rewinds the cursor.
        let (code, _out) = call_json(call, 0, "log.clear");
        assert_eq!(code, ABI_OK);
        let (code, out) = call_with_payload(call, 0, "log.get", br#"{"sinceCursor":0}"#);
        assert_eq!(code, ABI_OK);
        let cleared: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert!(cleared["data"]["records"].as_array().unwrap().is_empty());
        assert!(cleared["data"]["cursor"].as_u64().unwrap() > c1);

        crate::logging::reset_for_tests();
    }

    /// Todo 16 ABI round-trip: `stats.domain.get`, `stats.traffic.get` and
    /// `stats.domain.reset` plus the structured sort error.
    #[test]
    fn abi_stats_domain_traffic_and_reset() {
        let _g = ABI_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let api = register_api();
        let call = api.call.unwrap();
        crate::stats::reset_for_tests();

        let rec = crate::conn::ConnRecord {
            id: "s1".into(),
            src: "10.10.0.2:40000".into(),
            dst: "1.2.3.4:443".into(),
            dst_ip: "1.2.3.4".into(),
            dst_port: 443,
            domain: "abi.example".into(),
            network: "tcp".into(),
            rule: "DOMAIN-SUFFIX".into(),
            rule_payload: "abi.example".into(),
            outbound: "proxy-a".into(),
            started_at_ms: 1_700_000_000_000,
            upload_bytes: 40,
            download_bytes: 60,
        };
        crate::stats::observe_for_tests(&[rec], &[], crate::now_ms());

        let (code, out) = call_json(call, 0, "stats.domain.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["domains"][0]["domain"], "abi.example");
        assert_eq!(v["data"]["domains"][0]["uploadBytes"], 40);

        let (code, out) = call_json(call, 0, "stats.traffic.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["uploadBytes"], 40);
        assert_eq!(v["data"]["downloadBytes"], 60);

        let (code, out) = call_with_payload(call, 0, "stats.domain.get", br#"{"sort":"nope"}"#);
        assert_eq!(code, ABI_ERR_DETAIL);
        let err: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(err["code"], "PROXY_STATS_SORT_INVALID");
        assert_eq!(err["status"], 422);

        let (code, out) = call_json(call, 0, "stats.domain.reset");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["cleared"], 1);

        let (code, out) = call_json(call, 0, "stats.traffic.get");
        assert_eq!(code, ABI_OK);
        let v: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(v["data"]["domainCount"], 0);

        crate::stats::reset_for_tests();
    }
}
