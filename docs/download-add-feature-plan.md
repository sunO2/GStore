# 下载管理页「添加下载」能力实施计划

> 目标：在下载管理页提供完整的“输入下载链接 → 选择保存位置 → 更多选项 → 开始下载”闭环；落地前一轮评估中的一期 MVP、二期体验增强与三期可落地内核扩展。
> 明确边界：当前 Rust 下载内核只支持 HTTP(S) 单文件 GET + Range 分段；本次明确拒绝 `file://`/`content://`/磁力/HLS(m3u8)/POST 表单；每任务独立限速/通用 HTTP 代理不在本轮（`network.proxy_url` 是 GitHub 前缀，内核无通用代理/多限速器接入，避免虚假承诺）。GitHub 自动代理可按任务覆盖（跟随全局 / 直连）。系统公共 Downloads 目录通过 SAF 目录选择 + 完成后复制覆盖。

## 已确认的产品/技术决策

1. **保存位置**：
   - 默认「应用下载目录」（应用私有 `getApplicationSupportDirectory()`，FileProvider 覆盖，支持安装/通知/详情/打开）；
   - 可选「自选文件夹」：复用 `SafWorkspaceFs.pickDirectory()` 选择 SAF 目录；下载仍落应用私有目录，完成后由复制服务流式复制到所选目录（自动重名递增，不覆盖）；应用内副本保留用于管理/安装。
2. **通用下载任务模型**：`kind='file'`、`appId=''`、`version=''`、`appName=displayName ?? fileName`，`dedupKey` 用 URL+destPath 稳定指纹；host 校验对 `kind='file'` 允许空 `app_id`。
3. **高级选项**：请求头（含敏感头遮蔽）、SHA-256、APK 自动安装（默认关闭且仅 `.apk`）、优先级、连接数、冲突策略（keep/replace/append）、严格判重、代理开关（跟随全局 GitHub 前缀/直连）。
4. **预览/导入**：URL 分享文本提取；剪贴板粘贴（自动识别 cURL 或提取 URL）；cURL 导入（GET + headers）；链接预览（最终 URL / 文件名 / 大小 / Content-Type / Range 支持，best-effort）。
5. **文件类型/操作**：按扩展名分类图标与本地图片缩略图；详情页支持打开/分享、文件类型、SHA 校验状态、自定义文件夹复制状态/重试；分组列表通用文件使用文件类型图标。
6. **记忆与冲突**：记住上次保存位置；提交前检查同 URL 已有任务（活动提示 / 已完成询问重新下载）与同名文件存在（确认覆盖）；SAF 目标重名由复制服务自动编号。
7. **Share Intent**：新增 `gstore/download_add_intent` 通道；下载管理页监听期间收到系统分享/外链时直接打开「添加下载」并预填 URL；未监听时保持原浏览器行为不变。

## 文件所有权与并行分工

### Agent R：Rust 核心 / Host / FRB 扩展（独占）
拥有文件：
- `rust/gstore_core/src/download/port.rs`
- `rust/gstore_core/src/download/strategy.rs`
- `rust/gstore_core/tests/core_writes.rs`
- `rust/gstore_host/src/bridge.rs`
- `rust/gstore_host/tests/core_writes.rs`、`rust/gstore_host/tests/download_host_bridge.rs`（及其他因 `DownloadRequest`/`DownloadStartRequest` 构造需补字段的 Rust 测试）
- FRB 生成产物：`rust/gstore_host/src/frb_generated.rs`、`lib/core/rust/generated/bridge.dart`、`lib/core/rust/generated/frb_generated.dart`（通过 codegen 生成，不手改）
- `test/download_api_test.dart`（仅更新 `DownloadStartRequest` 构造新增字段及新字段转发断言）

实现：
1. `gstore_core::download::port::DownloadRequest` 新增字段：
   - `priority: i32`
   - `connections: Option<u32>`
   - `conflict: String`（`keep`/`replace`/`append`）
   - `strict_dedup: bool`
   更新所有 Rust 构造字面量（`strategy.rs`、port tests、core/host 集成测试）。
2. `port.rs`：
   - `start_payload` 向模块发送 snake + camel 兼容键：`priority`、`connections`、`conflict`、`strict_dedup`/`strictDedup`；确认模块 `StartReq` 实际 serde 字段（检查 `gstore_mod_download/src/lib.rs`，必要时兼容正确键名）。
   - `TaskRecord::from_request` 持久化 `priority`（若已有字段/upsert 支持），其他字段无需持久化。
3. `gstore_host/src/bridge.rs`：
   - `DownloadStartRequest` 增加 `priority: i32`、`connections: Option<u32>`、`conflict: String`、`strict_dedup: bool`，实现转换到 `DownloadRequest`。
   - `validate_start_request`：
     - `file_name` / `url` / `dest_path` 非空；
     - `kind == "app"` 或 `kind.is_empty()` 时 `app_id` 必须非空；`kind == "file"` 允许空 `app_id`（其他未知 kind 仍要求 app_id 或明确处理）；
     - `url` 必须以 `http://` 或 `https://` 开头（trim 后）；
     - `conflict` 只能 `keep`/`replace`/`append`（空？建议空视为 keep 或拒绝；请检查现有调用方并定明确）；
     - `connections` 若 Some 须 1..=16；
     - 保持错误前缀 `CORE_E_DOWNLOAD_INVALID_ARG`。
4. 运行 `cd rust/gstore_host && flutter_rust_bridge_codegen generate --config-file frb_config.yaml` 更新 Dart/Rust 生成文件（检查 diff 只含预期字段；如 codegen 改动其它无关内容需说明）。
5. 验证：`cargo test`（`gstore_core`、`gstore_host` 相关及新增校验测试）；`gstore_mod_download` 若需无需改，但确认 payload 键与 StartReq 匹配。
6. 固定 Dart 契约（Agent S/U 依赖）：
   - `rust.DownloadStartRequest` 新字段：`int priority`、`int? connections`、`String conflict`、`bool strictDedup`（FRB camelCase），构造必填；
   - 现有调用方（Agent S 负责 `RustDownloadService`）会补字段；R 负责更新 `test/download_api_test.dart` 的 `_request()`。

### Agent S：Dart 下载服务 / 解析 / 预览 / 保存位置与复制服务（独占）
拥有文件：
- 新建 `lib/core/download/model/manual_download_request.dart`
- 新建 `lib/core/download/download_link_utils.dart`
- 新建 `lib/core/download/download_preview_service.dart`
- 新建 `lib/core/download/manual_download_preferences.dart`
- 新建 `lib/core/download/manual_download_copy_service.dart`
- 修改 `lib/core/module/interfaces/service_interfaces.dart`
- 修改 `lib/core/download/rust/rust_download_service.dart`
- 修改 `lib/core/download/download_file_opener.dart`
- 测试：`test/download_file_opener_test.dart`，新建 `test/download_link_utils_test.dart`、`test/download_preview_service_test.dart`、`test/manual_download_preferences_test.dart`、`test/manual_download_copy_service_test.dart`

固定接口契约（Agent U/P 依赖）：
1. `manual_download_request.dart`：
```dart
enum ManualDownloadDestinationKind { appDirectory, safDirectory }

class ManualDownloadDestination {
  final ManualDownloadDestinationKind kind;
  final String treeUri;
  final String label;
  const ManualDownloadDestination.appDirectory();
  const ManualDownloadDestination.saf({required String treeUri, required String label});
  bool get isSaf;
  String get displayLabel; // 应用下载目录 / label（空则已选文件夹）
  Map<String, Object?> toJson();
  factory ManualDownloadDestination.fromJson(Map<String, Object?> json);
}

class ManualDownloadRequest {
  final String url;
  final String fileName;
  final String? displayName;
  final Map<String, String> headers;
  final String? expectedSha256;
  final bool installAfterDownload;
  final ManualDownloadDestination destination;
  final int priority;
  final int? connections;
  final String conflict; // keep / replace / append
  final bool strictDedup;
  final bool applyAutoProxy;
  const ManualDownloadRequest({required url, required fileName, displayName, headers=const{}, expectedSha256, installAfterDownload=false, destination=const ManualDownloadDestination.appDirectory(), priority=0, connections, conflict='keep', strictDedup=false, applyAutoProxy=true});
  ManualDownloadRequest copyWith(...);
}
```
2. `download_link_utils.dart`：`DownloadLinkUtils` 静态方法与 `el()`/`CurlParseResult`/`DownloadFileKind`：
   - `String? extractFirstUrl(String text)`：提取首个 http(s) URL，去掉末尾标点，支持分享文本；
   - `String? validateHttpUrl(String input)`：trim 后仅允许 http/https 且有 host；返回规范化 URL 或 null；
   - `String sanitizeFileName(String raw, {String fallback = 'download'})`：去路径分隔符/非法控制字符/首尾点空格，保留扩展名，限制合理长度（如 <=160/200），全空回退；
   - `String deriveFileNameFromUrl(String url, {String fallback = 'download'})`：末段 percent-decode，空/`/` 回退，再 sanitize；
   - `bool isApkFileName(String name)` 大小写无关；
   - `String? normalizeSha256(String? input)`：trim/lowercase，64 hex 返回，否则 null（空返回 null）；
   - header 校验：`isValidHeaderName`（RFC token 字符）、`isValidHeaderValue`（禁止 CR/LF/NUL）、`isReservedHeaderName`（range/host/content-length/content-range/connection/transfer-encoding 等禁止覆盖）、`isSensitiveHeaderName`（authorization/cookie/token/secret/password/proxy-authorization/x-api-key 等）、`Map<String,String> sanitizeHeaders(Map raw)`（trim/丢弃非法/去重）；
   - `String manualDedupKey({required String url, required String destPath})`：对规范化 URL + '\n' + destPath 做 SHA-256，返回 `manual:<hex>`（crypto 依赖已有）；
   - `CurlParseResult? tryParseCurl(String input)`：支持 `-H/--header`、`--url`、`-A/--user-agent`、`-e/--referer`、`-b/--cookie`、`-u/--user`（Basic auth header）、`-L/--location`、`-s/--silent`、`-k/--insecure`、`--compressed`（忽略）；`-X/--request` 非 GET 或 `-d/--data` 报错（返回 error，不抛异常）；正确解析单/双引号与转义；`CurlParseResult { String? url; Map<String,String> headers; String? error; List<String> warnings; }`；
   - `enum DownloadFileKind { apk, archive, image, video, audio, document, text, code, model, other }` + `DownloadFileKind classifyDownloadFile(String fileName)` + `String downloadFileKindLabel(DownloadFileKind kind)`（中文：安装包/压缩包/图片/视频/音频/文档/文本/代码/模型/文件）。
3. `download_preview_service.dart`：
   - `class DownloadPreviewInfo { final String? finalUrl; final String? suggestedFileName; final int? contentLength; final String? contentType; final bool supportsRange; }`
   - `class DownloadPreviewService` 单例 `instance`；`Future<DownloadPreviewInfo?> preview({required String url, Map<String,String> headers=const{}, Duration timeout=const Duration(seconds: 10)})`；使用 `dart:io HttpClient` 或 `package:http`，默认 UA + `Accept-Encoding: identity`；HEAD 成功解析 Content-Length/Content-Disposition/Content-Type/最终重定向 URL；HEAD 不可用/无长度时用 `Range: bytes=0-0` GET 并立即关闭响应；解析 `Content-Disposition` 的 `filename*`/`filename`；超时/异常/非 http(s) 返回 null，不抛；测试可注入 `HttpClient` 或本地 `HttpServer`。`close` 资源。
4. `manual_download_preferences.dart`：
```dart
class ManualDownloadPreferences {
  static const String storageKey = 'manual_download_destination_v1';
  static Future<ManualDownloadDestination> load();
  static Future<void> save(ManualDownloadDestination destination);
  static Future<void> reset();
}
```
使用 `SharedPreferences` JSON 存储；读取损坏/缺失回落 appDirectory。
5. `manual_download_copy_service.dart`：
```dart
enum ManualCopyStatus { pending, copying, completed, failed }
class ManualCopyRecord {
  final int taskId;
  final ManualDownloadDestination destination;
  final String fileName;
  final String sourcePath;
  final ManualCopyStatus status;
  final String? error;
  final String? copiedName;
}
class ManualDownloadCopyService extends ChangeNotifier {
  static final ManualDownloadCopyService instance = ...;
  Map<int, ManualCopyRecord> get records;
  ManualCopyRecord? recordFor(int taskId);
  Future<void> start(IDownloadService service); // 幂等；加载持久化 pending；仅在有 pending 时订阅 service.watchAll()；已完成的 seed 任务会处理
  Future<void> track({required int taskId, required ManualDownloadDestination destination, required String fileName, required String sourcePath});
  Future<bool> retryCopy(int taskId);
  @visibleForTesting static Future<String?> Function(ManualDownloadDestination dest, String sourcePath, String fileName)? copyOverride;
  @visibleForTesting Future<void> resetForTest();
}
```
实现：SharedPreferences `manual_download_pending_copies_v1` 持久化 pending/copying/failed 记录，成功复制后从持久化移除但内存保留 completed；使用 `WebDownloadSaver.instance.saveFileTo(WebDownloadLocation(target: WebDownloadTarget.safDirectory, treeUri:..., label:...), sourcePath:..., fileName:...)`（复制重名/流式已有）；监听 `watchAll` 中完成事件，任务取消/失败标记 failed/移除 pending；复制异常标记 failed+error；`copyOverride` 供测试；`ChangeNotifier` 通知详情/UI；dispose/cancel 订阅；禁止重复处理同一 taskId。
6. `service_interfaces.dart`：
   - 扩展 `IDownloadServiceManualAdd on IDownloadService`：`Future<DownloadTask> startManualDownload(ManualDownloadRequest request)`；动态分派实例方法（同现有任务操作模式）或明确 unsupported；保证现有仅实现旧接口的 fake 可编译但不强制实现新方法（用 extension + dynamic，找不到抛 UnsupportedError）。
7. `rust_download_service.dart`：
   - 现有 `DownloadStartRequest` 构造补 `priority: 0, connections: null, conflict: 'keep', strictDedup: false`（**依赖 Agent R 生成的字段名，若 FRB 字段不同以最终生成文件为准**）。
   - 实现实例方法 `Future<DownloadTask> startManualDownload(ManualDownloadRequest request)`：
     - 验证 URL（`validateHttpUrl`），非法抛 `ArgumentError`/`Exception`；
     - fileName 用 `sanitizeFileName`；
     - `destPath = await DownloadPaths.resolveSavePath(fileName: fileName)`；
     - `applyAutoProxy` 为 true 时用 `resolveDownloadUrl(rawUrl, autoProxy: await _readAutoProxyEnabled())`，false 用原 URL；
     - `dedupKey = DownloadLinkUtils.manualDedupKey(url: rawUrl, destPath: destPath)`；
     - `expectedSha256 = normalizeSha256(...)`（非法忽略/不传，同现有语义）；
     - `installAfterDownload = request.installAfterDownload && isApkFileName(fileName)`；
     - `headers = sanitizeHeaders(request.headers)`；
     - 构造 `rust.DownloadStartRequest(appId:'', appName: displayName非空?displayName:fileName, version:'', fileName, url, destPath, kind:'file', resourceId:'', resourceVersion:'', dedupKey, expectedSha256, installAfterDownload, headers, priority, connections, conflict, strictDedup)`；
     - `await _ensureCoreReady(); id=await DownloadFacade.instance.start(req); dto=await get(id) ...; task=toDownloadTask`;
     - 若 `request.destination.isSaf` 且 `task.id != null`：`await ManualDownloadCopyService.instance.track(taskId: task.id!, destination:..., fileName: task.fileName.isEmpty?fileName:task.fileName, sourcePath: task.filePath)`；
     - 返回 task；错误让上层捕获。
8. `download_file_opener.dart`：新增 `static Future<bool> shareFile(String path, {String? mimeType, String? title, String? subject})`，调用同一通道 `shareFile`（MainActivity 已有），失败返回 false 并 debugPrint；测试补 mock。
9. 测试：纯函数/预览（本地 HttpServer）/偏好/复制服务（注入 copyOverride + fake service/watch stream）/shareFile；使用明确工具路径。

### Agent U：添加下载 Sheet + 页面/Provider 接入（独占）
拥有文件：
- 新建 `lib/page/download/widgets/download_add_sheet.dart`
- `lib/page/download/view.dart`
- `lib/page/download/download_page_providers.dart`
- 测试：`test/download_manager_view_test.dart`、新建 `test/download_add_sheet_test.dart`、如需要新增 `test/download_manual_page_integration_test.dart`（不要改其他 agent 测试）

依赖契约（Agent S/P 提供，按此编码）：
- `ManualDownloadRequest`/`ManualDownloadDestination`/`ManualDownloadPreferences`；
- `IDownloadServiceManualAdd.startManualDownload` 扩展；
- `DownloadLinkUtils`、`DownloadPreviewService`；
- `ManualDownloadCopyService.instance.start(...)`；
- `DownloadShareIntent.watch()`（Agent P 新建 `lib/core/download/download_share_intent.dart`，提供 `static Stream<String> watch()` 与 `@visibleForTesting static Stream<String>? streamOverride`）；
- `DownloadFileTypeIcon`（Agent P 新建 `lib/page/download/widgets/download_file_type_icon.dart`，`DownloadFileTypeIcon({required String fileName, String? filePath, double size=48, bool completed=false})`）。

实现：
1. **入口**：
   - `DownloadManager` AppBar 增加 `IconButton(key: Key('download_add_button'), tooltip:'添加下载', icon: TablerIcons.plus)`，打开 `showDownloadAddSheet(context)`；
   - 空态增加 `FilledButton.icon` 按钮（`key: Key('download_add_empty_button')`）文案「添加下载」；
   - `_DownloadManagerState` 监听 `DownloadShareIntent.watch()`（initState/dispose 取消），收到 URL 时打开 add sheet 并预填 `initialUrl`（post-frame，避免 build 中开弹层；测试可覆盖 streamOverride）；
   - 可能其他入口（菜单不强制）。
2. **`showDownloadAddSheet(BuildContext context, {String? initialUrl})`**：
   - 使用 `AppSheet.showCustom` + `AppSheetScaffold(title:'添加下载', icon: link/plus, actions: [取消, 开始下载 FilledButton])`，表单可滚动；不硬编码颜色/字号，全部主题令牌；
   - 表单状态（ConsumerStatefulWidget）：
     - **URL** 输入框（controller、自动填充 initialUrl；支持从粘贴文本提取 URL / cURL）；onChanged 如果文件名未被用户手动编辑则自动更新文件名；错误文案展示；
     - **粘贴按钮**：读 Clipboard；若 `tryParseCurl` 有结果则填入 URL + headers + 提示；若错误展示解析错误；否则 `extractFirstUrl` 填入；无结果提示；
     - **cURL 导入**：一个「导入 cURL」按钮（可打开统一 `AppDialogs.showContentSheet` 多行输入 + 导入），或粘贴按钮自动识别；用户导入后填充 headers；（测试可覆盖 Clipboard seam? 使用 WidgetTester 设置 clipboard mock 或注入；如难测试可提供静态 seam）；
     - **解析链接**按钮：调用 `DownloadPreviewService.instance.preview(url, headers: 已填写有效 headers)`，loading/结果/失败 best-effort；展示最终 URL 简要、大小（formatBytes）、Content-Type、Range 支持；若用户未手改文件名且预览有 suggestedFileName 则更新文件名输入；
     - **文件名** 输入框 + 后缀/清理提示；校验 sanitize 后非空；
     - **保存位置**：
       - `SegmentedButton<ManualDownloadDestinationKind>` 或 radio：应用下载目录 / 自选文件夹；
       - 自选时显示「选择文件夹」按钮（`SafWorkspaceFs.pickDirectory()`，支持 `@visibleForTesting` 注入 seam）；已选显示文件夹名 + 更换/清除；说明文案「下载完成后自动复制副本到该文件夹，应用内保留用于管理/安装」；
       - 初始从 `ManualDownloadPreferences.load()` 读取（测试注入 SharedPreferences mock 或 prefs seam）；提交成功后 `save` 所选 destination；
     - **高级选项**折叠区域（ExpansionTile 或自定义展开）：
       - 请求头列表：key/value 行式输入，添加/删除；敏感头默认 `obscureText`（give/可见切换可选）；校验非法/保留头实时错误；显示提示；
       - SHA-256 输入 + 校验（64 hex 或空）；
       - 自动安装开关：仅当最终文件名 `.apk` 时显示/可用；默认 false；说明仅 APK 可安装；
       - 传输选项：优先级（数字输入，范围 -100..100 或类似，默认 0）、连接数（不设置/1/2/4/8/16 下拉，null=跟随全局）、冲突策略（保持已有 keep / 重新下载 replace / 另存一份 append）、严格判重开关、GitHub 自动代理开关（默认 true，文案「GitHub 链接使用全局代理（关闭则直连）」）；
       - 初始默认值符合 `ManualDownloadRequest`；
     - **提交校验**：
       - URL、文件名、SHA、headers 校验；
       - 读取当前 provider state 检测同 URL 已有任务：活动任务 → 提示「已有相同链接任务正在进行」并阻止/或提供查看；已完成/失败/暂停 → 确认「已有记录，是否重新下载覆盖？」确认则 `conflict='replace'`；取消返回表单；
       - 检查应用内 staging 文件已存在（`DownloadPaths.resolveSavePath(fileName: fileName)` + `File.exists`，异步）→ 确认覆盖；取消回到表单；可用 `File.exists` seam for tests；
       - 提交调用 provider 方法（见下），busy 状态禁用按钮/loading。
     - 成功后 `Navigator.pop` + `AppDialogs.showSuccess('已添加下载：$fileName')`（或 provider 不重复提示）；失败保持表单/提示错误。
3. **Provider 扩展** `DownloadManagerNotifier`：
   - `Future<DownloadTask?> addManualDownload(ManualDownloadRequest request, {bool replaceExisting = false})`：
     - 使用 `_service ?? ModuleManager.instance.get<IDownloadService>()`，若 null `AppDialogs.showWarning('下载模块未启用')` 返回 null；
     - `final effective = replaceExisting ? request.copyWith(conflict:'replace') : request;`
     - `try { final task = await service.startManualDownload(effective); state = state.copyWith(filter: DownloadFilter.all); await loadTasks(force: true); return task; } catch (e,st) { appLog.error...; AppDialogs.showError('添加下载失败：$e'); return null; }`
     - 测试 fake service 可通过实现 `startManualDownload` 实例方法配合扩展动态分派；注意现有 fakes 编译不受影响。
   - `build()` 中启动复制服务：`unawaited(ManualDownloadCopyService.instance.start(RustDownloadService.instance).catchError(...))`（确保测试 fake notifier build 不触发真服务报错；加 try/catch/unawaited）。
   - 删除/清空确认文案补充「自定义文件夹中的副本不会被删除」；批量动作广播/刷新保持现有行为。
   - 文件类型图标接入：在 View 分组卡片 `_buildAppIcon`/组头中，若组内所有任务 appId 为空/kind=='file'，改用 `DownloadFileTypeIcon(fileName: first.fileName, filePath: first.filePath, size: AppSpacing.massive, completed: first.isCompleted)`；否则保持 `DownloadAppIcon`。（依赖 Agent P 新 widget；最终集成编译。）
4. **测试**：
   - 更新 `test/download_manager_view_test.dart` 适配新增 AppBar 按钮/空态按钮/可能 Icons/finders（保持既有断言）；
   - 新增 `test/download_add_sheet_test.dart`：打开 sheet 表单渲染、URL 输入/校验/自动文件名、粘贴提取/ cURL 识别（mock Clipboard via `TestDefaultBinaryMessenger` 或 seam）、预览成功/失败（service seam 可注入 override）、保存位置切换/选文件夹（inject picker seam）、高级项 headers/SHA/自动安装 APK 条件/priority/connections/conflict/proxy、同名/同 URL 冲突确认、提交调用 provider fake 并关闭/错误提示、320dp/大字体不溢出；
   - Provider 集成测试可在 `test/download_add_sheet_test.dart` 或新文件：fake service 实现 `startManualDownload` 返回任务，验证 `addManualDownload` 调服务、切 filter/刷新/失败提示；复制服务启动不炸；`ManualDownloadRequest` 字段传递正确。

### Agent P：平台 Share Intent + 详情页文件类型/分享/复制状态（独占）
拥有文件：
- 新建 `lib/core/download/download_share_intent.dart`
- 新建 `lib/page/download/widgets/download_file_type_icon.dart`
- 修改 `lib/page/download/widgets/download_detail_sheet.dart`
- 修改 `android/app/src/main/kotlin/com/suno2/gstore/MainActivity.kt`
- 测试：`test/download_detail_sheet_test.dart`、可新建 `test/download_file_type_icon_test.dart`、`test/download_share_intent_test.dart`

契约（Agent S/U 依赖）：
1. `download_share_intent.dart`：
```dart
class DownloadShareIntent {
  static const String channelName = 'gstore/download_add_intent';
  static Stream<String> watch();
  @visibleForTesting static Stream<String>? streamOverride;
}
```
`watch()` 返回广播流：若 `streamOverride != null` 返回它；否则通过 EventChannel 接收字符串，忽略非 http(s) 与异常（MissingPlugin etc），可安全多订阅/异常降级；Android 侧仅当本页正在监听（sink 非空）时把外部分享/VIEW 的 http(s) 链接送到该通道，避免与现有浏览器 intent 抢流；未监听时保持原 `gstore/browser_intent` 行为不变。
2. `download_file_type_icon.dart`：
```dart
class DownloadFileTypeIcon extends StatelessWidget {
  const DownloadFileTypeIcon({super.key, required this.fileName, this.filePath, this.size = 48, this.completed = false});
}
```
用 Agent S 的 `classifyDownloadFile`/中文标签；APK/zip/image/video/audio/document/text/code/model/other 选 Tabler 图标 + 主题色背景圆角/容器；`completed && filePath != null && kind == image` 时用 `Image.file(cacheWidth/cacheHeight)` 缩略图（失败回退图标）；支持 `Semantics`/`Tooltip` 文件类型标签；无硬编码颜色/字号。
3. 详情页 `download_detail_sheet.dart`：
   - 头部：当 `task.kind == 'file' && task.appId.isEmpty`（或 appId 空且非 app）用 `DownloadFileTypeIcon(fileName: task.fileName, filePath: task.filePath, completed: task.status == completed)` 替代 `DownloadAppIcon`；普通应用保持原图标；
   - 统计信息补充：`文件类型`（`classifyDownloadFile` 中文标签 + maybe 扩展名）、`资源标识`（resourceId 非空时）、校验信息保留 expected/actual；SHA 状态更明确（如「期望 SHA-256 / 已校验 / 校验不一致」按 available 字段展示，简洁摘要）；
   - 复制状态：`ListenableBuilder(listenable: ManualDownloadCopyService.instance)` 或 AnimatedBuilder；若 `records[task.id]` 存在，在基本信息或独立区块展示：
     - 目标文件夹 label + 状态文案（等待复制/复制中/已复制（copiedName）/复制失败（error））
     - 失败时显示「重试复制」按钮调用 `ManualDownloadCopyService.instance.retryCopy(task.id)`（busy guard，成功/失败提示）；保留复制完成后备注自定义文件夹副本不受删除影响；
   - 次操作：已完成且未缺失、文件存在/非 APK 已打开；新增「分享」按钮（`DownloadFileOpener.shareFile(task.filePath, title: displayName)`，成功后 AppDialogs? 可仅提示失败），放在次操作 Wrap 中；对 APK 也可分享（可保留安装主操作）；保持现有打开文件/复制/删除/主操作行为/测试文案；
   - 删除确认文案补充「自定义文件夹中的副本不会被删除」；确认双选项仍保留；
   - 详情页大字体/320dp 仍不溢出。
4. Android MainActivity.kt：
   - 在 `configureFlutterEngine` 注册 EventChannel `gstore/download_add_intent`；`downloadAddSink`/`pendingDownloadAddUrl`（可选）；`handleBrowserIntent` 中当 sink 存在时，对 http(s) `ACTION_VIEW`/`ACTION_SEND` 提取 URL 发到下载 add 通道并 return（不发送 browser 通道）；sink 不存在时保持现有 browser 逻辑；onListen flush pending；onCancel 清 sink；不新增权限/不改 manifest；ACTION_SEND 文本提取沿用 `extractFirstUrl` 校验 http(s)。
   - 注意 `onNewIntent` 已调用 `handleBrowserIntent`? 检查/确保分享在热启动时也能到达；若未调用则补。
5. 测试：更新/新增详情 sheet 测试（文件类型图标、图片缩略图、分享按钮调用 mock channel、复制状态 pending/copying/completed/failed + retry、删除文案、细节文案兼容）；新增 `DownloadFileTypeIcon` 测试（各类型/图片缩略图回退/Semantics/窄屏）；`DownloadShareIntent` 测试用 `streamOverride` 验证多监听/过滤/取消；保持既有 48+ 测试通过。

### Agent D（主 Agent）：集成/验收
- 解决跨 agent 接口（FRB 字段、`ManualDownloadRequest`、`DownloadShareIntent`、`DownloadFileTypeIcon`、provider/UI）。
- 运行：
  - Rust：`cargo test`（`gstore_core`、`gstore_host`、如影响 `gstore_mod_download`）
  - Flutter 3.50.1：新增及既有下载测试（`test/download*`、`test/download/**`、detail/hero/icon/manager 等）
  - `dart analyze` 涉及文件无新增 error/warning（既有 material 弃用 info 除外）
  - `git diff --check`
- 更新计划文档执行结果；若 Kotlin/RS build 未验证说明。

## 验收清单
- [x] 下载管理页 AppBar/空态可打开「添加下载」Sheet；从剪贴板/分享 Intent 可预填 URL；cURL/分享文本可导入。
- [x] URL 提取/校验/文件名推导与清洗/SHA/headers 校验/敏感头遮蔽/保留头拦截完整。
- [x] 保存位置支持应用下载目录与 SAF 自定义文件夹，记住上次选择，完成后自动复制+重名编号+失败重试/状态展示。
- [x] 预览解析 best-effort 展示最终 URL/文件名/大小/Content-Type/Range。
- [x] 通用下载以 `kind=file`、空 appId、稳定 dedupKey 启动；Rust host 校验允许 file 空 appId；priority/connections/conflict/strictDedup 端到端透传并生成 FRB。
- [x] 同 URL 已有任务/同名文件覆盖提示；APK 自动安装仅 APK 可选且默认关闭；GitHub 代理可覆盖。
- [x] 文件类型图标/本地图片缩略图；详情页打开/分享/复制状态/重试；列表通用文件使用文件类型图标。
- [x] 所有新增/既有相关测试通过；无硬编码颜色字号；统一 AppSheet/AppDialogs。

## 执行结果（2026-12-18）

已完成并集成：

- **Rust / FRB（Agent R）**：`DownloadRequest` / `DownloadStartRequest` 新增 `priority/connections/conflict/strictDedup`；`start_payload`、`TaskRecord` priority 持久化、host `kind=file` 空 app_id、http(s)/conflict/connections 校验已完成；FRB codegen 已重新生成；Rust/Native 测试通过。
- **Dart 服务层（Agent S）**：新增 `manual_download_request.dart`、`download_link_utils.dart`、`download_preview_service.dart`、`manual_download_preferences.dart`、`manual_download_copy_service.dart`；`IDownloadServiceManualAdd.startManualDownload` 实现与 `RustDownloadService` 接入完成；`DownloadFileOpener.shareFile` 完成；相关 70 项测试通过。
- **添加下载 UI（Agent U）**：新增 `download_add_sheet.dart`（粘贴/cURL、链接预览、文件名清洗、应用目录/SAF 选择、高级选项、冲突处理、busy、320dp 大字体）；View AppBar/空态入口与分享 Intent 监听、通用文件分组图标、Provider `addManualDownload` 与复制服务启动集成完成；相关测试通过。
- **平台 / 详情（Agent P）**：新增 `DownloadShareIntent` 与 `DownloadFileTypeIcon`；MainActivity 新增 `gstore/download_add_intent` 且监听时优先路由；详情页文件类型/图片缩略图/分享/校验摘要/复制状态与重试/删除提示完成；相关 55 项测试通过。

验证结果：

- 下载相关目标套件（根目录下载/新增测试 + `test/download`）：全部通过（分别约 **256** 与 **54** 项；扩展根测试集 419 项中仅既有 `module_downloader_test.dart` 8 项因 Flutter 测试 HttpOverrides 返回 400 的既有环境问题失败，与本轮改动无关）。
- Rust：`gstore_core` download 20 项、`gstore_host` download_api 10 / download_host_bridge 4 / core_writes 7 项通过；`gstore_mod_download` StartReq 兼容测试通过。
- `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh`：**PASS**（new findings 0）。
- `git diff --check`：通过。

未验证/边界：
- 未执行 Android Gradle/Release APK 与真机验证（SAF 选择器/系统分享/文件打开/分享/复制实际落盘需真机验证）；Kotlin 修改已静态审查。
- 前轮明确不支持的 HLS/磁力/POST、每任务独立限速/通用 HTTP 代理未实现；表单对 m3u8 给出明确拒绝提示，GitHub 自动代理仅按任务开关覆盖。
- 既有 `test/module_downloader_test.dart` 的 8 项失败为 Flutter Test 默认 mock HttpClient 拦截 loopback 的既有环境问题，与本轮无关。
