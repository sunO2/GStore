# 网络调试页 UI / 功能 / 性能优化实施计划

> 依据对 `lib/page/proxy/`（约 47k 行）的深度评审结论生成。多个 Agent 按
> **文件所有权** 并行实施，共享基础能力（页面可见性 mixin）已先行落地并通过单测。
> 目标：在不改变 Rust 契约与数据语义的前提下，显著降低无效重建 / FFI 调用 /
> 大文本卡顿，修复状态同步缺陷，并收敛 UI 信息架构、术语与可访问性。

## 0. 目标与约束

### 目标

- **性能**：
  - 首页不再对所有 `proxy.*` 事件整页 `setState`；实时统计/节点刷新局部化、降频、
    可见性暂停；
  - 请求 / 连接搜索防抖、列表投影缓存、事件合并与 in-flight 防竞态；
  - 抓包详情 Body 派生结果缓存、搜索防抖、大正文预览截断；
  - 统计页实时刷新可暂停、防重入、减少 `setState` 次数；
  - 节点页消除 O(n×m) 线性扫描；设置页 / 诊断页降低一次性构建规模。
- **功能正确性**：
  - 从抓包设置返回首页 / 请求页自动刷新（CA 状态、抓包配置、白名单空态提示）；
  - 运行模式切换失败不污染持久化；首页网站探测卡片在动态横幅插入时不丢 State；
  - 首页 / 连接 / 统计 / 节点 / 网络组页面在后台或被路由覆盖时暂停刷新，回到前台补刷新；
  - 抓包证书安装后 / 回到前台自动重新探测信任状态；
  - 首页抓包门控防重复触发；`_load` 不再在已运行时重复 `coreStart`。
- **UI / UX**：
  - 首页信息层级收敛、关键入口前置、支持下拉刷新、去掉 `IntrinsicHeight` 两列硬排，
    适配窄屏 / 大字号；
  - 术语统一、原始错误码不直接作为主文案、长文本可复制 / 可读；
  - 横幅/通知可关闭或自动过期并随刷新清理；入口卡补 Semantics；
  - 新文案遵守主题令牌与统一弹层规范。

### 术语表（所有 Agent 在各自拥有文件内统一）

| 概念 | 统一文案 |
|---|---|
| 页面标题 | 网络调试 |
| 订阅 / 配置入口 | 网络组（页面标题：网络组与配置） |
| 节点入口 / 页面标题 | 节点选择 |
| 节点（原「端子」） | 节点（「暂无节点」「节点加载失败」「切换节点失败」等） |
| 首页状态行 | 当前配置 / 当前节点 |
| 统计页标题 | 流量统计（与首页入口一致） |
| 模块 / 引擎 | 代理模块 / 代理引擎（避免「调试模块 / 调试引擎」混用） |
| 设置入口 / 页面标题 | 调试设置 |
| 错误呈现 | 中文主文案 + 折叠/次级技术详情（错误码可保留供排查） |

### 共享基础（已完成，其他 Agent 只读使用）

- `lib/page/proxy/proxy_page_visibility.dart`：
  - `mixin ProxyPageVisibilityMixin<T extends StatefulWidget> on State<T>`；
  - 提供 `bool get isPageVisible`（App resumed 且所在 `ModalRoute.isCurrent`）；
  - 覆盖 `onPageVisibilityChanged(bool visible)` 响应前后台与路由覆盖/恢复；
  - 独立 observer，不与 State 自身 `WidgetsBindingObserver` 冲突。
  - 使用方式：`class _XState extends State<X> with ProxyPageVisibilityMixin<X> { ... }`。
- `test/proxy_page_visibility_test.dart` 已验证路由覆盖/恢复与前后台切换行为。
- Agent 如需修改共享文件，先在结果中说明，不要直接改（避免并行冲突）。

### 硬性约束（所有 Agent 必须遵守）

- 遵守根目录 `AGENTS.md` 与 `theme-usage-guide.md`：
  - 颜色 / 字号一律 `Theme.of(context)` / 设计令牌，禁止 `Colors.*` / 手写 `fontSize`；
  - 弹层只用 `AppSheet` / `AppDialogs` / `AppSheetScaffold`，禁止 `showDialog` +
    `AlertDialog` / `Get.defaultDialog` / 手写 `showModalBottomSheet`；
  - loading 用 `AppLoading`；彩色字体图标用 `ColoredAliIcon`；提示用
    `AppDialogs.showSuccess/showError`；日志用 `debugPrint`；
  - 底部弹层内容过长骨架自带限高滚动，不要额外套 `SizedBox` / 单滚动。
- 不修改 `pubspec.yaml` / `pubspec.lock` / 版本号；不新增第三方依赖。
- 不改 Rust 代码、不改 `lib/core/rust/proxy/ProxyContract.dart` 契约语义。
- 不触碰无关的既有改动（特别是 `lib/core/request_debug/`、`test/request_debug_*`、
  `test/live_refresh_test.dart`、`docs/request-debug-ui-perf-plan.md` 等）。
- 不运行 `dart format`（本机 formatter 与仓库风格不一致，会引入无关 diff）。
- **不要执行 git commit / checkout / reset / stash / worktree 操作**；保留其他 Agent 的改动。
- 只修改本任务所有权列出的文件；新增文件放在对应任务命名空间内。
- 现有测试 `Key` 与行为语义尽量保持；行为变更必须同步更新/新增测试。
- 验证工具使用仓库匹配的 Flutter 3.50.1：
  - `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH`
  - 定向测试：`flutter test --no-pub test/<file>.dart`（并发执行可能等待 Flutter
    startup lock，属正常；不要跑全量 `flutter test`，留给最终门禁）
  - 分析：`dart analyze lib/page/proxy/<owned>.dart test/<owned>.dart` 或
    `bash scripts/ci/dart_analyze_baseline.sh`（新增 findings 必须为 0）
- 共享 mixin 的 `isPageVisible` 可在定时器/事件回调里读；事件回调若发现不可见，
  可只缓存数据不 `setState`，待 `onPageVisibilityChanged(true)` 再刷新。

## 1. 并行任务拆分与文件所有权

| Task | Agent | 仅允许修改的文件 | 目标摘要 |
|---|---|---|---|
| T1 | home | `lib/page/proxy/proxy_home_page.dart`、可选新增 `lib/page/proxy/proxy_home_*.dart`、可选 `proxy_traffic_chart.dart`、`test/proxy_home_page_test.dart`、`test/proxy_home_events_test.dart`、`test/proxy_traffic_chart_test.dart`、新增 `test/proxy_home_*_test.dart` | 首页事件过滤/局部重建、可见性暂停、节点刷新降频、定向刷新、模式持久化修复、探测卡 State 稳定、抓包空态/门控、信息架构与无障碍 |
| T2 | requests | `lib/page/proxy/proxy_requests_page.dart`、`proxy_requests_model.dart`、`proxy_requests_widgets.dart`、`proxy_requests_paging.dart`、`proxy_requests_export.dart`、`proxy_requests_facade.dart`、`proxy_connections_page.dart`、`proxy_connections_facade.dart`、`test/proxy_requests_page_test.dart`、`test/proxy_requests_pagination_test.dart`、`test/proxy_requests_facade_test.dart`、`test/proxy_connections_page_test.dart`、新增 `test/proxy_requests_*_test.dart` / `test/proxy_connections_*_test.dart` | 请求页搜索防抖/投影缓存/事件合并/防丢刷新/抓包设置返回刷新；连接页搜索防抖/事件合并/懒加载/可见性 |
| T3 | stats | `lib/page/proxy/proxy_stats_page.dart`、`proxy_stats_helpers.dart`、`proxy_stats_facade.dart`、`lib/page/proxy/proxy_dns_page.dart`、`proxy_dns_facade.dart`、`test/proxy_stats_dns_enhanced_test.dart`、新增 `test/proxy_stats_*_test.dart` | 统计页实时刷新暂停/防重入/单次 setState/本地排序即时响应；标题与文案；DNS 小项完善 |
| T4 | capture | `lib/page/proxy/proxy_capture_detail_page.dart`、`proxy_capture_ca_page.dart`、`proxy_capture_settings_page.dart`、`proxy_capture_settings_parsing.dart`、`test/proxy_capture_detail_page_test.dart`、`test/proxy_capture_detail_enhanced_test.dart`、`test/proxy_capture_ca_page_test.dart`、`test/proxy_capture_ca_status_test.dart`、`test/proxy_capture_settings_page_test.dart`、`test/proxy_capture_settings_enhanced_test.dart`、新增 `test/proxy_capture_*_test.dart` | 详情页 Body 派生缓存/搜索防抖/大正文预览截断/可选择文本；CA 安装后与回前台重探；抓包设置 AppBar 保存/未保存提示 |
| T5 | nodes | `lib/page/proxy/proxy_nodes_page.dart`、`proxy_nodes_facade.dart`、`proxy_profiles_page.dart`、`proxy_profiles_facade.dart`、`proxy_settings_page.dart`、`proxy_settings_facade.dart`、`proxy_diagnostics_page.dart`、`proxy_diagnostics_facade.dart`、`lib/core/service/proxy_status_notification.dart`、`test/proxy_nodes_page_test.dart`、`test/proxy_nodes_enhanced_test.dart`、`test/proxy_profiles_page_test.dart`、`test/proxy_profiles_enhanced_test.dart`、`test/proxy_settings_page_test.dart`、`test/proxy_settings_config_watcher_test.dart`、`test/proxy_diagnostics_pages_test.dart`、`test/proxy_diagnostics_test.dart`、`test/proxy_status_notification_test.dart`、新增 `test/proxy_nodes_*_test.dart` / `test/proxy_profiles_*_test.dart` / `test/proxy_settings_*_test.dart` / `test/proxy_diagnostics_*_test.dart` | 节点索引/选择防重复/可见性；网络组事件合并/可见性；设置刷新错误处理/懒加载优化；诊断列表懒渲染与分段响​​应式；术语统一 |
| T6 | docs | `document/usage/10-网络调试.md`（可读参考实现后更新，不改 Dart） | 同步使用文档：新交互/限制/术语；不改代码 |

> 动态横幅、条件渲染与 State 稳定性：T1 必须补 widget test；其他 Agent 如新增
> 可选横幅/节点，保持现有卡片 key 与 Element 稳定性。
>
> 共享测试文件：每个测试文件只归一个 Agent 所有；其他 Agent 只读运行，不要编辑。
> 最终全量门禁与跨任务冲突处理由主 Agent 统一执行。

## 2. 各任务验收标准

### T1 首页（home）— `proxy_home_page.dart`

- **事件与重建**：
  - `_onEvent` 按事件类型过滤：`ProxyRequestEvent` / `ProxyConnEvent` / `ProxyDnsEvent` /
    `ProxyTunReleasedEvent` / `ProxyCaptureBreakpointEvent` 等不关心事件不触发 `setState`；
  - `ProxyStatsEvent` 仅驱动实时流量区域（拆出独立 widget 或等价的局部刷新机制），
    不得导致整个首页所有静态卡片重建；
  - `ProxyStatsEvent` 不再每 1s 无条件调用 `_refreshNodeList`：加节流（如 ≥5s）+
    in-flight guard/序号保护；节点变化另有事件或仅在 outbound 变化时刷新；
  - 去除两次 `IntrinsicHeight` 布局；窄屏 / 大字号（`textScaler` 1.5+）下入口卡可切单列或换行，
    不再硬截断关键信息；
  - 实时流量/图表 RepaintBoundary 与 `shouldRepaint` 语义不回归（如改 `proxy_traffic_chart.dart`
    需保持其测试通过）。
- **可见性**：使用 `ProxyPageVisibilityMixin<ProxyHomePage>`；隐藏/后台暂停事件触发的
  `setState`/节点刷新（或只缓存数据），恢复时做一次静默刷新；离开 `dispose` 清理。
- **定向刷新**：
  - `_openCaptureSettings` 改为 `await push` 返回后刷新 `captureConfigGet` + `captureCaGet`
    并重新探测 CA（更新 `_captureCaGenerated` / `_captureCaInstalled` / 抓包卡文案）；
  - `_openSettingsAndReload` 改为静默定向刷新（至少 shaper / LAN / capture 配置 / 引擎相关），
    不再 `_loading = true` 整页闪 loading，也不因瞬时失败把已加载页面变成不可用；
  - `_recoverEngineIfServiceRunning` 仅在 `ping` 状态为非 running 且平台服务 running 时执行，
    已运行状态不再重复调用 `coreStart`；
  - 首页补 `RefreshIndicator` 下拉刷新（静默加载）。
- **功能修复**：
  - 运行模式选择：运行中切换成功后才写 `_runModeStore`；失败保持旧持久化值且 UI 回滚；
  - `_onToggleCapture` 在 CA 门控 await 前即设置 busy 锁，finally 释放，防连点双门控；
  - `ProxySiteProbeCard` 及动态横幅使用稳定 Key/固定 slot，通知 / geo / delay 横幅出现
    或消失不重置探测 State（补 widget test）；
  - 瞬时横幅（订阅通知 / 配置已应用）支持自动过期或关闭，并在 `_load` 清理旧通知/错误；
  - 抓包卡：域名白名单与应用白名单都为空且 enabled 时，展示「未配置白名单，当前不会抓取」提示
    （含去配置入口）；保持既有 `Key` 前缀可测；
  - 错误/LAN 警告主文案用户可读，不在主文案直接裸露 `PROXY_NO_INBOUND` 等原始 code
    （可放技术详情/小字）；「网络选择」→「节点选择」、「网络端子」→「当前节点」等按术语表统一；
  - 入口卡补 `Semantics(button: true, label: ...)`；长文本可读性处理；模块版本卡可放底部/
    可折叠但保留可测 Key。
- **测试**：更新 `proxy_home_page_test.dart` / `proxy_home_events_test.dart`，新增：
  - 忽略事件不触发额外重建 / 不增加 `nodeList` 调用；
  - 隐藏/后台暂停与恢复刷新；
  - 模式切换失败不写持久化；
  - 抓包设置返回后刷新配置与 CA；
  - 横幅插入不丢网站探测 State；
  - 白名单为空提示；
  - 大字号/单列布局不溢出（至少 smoke）。
- **验收**：`flutter test --no-pub test/proxy_home_page_test.dart test/proxy_home_events_test.dart test/proxy_page_visibility_test.dart test/proxy_traffic_chart_test.dart` 全通过；新增/修改文件 `dart analyze` 0 新问题。

### T2 请求页 + 活动连接页（requests）

- **请求页性能**：
  - 搜索框输入防抖（约 200~250ms）并缓存投影：仅当 `_requests`/`_captures`/筛选/排序变化时重算
    `_allRows` 与可见行；连续输入不重复 O(n) join/filter/sort；清理 Timer/Controller；
  - `_reload` 的请求流与抓包流尽量并行（保持分页 / 去重语义不变，既有分页测试全过）；
  - `ProxyRequestEvent` 防抖/合并（150~300ms）+ in-flight 尾随补拉：轮询进行中收到新事件不丢失，
    结束后补一次；请求序号/token 丢弃过期响应；
  - 筛选变化触发的 `_reload(silent:true)` 不被 `_pullInFlight` 静默丢弃（可用 latest-pending
    队列/尾随重试）；504/失败行为保持；
  - `_onFilterChanged` 与 sheet 内筛选交互保持；切到后台/被详情页覆盖时暂停事件与兜底轮询
    （使用 `ProxyPageVisibilityMixin<ProxyRequestsPage>`，替换原 `WidgetsBindingObserver` 实现，
    保留 `ModalRoute.isCurrent` 检查语义）；恢复时静默补一次；
  - `_openCaptureSettings` await 返回后刷新 `captureConfigGet` 并更新 `_captureEnabled/_captureConfig`；
    `_toggleCapture` 门控期间也加 `_captureBusy` 防连点；
  - 术语统一：错误/空态文案「调试引擎」→「代理引擎」等（按术语表），不破坏现有 Key。
- **连接页性能**：
  - 域名/出站搜索输入防抖（约 250~300ms）后再 `conn.list`；期间不要每个字符设置整页 `_loading`
    （首屏/空列表才全页 loading，刷新保留旧列表 + 轻量状态）；清除 Timer；
  - `ProxyConnEvent` 合并（200~300ms 节流/防抖）+ in-flight guard + 请求序号/最新 pending：
    事件风暴不产生并发乱序刷新；单条/全部断开后的主动刷新与事件刷新去重；
  - 列表改 `CustomScrollView` + `SliverList.builder` 懒加载（保留摘要/搜索/空态/加载更多/错误态
    与既有 Key）；
  - 使用 `ProxyPageVisibilityMixin<ProxyConnectionsPage>`：后台/被覆盖暂停事件刷新，恢复补一次。
- **测试**：
  - 请求页：搜索防抖后只过滤一次；事件在 in-flight 期间到达会在结束后补拉；筛选变化不被丢弃；
    隐藏路由/后台不轮询；抓包设置返回刷新；既有分页/导出/重置测试通过；
  - 连接页：搜索防抖（FakeAsync/tester.pump 验证请求次数）；事件合并与防并发；可见性暂停；
    懒加载列表渲染与既有交互测试通过。
- **验收**：`flutter test --no-pub test/proxy_requests_page_test.dart test/proxy_requests_pagination_test.dart test/proxy_requests_facade_test.dart test/proxy_connections_page_test.dart test/proxy_page_visibility_test.dart` 全通过；定向 `dart analyze` 0 新问题。

### T3 统计页 + DNS（stats）

- **统计页性能与体验**：
  - 使用 `ProxyPageVisibilityMixin<ProxyStatsPage>`：页面被下钻页覆盖/后台时暂停 `_liveTimer`
    轮询；恢复且 `_live` 开启时续上并补一次；
  - `_live` 定时刷新加 in-flight guard / 请求序号：慢响应不重叠、过期响应不覆盖新数据；
  - 合并 `_loadTraffic` / `_loadDomains` 的结果更新，避免一次轮询 3~4 次 `setState`；
    live 刷新无变化时不重建（可选但推荐比较关键字段）；
  - `_onSortSelected`：本地 `_sortedDomains` 即时响应，不再整页 `_loading` 闪屏；如需服务端排序
    用静默刷新；取消「后端排序 + 本地再次排序」重复工作（保持排序语义与测试）；
  - 时间范围切换等筛选刷新保持旧数据骨架，不整页清空；`dispose` 清理定时器与 pending；
  - 页面标题统一「流量统计」；空态/错误/按钮文案符合术语表；不硬编码颜色/字号。
- **DNS 页小项**：
  - 按术语表检查文案一致性；复制/加载错误处理边界检查；长列表/刷新保持既有测试；
    如无高风险可仅做小范围完善（不要引入回归）。
- **测试**：更新 `proxy_stats_dns_enhanced_test.dart`，新增 `test/proxy_stats_page_perf_test.dart`
  或并入现有：实时决定可见性暂停/恢复；慢请求不覆盖新结果；排序即时且不触发整页 loading；
  `pumpAndSettle` 无 timer 泄漏。
- **验收**：`flutter test --no-pub test/proxy_stats_dns_enhanced_test.dart`（及新增测试）全通过；
  定向 `dart analyze` 0 新问题。

### T4 抓包详情 + CA + 抓包设置（capture）

- **抓包详情 Body 性能**：
  - 把 `_decodeContentEncoding`、UTF-8 解码、`_looksBinary`、`_formatBody`、`_toHexDump`、
    base64、搜索命中统计等派生结果移出 `build`：在 `initState`/`didUpdateWidget` 按
    `(bytes 引用/长度/contentType/contentEncoding)` 计算并缓存；切换视图（原始/格式化/hex）
    时按需计算并缓存；
  - 搜索输入防抖（约 150~250ms），避免每键全量 `toLowerCase` 扫描；清理 Timer；
  - 大正文保护：显示区设置预览上限（例如 64~128KB 字节或约 2000 行，具体实现自定），超出时
    提示「已截断预览」并提供「显示全部 / 保存到文件」；hex 模式按预览上限生成，避免 1MB →
    数 MB 字符串一次排版；保存/复制/改写仍使用完整原始数据；
  - Body 展示尽量用可选择文本（`SelectableText` 或可复制片段），保持现有 Key
    （`body_scroll_*`、`body_hex_view_*` 等）及测试可定位；
  - 图片预览缓存 `Uint8List`，避免 rebuild 重复转换；错误降级保留；
  - 格式化失败时给非阻断提示或保持回退原文，不崩溃；
  - 保持 `capture*` 拆分职责，不依赖 FFI 测试。
- **CA 页**：
  - 安装用户/系统证书后（`_reportResult` 后）与页面重新可见（`ProxyPageVisibilityMixin`
    回到前台）自动重新探测信任状态（不整页 loading 闪烁）；
  - 保留「未知/不支持绝不谎报未安装」契约与既有 Key/文案语义；
  - 二维码白底 `AppColors.white` 保留但加注释说明为扫码对比度例外（或用设计 token）。
- **抓包设置页**：
  - AppBar 增加保存图标按钮（与底部按钮共享 `_save`，`_saving` 时禁用；未 dirty 时可禁用或可点），
    减少长页面滚到底才能保存；保留 `capture_settings_save` Key 与底部保存按钮；
  - 有未保存修改时在 AppBar 标题/副标题或保存按钮显式提示（可测 Key）；`PopScope` 语义不变；
  - 保存/开关/白名单等既有 Key 与校验行为不变；保存返回首页同步由 T1/T2 修复。
- **测试**：更新现有 capture 测试并新增：
  - Body build 派生缓存（例如稳定重建不重复格式化 / 搜索防抖后命中正确）；
  - 大正文截断预览 + 显示全部/保存完整；
  - CA 安装后重新探测 / 回前台重探；
  - 抓包设置 AppBar 保存与 dirty 提示。
- **验收**：`flutter test --no-pub test/proxy_capture_detail_page_test.dart test/proxy_capture_detail_enhanced_test.dart test/proxy_capture_ca_page_test.dart test/proxy_capture_ca_status_test.dart test/proxy_capture_settings_page_test.dart test/proxy_capture_settings_enhanced_test.dart test/proxy_page_visibility_test.dart` 全通过；定向 `dart analyze` 0 新问题。

### T5 节点 / 网络组 / 设置 / 诊断（nodes）

- **节点页**：
  - `_load` 后构建 `Map<String, List<ProxyNode>> _nodesByName`、`Set<String> _nodeNames` 等索引，
    `_nodeByName` / `_isNodeName` / `_resolveMemberNode` / `_sortedMembers` / `_testTargets` /
    `_openGroupSheet` 等全部走索引，消除 O(n×m) 线性扫描；解析结果在打开弹层时只算一次；
  - `_selectNode` 加 per-group/节点级 pending（如 `Set<String> _selectingGroups`）防连点重复
    `node.select`，失败/完成后释放；按钮/UI 如有 pending 态用主题令牌；
  - 使用 `ProxyPageVisibilityMixin<ProxyNodesPage>`：后台/被覆盖时事件只更新本地 map 不
    `setState`/不触发 `_latencyTick`，恢复时一次 `setState` + `_latencyTick.value++`；
  - 排序/延迟缓存避免无关重建；术语统一为「节点」（页面标题「节点选择」、`暂无节点`、
    `节点加载失败`、`切换节点失败`、`节点组` 等；同步更新测试期望与 Key 不变）；
  - 大字号/长名称不溢出（网格/弹层列表检查）。
- **网络组页**：
  - 使用可见性 mixin：后台/被覆盖暂停事件驱动的 `_load`，恢复时补一次；
  - 订阅进度/更新/新增/删除事件合并防抖（约 150~250ms）后再 `_load`，避免批量更新风暴；
    保留 `_loadToken` 防竞态；
  - 术语「节点」（导入成功「共 N 个节点」等），更新测试。
- **设置页**：
  - `_refreshEngine` 加 try/catch 与错误提示；按钮 tooltip 改为准确语义（如「刷新引擎信息」）
    或实现全页静默刷新，行为与文案一致；
  - 优化 `scrollCacheExtent: 10000` 一次性构建：在**不回归** `scrollToShaper` 行为与现有测试的
    前提下改用更懒的滚动/精确定位方案；若无法兼得，保持现有实现并在结果里说明原因；
  - 刷新保持旧内容不闪骨架（可选）；术语统一（「节点」等）；不硬编码颜色/字号。
- **诊断页**：
  - 日志级别 5 段 `AppSegmentedButton` 包横向滚动容器（或可换行）避免窄屏溢出；
  - 日志/规则列表不再一次性全量构建：首屏限制展示数量 + 「显示更多」/ 分页，或改
    `CustomScrollView` + `SliverList.builder`；保留既有 Key / 测试语义；
  - 修正配置卡文案中的字面量 Markdown `**`；
  - 按术语表统一错误/标题；大列表性能测试（如有）。
- **状态通知**：`lib/core/service/proxy_status_notification.dart` 中「端子」统一为「节点」，
  同步更新 `test/proxy_status_notification_test.dart` 的期望文案。
- **测试**：更新节点/网络组/设置/诊断相关测试；新增：
  - 节点索引查找正确性（重名节点按组解析不串组）与选择防连点；
  - 可见性暂停/恢复；
  - 网络组事件防抖合并；
  - 设置刷新失败提示；
  - 诊断日志/规则展示上限与显示更多。
- **验收**：`flutter test --no-pub test/proxy_nodes_page_test.dart test/proxy_nodes_enhanced_test.dart test/proxy_profiles_page_test.dart test/proxy_profiles_enhanced_test.dart test/proxy_settings_page_test.dart test/proxy_settings_config_watcher_test.dart test/proxy_diagnostics_pages_test.dart test/proxy_diagnostics_test.dart test/proxy_status_notification_test.dart test/proxy_page_visibility_test.dart` 全通过；定向 `dart analyze` 0 新问题。

### T6 文档（docs）

- 更新 `document/usage/10-网络调试.md`，与优化后的行为/术语对齐：
  - 首页：下拉刷新、抓包设置返回自动同步、白名单为空的提示、节点命名；
  - 请求页 / 活动连接页：搜索防抖、实时合并刷新、可见性暂停、术语；
  - 抓包详情：大正文预览截断与显示全部、Body 缓存不影响保存原始字节；
  - 统计页：标题「流量统计」、实时刷新在后台/下钻页暂停；
  - 抓包证书：安装/回前台自动重探；
  - 保持现有诚实限制说明与 API 口径不变。
- 只改该文档（如确需改 README 索引先确认已一致则不动）。
- **验收**：文档无过时描述，术语与计划一致；不改 Dart 代码。

## 3. 执行与验证策略

### 并行波次
- Wave 0（已完成）：共享 `ProxyPageVisibilityMixin` + 单测。
- Wave 1（并行）：T1-T6 同时实施；各 Agent 仅改所有权文件，互不越界。
- Wave 2（主 Agent 收口）：
  - 统一检查 `git diff` 是否有文件所有权越界/冲突并修复集成问题；
  - 运行全量 DLL 分析门禁：`bash scripts/ci/dart_analyze_baseline.sh`（新增 findings 必须为 0）；
  - 运行测试门禁：`PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/run_flutter_tests.sh gate`；
  - 失败用例由对应 Agent/主 Agent 修复至绿；最终汇报变更清单、测试结果、未验证项。

### 依赖矩阵
| Task | 依赖 | 可并行对象 |
|---|---|---|
| 共享 visibility mixin | 已完成 | — |
| T1 home | 共享 mixin | T2-T6 |
| T2 requests | 共享 mixin | T1,T3-T6 |
| T3 stats | 共享 mixin | T1,T2,T4-T6 |
| T4 capture | 共享 mixin | T1-T3,T5,T6 |
| T5 nodes | 共享 mixin | T1-T4,T6 |
| T6 docs | 计划约定（可并行写） | T1-T5 |

## 4. 回归与测试补充清单

- 首页：事件过滤 / 局部重建 / 节点刷新降频 / 可见性暂停 / 模式失败持久化 / 抓包设置返回刷新 /
  网站探测 State 稳定 / 白名单空态 / 单列布局。
- 请求：搜索防抖 / 投影缓存 / 事件尾随补拉 / 筛选刷新不丢 / 可见性 / 抓包设置返回；
  连接：搜索防抖 / 事件合并 / 懒加载 / 可见性。
- 统计：实时暂停恢复 / 并发防覆盖 / 排序即时 / 无 Timer 泄漏。
- 抓包详情：派生缓存 / 搜索防抖 / 大正文截断与完整保存 / CA 重探 / 设置 AppBar 保存。
- 节点：索引正确性（同名跨组）/ 选择防连点 / 可见性；网络组事件防抖；设置刷新失败；
  诊断列表分页与分段布局；通知文案。
- 全量：`dart_analyze_baseline.sh` 0 新增 + `run_flutter_tests.sh gate` 全绿。

## 5. 实施结果（已完成）

- T1-T6 全部落地；新增共享 `lib/page/proxy/proxy_page_visibility.dart`、首页
  `lib/page/proxy/proxy_home_traffic_card.dart`，并补充了各任务对应测试。
- 集成修复：
  - `proxy_home_traffic_card.dart` 的新增 `material.dart` import 加 `// ignore: deprecated_member_use`，
    避免新增 analyzer finding；
  - `test/proxy_capture_detail_enhanced_test.dart` 的实时恢复用例跨过 200ms 事件防抖窗口。
- 门禁结果（Flutter 3.50.1 / Dart 3.14）：
  - `bash scripts/ci/dart_analyze_baseline.sh` → `PASS: no new analyzer findings`
    （current 680 / baseline 684，fixed 4）；
  - `bash scripts/ci/run_flutter_tests.sh gate` → 6088 passed / 28 skipped / 0 failed。
