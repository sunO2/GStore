# 下载详情 Sheet 优化计划

> 范围：下载页面「下载详情」底部弹层（`lib/page/download/widgets/download_detail_sheet.dart`）及其数据模型、状态工具、页面动作与必要平台能力。
> 目标：把上一轮分析列出的全部建议落地：状态精确化、异常/缺失提示、请求头脱敏、长文本收起、按状态动态信息、带文字主操作与次操作、删除文案与双选项、分段进度完善、任务消失兜底、异步动作反馈、格式化统一、渠道扩展、`.apk` 大小写无关等。

## 文件所有权与并行分工

### Agent A：模型 / 映射 / 状态工具（独占）
拥有文件：
- `lib/core/download/model/download_task.dart`
- `lib/core/download/download_facade.dart`
- `lib/core/download/rust/download_push_stream.dart`
- `lib/page/download/download_status_utils.dart`
- 测试：`test/download_api_test.dart`、`test/download_status_utils_test.dart`、`test/download/download_push_stream_test.dart`

实现：
1. `DownloadTask` 新增可选字段（均带默认值，保证现有构造调用不破坏）：
   - `int retries = 0`
   - `String kind = ''`
   - `String resourceId = ''`
   - `String resourceVersion = ''`
   - `String? expectedSha256`
   - `String? actualSha256`
   - `String? failKind`
   - `String? queueReason`
   - 新增 `bool get isApk => fileName.toLowerCase().endsWith('.apk');`
   - 更新 `copyWith`。
2. `toDownloadTask` 映射 FRB DTO 已有字段：`retries`、`kind`、`resourceId`、`resourceVersion`、`expectedSha256`；其余可选字段保持 null。
3. `DownloadPushStream`：
   - 解析/合并事件可选字段：`actualSha256`、`failKind`、`queueReason`（存在时覆盖，保留 base 其余字段）。
   - `_sameVisible` 考虑这些字段变化；`_merge` 保留所有模型字段。
4. `download_status_utils.dart` 新增公共工具（供 Sheet/View 共用）：
   - `String downloadStatusLabel(DownloadTask item, {bool missing = false})`：
     - missing → `已删除`
     - 否则按原始 status：`排队中 / 连接中 / 下载中 / 已暂停 / 已取消 / 已完成 / 失败`
   - `String formatBytes(int bytes)`：与现有详情页一致（0 B；KB/MB 1 位；GB 2 位）。
   - `String formatDateTime(DateTime dt)`：`yyyy-MM-dd HH:mm`。
   - `String formatEta(int seconds)`：复用 `formatDuration` 但去掉 `剩余 ` 前缀。
   - 扩展 `inferChannelLabel`：保留 GitHub/vivo；新增 F-Droid（`f-droid.org`）、OPPO（`oppo.com`/`heytapmobi.com`/`oppomobile.com`）、ModelScope（`modelscope.cn`）、Hugging Face（`huggingface.co`）、Gitee（`gitee.com`）；未知仍返回 null。
   - `primaryActionFor` 中 `.apk` 判断大小写无关（使用 `isApk`）。
5. 更新/新增对应测试，保持既有断言通过。

### Agent B：下载详情 Sheet UI（独占）
拥有文件：
- `lib/page/download/widgets/download_detail_sheet.dart`
- 测试：`test/download_manager_view_test.dart`（更新 `_TestDownloadNotifier` 的 `deleteDownload` override 签名，适配新增/修改断言）、新增 `test/download_detail_sheet_test.dart`

依赖契约（A/C 并行提供）：
- 模型字段与 `isApk` 来自 Agent A。
- 工具：`downloadStatusLabel`、`formatBytes`、`formatDateTime`、`formatEta`、`formatSpeed`、`formatDuration`、`inferChannelLabel`、`primaryActionFor` 来自 Agent A。
- Notifier 方法：`pauseDownload`、`resumeDownload`、`retryDownload`、`restartDownload`、`installApp`、`Future<void> cancelDownload`、`Future<void> deleteDownload(DownloadTask, {bool deleteFile = true})` 来自 Agent C。
- 打开文件辅助：`DownloadFileOpener.openFile(String path, {String? mimeType}) -> Future<bool>`（`lib/core/download/download_file_opener.dart`）来自 Agent C。

实现全部 UI 优化：
1. **状态精确化**：用手写原始状态标签（`downloadStatusLabel`）替换 `statusKindOf` 的合并展示；状态色/图标按 raw status 区分；缺失显示「已删除」。
2. **头部**：
   - appName 空时回退 fileName；版本为空不拼多余 ` · `；`total == 0` 时副标题显示「大小未知」不显示 0 B；文件名行保留。
3. **异常/缺失 Banner**：
   - 独立错误/缺失提示块（非统计网格项），完整展示错误文本、支持 SelectableText/复制，展示 `failKind`（如有）；失败但无 error 显示兜底文案；缺失显示原因说明 + 重新下载。
4. **操作区**：
   - 带文字主按钮：
     - downloading/connecting → 暂停
     - queued → 取消排队（调用 cancel）
     - paused/cancelled → 继续
     - failed → 重试
     - completed 且 APK 且未缺失 → 安装
     - completed 非 APK 且未缺失 → 打开文件（调用 `DownloadFileOpener.openFile`，失败提示不支持）
     - missing → 重新下载
   - 次操作文字按钮/Wrap：取消（适用活动/排队且非主操作时）、重新下载、删除（危险色）。复制路径/链接保留在路径行（保留唯一 tooltip `'复制链接'` 等既有断言）。
   - 异步动作 loading/busy 状态：禁用重复点击、await 结果、失败提示。
   - 安装使用 `task.isApk` 大小写无关。
5. **删除确认**：
   - 不再说「删除记录」却实际删文件；使用统一 `AppSheet.show<String>`/`AppDialogs.showContentSheet` 提供双选项或明确危险确认：
     - 「仅删除记录」（`deleteDownload(task, deleteFile: false)`）
     - 「删除文件和记录」（`deleteDownload(task, deleteFile: true)`）
     - 取消
   - 之后关闭详情 Sheet；提示由 notifier 负责，不重复 toast。
6. **动态统计网格**：
   - 按状态裁剪，移除重复「状态」与无效 `—` 项：
     - downloading/connecting：文件大小、已下载、下载速度、剩余时间、来源渠道、分段数（如有）、创建时间、应用标识（非空）。
     - queued：文件大小、排队原因（queueReason 或兜底「等待调度」）、来源渠道、创建时间、应用标识。
     - paused/cancelled：文件大小、已下载、暂停/取消说明（queueReason 或状态标签）、最后开始/创建时间、来源渠道、应用标识。
     - failed：文件大小、失败分类、重试次数、最后更新/创建时间、来源渠道、应用标识。
     - completed：文件大小、完成/更新时间、来源渠道、自动安装（开启/关闭）、校验信息（expected/actualSha256 存在时展示摘要/校验状态）、创建时间、应用标识。
   - 只有 downloading/connecting 展示速度/ETA；`appId` 空隐藏该行；保留既有测试需要的 `已下载`、`下载速度`、`1.0 MB/s`、`来源渠道`、`GitHub`。
   - `_StatsGrid` 去掉 `IntrinsicHeight`，改用普通 Row/等高友好布局。
7. **存储/路径行**：
   - 路径/链接默认最多 2 行省略，超出提供「展开/收起」；空值隐藏复制按钮；保留 SelectableText/Text 全文数据（既有测试 `find.text(完整 URL)` 仍能匹配），保留 tooltip `'复制保存路径'` / `'复制链接'` 各一个。
   - 区块顺序建议：头部 → 进度（Ring/Segment）→ 错误/缺失 Banner → 操作区 → 基本信息（动态统计）→ 存储与来源 → 请求头（折叠）。
8. **请求头隐私**：
   - 区块显示数量并默认折叠；敏感 key（authorization、cookie、token、secret、password、proxy-authorization、x-api-key、api-key 等，大小写无关）默认脱敏为 `••••••••`，提供显式「显示敏感信息/隐藏」；普通头按常见顺序排列；复制全部时保持脱敏或显式确认（至少不能默认明文复制泄露）。
9. **分段进度 Tab**：
   - 2+ 段时显示双 Tab；0/1 段时隐藏 TabBar 直接显示环形进度（或单连接文案，不出现无意义「分段进度」）。
   - 段编号显示从 `#1` 开始；每格增加 Tooltip/Semantics（段号、字节区间、已下/总量、百分比）；保留 `download_detail_segments` key、`共 N 段 · 已完成 X 段` 文案与 `颜色越深 = 该段完成度越高` 文案。
   - 内容高度自适应（按分段行数/大字体缩放，`ConstrainedBox`/计算高度，最大高度内部滚动），360dp 窄屏与大字体不溢出。
10. **任务消失兜底**：
    - `firstWhere` 找不到当前任务时不再回退旧 `initial`；显示「下载任务已删除」空态 + 关闭按钮，禁用所有操作。
11. **统一格式化**：删除本地 `_formatBytes`/`_formatDateTime`，使用 Agent A 公共工具。
12. **测试**：
    - 更新 `test/download_manager_view_test.dart` 既有详情断言（保持必要文案/key；`_TestDownloadNotifier.deleteDownload` 适配新签名）。
    - 新建 `test/download_detail_sheet_test.dart` 覆盖：精确状态标签（queued/connecting/paused/cancelled/failed/completed）、错误 Banner + failKind + 无错误兜底、缺失文件 Banner + 重新下载、动态统计（completed 隐藏速度/ETA、显示自动安装等）、未知名/空版本头部、请求头脱敏与显示切换、路径长文本展开收起、删除双选项、按钮主操作/次操作、分段 1-based/Tooltip/单段隐藏、360dp 和大字体不溢出、任务移除后空态。

### Agent C：Notifier 动作 / View / 平台打开文件（独占）
拥有文件：
- `lib/page/download/download_page_providers.dart`
- `lib/page/download/view.dart`
- `lib/core/download/download_file_opener.dart`（新建）
- `android/app/src/main/kotlin/com/suno2/gstore/MainActivity.kt`（仅 `gstore/system_intent` 增加 `openFile` 分支）
- 测试：`test/download/download_page_delete_guard_test.dart`（补充删除选项/取消行为），必要时新增 opener 测试（可用 MethodChannel mock）

实现：
1. `DownloadManagerNotifier`：
   - `cancelDownload` 改为 `Future<void>`：`await _runServiceAction('取消', ...)`，仅在成功后提示成功；保持失败提示与测试兼容（`view.dart` 调用点兼容）。
   - `deleteDownload(DownloadTask downStatus, {bool deleteFile = true})`：
     - `deleteFile == true`：保持现有行为（取消活动任务、删除 `.temp`/`.part*` 与最终文件、service.remove、刷新、提示）。
     - `deleteFile == false`：仅取消（若活动）+ service.remove + 刷新 +「已删除记录」提示，绝不删除磁盘最终文件；成功提示文案按选项区分。
   - `installApp` 使用 `downStatus.isApk`（大小写无关）判断，非 APK 提示保持。
2. `view.dart`：
   - 删除本地 `_formatFileSize`，改用 `formatBytes` 公共工具。
   - 状态徽标使用 `downloadStatusLabel(item, missing: true)`，与详情页状态语义一致（queued/connecting/paused/cancelled 等精确显示）。
   - 其余列表/分组逻辑不变，保持现有测试通过。
3. 新建 `lib/core/download/download_file_opener.dart`：
   - `DownloadFileOpener.openFile(String path, {String? mimeType}) -> Future<bool>`，经 `MethodChannel('gstore/system_intent')` 调用 `openFile`；路径为空/失败返回 false 并 debugPrint；按扩展名推断常见 MIME（apk、pdf、zip、txt、json、png/jpg、mp4 等，默认 `application/octet-stream`）。
   - 可注入 channel 便于测试。
4. `MainActivity.kt` 的 `gstore/system_intent` channel 新增 `openFile`：
   - 校验 path 非空、文件存在；使用 FileProvider 取 Uri，`Intent.ACTION_VIEW` + `setDataAndType(uri, mimeType)` + `FLAG_GRANT_READ_URI_PERMISSION`，try/catch 返回 error；不存在的错误码/信息清晰。
5. 测试：更新/新增 provider 测试，验证 `deleteFile: false` 不触碰文件且仍调用 remove、默认 `deleteFile: true` 保持原行为；可补 opener 失败/成功 channel 测试。不要修改 `test/download_manager_view_test.dart`（Agent B 负责）。

### Agent D：主 Agent 集成验收
- 检查三组接口完全衔接（模型字段/工具函数/Notifier 签名/Opener 导入）。
- 运行 `flutter analyze`（或 `dart analyze` 涉及文件）、相关 `flutter test`（`download_manager_view_test.dart`、`download_detail_sheet_test.dart`、`download_status_utils_test.dart`、`download_api_test.dart`、`download_page_delete_guard_test.dart`、`download_push_stream_test.dart`），修复测试/布局问题。
- 检查 git diff 只包含本轮相关文件；更新计划文档执行结果。

## 验收标准
- 详情 Sheet 所有上述行为落地，无硬编码颜色/字号（主题令牌）、统一底部弹层规范（`AppSheet`/`AppDialogs`，禁止裸 `showDialog`/`showModalBottomSheet`）。
- 既有测试全部通过；新增详情 Sheet 测试覆盖所有新行为。
- 360dp 窄屏、大字体、长文本、无 `error`/无 `failKind`/ 缺少可选字段等降级路径不溢出、不崩溃。

## 执行结果（2026-12-18）

已完成并集成：

- **模型/工具**：`DownloadTask` 新增元数据字段与 `isApk`；DTO/PushStream 映射；统一 `downloadStatusLabel/formatBytes/formatDateTime/formatEta`；渠道扩展；`.apk` 大小写无关。
- **详情 Sheet**：精确状态、头部降级、独立错误/缺失 Banner、动态统计网格、带文字主操作 + 次操作、异步 busy、删除双选项（仅删除记录 / 删除文件和记录）、路径展开收起、请求头默认折叠与敏感字段脱敏、分段 1-based/Tooltip/单段隐藏/自适应高度、任务消失空态。
- **页面动作/平台**：`cancelDownload` 异步且仅成功后提示；`deleteDownload({deleteFile})` 区分保留/删除文件；`DownloadFileOpener.openFile` + `MainActivity` `openFile` 分支；`view.dart` 使用公共格式化与精确状态徽标。

验证结果：

- 目标套件（含新增 `download_detail_sheet_test.dart`、`download_file_opener_test.dart`）：`127 passed / 0 failed`。
- 扩展下载相关套件（`test/download` 全目录 + `download_install_api_test.dart`、`download_task_watcher_test.dart`、`agent_download_progress_test.dart`、`detail_downloads_section_test.dart`、`browser_download_coordinator_test.dart`）：`78 passed / 0 failed`。
- `dart analyze` 涉及文件：无新增 error/warning（仅既有 `material.dart` 弃用与既有 info 风格项）。
- `git diff --check` 通过。

说明：本地默认 `flutter` 为 3.44.8/Dart 3.12.2，不满足项目 `sdk: ^3.13.0`，本轮测试与分析均使用仓库对齐的 `/home/hezhihu89/develop/flutter/flutter-3.50.1/bin/flutter` 与 `dart` 完成；Kotlin `openFile` 分支未做 Gradle 真机构建，按既有 `shareFile`/FileProvider 模式实现并静态核查。
