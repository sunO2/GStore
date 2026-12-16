// EventBridge：模块事件 → FRB Stream → Flutter（架构文档 6.8 事件通道）
//
// 与日志通道共用宿主→Dart 单向管道基础设施（FRB StreamSink + 环形缓冲），
// 但消息类型独立（ModuleEvent，含 module/instance 路由信息）。
// 模块经 GStoreModuleEntry.emit_event 回调把事件推给宿主。

use std::collections::VecDeque;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};

use crate::frb_generated::StreamSink;

/// 模块事件（FRB 生成 Dart 侧类；模块经 emit_event 推送，Dart 订阅 events_stream 消费）
pub struct ModuleEvent {
    pub module_id: u64,
    pub instance_id: u64,
    pub event_type: String,  // 事件类型（如 "progress" / "stream" / "status"）
    pub data: Vec<u8>,       // 事件负载（域 schema 编码）
    pub timestamp_ms: i64,
}

/// 环形缓冲上限（未订阅期间的事件补发量）
const EVENT_BUFFER_CAP: usize = 100;

/// 异步分发队列上限（订阅后 sink 过慢时吸收突发；超限丢弃最旧并计入 dropped）
const EVENT_DISPATCH_QUEUE_CAP: usize = 1024;

/// 内部缓冲事件：payload 用 `Arc<[u8]>` 共享，入环/入分发队列不复制；
/// 只有真正发给 Dart 或补发历史时才构造 `ModuleEvent`（保持对 Dart 的字段 shape 不变）。
struct BufferedEvent {
    module_id: u64,
    instance_id: u64,
    event_type: String,
    data: Arc<[u8]>,
    timestamp_ms: i64,
}

impl BufferedEvent {
    fn to_module_event(&self) -> ModuleEvent {
        ModuleEvent {
            module_id: self.module_id,
            instance_id: self.instance_id,
            event_type: self.event_type.clone(),
            data: self.data.to_vec(),
            timestamp_ms: self.timestamp_ms,
        }
    }
}

type SharedEvent = Arc<BufferedEvent>;

/// 订阅 sink 抽象：真实 FRB StreamSink 或测试用回放 sink。
/// 分发线程只在锁外 `send`，避免持有状态锁跨 FFI / 重入。
enum SinkTarget {
    Frb(StreamSink<ModuleEvent>),
    #[cfg(test)]
    Test(Arc<dyn Fn(ModuleEvent) -> Result<(), ()> + Send + Sync>),
}

impl SinkTarget {
    fn clone_target(&self) -> Self {
        match self {
            SinkTarget::Frb(sink) => SinkTarget::Frb(sink.clone()),
            #[cfg(test)]
            SinkTarget::Test(sink) => SinkTarget::Test(Arc::clone(sink)),
        }
    }

    fn send(&self, event: ModuleEvent) -> Result<(), ()> {
        match self {
            SinkTarget::Frb(sink) => sink.add(event).map_err(|_| ()),
            #[cfg(test)]
            SinkTarget::Test(sink) => sink(event),
        }
    }
}

struct BridgeState {
    /// 历史环形缓冲：按插入顺序保存最近 EVENT_BUFFER_CAP 条事件
    buffer: VecDeque<SharedEvent>,
    /// 当前订阅 sink 与待投递队列在同一把锁下维护，保证入环顺序 == 投递顺序
    sink: Option<SinkTarget>,
    /// 待异步投递事件（有界 FIFO）
    pending: VecDeque<SharedEvent>,
}

pub(crate) struct EventBridgeInner {
    state: Mutex<BridgeState>,
    cv: Condvar,
    /// 丢弃计数：无订阅者时环溢出淘汰、分发队列溢出、sink.add 失败
    dropped: AtomicU64,
}

impl EventBridgeInner {
    fn push(&self, event: BufferedEvent) {
        let shared = Arc::new(event);
        let mut notify = false;
        let mut drop_reason: Option<&'static str> = None;
        {
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            let has_sink = state.sink.is_some();
            if state.buffer.len() >= EVENT_BUFFER_CAP {
                state.buffer.pop_front();
                if !has_sink {
                    // 没有订阅者，被淘汰的历史事件不会再被任何 Dart 流收到
                    drop_reason = Some("ring_overflow_no_subscriber");
                }
            }
            state.buffer.push_back(Arc::clone(&shared));
            if has_sink {
                if state.pending.len() >= EVENT_DISPATCH_QUEUE_CAP {
                    state.pending.pop_front();
                    drop_reason = Some("dispatch_queue_overflow");
                }
                notify = state.pending.is_empty();
                state.pending.push_back(shared);
            }
        }
        if notify {
            self.cv.notify_one();
        }
        if let Some(reason) = drop_reason {
            self.record_dropped(reason);
        }
    }

    fn record_dropped(&self, reason: &str) {
        let total = self.dropped.fetch_add(1, Ordering::Relaxed) + 1;
        // 限频日志：首条/前几条与每 1000 条记录一次，避免异常路径刷屏
        if total == 1 || total <= 5 || total % 1000 == 0 {
            log::warn!("event_bridge: dropped event ({reason}); total_dropped={total}");
        }
    }

    fn install_sink(&self, sink: SinkTarget) {
        // 旧 sink 未投递的队列作废；新 sink 从历史缓冲完整补发
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let BridgeState {
            buffer,
            sink: sink_slot,
            pending,
        } = &mut *state;
        pending.clear();
        *sink_slot = Some(sink);
        for event in buffer.iter() {
            if pending.len() >= EVENT_DISPATCH_QUEUE_CAP {
                break;
            }
            pending.push_back(Arc::clone(event));
        }
        let has_pending = !pending.is_empty();
        drop(state);
        if has_pending {
            self.cv.notify_one();
        }
    }

    fn clear_sink(&self) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.sink = None;
        state.pending.clear();
    }

    fn run_dispatch_loop(self: Arc<Self>) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            if let Some(event) = state.pending.pop_front() {
                let sink = state.sink.as_ref().map(|s| s.clone_target());
                drop(state);
                match sink {
                    Some(sink) => {
                        if sink.send(event.to_module_event()).is_err() {
                            self.record_dropped("sink_send_failed");
                        }
                    }
                    None => {
                        // pending 与 sink 同锁维护，正常不会出现；防御性计数
                        self.record_dropped("missing_sink");
                    }
                }
                state = self.state.lock().unwrap_or_else(|e| e.into_inner());
                continue;
            }
            state = self.cv.wait(state).unwrap_or_else(|e| e.into_inner());
        }
    }
}

impl Clone for ModuleEvent {
    fn clone(&self) -> Self {
        Self {
            module_id: self.module_id,
            instance_id: self.instance_id,
            event_type: self.event_type.clone(),
            data: self.data.clone(),
            timestamp_ms: self.timestamp_ms,
        }
    }
}

/// 全局事件桥（唯一实例）
static EVENT_BRIDGE: OnceLock<Arc<EventBridgeInner>> = OnceLock::new();

pub(crate) fn global() -> Arc<EventBridgeInner> {
    EVENT_BRIDGE
        .get_or_init(|| {
            let bridge = Arc::new(EventBridgeInner {
                state: Mutex::new(BridgeState {
                    buffer: VecDeque::with_capacity(EVENT_BUFFER_CAP),
                    sink: None,
                    pending: VecDeque::new(),
                }),
                cv: Condvar::new(),
                dropped: AtomicU64::new(0),
            });
            let worker = Arc::clone(&bridge);
            if let Err(err) = std::thread::Builder::new()
                .name("gstore-event-bridge".to_string())
                .spawn(move || worker.run_dispatch_loop())
            {
                log::warn!("event_bridge: failed to spawn dispatch worker: {err}");
            }
            bridge
        })
        .clone()
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// 宿主注入给模块的 emit_event 回调（extern "C" 签名，供 GStoreModuleEntry.emit_event 使用）
///
/// 模块在 register 握手中收到此函数指针。事件负载约定：
/// 前 4 字节为 event_type 长度（小端），后续为 event_type 字节串 + data。
pub extern "C" fn host_emit_event(
    module_id: u64,
    instance_id: u64,
    data: *const u8,
    len: usize,
) {
    // 事件负载：前 4 字节为 event_type 长度（小端），后续为 event_type 字节串 + data
    if data.is_null() || len == 0 {
        return;
    }
    let raw = unsafe { std::slice::from_raw_parts(data, len) };
    let (type_len, rest) = if raw.len() >= 4 {
        (u32::from_le_bytes(raw[0..4].try_into().unwrap()) as usize, &raw[4..])
    } else {
        return;
    };
    let (type_bytes, payload) = if rest.len() >= type_len {
        (&rest[..type_len], &rest[type_len..])
    } else {
        return;
    };
    let event_type = String::from_utf8_lossy(type_bytes).into_owned();
    // Host-side control events (e.g. proxy.tun.released) act before delivery to
    // Dart; a consumed event (e.g. proxy.uid.query) is never pushed to the ring.
    if crate::tun_bridge::on_module_event(&event_type, payload) {
        return;
    }
    // 优先归属到「当前线程正在执行的长任务」；未命中才走全局事件总线。
    // 这样模块无需感知 Task（C ABI 零变更），而任务内的进度/token 会进该任务流。
    if crate::task_bridge::current_task_id().is_some()
        && crate::task_bridge::emit_current_thread(&event_type, payload.to_vec())
    {
        return;
    }
    global().push(BufferedEvent {
        module_id,
        instance_id,
        event_type,
        data: Arc::<[u8]>::from(payload),
        timestamp_ms: now_ms(),
    });
}

/// 订阅事件流（bridge.rs 的 EventBridge::events_stream 委托到此）。
/// 首次订阅时补发环形缓冲中的历史事件。
pub fn subscribe(sink: StreamSink<ModuleEvent>) {
    global().install_sink(SinkTarget::Frb(sink));
}

/// 清空订阅 sink（与 log_bridge::clear_sink 同理：丢弃指向上一个 isolate 的端口）
pub fn clear_sink() {
    global().clear_sink();
}

/// 便捷：宿主内部推送一条模块事件（供 Rust 侧测试/内嵌模块使用）
pub fn push_event(module_id: u64, instance_id: u64, event_type: &str, data: Vec<u8>) {
    global().push(BufferedEvent {
        module_id,
        instance_id,
        event_type: event_type.to_string(),
        data: Arc::<[u8]>::from(data),
        timestamp_ms: now_ms(),
    });
}

/// C ABI 兼容入口（无 context 版本，供未来模块直接调用；当前经 handshake 注入 host_emit_event）
pub extern "C" fn host_emit_event_simple(
    module_id: u64,
    instance_id: u64,
    data: *const u8,
    len: usize,
) {
    host_emit_event(module_id, instance_id, data, len);
}

/// 测试专用：读取环形缓冲最后一条事件（验证宿主注入的 `proxy.state` 生命周期事件）。
#[cfg(test)]
pub(crate) fn last_event_for_tests() -> Option<(String, Vec<u8>)> {
    global()
        .state
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .buffer
        .back()
        .map(|e| (e.event_type.clone(), e.data.to_vec()))
}

/// 测试专用：清空环形缓冲。
#[cfg(test)]
pub(crate) fn clear_buffer_for_tests() {
    global()
        .state
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .buffer
        .clear();
}

/// 测试专用：读取累计 dropped 计数。
#[cfg(test)]
pub(crate) fn dropped_count_for_tests() -> u64 {
    global().dropped.load(Ordering::Relaxed)
}

/// 测试专用：复位 dropped 计数。
#[cfg(test)]
pub(crate) fn reset_dropped_for_tests() {
    global().dropped.store(0, Ordering::Relaxed);
}

/// 测试专用：安装可观测的假 sink（执行 subscribe 的历史补发与实时异步分发路径）。
#[cfg(test)]
fn subscribe_for_tests<F>(handler: F)
where
    F: Fn(ModuleEvent) -> Result<(), ()> + Send + Sync + 'static,
{
    global().install_sink(SinkTarget::Test(Arc::new(handler)));
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    /// 清空桥状态（sink / 历史缓冲 / 待投递队列 / dropped 计数），保证测试隔离。
    fn reset_bridge_for_tests() {
        clear_sink();
        let bridge = global();
        let mut state = bridge.state.lock().unwrap_or_else(|e| e.into_inner());
        state.buffer.clear();
        state.pending.clear();
        reset_dropped_for_tests();
    }

    fn wait_until<F: Fn() -> bool>(timeout_ms: u64, cond: F) -> bool {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        while Instant::now() < deadline {
            if cond() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        cond()
    }

    /// 测试结束（含 panic）时确保不向后续测试残留 sink。
    struct ClearSinkOnDrop;
    impl Drop for ClearSinkOnDrop {
        fn drop(&mut self) {
            clear_sink();
        }
    }

    #[test]
    fn event_roundtrip_via_buffer() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();
        // 模拟模块推送事件（未订阅时入环形缓冲）
        let payload = b"progress payload".to_vec();
        let event_type = "progress".to_string();
        let data = event_bridge_data(&event_type, &payload);
        // 直接经 host_emit_event 模拟 C ABI 推送
        host_emit_event(1, 42, data.as_ptr(), data.len());
        let bridge = global();
        let state = bridge.state.lock().unwrap();
        assert!(!state.buffer.is_empty());
        let last = state.buffer.back().unwrap();
        assert_eq!(last.module_id, 1);
        assert_eq!(last.instance_id, 42);
        assert_eq!(last.event_type, "progress");
        assert_eq!(last.data.as_ref(), payload.as_slice());
    }

    /// 构造与模块约定一致的负载（前 4 字节 type 长度 + type + data）
    fn event_bridge_data(event_type: &str, data: &[u8]) -> Vec<u8> {
        let mut v = Vec::new();
        v.extend_from_slice(&(event_type.len() as u32).to_le_bytes());
        v.extend_from_slice(event_type.as_bytes());
        v.extend_from_slice(data);
        v
    }

    /// A burst of internal `proxy.uid.query` events is consumed host-side (never
    /// enters the 100-slot Dart ring); a later `proxy.state` still arrives, so
    /// the internal lane cannot starve the UI event channel.
    #[test]
    fn uid_query_burst_is_consumed_and_does_not_starve_dart_ring() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();
        crate::tun_bridge::reset_uid_worker_for_tests();

        for i in 0..300u64 {
            let query = format!(
                r#"{{"queries":[{{"recordId":{i},"protocol":"tcp","srcIp":"10.10.0.2","srcPort":40000,"dstIp":"93.184.216.34","dstPort":443}}]}}"#
            );
            let data = event_bridge_data("proxy.uid.query", query.as_bytes());
            host_emit_event(1, 1, data.as_ptr(), data.len());
        }
        {
            let bridge = global();
            let state = bridge.state.lock().unwrap_or_else(|e| e.into_inner());
            assert!(
                state.buffer.is_empty(),
                "consumed uid queries must never enter the Dart ring"
            );
            assert_eq!(dropped_count_for_tests(), 0);
        }

        let payload = br#"{"state":"running"}"#.to_vec();
        let data = event_bridge_data("proxy.state", &payload);
        host_emit_event(1, 1, data.as_ptr(), data.len());
        let (event_type, data) = last_event_for_tests().expect("proxy.state reaches Dart");
        assert_eq!(event_type, "proxy.state");
        assert_eq!(data, payload);
    }

    /// 无订阅者时环形缓冲保持 100 容量：满后 O(1) 淘汰最旧，保留最新 100 条且顺序正确，
    /// 被淘汰事件计入 dropped 计数。
    #[test]
    fn ring_buffer_capacity_order_and_no_subscriber_dropped_count() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();

        for i in 0..EVENT_BUFFER_CAP as u64 {
            push_event(9001, i, "test.cap", i.to_string().into_bytes());
        }
        assert_eq!(dropped_count_for_tests(), 0);

        for i in EVENT_BUFFER_CAP as u64..150 {
            push_event(9001, i, "test.cap", i.to_string().into_bytes());
        }

        let bridge = global();
        let state = bridge.state.lock().unwrap_or_else(|e| e.into_inner());
        assert_eq!(state.buffer.len(), EVENT_BUFFER_CAP);
        let ids: Vec<u64> = state.buffer.iter().map(|e| e.instance_id).collect();
        assert_eq!(ids, (50u64..150).collect::<Vec<_>>());
        assert!(state
            .buffer
            .iter()
            .all(|e| e.module_id == 9001 && e.event_type == "test.cap"));
        drop(state);
        assert_eq!(dropped_count_for_tests(), 50);
    }

    /// 订阅时按顺序补发最近 100 条历史事件，随后实时事件紧接其后、不重不漏。
    #[test]
    fn subscribe_replays_history_then_live_events_in_order() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();
        let _sink_guard = ClearSinkOnDrop;

        for i in 0..105u64 {
            push_event(9002, i, "test.history", format!("h{i}").into_bytes());
        }
        assert_eq!(dropped_count_for_tests(), 5);

        let received = Arc::new(Mutex::new(Vec::<ModuleEvent>::new()));
        let rec = Arc::clone(&received);
        subscribe_for_tests(move |event| {
            if event.module_id == 9002 {
                rec.lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push(event);
            }
            Ok(())
        });

        assert!(
            wait_until(3000, || received
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .len()
                >= EVENT_BUFFER_CAP),
            "history replay should deliver the 100 buffered events"
        );

        for i in 105u64..107 {
            push_event(9002, i, "test.live", format!("l{i}").into_bytes());
        }
        assert!(
            wait_until(3000, || received
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .len()
                >= EVENT_BUFFER_CAP + 2),
            "live events should follow history"
        );

        let events = received.lock().unwrap_or_else(|e| e.into_inner());
        let ids: Vec<u64> = events.iter().map(|e| e.instance_id).collect();
        let expected: Vec<u64> = (5u64..107).collect();
        assert_eq!(ids, expected);
        assert_eq!(events[0].event_type, "test.history");
        assert_eq!(events[0].data, b"h5".to_vec());
        assert_eq!(events[EVENT_BUFFER_CAP - 1].event_type, "test.history");
        assert_eq!(events[EVENT_BUFFER_CAP - 1].data, b"h104".to_vec());
        assert_eq!(events[EVENT_BUFFER_CAP].event_type, "test.live");
        assert_eq!(events[EVENT_BUFFER_CAP].data, b"l105".to_vec());
        assert!(events.iter().all(|e| e.timestamp_ms > 0));
    }

    /// 有订阅者时批量 push 全部按序投递；历史环照常只保留最近 100 条，
    /// 但被环形缓冲淘汰不视为 dropped（已经/正在投递给 sink）。
    #[test]
    fn subscriber_burst_is_delivered_in_order_without_dropped() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();
        let _sink_guard = ClearSinkOnDrop;

        let received = Arc::new(Mutex::new(Vec::<u64>::new()));
        let rec = Arc::clone(&received);
        subscribe_for_tests(move |event| {
            if event.module_id == 9003 {
                rec.lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push(event.instance_id);
            }
            Ok(())
        });

        for i in 0..150u64 {
            push_event(9003, i, "test.burst", i.to_string().into_bytes());
        }
        assert!(
            wait_until(5000, || received
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .len()
                >= 150),
            "all subscribed events should be delivered"
        );
        let ids = received.lock().unwrap_or_else(|e| e.into_inner()).clone();
        assert_eq!(ids, (0u64..150).collect::<Vec<_>>());
        assert_eq!(dropped_count_for_tests(), 0);

        let bridge = global();
        let state = bridge.state.lock().unwrap_or_else(|e| e.into_inner());
        assert_eq!(state.buffer.len(), EVENT_BUFFER_CAP);
        assert_eq!(state.buffer.front().unwrap().instance_id, 50);
        assert_eq!(state.buffer.back().unwrap().instance_id, 149);
    }

    /// sink 阻塞/过慢时 push 不阻塞调用线程；有界分发队列超限时丢弃并计数，
    /// 已投递事件仍保持严格递增顺序。
    #[test]
    fn dispatch_queue_overflow_counts_dropped_without_blocking_push() {
        let _g = crate::TEST_SERIAL.lock().unwrap_or_else(|e| e.into_inner());
        reset_bridge_for_tests();
        let _sink_guard = ClearSinkOnDrop;

        let gate = Arc::new((Mutex::new(false), Condvar::new()));
        let entered = Arc::new((Mutex::new(false), Condvar::new()));
        let received = Arc::new(Mutex::new(Vec::<u64>::new()));
        let gate_sink = Arc::clone(&gate);
        let entered_sink = Arc::clone(&entered);
        let rec = Arc::clone(&received);
        subscribe_for_tests(move |event| {
            if event.module_id == 9004 {
                {
                    let (lock, cv) = &*entered_sink;
                    *lock.lock().unwrap_or_else(|e| e.into_inner()) = true;
                    cv.notify_all();
                }
                let (lock, cv) = &*gate_sink;
                let mut open = lock.lock().unwrap_or_else(|e| e.into_inner());
                while !*open {
                    open = cv.wait(open).unwrap_or_else(|e| e.into_inner());
                }
                rec.lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push(event.instance_id);
            }
            Ok(())
        });

        push_event(9004, 0, "test.overflow", b"0".to_vec());
        assert!(
            wait_until(2000, || *entered
                .0
                .lock()
                .unwrap_or_else(|e| e.into_inner())),
            "worker should enter the blocking sink"
        );

        let extra = 100u64;
        let total = EVENT_DISPATCH_QUEUE_CAP as u64 + extra;
        let started = Instant::now();
        for i in 1..=total {
            push_event(9004, i, "test.overflow", i.to_string().into_bytes());
        }
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "push must not block on a slow sink"
        );
        assert_eq!(
            dropped_count_for_tests(),
            extra,
            "overflow beyond the bounded dispatch queue is counted"
        );

        {
            let (lock, cv) = &*gate;
            *lock.lock().unwrap_or_else(|e| e.into_inner()) = true;
            cv.notify_all();
        }
        assert!(
            wait_until(5000, || received
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .len()
                >= EVENT_DISPATCH_QUEUE_CAP + 1),
            "queued events should drain after the sink unblocks"
        );
        let ids = received.lock().unwrap_or_else(|e| e.into_inner()).clone();
        assert_eq!(ids.len(), EVENT_DISPATCH_QUEUE_CAP + 1);
        assert_eq!(ids[0], 0);
        assert!(ids.windows(2).all(|w| w[0] < w[1]), "order must be preserved");
    }
}
