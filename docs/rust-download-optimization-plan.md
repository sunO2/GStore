# Rust 下载核心优化计划（P0 前置 + P1/P2 全量）

> 范围：`rust/gstore_mod_download`、`rust/gstore_core/src/download`、`rust/gstore_host/src/download_host.rs` 以及必要的宿主集成。
> 原则：先收敛状态与文件一致性（P0 与 P1/P2 强耦合，必须同轮处理），再消除高频路径性能热点，最后补齐健壮性与契约细节；每一组改动补回归测试，最终统一跑 `cargo test` / `cargo check`。

## 目标

1. **正确性**
   - 原子化任务状态迁移，引入 run generation / cancel token，消除取消复活、暂停丢失、并发超限、双 writer、restart/replace/remove 竞态。
   - 统一 DB 分段、磁盘 `.part*`、`server_meta` 三者的清理/恢复语义；修复 Replace/Retry/Restart/ServerChanged/Checksum 的脏分段问题。
   - 启动时恢复的 `Queued` 任务能立即被调度；重启后请求头不丢。
   - 修复未知总长、零字节文件、Range 200/206 校验、响应体错误分类、真正全局限速与可取消等待。
2. **性能**
   - DB/文件阻塞操作移出 Tokio async worker；复用共享 `reqwest::Client`；进度持久化节流与分段增量 upsert；`stats/list` SQL 化、去 N+1；探测减少 RTT；磁盘峰值预检/合并 buffer 复用；连接数硬上限。
   - 宿主对账减少 FFI 往返/事务次数，处理核心投影分段与失败信息。
3. **健壮性 / 契约**
   - 迁移事务化、SQLite `busy_timeout`、panic hook `Once`、锁 poisoning、配置解析严格化、连接数上限、失败分类/重试语义、投影字段完整性、依赖/构建微调等。

## 文件所有权与并行分工

### Agent A：传输引擎 `rust/gstore_mod_download/src/engine.rs`（独占）
- 新增 `SharedRateLimiter`（实例级共享令牌桶）并提供：
  - `SharedRateLimiter::new(limit_bps: Option<u64>) -> Self`
  - `set_limit(&self, limit_bps: Option<u64>)`
  - `async fn wait(&self, bytes: u64, cancel: &AtomicBool) -> bool`（返回 false 表示取消）
- `DownloadParams` 新增 `pub shared_limiter: Option<Arc<SharedRateLimiter>>`（保留 `speed_limit_bps` 兼容），`Default` 为 `None`。
- 全局限速接入：有 `shared_limiter` 时用它，否则按 `speed_limit_bps` 构建任务内限速器；限速等待可被取消。
- 探测优化：优先 `Range: bytes=0-0` 获取 total/ETag/Last-Modified/206，必要时 HEAD/普通 GET 回退；保留对 200+1 字节非标准 CDN 的兼容；明确 `Accept-Encoding: identity`（若可行）。
- 零字节文件成功处理；未知总长按实际写入字节数收尾，不伪造 1 字节分段。
- 分段响应严格校验 `Content-Range` 的 start/end/total；`start > 0` 或分段场景收到 200 视为协议/服务端变更错误，不写入；写入不得超过段长。
- 响应体读取错误分类：`is_body`/source 链 → 可重试的 `Connect`/`Timeout`，不再落入不可重试 `Unknown`。
- 取消响应：读 chunk、重试退避、限速 sleep 全部 `select!`/可取消，避免最长 30s 延迟。
- 磁盘预检：峰值按 `2 * total` 左右预留并覆盖父目录不存在时向上找存在祖先；`checked_add` 防溢出；合理的最大长度保护。
- `finalize` 复用单块 buffer；保持原子 rename 与 sha256 校验。
- 更新/新增 engine 单测：零字节、未知总长、Content-Range 校验、200 拒绝、body 错误可重试、取消及时、全局限速行为等。

### Agent B：调度与状态机 `rust/gstore_mod_download/src/scheduler.rs`（独占）
- 状态机原子化：所有迁移使用条件 UPDATE + `rows_affected` 校验；引入 run generation/token，`cancels` 不被旧 run 覆盖。
- 修复取消/暂停/恢复/重试/重启/替换/删除竞态；终态不可被 `cancel` 覆盖；活动任务变更前等待/失效旧 run；取消不提前释放额度导致超并发。
- `start()` 启动后立即执行一轮调度（恢复的 `Queued` 任务不等 notify）。
- `run_task` 优先使用 DB `task.headers`，修复重启后 Header 丢失；per-task connections 做上限 clamp。
- Replace/Retry/Restart/Remove 统一清理 `.part*`/`.merge`/分段/`server_meta`；`ServerChanged`/`Checksum` 失败后重试语义正确，不再死循环或复用坏分段。
- 实例级共享 `reqwest::Client`；`SchedulerConfig` 更新时同步更新共享限速器上限。
- 进度出口节流：DB 写入按时间/变化节流（约 500ms~1s），无变化不发事件/不写库；分段持久化只在变化时通过 `store::save_segments`（store 内部做增量）。
- 补回归测试：取消/暂停/恢复竞态、启动恢复 Queued、重启 Header、Replace/Retry/ServerChanged/Checksum 分段清理、全局限速配置等。
- 使用 Agent A 约定的 `engine::SharedRateLimiter` 与 `DownloadParams.shared_limiter`。

### Agent C：持久化层 `rust/gstore_mod_download/src/store.rs`（独占）
- `open()`：`busy_timeout`、`wal_autocheckpoint`，pragma 失败显式处理/记录，不静默吞错。
- `migrate()`：整体事务包裹并同步更新 `user_version`，修复中途失败后的半迁移状态；检查/保持 v1→v4 顺序正确。
- `upsert_task()`：UPDATE 补全 `app_id/version/file_name/created_at` 等字段，合并 v4 列写入，减少语句数。
- `save_segments()`：从全量 DELETE+INSERT 改为事务内增量 diff（更新变化行、删除消失行、插入新行），避免每 100ms 重写整表。
- `list_tasks()`：status 过滤下推 SQL；分段批量加载（单次 IN 查询或按需加载）消除 N+1。
- 新增 `pub struct StatusCounts { queued, connecting, downloading, paused, completed, failed, cancelled }` 与 `pub fn status_counts(conn: &SharedConn) -> Result<StatusCounts, String>`，供 `lib.rs` 的 `download.stats` 使用。
- 热路径 SQL 使用 `prepare_cached` 或等价优化。
- 更新/新增 store 单测：迁移事务、增量分段、list 过滤、status_counts。

### Agent D：入口/配置/模型 + 核心投影/宿主 `lib.rs`、`config/model.rs`、`model.rs`、`gstore_core/src/download/port.rs`、`gstore_host/src/download_host.rs`
- `lib.rs`：
  - `download.stats` 改用 `store::status_counts`，不再全量加载任务/分段；`active` 语义修正（仅 connecting/downloading，queued 单列）。
  - `download.list` / `download.config` 非法 JSON 返回 `INVALID_ARGUMENT`，不再静默 `unwrap_or_default`。
  - `download.config` 对 `connections/max_concurrent` 做硬上限（与 schema 对齐，如 connections 1..=16）。
  - `install_panic_hook` 改为 `Once` 初始化，移除每次 C ABI 调用重复 `set_var`/分配 hook。
  - 关键锁统一处理 poisoning（若涉及）。
  - 明确 `network.proxy_url` 不生效的日志/统计语义（避免 `proxyConfigured` 误导，视兼容性保留字段但说明或仅真实可应用时置真）。
- `config/model.rs`：`parse_default_connections` 加合理上限（1..=16）；与 `download.config` 上限一致；保持 registry 默认值测试。
- `model.rs`：修正 `FailKind::is_retryable` 与引擎/调度实际语义一致（或注释明确任务级不自动重试），确保测试通过。
- `gstore_core/src/download/port.rs`：
  - `reconcile` 只对非终态/必要的行对账；优先用一次 `download.list` 批量获取（bridge 不支持时保持回退/兼容测试），并对核心行做变更比较，未变化不开事务。
  - 修复 `segments_json = COALESCE(...)` 导致重下/清空后旧分段清不掉的问题（显式区分空分段与未提供）。
  - `TaskRecord`/`from_module_value` 补齐 `error`、`fail_kind`、`retries` 等可用信息的投影（按核心 schema 现有列）。
- `gstore_host/src/download_host.rs`：减少无用 reconcile 重复事务/日志，保持 `refresh_and_list` 行为与测试契约；如改动 `watch_all` 需保持向后兼容。
- 更新/新增对应单测。

### Agent E（主 agent 集成/验收）
- 汇总并解决接口衔接（`DownloadParams.shared_limiter`、`store::status_counts` 等）。
- 处理跨模块小项：`reqwest`/`tokio` feature 裁剪评估、`collect` 其它 P2 小项、文档更新。
- 运行 `cargo test`（`gstore_mod_download` 及核心/宿主相关 crate）、`cargo check`；修复编译/测试问题。
- 静态检查：`dart analyze lib/` 不涉及本轮 Rust 改动，但确保未破坏现有 Dart 接口；检查 git diff 只包含本轮 Rust 相关文件。

## 验收标准

- `rust/gstore_mod_download` 全部单测通过，且新增针对上述缺陷的回归测试。
- `rust/gstore_core` 下载相关测试通过；`rust/gstore_host` 下载相关测试通过（可按环境跳过无法构建项并说明）。
- 无新增 `unwrap` 级联/忙等/高频全表重写路径；`download.stats`/`list` 不再全量加载分段。
- 代码风格遵循仓库现有写法，无无关 Dart/其它模块改动。

## 执行结果（2026-12-18）

已完成并回归：

- **引擎**：共享实例级限速器、单 RTT 探测与非标准 CDN 兼容、零字节/未知总长、`Content-Range` 严格校验与不当 200 拒绝、响应体错误可重试分类、可取消读取/退避/限速、2x 磁盘峰值与祖先目录预检、`finalize` buffer 复用。
- **调度**：原子条件状态迁移、run generation/cancel token、竞态与旧 run 抑制、启动立即调度、DB Header 恢复、统一临时文件/分段清理、共享 Client、500ms 进度节流、阻塞 DB/文件操作移出 Tokio worker（`spawn_blocking` / `block_in_place`）。
- **持久化**：WAL pragma/busy_timeout/autocheckpoint、事务化迁移与半迁移修复、增量分段 diff、SQL 过滤与批量分段加载、`prepare_cached`、`status_counts` 聚合。
- **入口/配置/投影**：`stats` 走 SQL 聚合、非法参数显式报错、配置/连接硬上限、panic hook `Once`、核心投影去重与批量对账、空分段可清除、失败/重试/元数据字段投影、resync 空分段差异同步。
- **依赖**：`tokio` 由 `full` 收敛到实际使用 features。

验证命令结果：

- `rust/gstore_mod_download`: `cargo test --lib` **118 passed / 0 failed**；`cargo check --all-targets` 通过且无新增 warning。
- `rust/gstore_core`: `cargo test --lib` **163 passed / 0 failed**；`download_resync` / `download_legacy_parity` 集成测试通过。
- `rust/gstore_host`: `download_api` 8、`download_host_bridge` 4、`core_writes` 7 全部通过；`--lib` 170 通过，剩余 8 项为环境缺失 `gstore_mod_*.so` 的既有前置条件失败（与本次改动无关）。
- `git diff --check -- rust` 无格式问题。

保留说明：

- `download.proxy_url` 仍仅观测不应用，`download.stats` 以 `proxyApplied: false` 明确表达；VPN `protect_fd` 仍需后续单独接入传输栈（当前未改变既有行为）。
- `opt-level = "z"` 暂保持不变，SHA256/合并热点如有实测瓶颈可后续单独评估 profile 调优。
- 旧 run 被取代时同步等待上限 5 秒；超时后通过 `superseded` 禁止其回写 DB/事件，极端情况下底层 socket/文件写入可能短暂滞后。
