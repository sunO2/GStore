# 网络调试 Rust 端性能 / 正确性优化实施计划

> 依据对 `rust/gstore_mod_proxy` 与宿主事件桥的审查结论生成。多个 Agent 按
> **严格文件所有权** 并行实施；跨任务接口在本文档中固定，最终由主 Agent 统一
> 集成、跑 Rust/Dart 门禁，并重建 4 ABI 代理模块产物。
> **本计划不改变任何已冻结 wire 契约字段/错误码/方法语义**（仅修复内部实现与
> `cancel` 从 no-op 变为 best-effort，且 `API.md` 同步说明）。

## 0. 目标与约束

### 目标

- **P0 正确性 / 生命周期**
  - LAN 模式补齐 `captures::configure`（含 sink 安装与 DB），统一持久化配置入口；
  - `configure` 幂等（相同 data_dir 且 DB 已打开时不重复 open/seed）；
  - ticker `stop()` 前/后强制 flush stats/requests/captures 的 pending 队列，避免
    `core.stop` / destroy / shutdown 丢最后 5 秒数据；
  - 未解密请求记录在关闭时写入最终 `uploadBytes/downloadBytes`，并在 tick 中同步
    活跃流字节（节流/仅变化时）；
  - 实现 `cancel`（best-effort 取消该实例进行中的长操作：delay_test / fetch / refresh）。
- **P0 性能**
  - 降低全局 store 锁持有时间：SQLite flush/查询尽量移出锁外（数据面 `record_open/
    record_close` 不再等待 SQLite I/O；UI 查询可等待独立 DB 锁）；
  - `requests`/`captures` 环形缓冲满后的插入不再每次 O(n) `reindex`；
  - 消除 `node.list` 每次全量读盘 + YAML 生成/解析（缓存 / 直接读 profile 分组）；
  - `profile.list` 避免每次全量解析所有 profile payload（保留损坏告警语义）；
  - `event_bridge` 去除高频 push 的双份拷贝、O(n) `remove(0)` 与长时间持 sink 锁。
- **P1 性能**
  - `stats` TopK/域名查询避免全量 clone + 全排序；tick 中减少字符串分配；
  - `conn::sync_full` 复用已格式化元数据，避免每 500ms 重建全部字符串；元数据字段
    变化才重格式化；
  - `captures` 规则匹配预编译 matcher（glob 不分配 `Vec<char>`、regex 预编译、无
    全局 cache 锁）；
  - 响应序列化单次完成：新增 `ok_serialized` 避免 `to_value` + `ok_data` 二次遍历；
  - `capture.rs` 白名单匹配避免每流对每条目 `normalize_host` 分配；
  - `dispatch.rs`：抓包关闭且已能从 fake-IP/DNS 映射得到域名时跳过基线 SNI 嗅探
    （抓包开启/需要 gate 时行为不变）；评估并做安全的 UDP/流包装微优化；
  - `rules.rs` 缩短 `ProviderSlot` 的 RwLock 读锁持有（克隆 Arc 后在锁外匹配）；
  - `shaper.rs` / `mode.rs` 配置文件原子写（temp+rename）。
- **可观测性与降噪**
  - `uid.result` 等高频下行日志降级，避免刷满日志环；
  - 事件桥增加 dropped 计数/测试；安全保守的日志/资源清理。

### 硬性约束（所有 Agent 必须遵守）

- 工作目录：`/home/hezhihu89/develop/flutter/project/GStore`。
- **严格遵守文件所有权**：只修改任务表列出的文件；新增文件仅允许任务指定的路径。
- **不要修改**：
  - `rust/gstore_mod_proxy/Cargo.toml`、`Cargo.lock`、`rust/Cargo.toml`、`rust/Cargo.lock`；
  - `rust/gstore_mod_proxy/src/limits.rs`、`src/mitm.rs`（避免触碰额外合约面）；
  - 任何 Dart / Flutter / `pubspec.*` / 现有 `docs/` 中其他文件（尤其已有未提交的
    `lib/page/request_debug`、`lib/page/proxy` 改动）；
  - 不要执行 git commit / checkout / reset / stash / worktree。
- 不运行全局 `cargo fmt`（避免无关 diff）；按现有 Rust 风格手工保持格式。
- 不改变既有 JSON 字段名/枚举值/错误码/内存预算常量；保持 `API.md` 契约方法/事件
  集合不变（仅允许更新 `cancel` 语义说明等文字）。
- 保持 panic-safe / 有界内存 / 无新高风险 `unsafe`；不要引入新依赖。
- 多 Agent 共享 cargo target 目录：`cargo` 会等待文件锁，属正常；**不要**清理
  `target/`。Host crate 与 Proxy crate 分开构建。
- **合约指纹文件提醒**（`build.rs` / `scripts/ci/assert_proxy_module_contract.sh` 哈希）：
  `src/lib.rs`、`src/capture.rs`、`src/mitm.rs`、`src/dispatch.rs`、`src/limits.rs`、
  `API.md`。本计划会修改 `lib.rs` / `capture.rs` / `dispatch.rs` / `API.md`，因此
  **最终必须重建 4 ABI 代理模块并重新暂存**（由主 Agent 在收口波次执行，Agent 不要
  自己构建 Android 产物，也不要因此跳过源码测试）。
- 验证工具：
  - Proxy 单测：`cd rust/gstore_mod_proxy && cargo test <filter>`（模块测试串行/
    `TEST_SERIAL` 已处理；全量 `cargo test` 由最终收口执行）；
  - Host 单测：`cd rust/gstore_host && cargo test <filter>`；
  - 本计划只允许 Rust 端源码测试；不要跑 Dart 全量门禁（主 Agent 收口）。
- 每个行为变化必须有对应 Rust 单测（可加在现有 `mod tests` 或任务拥有的新测试文件，
  但新测试文件路径必须在所有权内；优先放在所属源文件 `#[cfg(test)] mod tests` 内）。

### 跨任务固定接口（必须严格按签名实现/调用）

1. 持久化 flush（A1/A2/B 实现，B 调用）：
   - `requests.rs`：
     - `pub(crate) fn flush_now(now: u64) -> usize` — 忽略 5s 间隔强制 flush pending；
     - `pub(crate) fn refresh_active_bytes(records: &[crate::conn::ConnRecord])` — 对仍在
       open 的活跃记录同步 `upload_bytes/download_bytes`（仅变化时更新、标记 dirty、
       入 pending），无匹配则 no-op。
   - `captures.rs`：`pub(crate) fn flush_now(now: u64) -> usize`。
   - `stats.rs`：`pub(crate) fn flush_now(now: u64) -> usize`。
   - `stats_monitor.rs::stop()`：停止并 join ticker 线程后调用 `flush_all()`（依次
     `stats::flush_now` / `requests::flush_now` / `captures::flush_now`），即使无
     pending/DB 也安全 no-op。
2. 单次序列化（C 实现，A1/A2/B 可选用）：
   - `lib.rs`：`pub(crate) fn ok_serialized<T: serde::Serialize>(data: &T) -> Result<Vec<u8>, ModuleError>`
     输出 `{"ok":true,"data":<与 data 同形>}`；`requests.get` / `captures.get` /
     `captures.detail` 等大响应优先直接调用它，避免 `to_value` + 二次序列化。
3. 取消机制（C 实现，C 的 subscription 与 D 的 nodes.rs 使用）：
   - 新文件 `src/cancel.rs`：
     ```rust
     pub(crate) struct CancelToken { /* ... */ }
     impl CancelToken {
         pub(crate) fn is_cancelled(&self) -> bool;
         pub(crate) fn cancelled(&self) -> impl std::future::Future<Output = ()> + Send + 'static;
     }
     pub(crate) fn begin(instance_id: u64) -> CancelToken; // 自动在 Drop/结束注销
     pub(crate) fn cancel_instance(instance_id: u64) -> usize; // 返回取消 token 数
     ```
   - `lib.rs` 声明 `mod cancel;`；`cancel_impl` 解析/忽略 requestId，调用
     `cancel::cancel_instance(instance_id)`；因为 C ABI `call` 未携带 requestId，
     语义为 **best-effort 取消该实例当前所有进行中长操作**（在 `API.md` 说明）。
   - `subscription/fetch.rs` 的 connect/read/写循环与 `profile` 重试路径检查取消；
     `refresh_all` 在 profile 间检查取消并提前返回（保留已完成的 refreshed 列表）。
   - `nodes.rs` 的 `probe_delay_streaming` 每个 probe 与 `token.cancelled()` 做
     `tokio::select!`，取消时该节点返回 `Transport("cancelled")` 结果，不 panic。
4. D 的 `conn.rs` 在 `sync_full` 处理完 opened/closed 后调用
   `crate::requests::refresh_active_bytes(&live_output)`（锁外调用）。
5. A1/A2/B/C 对 `ok_serialized`、`flush_now`、`cancel` 的调用依赖上述精确签名；
   若实现需要微调签名，由主 Agent 收口协调，但不要擅自更改其他 Agent 的文件。

## 1. 并行任务拆分与文件所有权

| Task | Agent | 仅允许修改/新增的文件 | 目标摘要 |
|---|---|---|---|
| R1 | requests-store | `rust/gstore_mod_proxy/src/requests.rs` | 请求记录 bytes 修正、flush_now、configure 幂等、DB 写入移出状态锁、ring O(n) 优化、payload 解析/响应单次序列化 |
| R2 | captures-store | `rust/gstore_mod_proxy/src/captures.rs` | capture ring/索引/锁优化、flush_now、configure 幂等、规则预编译匹配（glob/regex 无锁无分配）、detail/get 单次序列化 |
| R3 | stats-monitor | `rust/gstore_mod_proxy/src/stats.rs`、`stats_monitor.rs` | tick 分配优化、TopK/查询优化、dirty flush、stats flush_now、stop 强制 flush、ticker current_thread |
| R4 | lifecycle-cancel | `rust/gstore_mod_proxy/src/lib.rs`、`mode.rs`、`lan.rs`、`subscription/mod.rs`、`subscription/fetch.rs`、新增 `src/cancel.rs`、`API.md` | LAN captures 配置、cancel 机制与长任务响应、ok_serialized、日志降噪、mode 原子写 |
| R5 | node-config-conn | `rust/gstore_mod_proxy/src/nodes.rs`、`config.rs`、`profile.rs`、`conn.rs` | 配置/节点缓存、profile list 优化、conn 增量同步、delay_test 取消接入 |
| R6 | dispatch-capture-rules | `rust/gstore_mod_proxy/src/capture.rs`、`dispatch.rs`、`sniff.rs`、`rules.rs`、`shaper.rs` | 白名单匹配去分配、安全跳过嗅探、流/UDP 微优化评估、ProviderSlot 锁优化、shaper 原子写 |
| R7 | host-events | `rust/gstore_host/src/event_bridge.rs` | 事件桥拷贝/锁/队列优化、dropped 计数与测试 |

> 共享源文件只归一个 Agent 所有。跨文件调用按 §0 接口约定；编译暂态错误由最终收口处理。
> 主 Agent 不参与上述文件实现，负责最终集成、全量 Rust 测试、模块 4 ABI 重建/暂存/清单、
> 合约守卫与 Dart 门禁复核。

## 2. 各任务实施要求与验收标准

### R1 requests-store — `requests.rs`

必须完成：
1. **正确性：记录最终字节**
   - `record_close` 的 `CloseReason::Closed` 将 `rec.upload_bytes/download_bytes` 写入对应
     active record（例如 `finalize_with_bytes(conn_id, now, up, down)`），标记 dirty 并入
     pending；`Stale` 不改终态语义。
   - 实现 `pub(crate) fn refresh_active_bytes(records: &[ConnRecord])`：仅对匹配 active
     记录的字节变化更新内存记录 + dirty + enqueue pending（避免每 tick 无变化入队）。
   - 注意 active record 投影在 open 时的初始字节仍可保留；关闭时/活跃刷新后必须准确。
   - 新增单测：open→close 后 bytes 为最终值；refresh_active_bytes 仅变化时更新；重复 close 幂等。
2. **生命周期：`configure_at` 幂等 + `flush_now`**
   - 相同 `data_dir` 且 `db.is_some()` 时 `configure_at` 直接返回（still log? 不必重复 seed/flush）；
     dir 为空/改变时保持既有行为（先 flush 旧 sink、open、seed、adopt）。
   - 提供 `pub(crate) fn flush_now(now: u64) -> usize`（忽略间隔强制 `do_flush`）。
   - 测试：重复 configure 不丢失/重复行、flush_now 落盘 pending。
3. **锁优化：SQLite 写入不再持有全局 store 锁**
   - 目标：`maybe_persist`/`flush_now` 在状态锁内只检查间隔、drain batch、清理状态；真正的
     `db.upsert_batch` 在状态锁**之外**执行（例如 `db: Option<Arc<Mutex<Persist>>>` 或等价）；
     若用 `db` 临时移出/Arc 方案，确保 `snapshot`/`detail`/`reset` 并发安全、错误回退 pending
     仍正确（失败重新入队/置 pending_overflow）。
   - `record_open/record_close` 不得等待 SQLite 事务；补并发测试（线程 A 反复 open/close，
     线程 B 触发 flush，不 panic/不丢记录）。
   - `snapshot_from_db` 的 SQL 查询尽量在状态锁外（拿 db Arc + 元数据快照后查库）。
4. **环形缓冲 O(n) reindex 消除**
   - 替换 `push` 满 cap 后每次 `reindex()` 的做法（例如 `BTreeMap<u64, RequestRecord>` +
     有序 id 队列，或 offset 映射/槽位映射；保持按 record_id 单调、cursor/去重/seed 语义、
     `snapshot_from_ring` 排序语义与所有公开行为不变）。
   - `stale_live` / `uid_pending` 如改动，保持确定性淘汰（oldest open_ts/deadline，tie by id）。
   - 补满 cap 后的内容/淘汰/游标测试（可降低 cap 做单测）。
5. **序列化与解析微优化**
   - `get_arm` 用 `crate::ok_serialized(&page)` 替代 `to_value + ok_data`；请求解析避免
     `from_slice::<Value>` + `from_value` 双重解析同时保留 `PROXY_REQUEST_CURSOR_INVALID`
     对非数字 cursor 的精确报错（可用自定义逐字段/`Option<Value>` 解析）。
   - `export` 大输出如能单次序列化/减少拷贝则做，但不得改变导出文件内容与字节数上限语义。

验收命令：
- `cd rust/gstore_mod_proxy && cargo test requests::`（以及 `cargo test request` 相关过滤）
- `cargo check` 无新 warning（允许原有 warning）。
- 不要编辑其他文件；若编译依赖其他 Agent 尚未落地的 `ok_serialized`，先按签名调用，最终收口验证。

### R2 captures-store — `captures.rs`

必须完成：
1. **`configure_at` 幂等 + `flush_now`**
   - 同 `requests.rs` 规则：相同 data_dir 且 db 已打开直接返回；空 dir / dir 变化保留原逻辑；
     `captures::configure` 仍需安装 sink（首次或 configure 调用安全重复设置相同 Arc）。
   - `pub(crate) fn flush_now(now: u64) -> usize` 强制写 pending。
2. **环形缓冲 O(n) `reindex` 消除**
   - `push_full` 满 cap（256）后不再每次重建 `by_record_id`；`delete`/`clear` 同步适配；
     保持 summary ring、`by_record_id`、`ws_sessions`、cursor/记录 ID 单调、seed 语义。
   - 注意 `delete` 目前 `retain + reindex`；改为高效路径同时保持持久化删除与 pending 过滤语义。
   - 补满 cap 淘汰与删除测试（可用小 cap）。
3. **SQLite 写入移出全局 store 锁**
   - 同 R1 思路：flush 在锁外执行 `Persist::upsert_batch`；`snapshot`/`detail` 的 DB 读取尽量
     不持有主状态锁（获取 DB 句柄/快照元数据后释放）；`detail` 读 1MB body 不可阻塞
     `push_full`/`ws_*`。错误重试/重新入队 capped（遵守 CAPTURE_FLUSH_QUEUE_BYTES）。
   - 并发测试：抓包 push 与 persist/detail 并行无 panic、无数据损坏。
4. **规则匹配热路径优化**
   - `RuleEntry` 发布/更新时预编译 matcher（exact/prefix/glob token/regex `Arc<regex::Regex>`），
     移除运行时全局 `CACHE` Mutex；`glob_matches` 改为无 `Vec<char>` 分配（线性双指针可用
     `char_indices`/字节迭代；保持 UTF-8 字符语义与现有测试）。
   - `match_rule` 仍返回 `Option<CaptureRule>`（`CaptureRuleSource` 接口不变，不改 mitm.rs）；
     但匹配阶段不得重新 compile/分配；命中计数仍原子递增；`rule_matches` 公共(crate) 行为保持。
   - 补测试：glob `*`/`?` 含 Unicode、regex 多次命中不重编译（可测行为等价）、规则更新后
     matcher 生效、disabled/method 过滤/首条命中语义不变。
5. **大响应单次序列化**
   - `get_arm` / `detail_arm` 使用 `crate::ok_serialized(&page/d)` 替代 `to_value + ok_data`；
     `rules_get_arm` 仍保持响应 shape。

验收命令：`cd rust/gstore_mod_proxy && cargo test captures::`（及相关过滤）；`cargo check`。

### R3 stats-monitor — `stats.rs`、`stats_monitor.rs`

必须完成：
1. **`stats.rs` 性能**
   - `maybe_emit` 每秒 TOP 5 使用 TopK（最小堆/`select_nth_unstable` 或缓存 top5），不要
     全量 clone + 全排序 2048 条；只 clone 结果；
   - `domain_get_arm`/`traffic_get_arm`：避免全表 clone+sort；按 range 过滤后再排序；只序列化
     limit 内条目；domain 排序可对引用/索引排序；
   - `observe_into`/`add_bytes` 减少每 tick 分配：`resolve_domain` 结果与 `rule/rule_payload/outbound`
     仅在变化时更新（比较后写入），避免每个有流量 flow 每 500ms 无条件克隆 3 个 String；
     `FlowObs` 可缓存 domain key；
   - 域淘汰/Flow 淘汰保持确定性（oldest last_seen，tie by id）与现有测试；可优化线性 `min_by`
     （堆/桶）但不得改变结果。
2. **持久化**
   - stats persist 只更新 dirty/变化 domain（维护 dirty set 或比较），不再每 5s 全量 upsert
     2048 条（若全量仍必要则至少与 dirty 语义等价并测试）；`Persist::wrap` 补 `busy_timeout=5000`；
   - `pub(crate) fn flush_now(now: u64) -> usize` 强制 flush（忽略间隔），失败恢复 dirty；
   - **flush 不持有 StatsStore 全局锁执行 SQLite**（可把 `db` 放独立 Arc<Mutex> 或锁外执行），
     保证 `stats.domain.get` 与 tick 聚合不被 SQLite 阻塞。
3. **`stats_monitor.rs`**
   - ticker runtime：`run()` 使用 `tokio::runtime::Builder::new_current_thread().enable_all()`（避免每
     次 start 建 4-worker 线程池；仍为专用 OS 线程，停止/join 语义保持）；
   - `stop()`：发送 stop + join 线程后调用 `flush_all()`，依次强制 flush stats/requests/captures
     （使用 §0 签名；任一失败 best-effort 日志不 panic），再返回；确保 `running_count` 断言
     与既有测试不变；
   - 新增测试：stop 会 flush 三个 store 的 pending（可通过已有测试 seams/临时目录验证）；
     ticker 仍单驱动、无泄漏。
4. 不要修改 `limits.rs`；内存预算断言必须保持通过。

验收命令：`cd rust/gstore_mod_proxy && cargo test stats::`、`cargo test stats_monitor`（或相关过滤）；
`cargo check`。

### R4 lifecycle-cancel — `lib.rs`、`mode.rs`、`lan.rs`、`subscription/*`、新增 `cancel.rs`、`API.md`

必须完成：
1. **LAN / 生命周期配置**
   - `lan.rs::configure_db` 补 `captures::configure(data_dir)`（并更新注释：stats/requests/captures）；
     LAN `reconcile_result`/`build_engine_only` 重复调用在 store `configure` 幂等后变廉价，不要
     删除必要调用；
   - `mode.rs`：`persist`（mode.json）改原子写（temp + rename + 尽量 fsync；不引入新依赖，用 std）；
     仅改写文件逻辑，不改状态机语义；
   - 检查 `lib.rs::destroy_impl`/`shutdown_impl`/`mode.rs` 停止路径：`stats_monitor::stop()` 已由
     R3 实现 flush；不要再重复 flush；如存在绕过 stop 的停止路径（例如 `lanProxy`/direct?）确认
     补 `stats_monitor::stop()` 或调用 flush。
2. **取消机制**
   - 按 §0 实现 `src/cancel.rs`（全局注册表 `Mutex<HashMap<u64, Vec<Weak<TokenInner>>>>` 或
     instance map；`CancelToken` Drop 注销；`cancelled()` 用 `tokio::sync::Notify/watch` 等已有
     tokio 功能；锁 poison 自愈；无内存泄漏/无未注册泄漏）；`lib.rs` 加 `mod cancel;`。
   - `cancel_impl(instance_id, request_id)` 调用 `cancel::cancel_instance(instance_id)` 并
     记录日志（忽略无法关联 requestId 的事实；API.md 更新说明 best-effort 实例级取消）；
   - `subscription/mod.rs` + `subscription/fetch.rs`：
     - `import_url`/`fetch_and_parse` 创建并在整个 fetch（connect/TLS/写/读/重定向循环）中持有
       CancelToken，取消时返回结构化 `fetch_failed("cancelled...")`（保持 error code 语义合理，
       不 panic）；现有 `fetch_and_parse` 测试签名可保持（内部可选参数/helper），不要破坏所有
       subscription 测试；
     - `profile_refresh_arm`/`profile_refresh_all_arm` 检查取消（refresh_all 在每个 profile 之间
       检查，取消后停止后续并返回已收集结果/跳过项，行为合理且有测试）；
   - `lib.rs` 增加 `mod cancel;` 后处理跨 Agent 的 `crate::cancel::*` 引用（R5 nodes.rs 调用）。
3. **序列化与杂项**
   - 实现 §0 `ok_serialized`（放在 lib.rs），并用于 lib.rs 内可直接用的大响应 arm（如 `logs.get`/
     `profile.get`/`profile.list` 等可顺带；重点保证 R1/R2/B 可调用）；
   - `call_impl` 避免每次 method `to_string_lossy().into_owned()`（可用 `&str` 匹配）；
   - `on_event_impl` 对高频 `uid.result` 只记 debug/失败日志，减少日志环刷屏（`log_message(0,...)`）；
   - 如 `lib.rs` 内 `start_engine`/`lan` 相关配置调用需配合 store 幂等，只需确保不重复副作用。
4. **API.md**
   - 更新 §1 lifecycle / cancel 描述：`cancel(instance, requestId)` 为 best-effort 取消该实例
     进行中长操作（ABI 无 requestId 关联，requestId 仅日志）；更新相关测试断言若检查文档文本。
   - 不改变方法/事件集合与字段表。

验收命令：`cd rust/gstore_mod_proxy && cargo test subscription::`、`cargo test mode::`、`cargo test lan::`、
`cargo test lib::`（或相关过滤 + 文档契约测试 `cargo test api_doc`）；`cargo check`。

### R5 node-config-conn — `nodes.rs`、`config.rs`、`profile.rs`、`conn.rs`

必须完成：
1. **消除 `node.list` 全量配置生成/读盘**
   - `config.rs` 增加有界进程级缓存（或 `try_generate` 缓存）：key 含 `data_dir`、`profile_id`、
     请求参数（stack/mtu/rules/dns hash or default flag）；缓存 `GeneratedConfig`（或仅 raw/groups）
     clone 返回；失效依据 profile generation（在 `profile.rs` 每次 create/update/delete/refresh/
     active 变更时递增全局 generation，缓存 key 包含 generation）或按 index revision；
     保持缓存有界（例如最多 32 项/单 active config 缓存）并线程安全。
   - `nodes::list` 避免走完整 YAML 生成/解析：可优先复用上述缓存或直接使用 `StoredProfile.profile`
     的 groups/nodes；构建输出字段与顺序与原逻辑一致（包括 live tunnel 缺失时 `engineRunning:false`）。
   - `delay_test_arm` 的 offline `try_generate` 复用缓存。
   - 测试：profile update/refresh 后 node.list 反映新 groups；缓存不返回陈旧节点；无 profile 行为不变。
2. **`profile.list` / 读写路径优化**
   - `ProfileStore::list` 在保留损坏文件告警语义前提下减少重复全量解析：例如优先用 index
     summary 并通过进程内 mtime/revision 缓存避免每次读全部 payload；首次/损坏/缺失仍产生
     现有 warnings 语义（先看现有测试再定方案，不能破坏 corrupt 检测测试）。
   - 如简化实现无法兼顾，至少做到同一内容在进程内缓存（写明失效点：create/update/delete/
     refresh/rename/schedule 写操作全部失效），并确保外部测试写入 corrupt 文件场景仍能检测
     （可基于 stat size/mtime 或保留显式校验路径）。
   - `profile.rs` 属主内可做小优化但不改 store 文件格式/版本/原子写语义。
3. **`conn.rs` 增量投影**
   - `sync_full` 不再每 tick 对所有 live 连接重新 `from_info` 格式化全部字符串：对上次 map 中
     已存在的 id，校验/复用已有 `ConnRecord` 的 id/src/dst/dstIp/dstPort/domain/network/rule/
     rule_payload/outbound/started_at_ms（仅在能从 info 检测到字段变化时更新），每 tick 只更新
     `upload_bytes/download_bytes`；新连接才走 `from_info`。仍按 started_at desc/id asc 排序返回
     `SyncOutcome.live`；closed/stale 检测语义与日志/请求记录行为不变（保持 `blocked` 语义）。
   - 在 `sync_full` 末尾锁外调用 `crate::requests::refresh_active_bytes(&out)`（按 §0 接口；注意
     `out` 后续还要 move 到 SyncOutcome，先借用再返回）。
   - `conn.list` 复用 `sync_full` 逻辑但保持返回结构/分页/过滤一致；`close_arm`/`close_all_arm`
     语义与幂等 tombstone 不变。
   - 测试：已有 conn 测试全部通过；补 metadata 复用/字节更新/关闭记录不重复 open 的测试（可配合
     伪造 meow info 的现有测试辅助；若难以单测 `from_info` 缓存，至少测连调 sync_full 后
     active 记录字段/字节正确，且不可变时需要构造两个 tick 的统计表）。
4. **`nodes.rs` 取消接入**
   - `probe_delay_streaming` 增加 `CancelToken`（或取消检查闭包），每个 probe 与
     `token.cancelled()` select; 取消时返回 `UrlTestError::Transport("cancelled")` 结果并继续
     收集其余已完成结果；`delay_test_arm` 创建 token（`crate::cancel::begin(instance_id)`），
     整个探测期间持有，函数结束自动注销；取消后及时返回（不等待 10s 超时/排队）。
   - 测试：用 hanging StubProxy + 取消 token 验证 delay_test/探测在取消后快速返回 cancelled
     结果（注意不要依赖长 sleep；可用短 timeout 构造）。

验收命令：`cd rust/gstore_mod_proxy && cargo test nodes::`、`cargo test config::`、`cargo test profile::`、
`cargo test conn::`；`cargo check`。

### R6 dispatch-capture-rules — `capture.rs`、`dispatch.rs`、`sniff.rs`、`rules.rs`、`shaper.rs`

必须完成：
1. **`capture.rs` 白名单匹配去分配**
   - `domain_allowed`/`domain_entry_matches`：避免对 allowlist 每条目调用 `normalize_host` 产生
     分配；先规范化 host 一次，条目比较用大小写不敏感/后缀判断（或 set 时预规范化并缓存）；
     保持 `*.example.com`/`.example.com`/`example.com` 语义、空白/端口/尾点处理与现有
     capture 测试完全一致；
   - 如引入 `CaptureConfig::sanitized` 时预规范化，需保持 `capture.config.get` 返回字段语义/
     测试期望（若测试期望原样保留 entry 大小写，则不要改 wire 值，只在匹配时无分配比较）。
   - 测试：现有 allowlist/gate 测试全过；补 Unicode/大小写/端口/尾点/空条目边界。
2. **`dispatch.rs` 数据面**
   - 安全优化：对 `handle_flow` 在 **抓包未启用且该目的地 IP 已能通过 `crate::dns::engine()`
     反查到 domain** 时，可以跳过基线 TLS/HTTP sniff（直接 passthrough，并把已知 domain 填入
     `metadata.sniff_host` 或按 Metadata 现有字段语义；需检查 `Metadata::rule_host` 行为并保持
     routing/conn/request 的 domain 归属不退化）。抓包开启（`config.enabled`）或 miss/无法反查时
     保持原有 sniff + gate 路径不变；测试覆盖 fake-IP 映射已知与未知两路径。
   - 评估并实施低风险微优化（若改动高风险可仅提交绑定/注释/测试并在结果说明）：
     - 不改变 UDP/DNS 语义的前提下减少明显无谓分配/重复工作；不建议为此大改 flow 表；
     - `LwipProxyConn` Mutex 若无法安全去除则保留，不要引入未经审计的 `unsafe`。
   - 不改变 `sniff_plan` 端口/超时契约（除非有测试证明）；若调整超时需保持现有 sniff 测试。
3. **`rules.rs`**
   - `ProviderSlot` 的 `matches`/`len`/`should_*`/`is_empty`/`matches_domain` 先在短读锁内 clone
     `Arc<dyn RuleSet>`，释放锁后再调用内部方法（避免长匹配期间阻塞 writer install）；
   - 检查 `recompute_and_apply` 持锁编译范围（可先在锁内 clone 必要 raw/ctx 数据，锁外 compile，
     再短暂锁发布；注意错误/warnings 写回一致性，不改变行为）；若复杂保持现状并说明。
   - 测试：现有 rules 测试全过，补 provider swap 并发/锁释放行为不回归。
4. **`shaper.rs`**
   - `persist` 改为原子写（temp+rename，尽量 fsync；不引入新依赖）；无 data_dir no-op 保持。
   - 测试：持久化 round-trip/无效不写入等现有测试通过。
5. `sniff.rs` 如需配合 dispatch 调整（例如暴露 helper），只做必要修改并保持现有 sniff 测试。

验收命令：`cd rust/gstore_mod_proxy && cargo test capture::`、`cargo test dispatch::`、`cargo test rules::`、
`cargo test shaper::`、`cargo test sniff::`；`cargo check`。

### R7 host-events — `rust/gstore_host/src/event_bridge.rs`

必须完成：
1. 优化 `EventBridgeInner::push`：
   - 环形缓冲改 `VecDeque`（O(1) 淘汰）并保持容量 100 / 未订阅补发历史语义；
   - 避免每次 push 的双份拷贝：至少将缓冲存储与 sink 发送解耦（可用轻量内部结构/`Arc<[u8]>`
     缓存历史，补发时再构造 `ModuleEvent`），确保 `host_emit_event` 到 Dart 的
     `ModuleEvent` 字段 shape 不变；
   - 避免在持有 sink Mutex 期间执行可能阻塞/重入的 `sink.add(event)`（若 FRB StreamSink 不支持
     克隆/Arc，使用独立有界分发线程+channel 或锁外 take/clone 方案；保持事件顺序与既有测试的
     同步观感：`host_emit_event` 后测试可读 buffer；新增异步投递不得破坏现有测试假设，若会破坏
     则保留同步但缩短临界区并说明）；
   - 增加 dropped/overflow 计数（`AtomicU64`/结构字段）用于可观测性（可提供测试用读取函数），
     并记录超限丢弃日志（避免刷屏用计数/限频）。
2. 保持 `proxy.uid.query` 等 consumed event 不进 ring 的语义（host 调用链不变）；
   `subscribe` 补发历史、`clear_sink`、`push_event`、`last_event_for_tests` 行为兼容现有测试。
3. 补/更新测试：高并发/批量 push 顺序与容量、订阅历史回放、无 sink 时 dropped 计数、
   `uid.query` burst 不挤占 UI 环的现有测试继续通过。

验收命令：`cd rust/gstore_host && cargo test event_bridge`；`cargo check`。

## 3. 执行与验证策略

### 并行波次
- **Wave 1（并行）**：R1-R7 同时实现；各自只改所有权文件，按 §0 接口互相调用。
- **Wave 2（主 Agent 收口）**：
  1. 检查 `git diff` 所有权边界，修复跨任务编译/接口不一致；
  2. `cd rust/gstore_mod_proxy && cargo test` 全量；
  3. `cd rust/gstore_host && cargo test`（至少 event_bridge/相关 + 全量如可行）；
  4. Dart 回归：`bash scripts/ci/dart_analyze_baseline.sh`（应为 0 new）+ 代理/契约相关测试
     （`flutter test --no-pub test/proxy_*test.dart` 等；本次不改 Dart，防止 API.md 解析契约测试回归）；
  5. **4 ABI 合约产物重建（必须，因为改了 lib.rs/capture.rs/dispatch.rs/API.md）**：
     - `GSTORE_MODULES=gstore_mod_proxy ./build_android_rust.sh`（按脚本要求环境/大超时）；
     - 将 `rust/release-modules/<abi>/libgstore_mod_proxy.so` 重新暂存到
       `android/app/src/main/jniLibs/<abi>/libgstore_mod_proxy.so`（4 ABI）；
     - `./generate_modules_manifest.sh rust/release-modules` 更新 `assets/app/modules.json` 等；
     - `scripts/ci/assert_proxy_module_artifacts.sh rust/release-modules` 必须 `PASS`
       （内含 contract fingerprint 守卫）；
     - 若构建环境失败，明确记录阻塞证据，不能把陈旧 .so 当验证通过。

### 依赖矩阵
| Task | 依赖接口 | 可并行对象 |
|---|---|---|
| R1 requests-store | §0 `ok_serialized`(可选调用) / `refresh_active_bytes` / `flush_now`；被 R3/R5 调用 | R2-R7 |
| R2 captures-store | §0 `ok_serialized`(可选调用) / `flush_now`；被 R3 调用 | R1,R3-R7 |
| R3 stats-monitor | 调用 R1/R2 的 `flush_now` | R1,R2 之外全部 |
| R4 lifecycle-cancel | 新增 `lib.rs` helper / `cancel.rs`，被 R5 subscription/nodes 调用 | R1,R2,R3,R5-R7 |
| R5 node-config-conn | 调用 R1 `refresh_active_bytes` + R4 `cancel` | R1-R4,R6,R7 |
| R6 dispatch-capture-rules | 不依赖其他任务（仅内部文件） | 全部 |
| R7 host-events | 不依赖其他任务 | 全部 |

> 编译期若因其他 Agent 尚未完成 §0 接口而报错属正常暂态；最终收口统一解决。不要在等待期间
> 修改他人文件或反复清 target。

## 4. 建议优先级的落地对应

- P0：R4 生命周期/LAN 配置 + R3 stop flush + R1 bytes 修复 + R1/R2/B 锁外 SQLite + R5 配置缓存 + R7 事件桥。
- P1：R5 conn 增量 + R1/R2 环缓冲 + R3 TopK + R2 规则预编译 + R1/R2/B ok_serialized + R6 白名单/嗅探 + R4 cancel。
- P2：R3 current_thread ticker + R4/R6 原子写 + 日志降噪 + R7 dropped 指标 + 各任务回归测试。

## 5. 实施结果（已完成）

- R1-R7 全部落地：
  - R1 `requests.rs`：最终字节修复 + `refresh_active_bytes`/`flush_now`；DB 读写锁外化；
    稳定槽位 `RecordRing` 消除满 cap O(n) reindex；`ok_serialized` 与大响应解析优化。
  - R2 `captures.rs`：`configure_at` 幂等 + `flush_now`；槽位索引与删除优化；DB 锁外化；
    规则 matcher 预编译（glob 无分配、regex 预编译无全局缓存锁）；WS reset 清理。
  - R3 `stats.rs`/`stats_monitor.rs`：TopK/引用排序、去重分配、dirty-domain 持久化、
    `busy_timeout`、锁外 SQLite、current_thread ticker、`stop()` 强制 flush 三 store。
  - R4 `lib.rs`/`mode.rs`/`lan.rs`/`subscription/*`/`cancel.rs`/`API.md`：LAN 补
    `captures::configure`；mode 原子写；实例级 best-effort 取消贯穿 fetch/refresh/refresh_all；
    `ok_serialized`；`uid.result` 日志降噪。
  - R5 `nodes.rs`/`config.rs`/`profile.rs`/`conn.rs`：`GeneratedConfig` 有界缓存 + profile
    generation 失效；`profile.list` payload summary 缓存；`conn::sync_full` 增量元数据复用
    + 活跃字节刷新；`delay_test` 取消接入。
  - R6 `capture.rs`/`dispatch.rs`/`rules.rs`/`shaper.rs`：白名单无逐条分配；capture 关闭且
    DNS 已有映射时跳过基线 sniff；ProviderSlot 锁外匹配 / rules 编译锁外化 + 代次保护；
    shaper 原子写。
  - R7 `event_bridge.rs`：`VecDeque` 历史环 + `Arc<[u8]>` 去双拷贝 + 有界异步分发线程 +
    dropped 计数/限频日志；保持 consumed event 语义。
- 验证结果：
  - `cd rust/gstore_mod_proxy && cargo test` → **583 passed / 0 failed / 4 ignored**；
  - `cd rust/gstore_host && GSTORE_ALLOW_MISSING_MODULE=1 cargo test --lib -- --test-threads=1`
    → **177 passed**；`cargo test --tests -- --test-threads=1`（同 env）→ 全部通过
    （并行全量因既有 dlopen 测试缺少其他模块 .so 导致全局锁 poison，与本轮改动无关）；
  - Dart 回归：`proxy_contract_test` / `proxy_contract_parse_test` / `proxy_module_test`
    → **50 passed**；`dart_analyze_baseline.sh` → **PASS（0 new findings）**；
  - 4 ABI 模块重建：`./build_android_rust.sh --module gstore_mod_proxy` 成功（已先补齐
    rustup android targets），4 ABI `.so` 暂存至 `android/app/src/main/jniLibs/`，
    `generate_modules_manifest.sh` 更新清单；
    `scripts/ci/assert_proxy_module_artifacts.sh rust/release-modules` → **PASS**
    （指纹 `GS_PROXY_CONTRACT_FP=d5f28e507d5d9917`，4 ABI 均一致）。
