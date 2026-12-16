# meow-rs 升级评估与执行记录（0.21.2 → 0.31.3）

日期：2026-12-16
目标范围：`rust/gstore_mod_proxy` 的 meow-rs 依赖升级与特性接入。

## 1. 结论

- **升级目标**：`v0.31.3`（tag `v0.31.3`，commit
  `dfc021b3678d1c042c78fc3f88493f56b6efa769`，2026-12-15 发布）；不追当日
  main（`d0ab7e4`）以避免未发布行为。
- **结论：可升级，且已完成代码适配与验证。** 19 处编译适配点全部修复；
  `Cargo.toml` 中全部 11 个 `meow-*` 依赖 pin 到新 rev，`Cargo.lock` 已更新；
  既有冻结 wire 契约（方法/事件集合、错误码、字段形状）保持不变。
- **新特性接入结论**：
  - **UDP 活动连接可见/可断开**：直接受益于 0.31 的
    `Statistics::connections` UDP 登记；已补测试并更新 `API.md` / 用户文档。
  - **Sniffer 多 TLS record / `NeedMore` / `NoMatch`**：已接入 meow 0.31
    `inspect_tls` / `inspect_http`，补 3 个测试（分片 TLS、分片 HTTP、
    `NoMatch` 提前停止）。
  - **UDP 回包读路径**：对照 `meow-android` 发现 GStore 原 dispatch 只有
    UDP 上行、没有 NAT 回包写回 TUN；本轮一并借鉴 meow-android
    `tun2socks.rs` 实现（详见 §5 与
    [`docs/meow-android-review.md`](meow-android-review.md)）。这让 UDP
    连接不仅“看得见/能断开”，而且业务回包真正可用。
  - **新协议/额外配置特性**（anytls / wireguard / masque / snell、system://
    DNS、global-client-fingerprint、global-ua、keepalive 等）暂不扩大接入
    面，原因见 §4。

## 2. 依赖与配置变化

1. `rust/gstore_mod_proxy/Cargo.toml`
   - 11 个 meow-* 依赖（`meow-common`, `meow-tunnel`, `meow-config`,
     `meow-proxy`, `meow-dns`, `meow-trie`, `meow-transport`, `meow-rules`,
     `meow-api`, `meow-listener`, `meow_lwip`）的 `rev` 全部改为
     `dfc021b3678d1c042c78fc3f88493f56b6efa769`。
   - `meow-config` 增加 feature `dns-encrypted`：0.31 把 DoH/DoT 支持改成
     显式 feature（新默认包含，但 GStore 使用 `default-features = false`，
     不显式开启会导致 `dns.set` / DoH 测试返回
     `encrypted DNS requires the 'encrypted' Cargo feature`）。同步给
     `meow-dns` 显式 `features = ["encrypted"]` 保持旧行为。
   - 其余协议 feature 集合保持不变：`ss,trojan,vless,vless-vision,vmess,hysteria2`
     + `meow-proxy` 无默认 feature；`snell/anytls/wireguard/masque/mux/
     ech-tls-tunnel/vless-encryption` 继续关闭。注意新 `meow-config` 的
     `vless` 会带入 `meow-transport/reality`；`hysteria2` 使用 quiche
     （Cargo.lock 已包含 quiche 0.30.0，与 BoringSSL 共用同一构建）。
2. `rust/gstore_mod_proxy/Cargo.lock`
   - 通过 `cargo update -p webpki-root-certs --precise 1.0.12` 解开新版依赖
     解析冲突；锁定 meow-* 0.31.3，并带来 `serde-saphyr`、
     `rustls-native-certs`、`x25519-dalek` 等版本更新。
3. `rust/gstore_mod_proxy/src/lib.rs`
   - `MEOW_REV` 更新为新 rev，`version` 返回值随之更新。
   - 增加仅测试用 `test_install_proxies`（发布 `ProxyRegistry` 再
     `Tunnel::update_proxies`）。

## 3. 编译/测试适配清单（19 处错误的归并）

| # | 位置 | 上游变化 | 适配 |
|---|---|---|---|
| 1 | `lan.rs` | `socks5::handle_socks5` 7→9 参（新增 `sniffer` / `route_override` / `routing_mark`）；`http_proxy::handle_http` 7→8 参（新增 `route_override`） | LAN 入站保持原语义，新增参数传 `None` |
| 2 | `mitm.rs` | `TunnelInner::resolve_proxy_lazy` 返回 `Option<ResolvedTarget>`（含 `adapter/rule_name/rule_payload/route`），不再返回三元组 | 解构 `ResolvedTarget`，保留 `route` 生命周期覆盖整个 upstream dial；`pre_handle_metadata` 返回 `PreHandleVerdict`，`Drop` 时返回上游错误 |
| 3 | `mitm.rs` / `tests/mitm_spike.rs` | 同上 | spike 解构 `ResolvedTarget`；rule 断言改为 mihomo 名称 `"DomainSuffix"` |
| 4 | `dispatch.rs` / `rules.rs` / `nodes.rs` / `lib.rs` 测试 | `TunnelInner::resolve_proxy` 变为 `async fn -> Option<ResolvedTarget>` | 测试改 async/`ops_runtime().block_on`；`rule_name` 断言 `"DomainSuffix"` / `"Match"` |
| 5 | `config.rs` | `parse_proxy_provider_node` 新增 `dialer: &Arc<dyn TcpDialer>`；`parse_proxy_group_lenient_with_store` 末参改为 `Option<&SelectorWriter>` | 创建 `DirectDialer`；用 `SelectorWriter::standalone(store)` 包装既有 `SelectorStore` |
| 6 | `nodes.rs` | `SelectorStore::global()` 删除；持久化改由 `SelectionBacking` / `SelectorWriter` 驱动；`SelectorGroup` 懒读 writer store | 模块自管按 `data_dir` 键控的 `SELECTOR_STORES` 缓存；`ensure_selector_store` 返回同一 `SelectorStore`；组通过 `SelectorWriter::standalone` 共享 |
| 7 | `nodes.rs` / 各测试 | `Tunnel::update_proxies(proxies, dialer_registry)` 需第二个 `ProxyRegistry` 参数 | `install_proxies` 创建并 `publish` registry 后调用；测试统一走 `test_install_proxies` |
| 8 | `nodes.rs` 测试 | 同上 + `SelectorGroup` 懒读共享 store 导致旧组 `current()` 能看见新选择 | 并发换表测试为两个 generation 使用独立 store，保持“旧组未被写入”的原断言意图 |
| 9 | `controller.rs` | `meow_api::routes::AppState` 字段变化：`config_path: Option<String>`、删除 `config_mutation_lock`，新增 `disk_baseline` / `provider_dialer_registry` / `rule_provider_refresh` / `proxy_provider_refresh` / `ui_storage` / `cors` / `listener_gate` / `ntp_reconcile` | 按默认值构造新 `AppState`（诊断控制器保持原行为） |
| 10 | `rules.rs` | `meow_config::rule_provider::load_providers` 新增 `strict: bool` 且返回 `Result<HashMap<..>>` | 传 `strict=false`，失败时记录日志并降级为空 map（保持非致命） |
| 11 | `subscription/parse.rs` | `parse_subscription_yaml(body, strict)` 返回 `SubscriptionData`，其中 `proxies/groups` 从 `serde_yaml::Value` 改为 `serde_json::Value`（`Vec<HashMap<String, serde_json::Value>>`） | `YamlValue` 别名改为 `serde_json::Value`，映射辅助函数改 `.as_object()`、数组改 `Value::Array`；`strict=false` |
| 12 | 编译/测试 | `meow-dns` 默认不再带 encrypted DNS（上文） | 恢复 `dns-encrypted` feature |
| 13 | 测试/fixture | 0.31 更严格校验：REALITY `public-key` 必须是 32 字节 base64url；`xtls-rprx-vision` 仅允许 raw TCP | 更新 `synthetic_provider.yaml` 为 32 字节合法 key、ws 节点去掉 flow；生产仍按 upstream 返回 `PROXY_CONFIG_NODE_UNSUPPORTED` warning 并跳过 |
| 14 | `conn.rs` | 0.31 `ConnectionInfo.rule` 使用 mihomo 显示名（`DomainSuffix`/`Match`） | 新增 `wire_rule_name`：`RuleType::from_mihomo_name` 归一化回 `DOMAIN-SUFFIX`/`MATCH` 等旧 wire 拼写，未知名称透传；补单测 |
| 15 | `dispatch.rs` 测试 | `pre_handle_metadata` 会把 fake-IP 反解为 hostname 并清 `dst_ip` | 更新 known fake-IP 测试断言为 `host=域名, dst_ip=None`，仍验证不触发首包 sniff 读取 |
| 16 | `sniff.rs` | 0.31 新增 `SniffResult` + `inspect_tls` / `inspect_http`（支持多 TLS record、`NeedMore`/`NoMatch`） | 升级 `sniff_prefix` 使用 `inspect_*` 循环，详见 §4 |
| 17 | `conn.rs` + `dispatch.rs` | 0.31 UDP NAT 会话登记进 `Statistics::connections` | 新增 UDP 可见/可关闭测试与 UDP 回包读路径，详见 §4 |
| 18 | `API.md` | 文档中旧 rev / “UDP 不入 conn.list” / 单 record sniff 描述过期 | 更新 rev、UDP 追踪与关闭语义、sniff 算法与验证状态 |
| 19 | `SPIKE.md` / `document/*` / `rust/deny.toml` | pinned rev、版本、依赖特性与限制说明过期 | 更新为 0.31.3 / `dfc021b`，补充 UDP 活动连接与普通 UDP 转发说明 |

## 4. 新特性接入与边界

### 4.1 已接入

1. **UDP 活动连接（上游自动生效 + 测试）**
   - meow 0.31 在非 headless `Statistics` 中为 UDP NAT 会话登记
     `ConnectionInfo`（`network: Udp`，`CountedPacketConn` 记字节计数器），
     `Statistics::close_connection` 同时移除行并关闭 `udp_nat` 绑定。
   - GStore `conn.rs` 的投影原本已按 `metadata.network` 映射；现在真实 UDP
     会话会出现在 `conn.list`（`network:"udp"`、有上下行字节、rule 归一化），
     `conn.close` 会关闭 NAT 会话。
   - 测试：`conn::tests::udp_flow_is_visible_and_closable_through_connection_table`
     （真实 `handle_udp` + DIRECT + 本地 UDP 目标 → 投影出现 → `conn.close`
     移除会话与行）。
   - 文档解除“UDP 不在 conn.list”限制；**抓包/MITM 仍 TCP-only**（`UDP/QUIC
     不终止不记录` 的抓包限制不变）。
2. **UDP 回包读路径（借鉴 meow-android，本轮补齐）**
   - `dispatch.rs` 新增 `dispatch_udp` / `spawn_udp_reply_reader` /
     `relay_udp_replies`：
     - 与 `handle_udp` 一致推导 NAT key（`pre_handle_metadata` → `pre_resolve`
       → 必要时 `resolver().resolve_ip_real`）；
     - 同一 `(src, resolved dst)` 只保留一个 reply reader，按 `Arc<UdpSession>`
       指针比较去重；
     - `relay_udp_replies` 固定 pin 住 read future，跨 5s 存活/空闲检查
       轮询，避免取消 stream-framed packet conn 的半条读导致协议失步；
     - 回包以应用原始目的地址作为源地址写回 TUN（fake-IP 场景保持源一致）；
     - 会话离开 NAT 表 / 空闲超过 `DEFAULT_UDP_IDLE` / 数据面关闭时退出并
       compare-and-remove 清理。
   - `Dispatcher` 增加 `shutdown_tx` watch，`shutdown()` 通知 reply reader
     释放 `TunnelInner`，避免长生命周期 reader 拖住旧 tunnel。
   - 测试：`dispatch::udp_reply_tests` 两个用例（顺序投递、TUN 投递失败停止）。
3. **Sniffer 改进**
   - `sniff_prefix` 改用 `inspect_tls` / `inspect_http`：`NeedMore` 继续读
     （多 TLS record / 部分 HTTP 请求 / 短读），`Host` 或 `NoMatch` 立即停止；
     `plan=None` / disabled 仍 0 读取。
   - 测试：多 record TLS ClientHello（7 字节短读）、分片 HTTP 请求、非 HTTP
     `NoMatch` 首块停止，共 9 个 sniff 单测。
4. **`connection-notes` / `proxy-providers` 等配置兼容**
   - 0.31 `RawConfig` 新字段对 GStore 生成模板兼容；既有测试覆盖无回归。
   - `pre_handle_metadata` 对 fake-IP 的解析行为与 `ResolvedTarget.route`
     生命周期读取已按 0.31 语义修正（见 §3）。

### 4.2 评估后暂不接入

- **新增协议适配器**（anytls / wireguard / masque / snell / trusttunnel /
  shadow-tls / restls / jls / gost-plugin 等）：保持现有 feature 白名单，
  避免扩大 `canonical node` 模型、设置 UI、导入/导出与 APK 体积；未开启的
  节点仍生成 YAML 但构建 registry 时给出结构化 warning 并跳过。
- **`system://` DNS、`global-client-fingerprint`、`global-ua`、keepalive、
  `external-controller-cors`、`dns.prefer-h3/quic-dns` 等**：GStore 的模板由
  模块受控生成，这些字段不是当前 canonical profile/设置项；若后续要开放需
  同步 schema/UI/契约与安全评估，不阻塞本次基础升级。
- **`meow-api` 的新配置写入/HTTP TLS/CORS/NTP/provider refresh 功能**：
  GStore 只使用诊断控制器最小路由，`AppState` 新字段使用默认空实现；不新增
  对外方法/事件。
- **meow 0.31 新增连接 notes / logbook / traffic-ledger / `meow-android`
  的网络切换 flush / live DNS fake-IP 保留等**：已在后续“高价值建议 1-5”
  落地（见 `docs/meow-android-review.md` 的落地状态；本轮新增
  `node.probe`/`conn.detail`/`logbook.*`/`stats.ledger.*`，启用
  `connection-notes`、持久 logbook 与 62 天 traffic-ledger，DNS 重建保留
  fake-IP/reverse cache + bootstrap 回退，网络切换 flush，profile IPv6 联动，
  离线 MaxMind IP 归属；lwIP 并发已核对为纯 channel 单 owner core）。

## 5. 文档与用户可见变化

- `rust/gstore_mod_proxy/API.md`：
  - `version.meowRev` → 新 rev；
  - §2.10 更新为 TCP + UDP 活动连接、UDP 字节计数、`conn.close` 关闭 NAT
    会话、UDP 回包读路径说明、`rule` 归一化说明；
  - §9.8 更新为 `inspect_tls/inspect_http` + `NeedMore/NoMatch` 多 record
    语义与验证项；
  - §11.4 更新验证状态（UDP 可见/可关闭与 sniff 新测试；剩余 on-device
    部分仍标注 UNVERIFIED）。
- `SPIKE.md`：pinned rev/version/依赖特性、quiche 实际编译状态、新
  `ResolvedTarget` / `update_proxies` 签名示例更新。
- `document/usage/10-网络调试.md`、`document/development/17-代理内核与VPN.md`：
  活动连接包含 TCP/UDP 并可断开；抓包/MITM 仍只处理 TCP，HTTP/3 QUIC 不终止
  不记录；普通 UDP 代理转发与活动连接可见性分离表述。
- `rust/deny.toml`：注释中的 pinned rev 更新。
- 新增 `docs/meow-android-review.md`（meow-android 可借鉴细节点评估）。

## 6. 验证结果

| 验证项 | 结果 |
|---|---|
| `cd rust/gstore_mod_proxy && cargo test` | **628 lib passed, 0 failed, 4 ignored**；另 `host_dlopen` 1 passed、`mitm_spike` 1 passed（含新增 probe/observability/DNS/conn.detail 测试） |
| `cd rust/gstore_host && GSTORE_ALLOW_MISSING_MODULE=1 cargo test --lib -- --test-threads=1` | **178 passed, 0 failed** |
| `cd rust/gstore_host && GSTORE_ALLOW_MISSING_MODULE=1 cargo test --tests -- --test-threads=1` | **全部通过**（integration tests 全部通过 + lib 178 passed；无 failed） |
| `flutter test --no-pub test/proxy_contract_test.dart test/proxy_contract_parse_test.dart test/proxy_module_test.dart test/proxy_vpn_config_test.dart test/proxy_high_value_test.dart` | **62 passed**（契约 34 + parse 8 + module 8 + vpn 8 + 新增高风险功能 4） |
| 其余受影响 Dart 页面测试（connections/nodes/diagnostics/stats） | 全部通过（104 passed） |
| `bash scripts/ci/dart_analyze_baseline.sh` | **PASS**（current 680 / baseline 684，new findings 0） |
| 4 ABI 代理模块重建 + 指纹守卫 | 见 §6.1 |
| 4 ABI host 重建 + release APK（arm64）构建 | 见 §6.1 |

### 6.1 构建产物验证

- **4 ABI 代理模块重建**：`./build_android_rust.sh --module gstore_mod_proxy`
  成功（arm64-v8a 22,527,288 B / armeabi-v7a 14,246,276 B / x86 25,786,296 B /
  x86_64 26,448,432 B），已复制到
  `android/app/src/main/jniLibs/<abi>/libgstore_mod_proxy.so`。
- **4 ABI host 重建**：`./build_android_rust.sh --host-only` 成功，更新 4 ABI
  `libgstore_host.so`（含 `vpn.network_changed` 广播）与 `libc++_shared.so`。
- **清单生成**：`./generate_modules_manifest.sh rust/release-modules` 成功；
  `rust/release-modules/modules.json`、`assets/app/modules.json`（与发布清单
  byte-identical）、`assets/app/modules_builtin.json` 已更新（proxy 版本
  0.2.3，min_host_abi 取自契约）。
- **合约指纹守卫**：`bash scripts/ci/assert_proxy_module_contract.sh` **PASS**
  （4 ABI 全部 `GS_PROXY_CONTRACT_FP=10c649937f14cc38`）。
- **产物断言**：`bash scripts/ci/assert_proxy_module_artifacts.sh
  rust/release-modules` **PASS**（4 ABI DT_NEEDED 仅
  `libc++_shared.so/libdl.so/libm.so/libc.so`、16KB 对齐、strip + unwind、
  清单 sha256/size 一致、jniLibs 4 ABI 指纹/清单匹配）。
- **Release APK（arm64）**：`flutter build apk --release --target-platform
  android-arm64` 构建成功：`build/app/outputs/flutter-apk/app-release.apk`
  （81.2 MB）。APK 内 `lib/arm64-v8a/libgstore_mod_proxy.so` 大小为 22,527,288 B
  （与暂存产物一致），内嵌指纹 `GS_PROXY_CONTRACT_FP=10c649937f14cc38`；
  `libgstore_host.so`（8,112,384 B）包含 `vpn.network_changed` 广播字符串；
  AGP 打包链路会再执行 strip/对齐，字节 sha256 与暂存产物不同属正常。APK 同时
  包含 `libc++_shared.so`。

## 7. 未验证/后续项

- 真机（Android + VpnService）上的 UDP 回包、UDP 断开、fake-IP QUIC 业务与
  切网行为未实测（无 adb 设备）；host 侧已有单元/契约测试覆盖。
- 高价值建议 1-5 已实现并通过主机构建/测试（真机切网、NAT/带宽探针的
  公网 STUN/Cloudflare 路径、MaxMind 文件实际存在时的 UI 展示仍属真机/环境
  验证项）。
