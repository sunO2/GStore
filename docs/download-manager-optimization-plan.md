# 下载管理页优化计划

> 范围：`lib/page/download/` 下载管理页（Provider/状态、页面 View、英雄卡、应用图标、必要服务寻址与文件操作），以及相关测试。
> 目标：落地上一轮分析列出的全部 P0/P1/P2 项：任务寻址安全、状态字段同步、批量操作一致性、加载/错误/空态、删除清理安全、分组 key 正确性、派生数据缓存与细粒度重建、文件/图标 I/O 优化、英雄卡双操作与等待统计、大字体/无障碍适配、生命周期与测试完善。

## 重要环境说明

- 仓库要求 Flutter 3.50.1 / Dart 3.13+；本地默认 `flutter` 为 3.44.8，会因 SDK 约束失败。
- 测试/分析统一使用：`/home/hezhihu89/develop/flutter/flutter-3.50.1/bin/flutter` 与 `/home/hezhihu89/develop/flutter/flutter-3.50.1/bin/dart`。
- 仓库当前有与本任务无关的未提交改动（`lib/page/detail/*`、`test/detail_*` 等），不要触碰或还原。

## 文件所有权与并行分工

### Agent A：Provider / 状态 / 动作 / 服务寻址（独占）
拥有文件：
- `lib/page/download/download_page_providers.dart`
- `lib/page/download/download_status_utils.dart`
- `lib/core/module/interfaces/service_interfaces.dart`
- `lib/core/download/rust/rust_download_service.dart`
- 测试：`test/download_status_utils_test.dart`、`test/download/download_page_delete_guard_test.dart`、`test/download/download_page_watch_coalescing_test.dart`、`test/download/jank_hotpath_benchmark_test.dart`，可新增 `test/download/download_page_provider_optimization_test.dart`。

实现：
1. **任务寻址安全（P0）**：
   - 在 `IDownloadService` 增加带默认实现的任务态方法（避免破坏所有既有 fake）：
     - `pauseTask(DownloadTask)`、`resumeTask`、`cancelTask`、`retryTask`、`restartTask`、`removeTask`；
     - 默认实现回退调用旧的 `int id` 方法（用 `task.id`，为空抛 StateError/明确错误）；
   - `RustDownloadService` override 这些方法：优先使用 `task.moduleTaskId` 字符串，缺失才回退 `task.id.toString()`，通过 `DownloadFacade` 调用核心；
   - Provider 所有单任务/批量/清理动作统一改用新 `*Task(task)` 方法，不再直接传裸 `id`；保留旧接口兼容现存调用方。
2. **状态与派生缓存契约（供 Agent B 消费）**：
   - `DownloadPageState` 保留现有字段，并新增（均带默认值，兼容既有测试构造）：
     - `bool isLoading = false`
     - `bool hasLoaded = true`（注意：默认 `true` 保证测试里手工构造的 `DownloadPageState(...)` 直接展示；Provider `build()` 显式返回 `hasLoaded: false` 初始态）
     - `String? errorMessage`
     - `bool batchBusy = false`
     - `DownloadOverview? overviewCache`
     - `Map<DownloadFilter, int>? filterCountsCache`
     - `Map<String, DownloadGroupSummary>? groupSummariesCache`
     - `List<String> orderedGroupKeys = const []`
     - `Map<String, List<DownloadTask>> groupsByKey = const {}`
   - 提供稳定读取方法（B 在 `view.dart` 使用；手工构造/测试数据缺缓存时自动退回计算）：
     - `List<String> get effectiveGroupKeys`：`orderedGroupKeys.isNotEmpty ? orderedGroupKeys : groups.where((g)=>g.isNotEmpty).map((g)=>downloadGroupKey(g.first)).toList(...)`
     - `List<DownloadTask> groupFor(String key)`
     - `DownloadOverview get effectiveOverview`
     - `Map<DownloadFilter, int> get effectiveFilterCounts`
     - `DownloadGroupSummary groupSummaryFor(String key)`
   - `download_status_utils.dart` 新增：
     - `String downloadGroupKey(DownloadTask item)`：appId 非空按 `app:<appId>\u001F<version>`；否则 resourceId 非空按 `res:<resourceId>\u001F<resourceVersion>\u001F<fileName>`；否则 `file:<filePath>\u001F<fileName>`，避免空 appId 任务合并与 `_` 碰撞。
     - `Map<DownloadFilter, int> computeFilterCounts(List<List<DownloadTask>> groups)`。
   - Provider 发布 state 时维护 `overviewCache/filterCountsCache/groupSummariesCache/orderedGroupKeys/groupsByKey`：
     - 内容未变时复用旧对象/List/Map 引用（尤其未变化 group 的 `List<DownloadTask>`、`DownloadGroupSummary`），保证 `view` 的 `select` 不会误触发无关组重建；
     - missingFileIds 变化时同步重算受影响的 group summaries。
3. **加载/错误/生命周期**：
   - `load()` 强制重置 missing scan 并 `loadTasks(force: true)`；Provider `build()` 初始 `hasLoaded: false`。
   - `loadTasks({bool force = false})`：
     - 首次加载设置 `isLoading=true`，成功设 `hasLoaded=true, errorMessage=null`；失败保留旧数据并设置 `errorMessage`（不抛异常）；已加载后普通刷新不重复触发 loading 状态（保持既有“无变化不发布 state”测试）；
     - 保持 `_loadInFlight` 合并语义；删除 `debugPrint('下载排序键: ...')`；
     - 增加 disposed 守卫（`ref.onDispose` 标记），异步完成后若已 dispose 不再写 state；
     - `force` 可用于下拉刷新/重试。
4. **派生缓存与 `_onTaskUpdate`**：
   - `_sameTask` 补全所有新字段：`retries/kind/resourceId/resourceVersion/expectedSha256/actualSha256/failKind/queueReason`（以及 headers 必要时）；
   - 维护任务 id 位置索引 `Map<int, (int, int)>` 或等价数据结构，`_onTaskUpdate` O(1) 定位并只替换该组；保持其他组列表/缓存引用不变；
   - `_buildGroups` 使用 `downloadGroupKey`，复用未变化组列表引用；`_applyFilter` 同样复用；
   - 批量/清理后避免不必要全量刷新，保留 watch 重建语义。
5. **批量操作重构**：
   - `pauseAll/resumeAll/cancelAllQueued/retryAllFailed` 统一返回 `Future<void>`；
   - 抽取受控并发（如 4）批量执行 helper：统计成功/失败；`batchBusy` 在 state 中置位/复位；结束后只 `loadTasks` 一次；提示真实结果（成功 N / 失败 M），失败有用户可见提示；`retryAllFailed` 保持成功后重置 watch 一次的既有契约；
   - 菜单/英雄卡调用方（Agent B）无需依赖 void 返回值。
6. **删除/清理安全与文件操作**：
   - `deleteDownload(task, {bool deleteFile = true})`：
     - 动作顺序改为取消活动任务 → `service.removeTask` 成功后再删除文件（`deleteFile=false` 绝不删文件）；若 remove 失败不提前删文件；保留既有成功/失败提示语义；
     - 文件删除统一用后台 isolate/批量 helper（`compute` + 不可用同步回退，可按需提供 `@visibleForTesting` seam 便于测试），清理最终文件、`.temp`、分段索引 `.part{i}` 以及连续性兜底；
   - `clearCompleted({bool deleteFile = true})`：批量 remove 成功/失败统计，后台批量删文件（可选保留文件），失败汇总提示；
   - `clearAll()`：确认改为 `AppDialogs.showConfirmSheet`（`title:'确认清空'`、`confirmText:'确认清空'`、`isDangerous:true`，文案明确会取消活动任务并删除文件与记录）；批量取消/删除统计，文件删除后台化；
   - `deleteDownloadsByAppId(appId, {bool deleteFile = true})`：取消活动任务、remove 记录、可选删文件，语义与命名一致；
   - 成功提示中 appName 为空回退 fileName；`_runServiceAction` 泛异常分支给出用户可见错误（同时保持测试兼容）。
7. **应用信息缓存/预取**：
   - `_appInfoLoading` 改为 `Map<String, Future<AppInfo?>>`：并发调用 await 同一 future；
   - 查询失败不永久缓存 null；确认 `summary == null` 才缓存 null；
   - `_prefetchAppInfos` 受控并发、只查询新增 appId、全部完成后一次更新 `appInfoCache`（避免 N 次状态发布）；
   - `appInfoCache` 上限控制（如保留最近 200 个 or LRU）可选实现。
8. **其它**：
   - `setFilter` 当前 filter 相同时直接 return；
   - `_onTaskUpdate`/`_refreshMissingFiles`/`_checkSingleFilePresence` 等避免 disposed 后写 state；`_checkSingleFilePresence` 不得重复发布相同 missing 集合；
   - 补测试覆盖：新字段同步、`moduleTaskId` 寻址、批量成功/失败计数、loading/error/retry、无变化不重建、group key、provider 缓存引用稳定、appInfo 并发去重与失败可重试、文件保留/删除，以及更新现有受影响的测试。

### Agent B：页面 View / 细粒度重建 / 加载错误态 / 大字体（独占）
拥有文件：
- `lib/page/download/view.dart`
- `test/download_manager_view_test.dart`
- 可新增 `test/download_manager_page_optimization_test.dart`

依赖契约（Agent A 提供，按此编码；也不得修改 A/C 文件）：
- `DownloadPageState` 的 `isLoading/hasLoaded/errorMessage/batchBusy` 与 `effectiveGroupKeys/groupFor/effectiveOverview/effectiveFilterCounts/groupSummaryFor/cachedAppInfo`；
- `downloadGroupKey`、`computeFilterCounts` 等工具；
- A/C 会在最终集成编译，按契约写即可。

实现：
1. **细粒度重建（性能核心）**：
   - 将页面外壳、英雄卡区域、筛选条区域、分组卡片拆为独立 `ConsumerWidget`/选择器：
     - `DownloadManager` 仅 `select` 外壳需要的字段（group keys/引用、isLoading、hasLoaded、errorMessage、groups 是否为空、batchBusy 等），任务进度变化且分组顺序不变时不重建整页；
     - 英雄卡区域只监听 `effectiveOverview` 的标量记录（速度/active/queued/completed/failed/waiting/canPause/canResume），避免其它状态变化重建；
     - 筛选条只监听 `filter` 与 `effectiveFilterCounts`；
     - 分组卡片 `DownloadGroupCard(key: ValueKey(groupKey), groupKey)` 独立 `ConsumerWidget`，分别 `select` `groupFor(groupKey)`、`groupSummaryFor(groupKey)`、对应 appInfo，只重建变化的分组；保留/增加 `ValueKey`；
   - 所有 `AnimatedSize` 仅在多文件组使用（单文件组不包）；保留现有 click/expand/retry 行为。
2. **加载 / 错误 / 空态 / 刷新**：
   - `!hasLoaded && (isLoading || errorMessage == null)` 显示加载占位/骨架（带 key 方便测试）；
   - 首次加载失败（`!hasLoaded && errorMessage != null`）显示错误态 + 重试按钮（调用 `notifier.loadTasks(force: true)`）；
   - 已加载且有数据时支持 `RefreshIndicator(onRefresh: () => notifier.loadTasks(force: true))` 包裹 `CustomScrollView`（`AlwaysScrollableScrollPhysics`）；已加载失败但保留旧数据可用轻量反馈/? 不破坏列表；
   - 空态保留现有「暂无下载记录 / 下载的应用会显示在这里」文案。
3. **批量动作与菜单**：
   - `pauseAll/resumeAll/cancelAllQueued/retryAllFailed/clearCompleted/clearAll` 使用 `unawaited(...)` 兼容返回 Future；
   - `batchBusy` 时禁用菜单项(`enabled: false`)、英雄卡操作（回调内部 guard 或传 disabled）；菜单条件仍按当前展示数据；
   - 菜单/英雄卡不再立即误导，提示由 A 统一；`clearAll` 确认由 A 内部处理。
4. **筛选/状态/分组细节**：
   - 筛选 chip 文案与语义对齐：将 `DownloadFilter.downloading` 显示标签改为「进行中」（其实际包含 downloading/connecting/paused/queued/cancelled）；更新 `test/download_manager_view_test.dart` 相关断言（保留枚举不改）；
   - 选中当前筛选时不重复动作；计数使用 `effectiveFilterCounts`；
   - 多文件组等待态展示更精确（如全部 paused→已暂停、含 cancelled→已取消/等待中），单条继续使用 `downloadStatusLabel`；
   - 组头 appName 为空时回退 fileName；版本为空时不拼多余 ` · `；通用下载（appId 空）标题使用更合理 fallback；
   - `_expandedKeys` 清理已不存在 group key；使用 `downloadGroupKey` 作为 key；卡片/列表项加稳定 `ValueKey`。
5. **无障碍/大字体/窄屏**：
   - 固定高度筛选头/英雄卡 delegate 按 `MediaQuery.textScalerOf(context)` 动态计算高度（至少避免 320dp/360dp + 大字体溢出）；英雄卡 `DownloadHeroCard` 传入新增 props？若 Agent C 修改了 hero 接口按最终集成适配，不主动改 C 文件；
   - 图标操作按钮/卡片/筛选 chip 加合理 Semantics/确保 tooltip 可用；保留既有测试文案/key（如 `download_settings_button`、`download_hero`、`download_item_*`、`暂无下载记录`、`下载中`? 注意标签改名后更新测试）；
   - 保留现有交互：英雄卡暂停/恢复、筛选切换回顶、多文件组展开/收起、点击条目打开详情、设置弹层、更多菜单。
6. **性能细节**：
   - 删除重复全量 `_filterCounts`/`summarizeOverview`/`summarizeGroup` 计算，改用 A 缓存；
   - 避免在 build 中新建无谓大列表/闭包；`const` 优化；
   - 不引入硬编码颜色/字号，主题令牌。

7. **测试**：
   - 更新 `test/download_manager_view_test.dart` 既有断言（筛选标签改名、可能的布局/状态变化、seed `hasLoaded` 默认仍 true）；
   - 新增 `test/download_manager_page_optimization_test.dart` 覆盖：loading 骨架、错误态+重试、下拉刷新调用、batchBusy 禁用菜单/按钮、筛选标签新文案与计数、group 卡片 ValueKey/多文件行为、空 appId 分组、大字体/320dp/360dp 不溢出、仅变化组重建（可用自定义 notifier/计数或状态 select 验证）。

### Agent C：英雄卡 / 应用图标（独占）
拥有文件：
- `lib/page/download/widgets/download_hero_card.dart`
- `lib/page/download/widgets/download_app_icon.dart`
- 测试：`test/download_hero_card_test.dart`、`test/download_app_icon_test.dart`，可新增 `test/download_hero_icon_optimization_test.dart`

实现：
1. `DownloadHeroCard`：
   - 支持同时存在下载中与等待中任务时显示「暂停全部」和「恢复全部」两个操作按钮（两个都传了对应 canPause/canResume 时渲染两个；只有一个时保持单按钮；保留现有 tooltip `暂停全部`/`恢复全部` 与旧 key 兼容）；
   - 统计行在 `waiting > 0` 时追加 ` · 等待 N`（`waiting == 0` 保持旧文案，兼容现有测试；更新 `test/download_hero_card_test.dart` 中 waiting>0 断言）；
   - 大字体/窄屏适配：避免固定 `SizedBox(height: AppSpacing.massive)` 裁剪标题/按钮文字，使用最小高度/弹性布局、`maxLines: 1 + ellipsis`；波形 `CustomPaint` 包 `RepaintBoundary`；保留动画禁用/低动态行为、`collapse` 连续收起逻辑；
   - 性能：避免无谓 `setState`/重算（仅必要速度变化推采样）；保持 `shouldRepaint` 正确性。
2. `DownloadAppIcon`：
   - 图片解码尺寸限制：按 `size * MediaQuery.devicePixelRatioOf(context)` 给 `Image.file` 传 `cacheWidth/cacheHeight`（或等效 `ResizeImage`），给 `CachedNetworkImage` 传 `memCacheWidth/memCacheHeight`/`maxWidthDiskCache`；
   - 已安装应用图标解析缓存：静态 map 缓存 `Future<String?>`（避免列表滚动/重建反复平台调用），大小上限（如 128/LRU）；`@visibleForTesting` reset 方法；保留非 Android/失败兜底首字母头像；
   - 网络图标 placeholder 改为静态轻量占位（不再使用无限动画 `AppLoading`），避免列表加载期间持续动画帧；
   - 更新测试：验证占位不产生持续动画/正常回退；可测缓存后 AppIconService 只调用一次（用注入 seam 或 mock channel）；测试不要依赖真实平台通道。
3. 测试运行：使用 Flutter 3.50.1 路径运行相关测试（`test/download_hero_card_test.dart`、`test/download_app_icon_test.dart` 等），若与 A/B 并行接口暂未完成说明即可。

### Agent D：主 Agent 集成验收
- 整合 A/B/C 接口；
- 使用 Flutter 3.50.1 运行：`test/download_manager_view_test.dart`、`test/download_manager_page_optimization_test.dart`、`test/download/download_page_delete_guard_test.dart`、`test/download/download_page_watch_coalescing_test.dart`、`test/download/jank_hotpath_benchmark_test.dart`、`test/download_status_utils_test.dart`、`test/download_hero_card_test.dart`、`test/download_app_icon_test.dart`、`test/other_pages_border_theme_test.dart`、`test/download_detail_sheet_test.dart` 等；
- `dart analyze` 涉及文件，无新增 error/warning（既有 material 弃用/info 除外）；
- 检查 `git diff --check` 与未触碰无关 dirty 文件；更新计划文档执行结果。

## 验收标准

- 上一轮列出的 P0/P1/P2 项全部落地或有明确代码实现：
  - 任务寻址优先 `moduleTaskId`；`_sameTask` 包含全部可见字段；
  - 批量操作返回 Future、真实成功/失败计数、batchBusy 禁用、失败提示；
  - 删除/清理顺序安全、后台文件操作、文案明确、`clearAll` 走 `showConfirmSheet`；
  - 分组 key 不再碰撞/误合并，卡片有稳定 key；
  - appInfo 并发去重/失败可重试/批量一次更新；
  - 页面派生缓存 + 细粒度 select 重建，不再每 tick 整页重建；
  - 排序诊断日志移除、无变化不发布 state；
  - loading/error/empty/refresh 完整；
  - 英雄卡双操作、等待统计、大字体/窄屏安全；
  - 图标按 DPR 限制解码尺寸、已安装图标缓存、静态占位；
  - 生命周期 disposed 守卫、`setFilter` no-op、筛选语义文案更新。
- 相关测试全部通过；新增测试覆盖核心回归点。
- 无硬编码颜色/字号；弹层/确认框统一 `AppSheet/AppDialogs`。

## 执行结果（2026-12-18）

已完成并集成：

- **Provider / 状态 / 动作**：`IDownloadService` 任务态扩展按 `moduleTaskId` 优先寻址；`DownloadPageState` 增加 loading/error/batchBusy 与派生缓存（overview/filterCounts/groupSummaries/orderedGroupKeys/groupsByKey）；`_sameTask` 补全新字段；`_onTaskUpdate` O(1) 定位并复用未变化组引用；`loadTasks(force)` 错误/生命周期守卫、移除排序诊断日志；批量操作统一 Future + 受控并发 + 真实计数 + batchBusy + 失败提示；删除/清理后台文件操作、顺序安全与明确文案；`getAppInfo` 并发 Future 去重/失败不缓存/预取一次更新/缓存上限；`setFilter` no-op；新增 `downloadGroupKey`/`computeFilterCounts`。
- **View**：外壳/英雄卡/筛选条/分组卡片细粒度 `select` 重建与稳定 `ValueKey`；仅多文件组 `AnimatedSize`；loading 骨架/错误态+重试/刷新错误条/下拉刷新；batchBusy 禁用菜单与英雄卡操作；筛选 `downloading` 标签改为「进行中」；多文件等待态精确区分已暂停/已取消/等待中；大字体与 320/360dp 动态高度；无障碍/key 完善。
- **英雄卡 / 图标**：英雄卡双操作按钮与等待统计、大字体适配、波形 `RepaintBoundary`；应用图标按 DPR 限制解码尺寸、已安装图标 LRU 缓存、静态网络占位。

验证结果（Flutter 3.50.1）：

- 下载管理页/Provider/详情/工具/英雄卡/图标等目标套件合计 **176 passed / 0 failed**。
- 扩展下载相关套件（`test/download` 全目录 + 安装/监听/详情下载/浏览器协调等）合计 **102 passed / 0 failed**。
- `dart analyze` 涉及文件：无新增 error/warning（仅既有 `material.dart` 弃用 info）。
- `git diff --check` 通过。

