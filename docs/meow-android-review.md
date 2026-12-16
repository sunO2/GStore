# meow-android 可借鉴细节点评估（2026-12）

评估对象：[`meow-rs/meow-android`](https://github.com/meow-rs/meow-android)
commit `0445ca2650a279bc9e85f008efb82e1b8bbd0b34`（2026-12-12，已升级到
meow-rs v0.31.1）。项目架构为 Compose UI → Kotlin `VpnService` + AIDL/JNI →
Rust FFI（`lwip` 用户态 tun2socks + meow-rs 引擎），UI 进程仅通过
`127.0.0.1:9090` 的 meow-api 读连接/日志/DNS 缓存/流量，不保留 loopback
SOCKS/HTTP 入站。

对照 GStore 当前实现（`rust/gstore_mod_proxy` + `gstore_host` +
`ProxyVpnService` + Dart UI），以下按**收益/风险**排序。

---

## P0 — 已在本轮升级中直接借鉴并落地

### 1. UDP 回包读路径（`dispatch_udp` / reply reader）

- **meow-android 做法**（`core/src/main/rust/meow-android-ffi/src/tun2socks.rs`）：
  - 先按 `handle_udp` 相同步骤推导 NAT key：`pre_handle_metadata`（fake-IP →
    host）→ `pre_resolve` → 若仍无 `dst_ip` 则 `resolver().resolve_ip_real`；
  - 调 `meow_tunnel::udp::handle_udp` 发首包后，从 `inner.nat_table` 取
    `Arc<UdpSession>`，按 session 去重后起 reply reader；
  - reader 中把 `read_packet` future `pin!` 后跨 tick 轮询（不能取消
    stream-framed packet conn 读到一半的 read，否则流式协议会失步）；
  - 空闲/不在 NAT 表时退出，`compare-and-remove` 清理 reader 与 NAT 表项；
  - 把回包按 `(原目标地址:端口 → 客户端地址:端口)` 写回 TUN。
- **GStore 原状**：`dispatch.rs` 只把 datagram 交给 `handle_udp`，**没有从
  `UdpSession::conn` 读回包写回 lwIP TUN 的路径**；普通 UDP/QUIC 业务只有
  上行，DNS 劫持因本地直接回复不受影响，所以之前的 loopback/契约测试未暴露。
- **已落地**：`rust/gstore_mod_proxy/src/dispatch.rs`
  - 新增 `dispatch_udp`、`spawn_udp_reply_reader`、`relay_udp_replies`；
  - key 推导与 meow 0.31 `handle_udp` 对齐（含 fake-IP 还原后解析）；
  - 回包 source 用应用原始目的地址（fake-IP 场景保持客户端看到的源一致）；
  - `Dispatcher` 增加 watch 关闭信号，`shutdown()` 通知所有 reply reader
    退出，避免旧 tunnel 被长生命周期 reader 持有；
  - 单测 `udp_reply_tests` 验证按序回包与投递失败停止。

---

## P1 — 建议后续排期（收益高、改动中等）

### 2. 网络切换时清理出站状态（Wi-Fi ↔ 蜂窝）

- **meow-android 做法**：
  - `bg/DefaultNetwork.kt` 不在 VPN 内用 `registerDefaultNetworkCallback`
    （系统里 VPN App 的默认网络是 VPN 自己），而是用
    `registerBestMatchingNetworkCallback`（API 31+）/ `requestNetwork`（28+）
    跟踪**非 VPN 的真实默认网络**及 `NetworkCapabilities`；
  - 网络真正变化时 `MeowInstance` 调 `nativeResetOutbound` →
    `meow_tunnel::Tunnel::flush_for_outbound_interface_change(TrackedTcp::Cancel, members)`：
    - `reset_sessions` 重置所有可达 adapter/group 的池化会话（QUIC/mux/Snell/
      hysteria2 等）与 provider member；
    - 丢弃 resolver 池化上游 DNS 连接（`reset_connections` +
      `meow_dns::reset_pooled_connections`）；
    - 取消受跟踪 TCP 流、关闭全部 UDP NAT 会话；
    - 记录 `network.change` logbook 事件（tcp/udp/dns/adapters 计数）。
  - 注释说明原因：受保护 socket 绑定原网络，不清理会让 App 连接挂到超时，或
    池化会话继续走旧网络；网络切换后主动清理让两端立即重拨。
- **GStore 现状**：
  - `ProxyVpnService.onNetworkChanged` 只做 `setUnderlyingNetworks(null)` +
    `nativeVpnEvent("network_changed")`；
  - 宿主 `jni_bridge::vpn_event_impl` 只给 Dart 发 `proxy.state`，**没有把
    `vpn.network_changed` 广播给模块**；
  - 模块 `on_event_impl` 的 `vpn.network_changed` 分支只写日志。
  - 结果：切换网络时旧 socket / 池化 DNS / 代理会话 / 活跃连接可能悬挂到超时。
- **建议**：
  1. 模块 `on_event_impl` `vpn.network_changed` 里取 `rules::active_tunnel()`，
     收集 `tunnel.route_snapshot().proxies.values().cloned()` 作为 额外 roots，
     调用 `tunnel.flush_for_outbound_interface_change(TrackedTcp::Cancel, members)`，
     记录 `OutboundFlush` 字段到日志/事件；
  2. 宿主 `vpn_event_impl` 对 `network_changed` 调
     `ModuleManager::broadcast_event("vpn.network_changed", ...)`（最好带
     network 描述/transport，去抖 available/lost 配对）；
  3. Kotlin 侧可借 `DefaultNetwork.kt` 改为跟踪真实底层网络，按需
     `onCapabilitiesChanged` 判断是否真的换了网络，并把 Wi-Fi/蜂窝标签用于统计。

### 3. `dns.set` / 配置热更新时保留 fake-IP 映射与反向缓存

- **meow-android 做法**（`live_dns.rs`）：
  - 复用 `meow_api::routes::reconcile_dns_config` 在同一 `CONFIG_MUTATION`
    lane 重建 resolver，再 `install_resolver_everywhere` + 更新 DNS 拦截；
  - 新 resolver **保留旧 resolver 的 fake-IP pool / reverse cache**：
    `restore_reverse_cache(...)`，并强制保留 `store_fake_ip`（内置 DNS 分支
    会丢掉 profile 的 `store-fake-ip`，空池会令 App 缓存的 fake-IP 指向别的
    域名/黑洞）；
  - 失败时保持旧 DNS 生效，不让设置页失败后引擎处于半更新状态。
- **GStore 现状**：`dns::set_config` / `apply_dns_overlay` 每次新建
  `DnsEngine::build`，创建全新的 `Pool`/`MemoryStore` 和 `Resolver`；已下发
  给 App 的旧 fake-IP 地址在新 resolver 中无映射，`dns.set` 后旧连接可能被
  `pre_handle_metadata` 视为 unmapped fake-IP 丢弃或解析失败。
- **建议**：
  - 至少对“仅 upstream/fallback 变化”的 `dns.set` 复用旧 fake-IP pool 或
    在重建前 `reverse_cache_snapshot()` 并在新 resolver 上
    `restore_reverse_cache`；
  - `DnsEngine::build` 失败时保持旧 engine 不替换（目前 `set_config` 先 build
    后 replace，失败保留旧的是对的；需要补充 fake-IP/池保留）；
  - 如需更彻底，直接对齐 meow-api 的 `reconcile_dns_config` 流程。

### 4. 内置 DNS 兜底 / 启动韧性

- **meow-android 做法**（`engine.rs::strip_and_inject` / `load_with_dns_fallback`）：
  - profile 自带 `dns:` 上游时优先用 profile；若加载失败（例如 DoT/DoH 域名
    无法用 bootstrap 解析）自动回退到内置 CN TCP 池（`tcp://119.29.29.29`,
    `tcp://223.5.5.5`）重试，避免 VPN 启动整体失败；
  - 默认池用 TCP 避免部分网络 UDP/53 被过滤；`store-fake-ip` 之外的
    `fake-ip-range` 固定为进程内 range，避免与 TUN 冲突；
  - 仍保留 profile 的 `nameserver`/`fallback`/`fake-ip-filter`。
- **GStore 现状**：`dns.rs` 有默认 CN 主/备 DNS 和 `DnsConfig` 校验，但
  `DnsEngine::build` 失败（如用户配置的 DoH/DoT hostname bootstrap 失败）会
  直接返回错误，`core.start`/`dns.set` 会失败；没有“profile DNS 失败则单次
  回退内置池”的兜底。
- **建议**：在生成/启动路径区分“profile 指定的加密 DNS 无法 bootstrap”与
  “显式配置非法”；前者自动回退模块内置池并发出 warning/日志（UI 可提示），
  后者仍按结构化 422 返回。注意不要偷偷改变用户设置，回退只作用于本次启动。

### 5. 连接详情 notes / 长周期流量账本 / 持久日志

- **meow-android 做法**：
  - meow 0.31 启用 `connection-notes`：每个流记录规则匹配、DNS 查询、
    policy path、dial 失败原因等；`GET /connections/{id}` 和
    `Statistics::connection_detail(id)` / `recently_closed()` 可读；
  - 启用 `meow-common` 的 `logbook` 与 `traffic-ledger` 特性：
    - logbook 持久记录启停、异常退出、配置/ provider 错误、dialer-proxy
      切换、网络切换；
    - traffic-ledger 按天（保留 62 天）按 host / app / policy / network
      聚合流量与请求数，UI 可读历史；网络变化时更新 interface 标签。
- **GStore 现状**：`conn.list` 只有平面字段；`requests` 是 7 天/4096 条
  易失+SQLite 环形记录；`stats` 是 24h 域名聚合；日志主要是内存 ring。
- **建议**：
  - 短周期：在模块生成的配置中开启 `connection-notes: true`（或按 profile
    默认开启），在 `conn.info` 仍保持冻结字段的前提下，通过新方法/新可选
    字段暴露 notes；对 `conn.close` 后的失败原因排障价值很大；
  - 中周期：启用 `meow-common` `traffic-ledger` 特性，在现有流量统计页增加
    “按应用 / 按代理链路 / 按网络”与更长周期视图；可复刻
    `meow-android/traffic.rs` 的读取/清除/时区/网络标签接口；
  - 复用 `logbook` 作为诊断页的持久事件源，补充崩溃/重启/配置失败记录。

---

## P2 — 细节体验/稳定性可借鉴

### 6. 连接归属（UID / package）与缓存

- meow-android `owner.rs` 用 `ConnectivityManager.getConnectionOwnerUid`
  （API 29+，协议号 TCP=6/UDP=17），`spawn_blocking` + 100ms 上限，uid→package
  缓存以 VPN session 为界、失败不缓存；UDP 在 NAT 命中的首个包解析 owner，
  后续包跳过 binder 往返；`Metadata.uid/process` 直接供规则 `PROCESS-NAME`
  与 `/connections` 展示。
- GStore 已有 `proxy.uid.query` → host `uid_worker` → Kotlin
  `queryOwnerUid` 链路，但可核对/对齐：
  - 包名查询失败缓存策略、100ms 级超时预算；
  - UDP 新会话只在建表首包做一次归属查询（不要每包查询）；
  - API <29 明确走 `routing`/域名白名单，不误报已解析。

### 7. 节点诊断探针扩展

- meow-android `probe/` 支持 per-node：`udp-latency`（DNS over UDP relay）、
  `http-get`、`nat`（STUN RFC 5780 NAT 类型）、`download`/`upload` 带宽采样；
  全部 direct dial adapter（不经过规则），失败返回结构化 `error`/`code`，
  支持取消。
- GStore 已有 `node.delay_test` 与站点探测/弱网模拟，可增加 NAT 类型/上下行
  测速/按节点 UDP 可用性探针，用于节点详情页的“为什么不可用”诊断（尤其
  Hysteria2/QUIC/TURN 场景）。

### 8. 离线 IP 归属（国家/ASN/组织）与连接详情

- meow-android `ip_info.rs` 在 UI 进程用 bundled MaxMind `Country.mmdb` /
  `GeoLite2-ASN.mmdb` 做离线查询，按 inode/mtime 重映射数据库文件（geo 更新
  写新文件后原地 rename），不联网。GStore 的 GeoIP/Geo 资产已下发，可把该
  信息接到连接详情/日志，不增加隐私外发。

### 9. TUN / 网络细节

- **IPv6 显式开关**：meow-android `VpnService` 在 profile `ipv6: false` 时
  不添加 IPv6 TUN 地址/路由（Android 13+ 无 IPv6 route 时系统阻止 IPv6，App
  立即回退 IPv4）；GStore 当前 Dart `kProxyVpnAddresses` / routes 固定带
  IPv6，可把 `raw.ipv6` 透传到 VPN 配置生成。
- **不声明 `setUnderlyingNetworks`**：两者在 API 29+ 都保持不声明，避免
  Android 把 VPN 当成“唯一底层网络”导致 Wi-Fi 切换后 App 断网；GStore 现状
  已一致，继续保持。若要跟踪真实网络用于 flush/统计，优先用
  `registerBestMatchingNetworkCallback`/`requestNetwork`（见 P1 #2）。
- **Per-socket protect**：meow-android 通过 JNI `VpnService.protect(fd)` 安
  装到 meow `SocketProtector`；GStore ABI v3 `protect_fd` + `gstore_host`
  已覆盖所有出站 socket，保持即可。
- **lwIP 并发/UAF 修复**：meow-android fork 了 `madeye/lwip` 修复多线程
  runtime 下 `poll_next` 未持锁导致的 UAF/SIGSEGV、`poll_flush` 无 waker
  死锁、以及 FIN_WAIT 泄漏；建议核对 GStore 当前 `meow_lwip` 是否包含等价
  修复，若后续出现高并发 TUN 崩溃/卡死，可直接参考其 patch rev。

### 10. 其他可参考但非必须

- **内置 DNS 开关 / 路由模式跨重启记忆**：meow-android 用单行文件在 `:vpn`
  与 UI 进程间共享启动配置；GStore 已有显式 store/设置，注意多进程一致即可。
- **速度通知栏采样**：meow-android `SpeedMeter` 把累计字节做增量、避免跨睡眠
  平均、处理引擎重启计数器归零；GStore `proxy_status_notification` 可核对是否
  有同类边界。
- **TUN 停止唤醒**：meow-android tun2socks 的 UDP reply reader 与 TUN reader
  都有 `stop` 唤醒/超时/任务回收测试；GStore 已有 `tun.rs` 单 reader/生命周期
  测试，本轮补的 reply reader shutdown watch 与其思路一致。

---

## 本轮已直接采用的改动

- UDP 回包读路径 + shutdown 通知 + 单测（见本文件 P0 #1，实现于
  `rust/gstore_mod_proxy/src/dispatch.rs`，并更新 `API.md` §2.10）。

## 高价值建议 1-5 落地状态

1. **网络切换 flush**：Kotlin `ProxyVpnService` 网络回调按 transport 生成接口
   标签（`Wi-Fi`/`Cellular`/`Ethernet`/`Other`/`None`）并对重复事件去重，以 JSON
   detail 上报；host `vpn_event_impl` 广播 `vpn.network_changed`；proxy 调用
   `Tunnel::flush_for_outbound_interface_change(TrackedTcp::Cancel, [])`，更新
   traffic-ledger interface 并记录 `network.interface` logbook 事件。
2. **DNS 重建保留 fake-IP / reverse cache**：`dns.set` 将旧 engine 传给
   `DnsEngine::build_with_prior`；同 range 时复用旧 `Pool`（`fakeip_pool_over`），
   通过 `reverse_cache_snapshot`/`restore_reverse_cache` 恢复反向缓存并保留
   mapping ring。
3. **DNS bootstrap 回退内置池**：bootstrap 失败时以内置明文池
   `223.5.5.5/119.29.29.29`（fallback `1.1.1.1/8.8.8.8`）重建并保留 mode/
   fake-IP/hosts/ipv6，`dns.get.stats.bootstrapFallback` 标记；`ensure_engine`
   同样先回退内置池而非空 resolver。
4. **connection-notes / logbook / 62 天 traffic-ledger**：`dispatch::build_engine`
   开启 `set_connection_notes(true)`；`meow-common` 启用 `logbook` +
   `traffic-ledger`（目录 `<data_dir>/logbook`、`<data_dir>/traffic`），新增
   `conn.detail`、`logbook.get/clear`、`stats.ledger.get/clear`，生命周期/
   配置切换/节点选择/订阅刷新/网络切换写入 logbook，`core.start`/
   `config.apply` 支持 `timezoneOffsetSeconds`，停止/切网/查询/定时 flush。
5. **诊断与 IPv6 联动**：新增 `node.probe`（`http-get`/`udp-latency`/`nat` RFC5780/
   `download`/`upload`，直连 adapter、失败为数据）；`conn.detail.ipInfo` 离线
   查询 `<data_dir>/geo` MaxMind（country/ASN/org）；profile 导入捕获顶层
   `ipv6` → canonical → 生成配置 `ipv6:` → Dart `ImportedProfile.ipv6`；
   `ProxySettingsConfig.toVpnConfigJson(ipv6: ...)` 在 `ipv6:false` 时过滤 IPv6
   地址/路由，首页门面读取当前选中 profile 决定。
   - **lwIP 并发核对结论**：GStore 使用的 `meow-lwip@dfc021b` 已是纯 channel、
     单 owner core 架构（注释明确替代旧全局 `LWIP_MUTEX`，`stack.rs`/
     `tcp_stream.rs` 通过 channel 操作 core，不再有旧多线程 `poll_next` 竞争），
     `core.rs` 已包含 `tcp_close`、`TF_RXCLOSED` FIN_WAIT_2 reap 等修复；无需
     再移植 meow-android 的旧 fork patch。

其余 P2 项（UID 缓存细节、速度通知栏采样等）保留为后续建议。
