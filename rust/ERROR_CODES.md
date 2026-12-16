# 错误码总表（协议层）

> 权威定义：`rust/gstore_contract/src/error.rs`（`StatusCode` + `ERR_*` 常量）。
> 本文件为决策 #6 要求的随代码同步文档；**以代码为准**。

## 状态码（信封 `EnvelopeResponse.status`，仿 HTTP 语义）

| status | StatusCode | 语义 |
|---|---|---|
| 200 | `Ok` | 成功 |
| 201 | `Created` | 已创建 |
| 301 | `ModuleNotLoaded` | 模块未加载（客户端应触发加载，非错误） |
| 302 | `InstanceExpired` | 实例已失效 |
| 400 | `BadRequest` | 请求不可解析（信封解码失败等） |
| 404 | `ModuleNotFound` | 模块不存在 |
| 405 | `MethodNotFound` | 域内方法不存在 |
| 410 | `InstanceNotFound` | 实例不存在 |
| 422 | `InvalidArgument` | 参数非法 |
| 426 | `VersionMismatch` | 版本不匹配（ABI/功能版本降级被拒） |
| 499 | `Aborted` | 主动取消 |
| 500 | `InternalError` | 模块内部错误 |
| 5001 | `PanicCaught` | 模块 panic 被 `catch_unwind` 捕获 |
| 507 | `ResourceExhausted` | 资源耗尽 |
| 504 | `Timeout` | 调用超时 |

## 错误码（`error_code` 字段）

协议层（宿主兜底，所有模块通用）：

| code | 常量 | 通常 status |
|---|---|---|
| `MODULE_NOT_FOUND` | `ERR_MODULE_NOT_FOUND` | 404 |
| `METHOD_NOT_FOUND` | `ERR_METHOD_NOT_FOUND` | 405 |
| `INSTANCE_NOT_FOUND` | `ERR_INSTANCE_NOT_FOUND` | 410 |
| `BAD_REQUEST` | `ERR_BAD_REQUEST` | 400 |
| `INVALID_ARGUMENT` | `ERR_INVALID_ARGUMENT` | 422 |
| `VERSION_MISMATCH` | `ERR_VERSION_MISMATCH` | 426 |
| `INTERNAL_ERROR` | `ERR_INTERNAL` | 500 |
| `PANIC_CAUGHT` | `ERR_PANIC_CAUGHT` | 5001 |
| `CANCELLED` | `ERR_CANCELLED` | 499 |

域层（模块自填，建议 `模块名_` 前缀，避免与协议层冲突）。

| code | 模块 | 通常 status | 含义 |
|---|---|---|---|
| `PROXY_TUN_FD_INVALID` | proxy | 422 | TUN fd 非法（<0 / 已关闭 / `dup` 失败）或 `core.start` 时无可用 fd（Todo 6） |
| `PROXY_NO_INBOUND` | proxy | 422 | 选择 `lanProxy` 运行模式但 LAN 监听未启用（`lan.get().enabled==false`）。**在拆除当前模式之前**校验，返回结构化错误而非静默 no-op（Todo 29） |
| `PROXY_MODE_INVALID` | proxy | 422 | `core.set_mode`/`core.start`/`core.restart` 收到未知 `mode` 字符串（仅接受 `off`/`vpn`/`lanProxy`；缺字段或非 JSON 载荷按历史兼容默认 `vpn`）（Todo 29） |
| `PROXY_LAN_CONFIG_INVALID` | proxy | 422 | `lan.set` 载荷非法（`bindAddress`/`allowedIps` CIDR/`port` 非法，或 `auth.user`/`auth.pass` 为空），或 LAN 监听绑定失败（Todo 28） |
| `PROXY_LAN_DISABLED` | proxy | 422 | 在 LAN 未启用时请求 LAN 能力（Todo 28）。`gstore_contract::StatusCode` 无 409 变体，沿用本模块 422 域错误约定 |
| `PROXY_LAN_NO_AUTH` | proxy | —（行内 warning） | LAN 监听已启用但未配置 `auth`：`proxy.state` 事件与 `lan.*` 响应的 `warning` 字段回传（Todo 28） |
| `PROXY_SHAPER_CONFIG_INVALID` | proxy | 422 | `net.shaper.set` 载荷非法：非 JSON 对象、未知字段、字段越界（如 `rateBps` 非 `0` 且不在 `[1000, 1000000000]`、`reorderGap>255`）或跨字段冲突（`order=reorder` 且 `reorderPct>0` 且 `rateBps==0`）；校验失败时**不改动**内存/磁盘上的既有配置（Todo 15） |
| `PROXY_PROTECT_FAILED` | proxy | 500 | 宿主 `protect_fd(fd)` 返回非 0：拒绝使用未受保护的出站 socket（Todo 7） |
| `PROXY_DNS_CONFIG_INVALID` | proxy | 422 | DNS 配置非法（nameserver/DoH/DoT URL 解析失败、fake-ip range 非法、空 nameserver 列表）（Todo 8） |
| `PROXY_DNS_BOOTSTRAP_FAILED` | proxy | 500 | DNS bootstrap/加密上游构建失败；`default-nameserver` 非明文时为 422（Todo 8） |
| `PROXY_DNS_TIMEOUT` | proxy | 504 | DNS 查询无应答（上游不可达 / 无 fallback），已写入失败日志记录（Todo 8） |
| `PROXY_RULE_INVALID` | proxy | 422 | 规则行解析失败（未知类型/缺列/非法 CIDR）或整个 Clash 配置/`rules.reload` 载荷不可解析；报告会点名具体 `line`，其余规则仍加载。仅整配置不可解析时作为顶层 422，单行失败在 `rules.get.errors[]` 内回报（Todo 9） |
| `PROXY_RULE_PROVIDER_FAILED` | proxy | —（行内） | `rule-providers` 加载失败；该 provider 对应的 `RULE-SET` 规则保持空集（不匹配），`rules.get` 的 `providers[].code` 回报（Todo 9） |
| `PROXY_GEO_UNAVAILABLE` | proxy | —（行内） | `GEOIP`/`GEOSITE`/`IP-ASN` 规则所需地理库未就绪（缺失/下载中/校验失败）；该行记入 `rules.get` 的 `errors[]`，其余规则仍加载（Todo 9） |
| `PROXY_NODE_NOT_FOUND` | proxy | 404 | `node.select`/`node.delay_test` 指定的 group 不存在，或 node 不在该 group 内（Todo 10）；亦可能来自构建期级联丢弃（见下方注记） |
| `PROXY_GROUP_NOT_SELECTABLE` | proxy | 422 | 目标不是可选择的 group（selector/url-test/fallback）：叶子节点、load-balance、relay 均无 `ProxySelection`（Todo 10） |
| `PROXY_NOT_CONFIGURED` | proxy | 409 | engine/tunnel 未运行即调用 `node.*`/`conn.list`（Todo 10）；`core.start` 前需先由 Todo 13 注入 proxies 并启动 TUN |
| `PROXY_SUB_URL_INVALID` | proxy | 422 | 订阅 URL 非法：非 `http(s)` scheme（`file://`/`ftp://` 等）、URL 不可解析或无 host（Todo 11） |
| `PROXY_SUB_SSRF_BLOCKED` | proxy | 422 | 用户提供的订阅 URL 指向 loopback/private/link-local/CGNAT 地址（SSRF 守卫；每一跳重定向都会复检）（Todo 11） |
| `PROXY_SUB_FETCH_FAILED` | proxy | 500 | 订阅抓取失败：连接/读取/TLS 错误、非 2xx、重定向缺 `Location`、重定向超限，或 `Content-Encoding` 非 `identity`（Todo 11） |
| `PROXY_SUB_TOO_LARGE` | proxy | 507 | 订阅 body/text/link 超过硬上限，或声明 `Content-Length` 超上限，或节点数超限（Todo 11） |
| `PROXY_SUB_FORMAT_UNKNOWN` | proxy | 422 | 内容既非 Clash YAML、也非 base64 URI 列表或明文 URI 列表（Todo 11） |
| `PROXY_SUB_PARSE_FAILED` | proxy | 422 | 已识别格式解析失败（YAML 畸形、body 非 UTF-8）（Todo 11） |
| `PROXY_SUB_NODE_INVALID` | proxy | 422 | 分享链接畸形或缺必填字段（server/port/密钥，外部 SIP003 `plugin`）（Todo 11） |
| `PROXY_SUB_SCHEME_UNSUPPORTED` | proxy | 422 | 分享链接 scheme 不在支持集合（`ss`/`ss2022`/`vmess`/`vless`/`trojan`/`hysteria2`）（Todo 11） |
| `PROXY_SUB_NO_NODES` | proxy | 422 | 解析成功但无可导入节点（Todo 11） |
| `PROXY_PROFILE_NOT_FOUND` | proxy | 404 | `profile.get/update/delete/refresh` 指定的 profile id 不存在（Todo 12） |
| `PROXY_PROFILE_INVALID` | proxy | 422 | profile 存储请求非法：缺 `profile`、profile 名为空/无节点、id 非 `[A-Za-z0-9_-]{1,64}`、显式 id 重复、`refresh.state` 非 `requested\|done\|failed`（Todo 12） |
| `PROXY_PROFILE_NOT_REFRESHABLE` | proxy | 422 | 对非 URL 来源（text/link）的 profile 调用 `profile.refresh`（Todo 12） |
| `PROXY_PROFILE_REFRESH_BACKOFF` | proxy | 507 | 非 force 的 `profile.refresh` 落在失败退避窗口内（30s→6h 指数退避，封顶 6h）；`force:true` 可绕过（Todo 14） |
| `PROXY_PROFILE_SCHEMA_UNSUPPORTED` | proxy | 422 | 磁盘上的 profile schema 版本高于当前模块支持版本（拒读，避免旧模块截断新数据）（Todo 12） |
| `PROXY_PROFILE_TOO_LARGE` | proxy | 507 | profile/index 载荷超硬上限、profile 数超 4096、单 profile 节点数超 4096（Todo 12） |
| `PROXY_PROFILE_STORE_FAILED` | proxy | 500 | profile 存储 I/O / 原子写（temp+fsync+rename）失败（Todo 12） |
| `PROXY_PROFILE_CORRUPT` | proxy | —（`list` 行内 warning）/ 500（`get`） | 单个 payload/index 文件不可解析；`profile.list` 跳过该文件并回报结构化 warning，`profile.get` 返回 500（Todo 12） |
| `PROXY_PROFILE_MISSING` | proxy | —（`list` 行内 warning） | index 引用的 payload 文件已不存在；`profile.list` 回报结构化 warning（Todo 12） |
| `PROXY_CONFIG_PROFILE_REQUIRED` | proxy | 422 | `config.generate`/`profile.export_clash` 时既无 `profileId` 也无已存储 profile（或实例 `data_dir` 为空）（Todo 13） |
| `PROXY_CONFIG_INVALID` | proxy | 422 | 配置 overlay 非法（如 `mtu` 低于 1280）或生成的文档解析失败（Todo 13） |
| `PROXY_CONFIG_NODE_UNSUPPORTED` | proxy | —（行内 warning） | 规范模型中的节点类型无法由当前启用的协议集重建/构建；该节点仍写入 YAML，但在 registry 构建时被跳过，不中断启动（Todo 13） |
| `PROXY_LOG_LEVEL_INVALID` | proxy | 422 | `log.set_level` / `log.get` 指定了未知日志级别（应为 `debug`\|`info`\|`warn`\|`error`）（Todo 15） |
| `PROXY_STATS_SORT_INVALID` | proxy | 422 | `stats.domain.get` 指定了未知排序键（应为 `bytes`\|`connections`\|`lastSeen`\|`domain`）（Todo 16） |
| `PROXY_REQUEST_EXPORT_TOO_LARGE` | proxy | 507 | `requests.export` 单个导出的总字节数（CSV + JSON）超过硬上限 `REQUEST_EXPORT_MAX_BYTES`（64 MiB）；**在写任何文件之前**拒绝，绝不留下半写文件（Todo 10） |
| `PROXY_REQUEST_EXPORT_FILTER_INVALID` | proxy | 422 | `requests.export` 的 `filter` 不是合法的 `RequestFilter` 对象（非对象或字段类型错误，如 `uid` 非数字）（Todo 10） |
| `PROXY_REQUEST_CURSOR_INVALID` | proxy | 422 | `requests.get` 的 `cursor` 存在但非非负整数（Todo 10） |
| `PROXY_CONN_NOT_FOUND` | proxy | 404 | `conn.close`/`conn.detail` 收到本模块从未跟踪过的连接 id（既不在活动表，也不在「最近关闭」墓碑内）（Todo 17） |
| `PROXY_LOGBOOK_QUERY_INVALID` | proxy | 422 | `logbook.get` 的 `level`/查询参数非法（level 仅接受 `info`/`warning`/`error`） |
| `PROXY_LEDGER_QUERY_INVALID` | proxy | 422 | `stats.ledger.get` 日期非法（非 `YYYY-MM-DD`）、`from > to` 或区间超过 731 天 |
| `PROXY_CLASH_API_FAILED` | proxy | 500 | `diagnostics.clash_api.start` 无法绑定 `127.0.0.1:<port>` 或无法启动其 runtime/线程（Todo 18） |
| `PROXY_DATAPLANE_DEAD` | proxy | —（supervisor 事件） | TUN 数据面 worker（reader/egress/ingress）在隧道存活时意外结束或 panic：以结构化 `proxy.state` 的 `error.code` 上报**原始**原因并触发有界退避重启；预算耗尽后置为 `dataplane_failed`（Todo 24） |

> **`PROXY_NODE_NOT_FOUND` 的构建期级联与引擎对齐。** 除上表的直接原因外，该 404 还可能在
> registry 构建阶段产生：当某声明的 proxy-group 依赖的兄弟 group 无法构建（例如节点类型
> 不受支持）时，依赖它的 group 会一并被丢弃，`node.select` 因此报 `group not found` ——
> 这是**构建期级联**，不是客户端请求错误。此外，运行中的引擎在 `profile.refresh` 或切换
> 订阅后可能持有**过期 registry**；当 UI 展示的 profile 含某 group 而活动引擎没有时，节点
> 选择会触发一次 `config.apply` 重放当前 profile 以对齐活动引擎，**无需手动重连**（引擎
> 停止时的离线选择不受影响）。构建结果见诊断日志
> `proxy: registry groups built=[...] missing=[...]`：`built` 列出成功进入 registry 的声明
> group，`missing` 列出被丢弃者，即上述 404 的潜在来源。

## 跨 ABI 错误透传

C ABI `call` 返回 `ABI_ERR_DETAIL (-8)` 时，模块在 out 缓冲写入
`ModuleError::to_payload()` 的 JSON（`{status, code, message}`），宿主
`DlModuleAdapter` 据此还原为完整错误。**未实现该约定的旧模块返回通用 `-1`，
宿主回退为 `INTERNAL_ERROR`。** 这使得 404/405/422 等域错误不再在 ABI 边界塌成 500。

## ABI 返回码（模块 `extern "C"` 返回）

| code | 常量 | 含义 |
|---|---|---|
| 0 | `ABI_OK` | 成功 |
| -1 | `ABI_ERR_NULL` | 空指针参数 |
| -2 | `ABI_ERR_ABI_MISMATCH` | ABI 版本不兼容（握手/加载被拒） |
| -3 | `ABI_ERR_ALREADY` | 已存在 |
| -4 | `ABI_ERR_NO_INSTANCE` | 实例不存在 |
| -5 | `ABI_ERR_NO_METHOD` | 方法不存在 |
| -6 | `ABI_ERR_PANIC` | 模块 panic 被捕获 |
| -7 | `ABI_ERR_INTERNAL` | 内部错误 |
| -8 | `ABI_ERR_DETAIL` | 错误明细在 out 缓冲（见上） |

## MITM 上游重发起（Todo 7，`proxy-http-capture.md`）

| code | 模块 | 通常 status | 含义 |
|---|---|---|---|
| `PROXY_CAPTURE_UPSTREAM_FAILED` | proxy | —（数据面 HTTP 502） | MITM 解密后的请求经 tunnel outbound 重发起失败：`resolve_proxy_lazy` → `dial_tcp`（经 rules/protect seam）拨号失败，或上游 TLS 握手失败；捕获层返回 502 风格响应，不 panic。`skipCertVerify` 默认严验（Todo 7） |


> **域层并发追加区。** 后续各原子提交（Wave 3）在此追加各自新增的域层错误码行，
> 均不重写上文的既有错误码表。

| code | 模块 | 通常 status | 含义 |
|---|---|---|---|
| `PROXY_CAPTURE_CONFIG_INVALID` | proxy | 422 | `capture.config.set` 载荷非法：非 JSON 对象、未知字段、`tlsPorts` 含 `0` 或为空、`maxBodyBytes` 越界（不在 `[1, 1048576]`）；校验失败时**不改动**内存或磁盘上的既有配置（Todo 10） |
| `PROXY_CAPTURE_CA_FAILED` | proxy | 422 / 500 | `capture.ca.generate` 载荷非法（`regenerate` 非 bool、非对象、未知字段 → 422），或 CA 生成/读取/重置失败（`rcgen` 签发 / I/O → 500）；`capture.ca.get` 未生成**不是**错误（`generated:false`），`reset` 无 CA 时 `cleared:false`（Todo 11） |
| `PROXY_CAPTURE_NOT_FOUND` | proxy | 404 | `captures.detail` 请求的 `recordId` 不在保留窗口（环 / 待刷盘队列 / SQLite 表）中（Todo 12） |
| `PROXY_CAPTURE_CURSOR_INVALID` | proxy | 422 | `captures.get` 的 `cursor` 存在但非非负整数（Todo 12） |
| `PROXY_CAPTURE_STORE_FAILED` | proxy | 500 | captures 持久层读/写失败（SQLite）；内存摘要环保持不变、不回滚（Todo 12） |
| `PROXY_CAPTURE_BODY_TOO_LARGE` | proxy | 507 | `captures.detail` 请求的 Body 超过读盘上限（`CAPTURE_BODY_MAX_BYTES`）的防御性守卫（Todo 12） |
| `PROXY_CAPTURE_RULE_INVALID` | proxy | 422 | `capture.rules.set` 载荷非法：`url` 非绝对 `http(s)` URL、`kind` 非 `replace`/`local`、`id` 不符 `[A-Za-z0-9_-]{1,64}` 或未知字段；校验失败时**不改动**内存/磁盘上的规则表（Todo 14） |
| `PROXY_CAPTURE_RULE_LIMIT` | proxy | 507 | `capture.rules.set` 新增规则会使规则表超过 `CAPTURE_RULE_CAP`（128），或单条规则序列化超过 `CAPTURE_RULE_ENTRY_MAX_BYTES`（2048）；被拒的 `set` 绝不落盘（Todo 14） |
| `PROXY_CAPTURE_BREAKPOINT_NOT_IMPLEMENTED` | proxy | 500 | `captures.breakpoint.*` 为**冻结契约草图**（Todo 34）：线缆形状已冻结，但 MITM 暂停/恢复数据面路径本期未实现，故每个断点方法都返回此码。默认关，流量不受影响（Todo 34） |

## 核心域（`gstore_core`，Wave 04）

`gstore_core` 是数据服务：**事实进、决策出**，不经过模块信封（见
[`ARCHITECTURE.md`](./ARCHITECTURE.md) §0 与 [`docs/adr/0001-core-boundary.md`](./docs/adr/0001-core-boundary.md)）。
因此下表的错误以 `gstore_core::Error` 变体携带稳定 `code` 字符串的形式跨越 FRB
（宿主 `core_err` 渲染为 `"<error.code()>: <message>"`），不会塌缩成 500。

| code | 模块 | 通常 Error 变体 | 含义 |
|---|---|---|---|
| `CORE_E_FACTS_MISSING` | core | `Unsupported` | 前端从未推送过平台事实（`platform_facts` 表无行）：更新判定无法开始，整批中止（`UpdateService`）。前端应在 `CoreBootstrap.start()` 里 `pushPlatformFacts` 后再调用更新检查 |
| `CORE_E_INVENTORY_STALE` | core | `Conflict`（push）/ `Unsupported`（判定时） | 两处语义：`InventoryStore::push` 收到同一 `source_id` 的 `seq < stored_seq` → `Conflict`，消息即该常量；更新判定时库存龄期超过 `UpdateRules.max_inventory_age_secs` → `Unsupported`（`force` 可绕过）。批量检查里单个应用的库存缺失/过期**只**把该应用标为 skipped（`inventory_missing` / `inventory_stale`），不整体中止 |
| `CORE_E_RULES_INVALID` | core | `InvalidArgument` | `setInstallRules` / `setUpdateRules` 载荷的版本、JSON 或枚举值非法（消息以 `CORE_E_RULES_INVALID: ` 开头）；被拒的写入不改变已有规则 |
| `CORE_E_INSTALL_SESSION` | core | `NotFound` | `InstallService::on_result` 收到未知 `session_id`（宿主 `bridge.rs` 会再补一次 `CORE_E_INSTALL_SESSION:` 前缀）；前端应经 `pendingRequests()` 重新对账后重报 |
| `CORE_E_DOWNLOAD_RESYNC_CONFLICT` | core | `PortError::ResyncConflict` | 三路下载 resync 发现身份冲突：同一 `(app_id, version, file_name)` 的既有 `dedup_key` 不一致，或核心行带有模块库中不存在的 `module_task_id` 且状态非终态（`completed`/`cancelled`/`removed`/`failed`）。`apply=true` 时也**零写入**（不建快照、不改核心/模块库） |
| `CORE_E_DOWNLOAD_RESYNC_DB` | core | `PortError::Db` | resync 读取/写入数据库失败：模块库或 Floor 库存在但不可读（非 SQLite、缺 `download_task`、截断）、快照 `VACUUM INTO` 失败，或应用事务失败（事务回滚，已建快照保留） |
| `CORE_E_DOWNLOAD_RESYNC_INTERNAL` | core | `PortError::Module`/`UnknownTask`/`NeedsRestart` | resync 不会经模块桥；出现这些变体说明内部契约被破坏，按内部错误处理 |
| `CORE_E_DOWNLOAD_MODULE_UNAVAILABLE` | core / host（`bridge.rs::download_err`） | `PortError::Module`（`download-module-unavailable: ` 标记） | 下载模块未挂载或不可用（未打包、ABI 不符、实例创建失败）：宿主 `HostDownloadPort` 取不到 `download` 模块时写入标记，`download_err` 剥离标记后改写成该码；Dart 侧映射为 `DownloadModuleUnavailableException`。这是**类型化失败**，不存在 Dart 回落：调用方应提示重试或重装，而不是切回旧内核 |
| `CORE_E_INSTALL_NOT_FOUND` | host（`bridge.rs::install_err`） | `CoreError::NotFound` | 安装域找不到任务或镜像行（未知 `module_task_id`，或按 `dest_path` 查不到核心下载行）；非 `CORE_E_INSTALL_SESSION` 的 `NotFound` 都映射到该码。`installTask` 自 Wave 6B 起只走 core，无 legacy 分支；调用方应重新枚举/对账后再重试 |
| `CORE_E_SNAPSHOT_DISK` | core（`db.rs`） | `DbError`（`SNAPSHOT_DISK` 前缀） | 快照恢复预检失败：目标盘剩余空间不足 `2 ×` 快照大小，或 `stat` 剩余空间失败。在任何写入前拒绝，live DB 保持不变；释放空间后重试即可 |
| `CORE_E_SNAPSHOT_BACKUP` | core（`db.rs`） | `DbError`（`SNAPSHOT_BACKUP` 前缀） | 恢复前 live DB 备份失败（创建 `migration/backups`、取时钟或 `VACUUM INTO` 失败）。失败时不产生备份也不触碰 live DB；修复目录/磁盘后重试 |
| `CORE_E_NOT_INITIALIZED` | host（`bridge.rs`，`const CORE_E_NOT_INITIALIZED`） | —（`Result<_, String>` 的 `Err`） | `CoreApi.init()` 尚未调用（路径/DB 锁中毒也复用同一码）：任何依赖 `paths`/`db` 的宿主 API 在 `init` 前调用都返回 `CORE_E_NOT_INITIALIZED: CoreApi.init() has not been called`。**fatal**：调用方必须先 `init()`；宿主经 FRB 原样透出该字符串 |
| `CORE_E_IMPORT_MIGRATION` | host（`bridge.rs::import_migration_file`） | —（`Result<_, String>` 的 `Err`） | 旧数据迁移导入失败：`pack` / `added_apps_db` / `catalog_db` / `channel_db` / `channel_env` / `fdroid_sources` 各分支的打开、解析或写入错误（消息以 `CORE_E_IMPORT_MIGRATION: ` 开头）。**fatal**：导入失败时旧文档保留、`core_writes` 不被 arm，可修复后重试 |
| `CORE_E_WRITE_BLOCKED` | core（`migration.rs::ensure_legacy_write_allowed`） | `DbError`（`CORE_E_WRITE_BLOCKED:` 前缀） | 某域已被 core 写入（`core_writes` 表存在该域标记）后，旧 Dart 写入被 **fail-closed** 拒绝；消息为 `CORE_E_WRITE_BLOCKED: <domain>`。Dart `LegacyWriteGuard` 探测该标记后抛 `LegacyWriteBlocked`；后台写入（安装后、备份恢复）改为类型化 `CoreWriteBlockedWarning`（**surfaced-as-typed-warning**，不逃逸为裸异常） |

## Dart 侧守卫（DART-SIDE GUARD，**非** Rust 核心发出）

以下常量**不由 `gstore_core` 发出**，而是由 Dart 前端在调用核心之前产生。它们沿用共享错误码的
`CORE_E_` 前缀约定（便于 UI 用同一套 `startsWith('CORE_E_')` 逻辑识别并展示），但它们从未出现在
任何 Rust `Error` 变体或 FRB 错误消息里；在 Rust 源码中 grep 不到。

| code | 产生位置 | 触发条件 | 含义 |
|---|---|---|---|
| `CORE_E_UPDATE_CUTOVER_ORDER` | Dart `lib/core/update/update_report.dart`（`CoreUpdateException.cutoverOrder`），由 `lib/core/update/update_facade.dart` 的 `_assertCutoverOrder` 抛出 | 顺序守卫的两个触发条件：(1) `catalog` 尚未权威（`CoreFlags.catalog == false`）→ 抛本码；(2) `CoreBootstrap` 尚未就绪（未推送平台事实 + 库存，`CoreBootstrap.ready == false`）→ 同一守卫函数抛 `CORE_E_FACTS_MISSING`（见上表） | `update` 在 `catalog` 权威之前、或在 bootstrap 完成之前被翻转时拒绝执行。这是 plan 强制的 cutover 顺序守卫（catalog → update），不是核心返回的运行时错误；Dart 侧保证不会静默回落到 legacy 引擎 |
| `CORE_E_CHANNEL_LEGACY_DISABLED` | Dart `lib/core/channel/impl/channel_loader.dart`（`ChannelImportDisabledException.code`，`importZip` 在 `:280` 抛出） | 走到旧 Dart zip 写入分支（`CoreFlags.jsChannel == false`）时，`CoreFlags.channels == true` 或 `ChannelManager.dartScriptChannelsEnabled == false` | `channels` 域已由 Rust core 接管，旧渠道包写入路径停用；**fatal**：类型化拒绝，调用方按 `code` 提示，绝不静默写盘 |
| `CORE_E_CHANNEL_SCRIPT_IMPORT_FAILED` | Dart `lib/core/script/script_channel_service.dart`（`ScriptChannelImportException.code`，`importPack`/`removePack` 在 `:189`/`:209` 抛出） | Rust `ScriptApi.import`/`remove` 失败（staging、transport 或 Rust 错误；`pack_not_found` 的 remove 视为幂等 no-op） | Rust 脚本通道导入/移除失败；临时文件在 `finally` 清理，旧渠道目录不被触碰；**fatal** |
| `CORE_E_CUTOVER_SNAPSHOT` | Dart `lib/core/rust/core_cutover.dart`（`CoreCutoverException.snapshotFailed`，`_ensureSnapshot` 在 `:308` 抛出） | `CoreApi.exportSnapshot`（`VACUUM INTO`）失败、报告成功却无文件、或快照 SQLite 头/页校验失败 | 一次性 cutover 的**唯一** pre-closeout 快照无法建立；marker 不写，**下次启动重试**（`CoreBootstrap` 捕获后仅记日志，进程不崩） |
| `CORE_E_CUTOVER_PARITY` | Dart `lib/core/rust/core_cutover.dart`（`parityFailed`，`:228` 抛出） | 某域重放后**行级** parity 校验失败（丢一行即失败） | 重放未达 fixpoint；fail-closed，marker 不写、下次重试 |
| `CORE_E_CUTOVER_EMPTY_IMPORT` | Dart `lib/core/rust/core_cutover.dart`（`emptyImport`，`:221` 抛出） | 某域存在 legacy 数据但重放导入 **0 行**（真正 fresh install 例外） | plan 强制的 **fail-closed** 规则，防止静默 no-op；marker 不写、下次重试 |
| `CORE_E_CUTOVER_MARKER` | Dart `lib/core/rust/core_cutover.dart`（`markerFailed`，`_writeMarkerAtomic` 在 `:407` 抛出） | `cutover_v6.done` 原子写失败（temp `writeAsString(flush)` 或 `rename` 失败） | marker 未落地；下次启动重试；**fatal**（仅限该次 cutover，进程不崩） |
| `CORE_E_SCRIPT_JS_CHANNEL_DISABLED` | Dart `lib/core/script/script_api.dart`（`ScriptApiDisabledException.code`，`_ensureEnabled` 在 `:183` 抛出） | `CoreFlags.jsChannel == false` 时调用任一 `ScriptApi` 入口（`init`/`import`/`run`/…） | jsChannel 尚未权威；在任何 FFI 调用前拒绝，**绝不**静默回落到旧 Dart 通道 |
| `CORE_E_SCRIPT_UI_NO_ACTIVE_DETAIL` | Dart `lib/core/script/script_ui_handler_registry.dart`（`ScriptUiHandlerRegistry.noActiveDetailCode`，`_dispatch` 在 `:108`/`:189` 返回） | 无活动详情页（`_callbacks`/`appId` 为空）或未知 kind 时收到 `ui.*` 请求 | 返回类型化 envelope `{ok:false, error:'CORE_E_SCRIPT_UI_NO_ACTIVE_DETAIL', ...}`（**surfaced-as-typed-envelope**，非抛出），取代 router 的静默 `ui.<kind> 未注册` |
| `CORE_E_UPDATE` | Dart `lib/core/update/update_report.dart`（`CoreUpdateException.generic`，`fromRaw` 在 `:43` 兜底；`update_facade.dart`/`update_backends.dart` 抛出） | core update 失败无法映射到更具体的码（`CORE_E_FACTS_MISSING`/`CORE_E_INVENTORY_STALE`）时：桥不可用、序列化等 | 通用类型化 update 失败；**fatal**：永不静默回落到 legacy 引擎 |
