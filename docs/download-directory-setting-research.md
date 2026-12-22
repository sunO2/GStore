# 下载目录配置研究报告

日期：2026-12-22  
范围：仅调研，不修改业务代码、测试或构建文件。  
关联计划：`docs/download-notification-vibrate-fix-plan.md` 中「问题 2 / Agent 3」部分。

---

## 0. 结论摘要

1. **当前所有下载（应用下载、手动链接下载、更新/Agent/网页触发的下载）最终都由 Dart 侧解析成绝对路径 `destPath`，默认强制落在应用私有目录 `getApplicationSupportDirectory()`**，即 Android `/data/user/0/<pkg>/files`。这是刻意的设计：`res/xml/file_paths.xml` 的 `<files-path path="."/>` 覆盖该目录，系统安装器经 `FileProvider.getUriForFile` 才能读到 APK（`lib/core/download/download_paths.dart:18-32`、`android/app/src/main/res/xml/file_paths.xml:5-10`）。
2. **不能简单把 `destPath` 指向任意外部目录或 SAF tree URI**：
   - SAF（`content://`）不是文件系统路径，Rust 下载引擎的分段 `.part{i}`、随机写、原子 rename、断点续传都无法直接写入；现有 SAF 能力是「先下载到应用私有目录，完成后复制副本」（`ManualDownloadCopyService` / `WebDownloadSaver`）。
   - 公共外部存储（`/sdcard/Download` 等）在 Android 10+ Scoped Storage 下不能靠普通 `dart:io` / Rust 文件 API 任意写；申请 `MANAGE_EXTERNAL_STORAGE` 成本和上架风险高（当前 Manifest 未声明）。
   - APK 安装仍依赖内部可读路径或 FileProvider 覆盖的路径；仅把 APK 放进 SAF 副本会导致应用内安装失败。
3. **推荐分阶段实现**：
   - **Phase 1（最小闭环）**：默认值保持「应用私有目录」不变；新增「下载目录」配置，支持在应用私有 `files/` 下选择**安全子目录**（`app_subdir`）；可选再评估「应用专属外部下载目录」（`external_app`，`Android/data/<pkg>/files/downloads`，无需权限且已被现有 `file_paths.xml` 的 `<external-files-path path="downloads"/>` 覆盖）。所有引擎路径能力（APK 安装、断点续传、分段、原子重命名、清理、已存任务）完整保留。
   - **Phase 2**：支持用户经 SAF 选择「自选文件夹」，定位为**完成后自动复制副本**（`saf_copy`），复用并泛化现有 `ManualDownloadCopyService`，引擎主落盘仍在应用目录；UI 明确标注「应用内保留副本用于管理与安装」。
   - **明确不推荐**：直接把 `destPath` 设成 SAF tree URI、直接写公共 Downloads、依赖 `MANAGE_EXTERNAL_STORAGE`、让 MediaStore 成为下载引擎目标。
4. **切换目录只影响新任务，不迁移旧任务**：Rust 模块库 `download_task.file_path` 与核心库 `download_task.dest_path` 都是持久化绝对路径；旧任务的继续/重试/重新下载/删除/安装都按已存路径工作，切换配置不会破坏旧文件。注意应用下载的 `dedup_key` 不包含目录，若旧任务已完成且文件存在，`conflict=keep` 可能直接复用旧任务而不是在新目录重下（需在 UI/策略中明确处理）。

---

## 1. 现有下载设置入口与结构

### 1.1 入口

- 设置页入口：`lib/page/settings/settings_page.dart:796-812`  
  `_buildDownloadSection` 只有一项「下载设置」，副标题「多段下载 · 并发数 · 仅 WiFi · 重试次数 · GitHub 代理」，点击调用 `showDownloadSettingsSheet(context)`。
- 下载管理页入口：`lib/page/download/view.dart:270-271`  
  AppBar 的「下载设置」按钮打开同一个弹层。
- 弹层统一入口：`lib/page/download/download_settings_sheet.dart:19-24`  
  使用 `AppSheet.showCustom<void>(context: context, builder: ...)`；主体使用 `AppSheetScaffold`（`download_settings_sheet.dart:47-96`）。

### 1.2 现有设置项与读取/保存方式

`_DownloadSettingsSheet`（`download_settings_sheet.dart:27-98`）结构：

- 标题「下载设置」，副标题「传输与代理设置」，右上角「完成」关闭。
- 分组「传输」：
  1. 多段下载：`ConfigKeys.downloadMultiSegmentEnabled`（`_MultiSegmentDownloadTile`，337-410）
  2. 最大并发下载数：`ConfigKeys.downloadMaxConcurrent`（滑块 1-10，416-507）
  3. 仅 WiFi 下载：`ConfigKeys.downloadWifiOnly`（UI-only 偏好，文档注释已说明 Rust 模块不消费，518-590）
  4. 最大重试次数：`ConfigKeys.downloadMaxRetries`（滑块 0-5，596-685）
- 分组「网络」：
  - GitHub 代理：`_GitHubProxySection`（104-331），输入框/预设即生效 + 「应用代理」归一化保存；自动代理开关写 `ConfigKeys.downloadAutoProxyEnabled`（185-204）。
  - 代理 URL 通过 `updateProxy(value)` 保存（`getProxy()` 读取，旧函数封装）。
- 每项外层包 `ConfigReactive(keys: {key}, child: ...)`（`download_settings_sheet.dart:68-89`），用于监听 `ConfigService.onChange` 外部变更后重建子树（`lib/core/design/config_reactive.dart:8-25, 70-112`）。
- 单项组件普遍是 `StatefulWidget`：`initState` 调 `ConfigService.instance.getT<T>` 读取一次，写入用 `ConfigService.instance.set(key, value, source: ConfigChangeSource.user)`，乐观更新/失败处理按组件各自实现。示例：多段下载 `download_settings_sheet.dart:355-393`，并发数 `435-474`。
- UI 约定：
  - 颜色/字体全部走 `Theme.of(context)` / `theme.colorScheme` / `theme.textTheme`；
  - 图标用 `TablerIcons` + `AppTypography.iconMD`；
  - 文字色 `${scheme.onSurfaceVariant}`；
  - 弹层/确认框走 `AppSheet`、`AppDialogs`；
  - Tile 采用 `SwitchListTile` / `ListTile` / `Slider`；
  - 当前 `content` 外层显式包 `Material(type: MaterialType.transparency)` 以承载 `ListTile` 水波纹（`download_settings_sheet.dart:57-64`）。
- 新增「下载目录」时应继续遵守：放在同一弹层、走 `ConfigReactive`、使用主题令牌、用 `AppSheet`/`AppDialogs`，不要在设置页另起入口或只用手写 `showModalBottomSheet`。

### 1.3 `download_page_providers.dart` 中与设置相关的逻辑

文件 `lib/page/download/download_page_providers.dart` 主要是下载页状态管理，但有两个初始化副作用会影响目录/复制能力：

- `DownloadManagerNotifier.build()`（236-263）：
  - 启动 `DownloadTaskWatcher.instance.start(RustDownloadService.instance)`（通知 + 自动安装）；
  - 启动 `ManualDownloadCopyService.instance.start(RustDownloadService.instance)`（幂等，用于手动下载的 SAF 副本持久化恢复）。
- 安装 `installApp`（985-1033）直接把 `downStatus.filePath` 传给 `InstallManager.installApk`；删除 `deleteDownload`（1326-1369）在移除任务后按 `downStatus.filePath` 清理内部文件。两者都假设任务路径是真实文件系统绝对路径。
- 文件存在性检查 `_refreshMissingFiles`（393-419）与 `File(task.filePath).exists()`（428）也依赖持久化路径。

目前该 Provider 文件中没有读取「下载目录设置」的逻辑；后续需在任务启动前（服务层）读取配置，而不是在 UI 层拼路径。

---

## 2. 当前下载落盘路径解析完整链路

### 2.1 唯一解析规则：`DownloadPaths.resolveSavePath`

`lib/core/download/download_paths.dart:9-47`：

```dart
static Future<String> resolveSavePath({
  String? saveFileName,
  required String fileName,
  Future<Directory?> Function()? downloadsDirProvider,
  Future<Directory> Function()? docsDirProvider,
}) async {
  if (saveFileName != null && saveFileName.startsWith('/')) {
    return saveFileName; // 显式绝对路径直接采用
  }
  final injectedDownloadDir =
      downloadsDirProvider == null ? null : await downloadsDirProvider();
  final dir = injectedDownloadDir ??
      await (docsDirProvider ?? getApplicationSupportDirectory)();
  return '${dir.path}/$fileName';
}
```

关键点：

- 若调用方传了以 `/` 开头的 `saveFileName`，**绝对路径优先、原样返回**。
- 否则按「注入 downloadsDir（仅测试 seam）→ docsDirProvider → `getApplicationSupportDirectory()`」解析。
- 生产环境实际传入的 `docsDir` 由 `RustDownloadService` 用 `(await getApplicationSupportDirectory()).path` 提供（见下）。
- 注释明确说明必须落 `files/` 的原因：`file_paths.xml` 的 FileProvider 根覆盖 `<files-path path="."/>`，且旧默认 `getDownloadsDirectory()` 在本机可能返回 null、旧 `getApplicationDocumentsDirectory()`（`app_flutter`）不在 FileProvider 覆盖范围内，曾导致 APK 安装器无响应（`download_paths.dart:18-26`）。
- 测试 fixture：`test/fixtures/download_path_cases.json` 覆盖绝对路径优先、downloadsDir 优先、docsDir 回退、嵌套文件名、相对 saveFileName 回退等 6 个用例；改动解析规则必须保持这些契约或同步更新测试。

### 2.2 `CoreDownloadBuilder.build`

`lib/core/download/core_download_builder.dart:53-93`：

- 构造 `CoreDownloadRequest`（与 Rust `gstore_core::download::port::DownloadRequest` 字段一一对应，包含 `destPath`，12-42）。
- `build` 调用 `DownloadPaths.resolveSavePath`（69-75），把 `downloadsDir` / `docsDir` 包成 provider 传入；`destPath` 写入请求（84）。
- 日志：`appLog.info('download: destPath=$destPath')`（76），用于核对 FileProvider 覆盖范围。
- `dedupKey: 'app:$appId:$version:$fileName'`（88），**不包含 destPath**。
- `CoreDownloadRequest` 消费方 `RustDownloadService._downloadViaCore` 通过 `DownloadFacade.instance.start(rust.DownloadStartRequest(... destPath: core.destPath ...))` 启动核心任务（`rust_download_service.dart:273-293`）。

### 2.3 `RustDownloadService`

`lib/core/download/rust/rust_download_service.dart`：

- `download(...)`（124-153）：读取 `downloadAutoProxyEnabled`，调用 `_downloadViaCore`。
- `downloadWithContext(...)`（156-186）：取惰性 URL，`saveFileName: request.savePath ?? saveFileName`（180），透传 headers / expectedSha256 / expectedSignerSha256。
- `_downloadViaCore(...)`（192-300）：
  - 首部注释再次强调：非绝对 `saveFileName` 时目录必须在 FileProvider `<files-path>` 根内，app support `/data/user/0/<pkg>/files` 被覆盖，`app_flutter` 不被覆盖（223-228）。
  - 目录解析（229-231）：
    ```dart
    final docsDir = saveFileName != null && saveFileName.startsWith('/')
        ? ''
        : (await getApplicationSupportDirectory()).path;
    ```
  - 调 `CoreDownloadBuilder.build(... docsDir: docsDir ...)`（232-243）。
  - `ApkExpectedSignerRegistry.register(filePath: core.destPath, ...)`（248-254），按路径登记签名指纹。
  - `forceDownload` 时 `_restartForDest(core.destPath)`（260-263, 383-399）：按 `destPath` 找历史任务并 restart。
  - 启动前确保 watcher（269-271），然后 `DownloadFacade.instance.start`（273-293）。
- 手动下载 `startManualDownload`（309-380）：
  - `fileName = sanitizeFileName(request.fileName)`（314）；
  - `destPath = await DownloadPaths.resolveSavePath(fileName: fileName)`（315）——**没有传目录参数**，因此固定走默认 `getApplicationSupportDirectory()`；
  - `dedupKey = manualDedupKey(url: rawUrl, destPath: destPath)`（319-320），同时含 URL 与 destPath；
  - `kind: 'file'`、`appId: ''`，`installAfterDownload` 仅在 APK 文件名时为 true（330-331）；
  - 如果 `request.destination.isSaf && task.id != null`，登记 `ManualDownloadCopyService.track(taskId, destination, fileName, sourcePath: task.filePath)`（371-378）——**SAF 仅作为完成后副本目标，不改变引擎主 destPath**。

### 2.4 策略层是否自行决定 `savePath`

- `BaseDownloadStrategy.buildBaseRequest` 明确 `savePath: null`（`lib/core/download/strategy/BaseDownloadStrategy.dart:45-72`），注释「不包含保存路径，由 DownloadManager 填充」。
- 5 个策略实现都只是构造请求 URL / headers / sha256 / signer：
  - `LocalDbDownloadStrategy.dart:9-41`
  - `GitHubDownloadStrategy.dart:9-57`
  - `HttpDownloadStrategy.dart:11-33`
  - `VivoDownloadStrategy.dart:11-52`
  - `FdroidDownloadStrategy.dart:12-65`
- 结论：**应用下载策略层不决定 savePath**，最终目录由 `DownloadPaths` / `RustDownloadService` 统一决定；手动下载也复用 `DownloadPaths`。因此把目录配置收敛在解析层即可覆盖所有渠道。
- Rust 侧镜像规则：`rust/gstore_core/src/download/strategy.rs:1-29` 的 `resolve_save_path(downloads_dir, docs_dir, save_file_name, file_name)` 与 Dart 规则一致（绝对 `save_file_name` 优先，否则 `downloads_dir ?? docs_dir` 拼接）；`LocalDbStrategy::build` 使用它（54-84）。当前运行时实际 `start` 由 Dart 传完整 `dest_path`，Rust 规则主要服务于测试/迁移/parity 路径；如果未来在 Rust 侧引入目录配置，需保持两边一致。

### 2.5 手动下载的配置/复制机制（可复用性）

- `lib/core/download/manual_download_preferences.dart`：
  - SharedPreferences key `manual_download_destination_v1`（16）；
  - `load()` 缺失/损坏回落到 `ManualDownloadDestination.appDirectory()`（19-39）；
  - `save()` / `reset()` 写 JSON（42-59）。
  - 注意：它保存的是**手动添加下载弹层上次选择的保存位置**，不是全局默认下载目录，且不走 `ConfigService`，不会自动进入配置备份。
- `lib/core/download/model/manual_download_request.dart:8-80`：`ManualDownloadDestinationKind { appDirectory, safDirectory }`，`treeUri` + `label`，`isSaf` 需 kind 为 saf 且 treeUri 非空。
- SAF 选择器：`lib/core/agent/workspace/saf_workspace_fs.dart:28-37` `pickDirectory()` → MethodChannel `gstore/saf_workspace`；`SafWorkspaceChannel.kt:50-74` 使用 `ACTION_OPEN_DOCUMENT_TREE` 并 `takePersistableUriPermission(READ|WRITE)`；`hasPermission`（`SafWorkspaceChannel.kt:174`）可检测授权是否仍有效。
- `ManualDownloadCopyService`（`lib/core/download/manual_download_copy_service.dart`）：
  - 文件头说明：下载本体仍落应用私有目录，完成后流式复制到所选 SAF 目录，重名编号复用 `WebDownloadSaver.saveFileTo`（1-7）。
  - `track` 仅对 `destination.isSaf` 生效，写入 `ManualCopyRecord`（含 taskId / destination / fileName / sourcePath / status / copiedName）并持久化到 SharedPreferences key `manual_download_pending_copies_v1`（140-142, 192-216）。
  - 仅存在 pending 记录时才订阅任务流（248-268），按 taskId 查记录，任务完成时执行复制（278-321）。
  - `_copyRecord` 调 `WebDownloadSaver.instance.saveFileTo(...)`，失败记录 error，进程死亡后 `copying` 恢复为 `pending`（323-408）。
  - 记录在内存中保留 completed 供详情页展示，持久化时排除 completed（410-428）。
- `WebDownloadSaver.saveFileTo`（`lib/core/webview/web_download_saver.dart:67-110`）：
  - 重名校验：`_uniqueName` 追加 ` (1)`、` (2)`…，避免覆盖（93-111）；
  - 通过 `SafWorkspaceFs.copyFileIntoTree` 流式拷贝（`SafWorkspaceChannel.kt:113-121` → `writeFileFromPath`）。
- 浏览器下载也已采用同样范式：`WebDownloadLocation`（`lib/core/webview/web_download_location.dart:6-128`）有 `appDownloads` / `safDirectory`，`askEachTime` 默认 true，单独 SharedPreferences key `web_download_location_v1`。
- **可复用结论**：自定义目录的「复制到 SAF」机制现成，已有持久化、重试、重名编号、进程恢复；但它目前只针对手动下载的 SAF 目标。若要做全局「下载目录 = SAF 副本」，需要泛化到所有任务（应用下载、更新、Agent 等）并在启动任务时登记记录，而不是另起一套复制逻辑。

### 2.6 Rust 下载模块 / DB 的 `dest_path` 持久化与断点续传依赖

- 核心库 schema：`rust/gstore_core/migrations/V1__core_schema.sql:137-140`，`download_task` 表含 `dest_path TEXT`；核心下载 DTO 读取 `dest_path`（`rust/gstore_core/src/download.rs:19-70`）。
- 模块库 schema：`rust/gstore_mod_download/src/store.rs:105-151`，`download_task` 表含 `file_path TEXT NOT NULL`（115）；`store.rs:19-20` 当前 `SCHEMA_VERSION = 4`，v1-v4 迁移均在事务中幂等执行（94-...）。
- 端口映射：`rust/gstore_core/src/download/port.rs:28` 请求有 `dest_path`，写入任务行/读回任务行（例如 552、594、636、787-788、840-911）；`gstore_core/tests` 与 parity 测试也直接校验 `dest_path` 持久化。
- 分段/续传依赖（`rust/gstore_mod_download/src/engine.rs`）：
  - `.part{i}` 紧邻目标文件：`part_path(dest, index) = "{dest}.part{index}"`（981-982）；
  - 写入前创建父目录（1128-1130, 1311-1313, 1414-1417）；
  - 合并阶段先写临时 `.merge` 文件，同一目录内 `tokio::fs::rename(&tmp, dest)` 原子替换（1404-1472）；
  - 服务器变更/校验失败清理分段与临时文件（`cleanup_parts`，1476-1482；scheduler 多处 `remove_disk_artifacts`）。
- 断点续传/重试（`scheduler.rs`）：
  - `NewTask.file_path` 落库前校验非空（338-339）；
  - 同一路径不允许两个活动任务（436-447；另有 schema 唯一索引兜底）；
  - 任务从 DB 读取后 resume/retry/restart 使用已持久化的 `file_path`（606-770、1059、1332+）。
- **结论**：`destPath` 是任务身份与磁盘状态的组成部分；目录切换后旧任务不会自动改路径，续传仍依赖旧目录中的 `dest_path` 与 `.part{i}`，因此不能对旧任务直接改目录或搬文件（否则丢分段/续传失效）。Rust 引擎假设目标路径是本地真实文件系统路径，可创建父目录、随机写、原子 rename；SAF URI / MediaStore URI 均不满足。

---

## 3. 配置体系接入方式

### 3.1 事实来源与镜像

- 唯一事实来源是 Rust 注册表 `rust/gstore_core/src/config/schema.rs`；Dart `lib/core/config/config_registry.dart:1-12` 只是常量镜像，元数据必须与 Rust 一致。
- Rust 下载相关条目在 `schema.rs:210-265`：`multi_segment.enabled`、`auto_proxy.enabled`、`wifi_only`、`max_concurrent`、`default_connections`、`max_retries`、`speed_limit_bps`。新增 key 需同时加：
  - Rust `EntrySpec::new("download", ...).default_json(...)...`；
  - Dart `ConfigKeys.downloadXxx = 'download.xxx'`、加入 `ConfigKeys.all`（`config_registry.dart:281-342`）、在 `_appCoreConfigEntries` 加对应 `ConfigEntry`（`config_registry.dart:465-537`）；
  - 更新由 Rust 注册表生成的 `test/fixtures/config_registry_keys.json`（`test/config_keys_grouped_test.dart:1-9` 会校验 Dart 与 Rust 的类型/默认值/敏感/Agent 可见性/描述/范围/枚举完全一致）。仓库内可能有生成工具脚本，实施时按现有流程重新生成。
- `ConfigEntry` 字段：`key/type/defaultValue/sensitive/agentAccessible/description/descriptionEn/enumValues/category/unit/min/max/example`（`lib/core/config/config_service.dart:113-168`）。
- `ConfigService`：
  - `set` 会做未知 key 拒绝、类型校验、数值 min/max 校验、enumValues 校验（`config_service.dart:610-690`）；因此目录模式/子目录等可借助 enum 与字符串长度/格式校验；子目录合法性还需服务层额外校验。
  - 订阅 `onChange` / `watch`；`ConfigReactive` 依赖该事件流。
- 配置分组：`category: 'download'`，`ConfigModules.download = 'download'` 已存在（`config_registry.dart:31-32, 68-82`）。

### 3.2 默认值、迁移

- 新 key 默认值由 Rust `default_json` 与 Dart `defaultValue` 一致；旧用户未设置时读取默认值即可，无需启动迁移。
- 现有旧键迁移表 `lib/core/config/migration/legacy_config_mapping.dart:23-29` 只列 4 个下载历史字段；新增目录 key 不需要 legacy 映射（除非要把 `ManualDownloadPreferences` / `WebDownloadLocation` 的旧值迁入全局配置，这属于可选的一次性迁移，需单独设计）。
- `config_restore_adapter.dart:218-238`：恢复备份时能识别 grouped key 并交给 Rust import；若 key 未在 Rust 注册会报 `config_unregistered_key` 或 unrecognized 失败。因此必须先在 Rust 注册再允许备份恢复。
- 恢复后若配置了另一台设备的 SAF `treeUri`，本地大概率无权限；必须在解析/使用时 `hasPermission` 校验并回退默认目录，不能让下载直接失败。

### 3.3 备份导出是否自动包含

- 是。`BackupService._buildAppConfigMap`（`lib/core/service/backup_service.dart:158-174`）通过 `ConfigService.exportRaw()`（`config_service.dart:507-515` → `ConfigApi.export()`）导出所有注册 key 到 `app_config.json` / `apps.json.appConfig`；新增非敏感 key 会自动包含。
- `BackupConfigCodec.addLegacyConfigAliases`（`lib/core/service/backup/backup_config_codec.dart:95-119`）会为旧客户端生成聚合 `download_config` 对象，目前只含 5 个旧字段（`multiSegmentEnabled/maxSegments/segmentSizeBytes/maxConcurrentDownloads/wifiOnly/maxRetryCount`）。新目录 key 不在该聚合镜像里，但 grouped key 仍在 `configs` 中；若要兼容旧客户端可评估是否加字段，旧客户端应忽略未知字段。注意默认导出会剥离敏感字段（`stripSensitiveFields`，17-53），目录配置不属于密钥，但包含设备特定路径/SAF URI，恢复时需做可用性校验。
- 备份恢复测试相关：`test/backup_config_export_test.dart`、`config_restore_adapter` 相关测试；新增 key 后需确认导入导出测试不因注册表数量变化失败。

---

## 4. Android 平台约束与方案比较（重点）

### 4.1 当前默认路径与 FileProvider 的关系

- `getApplicationSupportDirectory()` 在 Android 由 path_provider 映射到应用内部 `filesDir`：`/data/user/0/<pkg>/files`（`download_paths.dart:15-16, 18-26`）。
- `android/app/src/main/res/xml/file_paths.xml`：
  ```xml
  <external-files-path name="external-files-downloads-path" path="downloads" />
  <files-path name="app-files-path" path="." />
  <external-path name="external-root" path="." />
  ```
  - `<files-path path="."/>` 根 = `Context.getFilesDir()` = `/data/user/0/<pkg>/files`，所以当前默认下载目录及任意子目录都在 FileProvider 覆盖范围内。
  - `<external-files-path path="downloads"/>` 根 = `Context.getExternalFilesDir(null)/downloads` = `/storage/emulated/0/Android/data/<pkg>/files/downloads`。
  - `<external-path path="."/>` 根 = `Environment.getExternalStorageDirectory()` = `/storage/emulated/0`（范围很宽，注释写「绝对 saveFileName 可能落在主外部存储」；实际上 Android 10+ Scoped Storage 下应用无权限直接写公共根目录，且过宽暴露面后续应收紧）。
- 安装链路：
  - `AppInstallerChannel.kt:50-60`：`ACTION_VIEW` 安装时调用 `FileProvider.getUriForFile(context, "${packageName}.fileProvider", file)`；若 `file` 不在 FileProvider 任一 configured root 内会抛异常，被 catch 返回 `INSTALL_FAILED`（62-65）。
  - `InstallerBridge.kt:541-568`：PackageInstaller 失败后系统 Intent fallback 同样走 `FileProvider.getUriForFile`；若异常落在 `rememberTerminal(...CORE_E_INSTALL_INTENT...)`（557-566）。
  - `InstallerBridge.kt:441-518`：PackageInstaller 会话直接在本应用进程里 `FileInputStream(apk)` 流式写入会话（483-489），因此理论上不依赖 FileProvider，但 fallback/系统安装器路径仍依赖。
  - `InstallerBridge.kt:340-379`：Shizuku 路径先 `cp <apk> /data/local/tmp/...` 再 `pm install`（Stage 权限为 shell，应用私有文件通常无法被 shell 直接读，故需复制；Rust/Dart 文件路径仍必须可读）。
- 打开/分享文件也走 FileProvider：`MainActivity.kt:462-509`。

### 4.2 Android 10+ 存储模型与可选目录

| 方案 | 是否真实文件路径 | 可直接作为引擎 destPath | APK 安装 | 断点续传/分段/原子 rename | 权限/限制 | 结论 |
|---|---|---|---|---|---|---|
| 应用私有 `files/`（当前默认 `getApplicationSupportDirectory()`） | 是 | 是 | FileProvider `<files-path>` 已覆盖，稳定 | 完整支持 | 无需存储权限；卸载即删；用户无法直接经文件管理器查看 | **默认方案，必须保留** |
| 应用私有 `files/` 下自定义子目录 | 是 | 是 | 同上，所有子目录都在 `<files-path path="."/>` 下 | 完整支持 | 仅需校验相对路径安全（禁止 `..`/绝对路径/空段） | **Phase 1 推荐支持** |
| 应用专属外部 `Android/data/<pkg>/files/downloads`（`getExternalFilesDir` 下） | 是 | 是 | 现有 `<external-files-path path="downloads"/>` 已覆盖；需严格限制在该子目录 | 完整支持 | 无需权限；目录可能在外部存储不可用/被移除时为空；卸载即删；Android 11+ 文件管理器对 `Android/data` 访问受限 | 可选 Phase 1.5 / 需设备兼容验证 |
| 公共 Downloads / 任意 `/sdcard/...` | 是（实际受限） | Android 10+ 普通 File API 不可写 | FileProvider `<external-path>` 虽配了根，但写入本身失败；且路径范围宽 | 不可用 | 需 `MANAGE_EXTERNAL_STORAGE` 或 legacy storage；高隐私/上架风险 | **不推荐** |
| SAF tree URI（`ACTION_OPEN_DOCUMENT_TREE`，`content://`） | 否（DocumentFile/ContentResolver） | 否；Rust 引擎无法按路径写 `.part`/rename | 副本不在应用文件系统，不能直接用 FileProvider 安装 | Rust 引擎不可用；需先写内部再复制 | 可持久化读写权限，但用户可撤销、云盘/Provider 可能不支持随机写/rename；跨设备备份 URI 失效 | 只能做**完成后副本**（Phase 2） |
| MediaStore Downloads（Android 10+） | 否（content URI） | 否；需 native 写入/复制 | 需再从内部复制或 native 安装 | 引擎不可用 | 免存储权限但接入成本高；不适合作为 Rust 引擎落盘目标 | **不推荐作为默认目录** |
| `MANAGE_EXTERNAL_STORAGE` + 公共目录直写 | 是 | 技术可行 | FileProvider 可行（需正确 path root） | 完整支持 | 需 `MANAGE_EXTERNAL_STORAGE`（`android.permission.MANAGE_EXTERNAL_STORAGE` 当前 Manifest 未声明），Google Play 严格审核；普通用户授权流程重 | **不推荐**（除非明确做非 Play 分发且接受风险） |

### 4.3 各方案限制细节

- **APK 安装**：系统安装器的 `ACTION_VIEW`/`FileProvider.getUriForFile` 要求文件位于 `file_paths.xml` 配置根内；默认内部 `files/` 最稳。若未来选应用专属外部 `getExternalFilesDir()/downloads`，路径必须严格落在 `<external-files-path path="downloads"/>` 下；不要依赖过宽的 `<external-path path="."/>`。SAF 副本与 MediaStore 文件不能直接作为应用 FileProvider 文件路径，安装需保留内部主副本。
- **断点续传与分段**：Rust 引擎使用 `.part{i}` 同目录写入、同目录 `.merge` 临时文件与原子 `rename`（`engine.rs:981-982, 1404-1472`），要求目标目录支持普通文件随机写/fsync/rename。SAF/MediaStore 不满足；不可直接改 destPath。应用私有内部目录与 app-specific external 满足。
- **重名冲突**：引擎同路径活动任务有唯一约束，`conflict=keep` 会复用已完成且文件存在的任务；应用下载 `dedupKey` 为 `app:$appId:$version:$fileName`，`strictDedup=false`，`forceDownload` 通过 `_restartForDest(destPath)` 查找同一 destPath（`rust_download_service.dart:256-263, 383-399`）。手动下载 `manualDedupKey` 包含 URL + destPath（`rust_download_service.dart:319-320`）。因此换目录后：旧应用任务可能仍被复用（旧目录文件仍在），需要显式说明或设计「重新下载到新目录」策略；手动下载会因 destPath 变化生成新去重键。SAF 复制由 `WebDownloadSaver._uniqueName` 追加编号防覆盖（`web_download_saver.dart:93-111`）。
- **清理/删除**：`deleteDownload` / 缓存清理按 `task.filePath` 删除内部文件（`download_page_providers.dart:1326-1369`、`cache_service.dart:444`）；SAF 副本不受应用内部清理影响，详情页已提示「删除应用内文件不会删除自定义文件夹中的副本」（`download_detail_sheet.dart:1141`）。若自定义内部目录，需保证清理页/空间统计能识别新目录（当前清理页按任务路径，不依赖固定目录，但缓存页的「下载目录扫描」`cache_service.dart:68-74` 若扫描公共 Downloads 会与新目录不一致，需要同步调整或明确分工）。
- **权限申请/失效**：内部目录/应用专属外部目录无需运行时权限；SAF 需 `takePersistableUriPermission`，用户撤销或 Provider 不可用时 `SafWorkspaceFs.hasPermission` 返回 false / 操作抛 `SecurityException`（`SafWorkspaceChannel.kt:41-46, 174`）。配置读取时需校验并回退，复制失败可重试（`ManualDownloadCopyService.retryCopy`）。
- **重启恢复**：Rust 模块从 DB 恢复任务并保持 `file_path`（`scheduler` 的 recover/resume 依赖持久化行）；编译器重启后新任务读新配置，旧任务维持原路径。若配置指向不可用目录，启动时不删除旧文件，新任务回退默认目录并提示；`ManualDownloadCopyService` 已支持进程死亡后 `copying → pending` 继续复制（`manual_download_copy_service.dart:395-398`）。
- **FileProvider 安全**：现有 `<external-path path="."/>` 暴露整个主外部存储根，若后续开放外部目录，建议改为仅暴露明确子目录或依赖 `<external-files-path path="downloads"/>`，并保持 `DownloadPaths` 只产出于白名单根内的路径。

---

## 5. 推荐方案、UI 与切换策略

### 5.1 推荐配置模型

新增配置项统一放在 `download` 分组，默认值保持当前行为不变。建议分阶段注册：

Phase 1：
- `download.directory.mode`：`ConfigValueType.string`，默认 `"app_default"`，枚举 `["app_default", "app_subdir"]`（如确认支持外部应用目录，可加 `"external_app"`），`category: "download"`，`agentAccessible: false`（设备路径类配置不建议 Agent 任意改）。
- `download.directory.subdir`：`ConfigValueType.string`，默认 `""`（仅 `app_subdir` 模式生效）；由解析器校验：trim 后不能以 `/` 开头、不能含 `..`/`\`/空字节、按 `/` 拆分每段合法且非 `.`/`..`，解析后必须位于 `getApplicationSupportDirectory()` 下（`path` 归一化后前缀校验）。

Phase 2（如支持 SAF 副本）：
- `download.directory.mode` 枚举追加 `"saf_copy"`；
- `download.directory.saf_tree_uri`：String，默认 `""`；
- `download.directory.saf_label`：String，默认 `""`（仅 UI 展示）；
- 可考虑 `download.directory.saf_ask_each_time` 或将「自选文件夹」与「全局下载目录」拆成独立开关，避免与全局默认冲突。

> 备选：用单个 JSON key `download.directory.config` 保存 `{mode, subdir, safTreeUri, safLabel}`。优点是少占注册表条目、扩展方便；缺点是 `ConfigService` 的 `enumValues/min/max` 无法校验内部字段，且备份/属性展示不如分键清晰。本报告更推荐上述分键方案。

### 5.2 解析 API 草案（不实际改代码）

新增 `lib/core/download/download_directory_resolver.dart`（名称示意）：

```dart
enum DownloadDirectoryMode { appDefault, appSubdir, externalApp, safCopy }

class DownloadDirectoryConfig {
  final DownloadDirectoryMode mode;
  final String subdir;
  final String safTreeUri;
  final String safLabel;
  // fromConfig / toConfig ...
}

class ResolvedDownloadDirectory {
  final String baseDir;       // 传给 DownloadPaths / CoreDownloadBuilder 的真实目录
  final DownloadDirectoryMode effectiveMode;
  final String? safTreeUri;   // 仅副本模式
  final String? safLabel;
  final bool usedFallback;    // 配置不可用时回落默认
  final String? warning;
}

class DownloadDirectoryResolver {
  Future<ResolvedDownloadDirectory> resolve();
  Future<ResolvedDownloadDirectory> resolveForRequest({
    String? saveFileName, // 绝对 saveFileName 仍需优先（现有契约）
  });
  Future<bool> validateSubdir(String subdir);
  Future<bool> validateSaf(String treeUri);
  Future<void> ensureWritable(String dirPath);
}
```

接入点：

1. `DownloadPaths.resolveSavePath` 增加可选 `baseDir` / `directoryResolver` 参数（保留 `saveFileName` 绝对路径优先、`downloadsDirProvider`/`docsDirProvider` 测试注入契约），生产默认仍 `getApplicationSupportDirectory()`；或让调用方用解析器得到 baseDir 后经 `docsDirProvider` 传入。
2. `RustDownloadService._downloadViaCore`（`rust_download_service.dart:229-243`）把 `getApplicationSupportDirectory()` 替换为 `DownloadDirectoryResolver.resolve()` 的 `baseDir`；`CoreDownloadBuilder.build` 接收解析后的 `docsDir`，不改变 `resolveSavePath` 核心契约。
3. `RustDownloadService.startManualDownload`（`rust_download_service.dart:315`）同样使用解析器 baseDir；若全局模式是 `saf_copy`，任务启动后统一登记 `ManualDownloadCopyService`（或泛化后的 `DownloadCopyService`）。
4. 其它调用 `service.download/downloadWithContext` 的入口（详情页 `page/detail/logic.dart`、更新、Agent、本地 LLM、网页下载）都经过 `RustDownloadService`，无需逐个改。
5. **不要**在 UI/Provider 层拼路径，保持解析规则单一事实来源；`DownloadPaths` 注释需同步更新。

### 5.3 UI 展示/选择器

在 `lib/page/download/download_settings_sheet.dart` 的「传输」区域新增一项，或新增「存储」分组（推荐单独分组更清晰）：

- `ListTile` 标题「下载目录」，副标题显示当前模式解析后的可读路径/标签（如「应用私有目录（/data/user/0/.../files）」/「应用私有目录 / downloads」/「应用外部目录（Android/data/.../files/downloads）」/「应用目录（完成后复制到：xxx）」）。
- 点击弹统一 `AppSheet` 选择器（或内联展开，参考 GitHub 代理内联区块）：
  - 单选：默认（应用私有目录）、自定义子目录（显示 TextField 输入相对路径，支持应用 + 校验提示）、可选「应用专属外部目录」；
  - `saf_copy` 时展示 `SafWorkspaceFs.pickDirectory()` 按钮、已选目录名、`更换` / `清除`，复用 `download_add_sheet.dart:1257-1403` 的视觉组件和文案约定；
  - 展示提示：
    - 内部/应用专属外部目录：「下载文件在此目录中，应用内可直接管理/安装」；
    - SAF 副本：「下载本体仍保存在应用目录，完成后自动复制副本到所选文件夹；删除应用内文件不会删除副本」；
  - 保存走 `ConfigService.instance.set(..., source: ConfigChangeSource.user)`，失败提示用 `AppDialogs.showError`，并对目录做写权限/存在性校验；
  - 外层包 `ConfigReactive` 监听 `download.directory.mode` / `download.directory.subdir`（以及 Phase 2 的 saf key）。
- 路径校验失败/权限失效时保留已填值但提示，不静默回退；实际下载任务解析时若仍不可用则回退默认并记录日志/通知。

### 5.4 切换目录后的旧任务/新任务策略

- **新任务**：启动时读取当前配置解析 `destPath`；任务创建后路径写入 DB，后续不再随配置变化。
- **旧任务**：不迁移、不搬文件、不改 DB 路径；继续/暂停恢复/重试/重新下载均使用原 `file_path`/`dest_path`，避免破坏 `.part{i}` 与断点续传。
- **已存在任务兼容**：
  - 应用下载同 `appId+version+fileName` 旧任务若已完成且文件存在，`conflict=keep` 会复用旧任务（不因换目录重下）；UI 可提示「仅影响新下载任务」；如需重下到新目录，用户需「删除记录并重下」或实现显式「重新下载到当前目录」（需评估去重键/任务唯一约束，不建议 Phase 1 引入复杂逻辑）。
  - 手动下载 `dedupKey` 含 destPath，换目录生成新任务；旧任务保留旧路径。
  - 旧任务的安装/打开/分享/删除继续按旧路径工作；旧目录不会被自动清理。
- **回滚/恢复默认**：提供「恢复默认目录」按钮写回 `app_default` / 清空 `subdir`；不移动已有文件；旧任务仍可用；新任务回到 `getApplicationSupportDirectory()`。若启动时配置非法/目录不可写：回退默认目录 + 日志 + 可选用户提示，不删除任何文件。

### 5.5 迁移与备份

- 新 key 默认 `app_default`，旧用户零迁移。
- `ManualDownloadPreferences` 保持独立（手动添加弹层的上次选择），不与全局默认目录强行合并；如需统一，可在 Phase 2 提供「手动添加默认跟随全局目录」选项，避免互相覆盖。
- 备份自动导出所有注册 key；恢复时对 `subdir` 重新校验、对 `saf_tree_uri` 调 `hasPermission`，无效则回退 `app_default` 并保留原配置供用户重选，不让恢复流程失败。
- 若在 `BackupConfigCodec.addLegacyConfigAliases` 的 `download_config` 聚合中增加字段，注意旧版本客户端可能忽略未知字段但恢复测试需覆盖；也可不加，仅保留 grouped key。

---

## 6. 分阶段实现建议

### Phase 1：应用私有目录 + 子目录配置（低风险，可先落地）

1. Rust `schema.rs` 注册 `download.directory.mode`（enum `app_default|app_subdir`）与 `download.directory.subdir`（字符串默认空），`agentAccessible: false`，`category: "download"`；同步 Dart `ConfigKeys` / `ConfigRegistry` / `ConfigKeys.all` / fixture。
2. 新增 `DownloadDirectoryResolver`：读配置、校验安全相对路径、确保目录存在可写、失败回退默认并给出 warning；提供 `resolve()`。
3. 接入 `RustDownloadService._downloadViaCore` 与 `startManualDownload`，保持 `DownloadPaths.resolveSavePath` 绝对 `saveFileName` 优先和现有测试 fixture 契约；同步注释与日志。
4. `download_settings_sheet.dart` 增加「下载目录」入口/选择器（Phase 1 可只提供默认 + 子目录输入），使用主题令牌、`ConfigReactive`、`AppDialogs` 反馈。
5. 测试：`DownloadPaths` 解析规则单测/新增 resolver 单测（非法子目录拒绝、回退、绝对 saveFileName 仍优先）；settings sheet 交互测试；配置注册表一致性测试；补 APK 安装路径仍位于 `<files-path>` 的回归验证。

### Phase 1b（可选，需真机验证）：应用专属外部下载目录

- 增加 `external_app` 模式，严格映射到 `getExternalFilesDir(null)/downloads`（或至少固定到既有 `<external-files-path path="downloads"/>` 根）；
- 真机验证 FileProvider `getUriForFile` 对 APK 安装、PackageInstaller/Shizuku fallback、重启/卸载/外部存储不可用、清理页扫描；
- 若支持，所有新下载路径都必须校验位于该根内；不要依赖 `<external-path path="."/>` 过宽配置，并考虑移除/收紧该条。

### Phase 2：SAF 自选文件夹（完成后复制副本）

1. 将 `ManualDownloadCopyService` 泛化为支持所有下载任务（或提取 `DownloadCopyService`），在任务启动时按全局 `saf_copy` 配置登记目标；处理应用下载/更新/Agent/网页下载各入口（统一在 `RustDownloadService` 或 watcher 层）。
2. 复用 `SafWorkspaceFs.pickDirectory`、`hasPermission`、`WebDownloadSaver.saveFileTo` 的流式复制、重名编号、失败重试与 pending 持久化；权限失效时提示重选并回退默认。
3. UI 增加 SAF 选项、已选目录卡片、更换/清除和清晰文案；详情页可复用现有复制状态区（`download_detail_sheet.dart:695-730, 1095-1241`）。
4. 可选：清理页/空间统计区分「应用内副本」与「SAF 副本」，明确删除只删内部副本。
5. 注意：不把 SAF URI 写入 Rust `destPath`；不尝试直接分段写入 SAF。

### 不建议/后续再评估

- 公共 Downloads 直写 + `MANAGE_EXTERNAL_STORAGE`：权限与合规成本高，除非产品明确非 Play 场景。
- MediaStore 直写：需要 native 桥接写入且与 Rust 分段/断点机制不兼容，优先用「内部下载 + 复制导出」。
- 旧任务批量迁移：风险大（断点、去重、路径冲突、安装登记），建议永不自动迁移，只改新任务。

---

## 7. 风险清单 / 待确认项

### 风险清单

1. **APK 安装路径**：任何新模式都必须在 FileProvider 根内或保留内部可安装副本；SAF 副本不能替代；`file_paths.xml` 中 `<external-path path="."/>` 过宽，打开外部目录前需收紧并验证。
2. **配置被备份/恢复跨设备**：`exportRaw` 自动导出所有注册 key；SAF tree URI 跨设备无效、外部/内部绝对路径不可移植；解析时必须校验+回退，避免恢复后下载全失败。
3. **旧任务复用与 dedup**：应用任务 `dedup_key` 不含目录，切换目录后同 app/version/file 可能命中旧目录的已完成任务；需产品确认是否接受「仅影响新任务」及是否提供强制重下入口。
4. **Rust 目录创建/权限错误**：外部存储不可用/权限失效时引擎在父目录创建或写入处报 `FailKind::Disk`；需在启动前/完成前预检，并确保回退逻辑不产生半下载残留。
5. **清理页/缓存页目录假设**：`CacheManageService._downloadsDir` 仍取 `getDownloadsDirectory()`/documents（`cache_service.dart:67-74`），切换目录后可能扫描不到新目录或误认旧目录；需同步梳理扫描范围与文案。
6. **SAF 复制服务扩容**：`ManualDownloadCopyService` 目前只由 `startManualDownload` 登记（`rust_download_service.dart:371-378`），全局模式需覆盖所有任务且避免重复记录/漏订阅；复制失败重试/进程恢复已有基础，但需补测试。
7. **配置注册表一致性**：Rust 与 Dart 元数据/fixture 不同步会导致 `config_keys_grouped_test` 或备份恢复失败；新增 key 必须双侧同步。
8. **存储耗尽/双份占用**：SAF 副本 + 内部主副本双份空间；大文件/多任务需在 UI 提示，清理策略需明确。

### 待确认项

1. 产品预期「下载目录」是**真正改变引擎落盘位置**，还是**用户可见的导出/副本目录**？（若主要诉求是用户能找到文件，优先考虑 Phase 1b/Phase 2 体验设计。）
2. Android 是否接受「仅应用私有子目录」（用户无法直接经文件管理器看到）作为第一版能力范围？是否需要提供当前解析出的完整路径展示/复制？
3. 是否需要支持非 Android 平台（Windows/Linux/macOS）的目录选择器？本报告聚焦 Android 约束；其它平台 `getApplicationSupportDirectory` 同样可用，但选择器/权限模型不同，建议另行设计平台分支。
4. 切换目录后，已完成应用是否允许一键「重新下载到当前目录」（涉及 dedup/任务唯一键与旧文件保留策略）？
5. SAF tree URI 是否允许进入配置备份导出？（若不允许，可将其存 SharedPreferences 或备份时按设备本地配置脱敏/跳过；但当前 `ConfigApi.export` 会自动包含非敏感 key，需要显式策略。）
6. 是否引入「下载目录」独立设置页/二级弹层，还是仅在 `download_settings_sheet.dart` 内联展开？需与设计规范确认。
7. 是否需要支持应用专属外部目录（`Android/data/<pkg>/files/downloads`）取决于目标 Android 版本范围与用户可见性预期（Android 11+ 对 `Android/data` 访问受限）。

---

## 8. 关键文件/行号索引

| 主题 | 文件:行号 |
|---|---|
| 下载设置弹层入口与骨架 | `lib/page/download/download_settings_sheet.dart:19-24, 47-96` |
| 现有下载设置项/ConfigReactive | `lib/page/download/download_settings_sheet.dart:66-93, 337-685` |
| 设置页下载设置入口 | `lib/page/settings/settings_page.dart:796-812` |
| 下载页设置按钮 | `lib/page/download/view.dart:270-271` |
| ConfigReactive 机制 | `lib/core/design/config_reactive.dart:8-25, 70-112` |
| 下载页 Provider 启动复制/watch | `lib/page/download/download_page_providers.dart:236-263` |
| 安装/删除/文件存在性按任务路径 | `lib/page/download/download_page_providers.dart:393-443, 985-1033, 1326-1369` |
| 路径唯一解析规则 | `lib/core/download/download_paths.dart:9-47` |
| 路径测试 fixture | `test/fixtures/download_path_cases.json:1-50` |
| 构建 CoreDownloadRequest / destPath | `lib/core/download/core_download_builder.dart:53-93` |
| RustDownloadService 目录解析/启动 | `lib/core/download/rust/rust_download_service.dart:122-153, 156-243, 256-299` |
| 手动下载落盘与 SAF 副本登记 | `lib/core/download/rust/rust_download_service.dart:309-380` |
| 策略层 savePath=null | `lib/core/download/strategy/BaseDownloadStrategy.dart:45-72` 及各 strategy impl |
| 手动下载位置偏好 | `lib/core/download/manual_download_preferences.dart:16-59` |
| 手动下载目标模型 | `lib/core/download/model/manual_download_request.dart:8-80` |
| SAF 复制服务 | `lib/core/download/manual_download_copy_service.dart:1-7, 144-216, 278-428` |
| 流式复制/重名编号 | `lib/core/webview/web_download_saver.dart:67-111` |
| SAF 选择/权限持久化 | `lib/core/agent/workspace/saf_workspace_fs.dart:28-62`; `android/.../SafWorkspaceChannel.kt:50-74, 113-121, 174` |
| 浏览器下载位置（同类范式） | `lib/core/webview/web_download_location.dart:6-128` |
| Rust 模块 DB `file_path` | `rust/gstore_mod_download/src/store.rs:19-20, 105-151` |
| 核心库 `dest_path` | `rust/gstore_core/migrations/V1__core_schema.sql:137-140`; `rust/gstore_core/src/download.rs:19-70` |
| Rust 路径解析镜像 | `rust/gstore_core/src/download/strategy.rs:1-29, 54-84` |
| Rust 分段/续传/原子落盘 | `rust/gstore_mod_download/src/engine.rs:4-10, 981-982, 1404-1482` |
| Rust 调度去重/路径冲突/续传 | `rust/gstore_mod_download/src/scheduler.rs:334-447, 606-770` |
| 配置注册表 Dart | `lib/core/config/config_registry.dart:1-12, 100-124, 286-342, 465-537` |
| 配置注册表 Rust | `rust/gstore_core/src/config/schema.rs:188-265` |
| ConfigService 校验/导出 | `lib/core/config/config_service.dart:113-168, 610-690, 507-515` |
| 配置备份自动导出 | `lib/core/service/backup_service.dart:158-174`; `lib/core/service/backup/backup_config_codec.dart:95-119` |
| 备份恢复 grouped key | `lib/core/config/migration/config_restore_adapter.dart:214-239` |
| 旧配置迁移映射 | `lib/core/config/migration/legacy_config_mapping.dart:23-29` |
| FileProvider 路径配置 | `android/app/src/main/res/xml/file_paths.xml:5-10` |
| APK 安装 FileProvider 依赖 | `android/.../AppInstallerChannel.kt:50-65`; `android/.../InstallerBridge.kt:340-379, 441-518, 541-568` |
| 打开/分享文件 FileProvider | `android/.../MainActivity.kt:462-509` |
| 缓存/清理页下载目录假设 | `lib/page/cache_manage/cache_service.dart:67-74, 444` |
| 手动下载 SAF 副本 UI/详情 | `lib/page/download/widgets/download_add_sheet.dart:1257-1403`; `lib/page/download/widgets/download_detail_sheet.dart:695-730, 1095-1241` |
