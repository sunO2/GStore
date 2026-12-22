# 下载目录外部存储改造（FluxDown 方案）实施计划

日期：2026-12-22
状态：待执行（多 Agent 并行）
前置：
- `docs/download-directory-setting-research.md`
- `docs/download-directory-setting-implementation-plan.md`（Phase 1 已实现，当前工作区未提交）
- FluxDown Android 实现：`LocalStorage.kt` / `LocalDirectoryPicker.kt` / `LocalDirectoryFiles.kt` / `ExternalLocalDirectory.kt` / `SharedDiagnosticLogs.kt`

## 1. 目标与结论

把全局下载目录从「仅应用私有目录 / 私有子目录」扩展为 FluxDown 式的**真实文件系统路径直写**：

- Rust 下载引擎继续直接写真实 `destPath`，分段 `.part{i}`、断点续传、同目录 `.merge` + 原子 rename 全部保留；
- **不再采用 SAF 作为全局下载目录**（不复制副本、不产生双份占用、不把 `content://` 交给引擎）；
- 支持 FluxDown 的两类外部目录：
  1. `external_app`：应用专属外部目录 `getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)`（即 `Android/data/<pkg>/files/Download`，不可用时回退）；无需存储权限，对应 FluxDown 默认保存目录。
  2. `external_path`：用户通过 FluxDown 式本地目录选择器选择的任意外部绝对路径（如 `/storage/emulated/0/Download/GStore`、SD 卡目录）；按 FluxDown 方式授权：
     - Android 11+：`MANAGE_EXTERNAL_STORAGE`（系统「所有文件访问」）；
     - Android 10 及以下：`WRITE_EXTERNAL_STORAGE` 运行时权限 + `requestLegacyExternalStorage="true"`；
     - 选择/保存/每个新任务解析前做**真实写探针**（创建临时文件→写入→删除），失败回退默认目录，不阻断下载。
- **自定义 FileProvider**：替换 AndroidX `FileProvider` 静态 XML 白名单，新增 `GStoreFileProvider`（`ContentProvider`），动态允许：
  - 应用私有 `files/`、`cache/`、`no_backup/`；
  - 所有应用专属外部目录 `getExternalFilesDirs(null)`；
  - 系统公共 `Download` 目录（兼容旧绝对路径/旧任务）；
  - 持久化的已配置外部下载目录根（由 Dart 同步，存 SharedPreferences，进程重启后 provider 仍可读）；
  - 继续拒绝根外路径及路径逃逸（按规范化真实路径校验），支持 APK 安装 Intent fallback、打开、分享。
- **默认模式保持不变**：`app_default`（应用私有 `files/`），避免存量用户下载路径/旧任务行为突变；FluxDown 的两种外部目录作为显式可选模式。后续如需把默认切到 `external_app`，只需改默认值和 UI，不影响本次架构。
- 保留现有 SAF 能力（手动下载弹层的 SAF 副本、浏览器下载 SAF 副本）不动；本计划只替换/扩展「全局下载目录」体系。
- 旧任务不迁移、不搬文件；仅影响新下载任务。配置非法、权限被撤销、目录不可写时一律回退应用私有默认目录并记录 warning，不阻断下载。
- 不修改无关文件、不回退当前工作区已有历史改动（通知静默修复 + Phase 1 下载目录），不修改 `pubspec.lock`。

## 2. 配置模型（Agent 1）

事实来源仍是 Rust `rust/gstore_core/src/config/schema.rs`，Dart `lib/core/config/config_registry.dart` 镜像。

### 2.1 `download.directory.mode`

- type: string
- default: `"app_default"`
- enumValues: `["app_default", "app_subdir", "external_app", "external_path"]`
- agentAccessible: false
- category: `download`
- 中文描述：`下载目录模式：app_default=应用私有目录 app_subdir=应用私有目录下的自定义子目录 external_app=应用专属外部目录 external_path=自定义外部目录`
- 英文描述：`Download directory mode: app_default (app private directory) / app_subdir (custom subdirectory under app private directory) / external_app (app-specific external directory) / external_path (custom external directory)`

### 2.2 `download.directory.external_path`

- `ConfigKeys.downloadDirectoryExternalPath = 'download.directory.external_path'`
- type: string
- default: `""`
- agentAccessible: false
- category: `download`
- 中文描述：`自定义外部下载目录绝对路径（仅 external_path 模式生效；Android 11+ 需要所有文件访问权限）`
- 英文描述：`Absolute path of the custom external download directory (used when mode=external_path; requires All files access on Android 11+)`

### 2.3 同步项

- `ConfigKeys.all` 增加 `downloadDirectoryExternalPath`；
- `test/fixtures/config_registry_keys.json`：57 → 58 条；更新 `download.directory.mode` 的 `enum_values`/描述；按 key 排序插入 `download.directory.external_path`；
- `test/config_keys_grouped_test.dart`：长度 57 → 58，补 spot check；
- `test/backup_config_roundtrip_test.dart`：`_registryTypes` 补 external_path；
- `docs/config-architecture.md`：`download` 表补齐当前缺失的 `download.auto_proxy.enabled`、`download.directory.mode`、`download.directory.subdir`，并新增 `download.directory.external_path`；修正 section count 使其通过 `bash scripts/tests/config_docs_assert.sh`。

## 3. Android 原生能力（Agent 2）

### 3.1 Manifest（`android/app/src/main/AndroidManifest.xml`）

- `<manifest>` 增加 `xmlns:tools="http://schemas.android.com/tools"`。
- 权限：
  - 新增 `<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" tools:ignore="ScopedStorage" />`；
  - `WRITE_EXTERNAL_STORAGE` 增加 `android:maxSdkVersion="29"`（与 FluxDown 对齐；`READ_EXTERNAL_STORAGE` 保持现有用途，必要时同样限制 maxSdkVersion 29）；
  - `<application>` 增加 `android:requestLegacyExternalStorage="true"`。
- 将 `androidx.core.content.FileProvider` provider 替换为自定义 `.GStoreFileProvider`，保持 authority 仍为 `com.suno2.gstore.fileProvider`，`exported="false"`、`grantUriPermissions="true"`；去掉 `FILE_PROVIDER_PATHS` metadata；删除不再使用的 `android/app/src/main/res/xml/file_paths.xml`（确认无其他引用）。

### 3.2 自定义 `GStoreFileProvider`（新文件 `android/app/src/main/kotlin/com/suno2/gstore/GStoreFileProvider.kt`）

实现 `ContentProvider`（不再依赖 AndroidX `FileProvider` 的私有 `PathStrategy`）：

- 支持根（每次调用动态构建，按最长根匹配）：
  - `context.filesDir`
  - `context.cacheDir`
  - `context.noBackupFilesDir`
  - `context.getExternalFilesDirs(null).filterNotNull()`（覆盖应用专属外部目录/FluxDown 默认 `.../files/Download`）
  - `Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)`（公共 Download，兼容旧绝对路径和公共目录模式）
  - SharedPreferences `gstore_download_storage` / key `external_roots`（JSON 字符串数组）中的已配置外部根；提供 `setExternalRoots(context, paths)` 给通道写入。
- 根 ID：对根 canonical path 做 SHA-256 取前 16 位十六进制（同根在重启/根列表变化后 URI 仍稳定；根被移除后旧 URI 自动失效）。
- URI 形态：`content://com.suno2.gstore.fileProvider/<rootId>/<encoded relative segments...>`；每段 `Uri.encode`，`pathSegments` 解码后逐段校验：拒绝 `.`、`..`、空段、含 `/` 或 `\0` 的段；拼接后用 canonical path 做边界校验（允许根自身/子路径，拒绝 symlink 逃逸）。
- `getUriForFile(context, file)` 伴生/静态入口：把 file 解析为 canonical path，找最长匹配根；找不到抛 `IllegalArgumentException("file outside allowed roots: ...")`（调用方按现有 catch 转错误），找到返回上述 URI。
- Provider 行为：
  - `openFile`：按 AndroidX FileProvider 语义映射 mode（`r`/`w`/`wt`/`wa`/`rw`/`rwt`），文件不存在/非文件/越界抛 `FileNotFoundException`；仅打开解析后的真实路径。
  - `query`：支持 `OpenableColumns.DISPLAY_NAME`（`_display_name`）与 `SIZE`（`_size`），返回 `MatrixCursor`，供安装器/其他应用查询。
  - `getType`：按扩展名 `MimeTypeMap` 推断，未知回落 `application/octet-stream`。
  - `insert` 抛 `UnsupportedOperationException`；`update`/`delete` 返回 0 或拒绝，provider 只读语义。
  - `onCreate` 返回 true。
- 替换所有调用点（保留原 authority 字符串）：
  - `AppInstallerChannel.kt` 的 `installApk`
  - `InstallerBridge.kt` 的 `installViaIntent`
  - `MainActivity.kt` 的 `shareFile` / `openFile`
  - 文案/注释同步（原“file_paths 覆盖范围”改为“GStoreFileProvider 动态根”）。

### 3.3 本地存储通道 `DownloadStorageChannel`（新文件 `android/app/src/main/kotlin/com/suno2/gstore/DownloadStorageChannel.kt`）

- Channel：`gstore/local_storage`。
- 在 `MainActivity.configureFlutterEngine` 注册（使用 `this` 作为 Activity，以便跳系统权限页/请求运行时权限）。
- 重 IO 操作放到独立单线程 executor，结果回主线程 `result.*`；对 `listDirectories`/`createDirectory`/`prepareDirectory`/`inspectPath` 加 8~10 秒超时（超时返回 `timeout`，界面不永久转圈，阻塞线程自行结束）。
- 错误码统一小写字符串，经 `result.error(code, message, null)` 返回：
  `invalid_path`、`not_absolute`、`protected_path`、`permission_required`、`not_writable`、`not_found`、`not_directory`、`already_exists`、`invalid_name`、`io_error`、`timeout`、`no_activity`、`unsupported`。
- 方法契约（与 Agent 3 Dart 封装严格一致）：

| 方法 | 参数 | 返回 |
|---|---|---|
| `getLayout` | 无 | `{sdkInt:int, primaryRoot:String, publicDownloadsDir:String, appExternalDownloadsDir:String?, volumes:[{label:String,path:String,removable:bool}], appRoots:[String], hasSharedStorageAccess:bool, requiresAllFilesAccess:bool}` |
| `requestSharedStorageAccess` | 无 | `bool`：已授权返回 true；否则发起请求/打开设置并返回 false（失败抛 `no_activity`） |
| `inspectPath` | `{path:String}` | `{normalizedPath:String, exists:bool, isDirectory:bool, protectedPath:bool, requiresPermission:bool, hasPermission:bool}`；非法/非绝对抛错误 |
| `listDirectories` | `{path:String}` | `[{name:String, path:String}]`：仅直接子目录、跳过 `.` 开头隐藏目录，按名称忽略大小写排序 |
| `createDirectory` | `{parent:String, name:String}` | 创建/复用目录后的 canonical path：`String`；名称去空格后非空、非 `.`/`..`、不含 `/`、`\0`、UTF-8 ≤255 字节 |
| `prepareDirectory` | `{path:String}` | canonical path：`String`；创建目录+写探针成功才返回 |
| `setAllowedExternalRoots` | `{paths:[String]}` | `null`：写入 `GStoreFileProvider` SharedPreferences（过滤空白、去重、最多保留 8 个） |

- 存储布局/权限/路径判定遵循 FluxDown 语义：
  - `getLayout`：
    - `primaryRoot = Environment.getExternalStorageDirectory()`；
    - `publicDownloadsDir = Environment.getExternalStoragePublicDirectory(DIRECTORY_DOWNLOADS)`；
    - `appExternalDownloadsDir = getExternalFilesDir(DIRECTORY_DOWNLOADS)?.path ?: File(filesDir, "downloads").path`（返回 null 也可由 Dart 回退，Kotlin 优先返回实际路径）；
    - `volumes`：API 30+ 用 `StorageManager.storageVolumes`（mounted/mounted_ro，label 主卷用「内部存储」、非主卷用 `getDescription` 或「SD 卡」）；API 24–29 由 `getExternalFilesDirs(null)` 的反推卷根，去重；
    - `appRoots`：`getExternalFilesDirs(null)` + `filesDir` + `cacheDir`；
    - `hasSharedStorageAccess`：API 30+ `Environment.isExternalStorageManager()`；否则 `checkSelfPermission(WRITE_EXTERNAL_STORAGE)==GRANTED`；
    - `requiresAllFilesAccess = Build.VERSION.SDK_INT >= 30`。
  - 路径规范化/真实路径解析参考 FluxDown `ExternalLocalDirectory.resolveAbsolute`：先做绝对路径/语法校验与 normalize（支持 `/sdcard`、`/storage/self/primary` 别名映射到 primaryRoot 做共享存储判断）；找最近已存在祖先 `toRealPath()` 再拼回不存在段，防止 symlink 逃逸。
  - 保护目录：
    - 拒绝 `/Android/data`、`/Android/obb`、`/Android/sandbox` 下其他应用目录；允许本应用自己的外部目录根（位于 `getExternalFilesDirs(null)` 或 `/Android/data/<pkg>` 下）。
    - 拒绝应用内部私有数据目录（`dataDir` / device-protected dataDir，及 `filesDir`/`cacheDir`）用于 `external_path` 选择（这些请用私有模式）。
  - 共享存储判定：路径位于任一存储卷根下且不属于应用自有目录（`appRoots`）时 `requiresPermission=true`；无权限时 `inspectPath` 仍返回信息，`listDirectories`/`createDirectory`/`prepareDirectory` 抛 `permission_required`。
  - `prepareDirectory`：规范化真实路径 → 保护/权限检查 → `mkdirs` → 创建临时探针 `.gstore-write-<random>.tmp`、写入 1 字节、删除；任一步异常映射 `not_writable`/`io_error`；成功后再次 `toRealPath()` 返回 canonical path。
  - `requestSharedStorageAccess`：API 30+ 先试 `Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION`（`package:<pkg>`），`ActivityNotFoundException` 回退 `ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION`；API <30 调 `ActivityCompat.requestPermissions(activity, arrayOf(WRITE_EXTERNAL_STORAGE), ...)`。不要求通道阻塞等待结果；Dart UI 依赖生命周期 resume + 延迟重查；Kotlin 若已授权直接返回 true。
  - 所有耗时文件操作在 IO 线程执行，捕获 `SecurityException`/`IOException`/`InvalidPathException` 并转为上述错误码，不能崩溃/卡主线程。

## 4. Dart 平台封装与目录解析（Agent 3）

### 4.1 `lib/core/download/download_storage_platform.dart`（新文件，经 `download.dart` 导出）

```dart
@immutable
class StorageVolume {
  const StorageVolume({required this.label, required this.path, required this.removable});
  final String label;
  final String path;
  final bool removable;
}

@immutable
class StorageLayout {
  const StorageLayout({
    required this.sdkInt,
    required this.primaryRoot,
    required this.publicDownloadsDir,
    required this.appExternalDownloadsDir,
    required this.volumes,
    required this.appRoots,
    required this.hasSharedStorageAccess,
    required this.requiresAllFilesAccess,
  });
  final int sdkInt;
  final String primaryRoot;
  final String publicDownloadsDir;
  final String? appExternalDownloadsDir;
  final List<StorageVolume> volumes;
  final List<String> appRoots;
  final bool hasSharedStorageAccess;
  final bool requiresAllFilesAccess;
}

@immutable
class StorageDirectoryEntry {
  const StorageDirectoryEntry({required this.name, required this.path});
  final String name;
  final String path;
}

@immutable
class StoragePathInspection {
  const StoragePathInspection({
    required this.normalizedPath,
    required this.exists,
    required this.isDirectory,
    required this.protectedPath,
    required this.requiresPermission,
    required this.hasPermission,
  });
  final String normalizedPath;
  final bool exists;
  final bool isDirectory;
  final bool protectedPath;
  final bool requiresPermission;
  final bool hasPermission;
}

class LocalStorageException implements Exception {
  const LocalStorageException(this.code, this.message);
  final String code;
  final String message;
}

abstract class DownloadStoragePlatform {
  /// 可替换以便测试（测试替换后需恢复）。
  static DownloadStoragePlatform instance = MethodChannelDownloadStoragePlatform();

  Future<StorageLayout> getLayout();
  Future<bool> requestSharedStorageAccess();
  Future<StoragePathInspection> inspectPath(String path);
  Future<List<StorageDirectoryEntry>> listDirectories(String path);
  Future<String> createDirectory(String parent, String name);
  Future<String> prepareDirectory(String path);
  Future<void> setAllowedExternalRoots(List<String> paths);
}

/// 与 `gstore/local_storage` 通道对应的实现；PlatformException.code 保留为
/// LocalStorageException.code；MissingPluginException 映射为 `unsupported`。
class MethodChannelDownloadStoragePlatform implements DownloadStoragePlatform { ... }

/// 把绝对路径转为友好展示（卷标签 + 路径段，`/sdcard` 视同主存储根）。
String friendlyStoragePath(String path, StorageLayout layout) { ... }
```

- Channel 名 `gstore/local_storage`，参数/返回 key 严格按 3.3 表解析；`getLayout` 对 `appExternalDownloadsDir` null 保持 null；`volumes` 解析 `label/path/removable`。
- `friendlyStoragePath` 参考 FluxDown `friendlyPath`：路径以最长匹配卷根（或 `primaryRoot`）开头时显示 `卷标签 › 子目录 › ...`，无匹配返回原路径（仅展示用，保存仍存真实绝对路径）。

### 4.2 扩展 `DownloadDirectoryResolver`（`lib/core/download/download_directory_resolver.dart`）

- `enum DownloadDirectoryMode { appDefault, appSubdir, externalApp, externalPath }`，并增加可读 name/`wireValue`（如需要）。
- `ResolvedDownloadDirectory` 保持现有字段（`baseDir/mode/subdir/usedFallback/warning`），外部模式下 `baseDir` 为核验后的 canonical 外部目录，`subdir=''`。
- 构造函数新增 `DownloadStoragePlatform? storagePlatform`（不传时每次调用读取 `DownloadStoragePlatform.instance` 以支持测试替换）。
- `resolve()` 读取 `download.directory.mode`、`download.directory.subdir`、`download.directory.external_path`（读取异常/未知 mode → 回退 `appDefault` + warning）。
  - `app_default`：行为不变（私有无子目录）。
  - `app_subdir`：行为/校验不变。
  - `external_app`：调用 `platform.getLayout()` 取 `appExternalDownloadsDir`；为空则回退 `appDefault`；否则调用 `platform.prepareDirectory(path)` 校验创建并取 canonical；抛任何异常 → 回退 `appDefault` + warning，不抛出。
  - `external_path`：trim 后为空/非绝对 → 回退 `appDefault` + warning；调用 `platform.prepareDirectory(raw)` 取 canonical；成功后再 best-effort 调用 `platform.setAllowedExternalRoots([canonical])`（同步失败只 debugPrint，不导致目录解析失败、不抛异常）；`prepareDirectory` 抛异常（`LocalStorageException` 等）→ 回退 `appDefault` + warning（包含用户可读 message），不抛出。
- `resolveForConfig({required String mode, String subdir = '', String externalPath = ''})` 同样支持四个模式（供 UI 预览/保存前校验）；不读配置。
- 注意更新既有测试：
  - 原 `unknown mode` 用例使用 `'external_app'` 已变为合法模式，改为 `'unknown_mode'`（或 `'saf_copy'`）；
  - 读取 key 列表测试补 `ConfigKeys.downloadDirectoryExternalPath`；
  - 新增外部模式成功/回退/权限/异常/同步根等用例（使用注入 fake platform，不依赖 MethodChannel）。
- 更新 `lib/core/download/download_paths.dart`、`rust_download_service.dart` 中关于「必须落在 FileProvider `<files-path>`」的过时注释：说明路径由 `DownloadDirectoryResolver` 统一解析，FileProvider 由 `GStoreFileProvider` 动态白名单覆盖；绝对 `saveFileName` 短路契约不变。
- 检查 `DownloadPaths.resolveSavePath` fixture/parity 测试保持通过，不改解析优先级。
- 新增 `test/download_storage_platform_test.dart`（通道解析/错误映射/`friendlyStoragePath`，通过 mock MethodChannel 或伪实现）并扩展 `test/download_directory_resolver_test.dart`；在 `test/download_manual_start_service_test.dart` 增加一个使用 fake platform 的 `external_path`/`external_app` 落盘集成用例（临时目录内真实创建，验证 `destPath`）。
- 同步更新 `test/download_install_api_test.dart` 若其断言受注释/路径行为影响（实际应保持不变）。

## 5. 设置 UI 与目录选择器（Agent 4）

所有 UI 必须遵守 `AGENTS.md`：颜色/字号用 `Theme` + `AppTypography/AppSpacing/AppRadius`，不硬编码；弹层统一 `AppSheet`/`AppSheetScaffold`；提示统一 `AppDialogs`；禁止手写 `showDialog`/`showModalBottomSheet`。

### 5.1 下载设置弹层 `lib/page/download/download_settings_sheet.dart`

- `ConfigReactive` 监听追加 `ConfigKeys.downloadDirectoryExternalPath`。
- `_DownloadDirectoryTile`：
  - 读取/保存新增 `external_path`；副标题模式标签：
    - `app_default`：`应用私有目录（默认）`
    - `app_subdir`：`应用私有目录 / <subdir>`
    - `external_app`：`应用专属外部目录`
    - `external_path`：`外部目录`（解析失败/回退时沿用 warning 展示，路径仍显示解析结果）
  - 展示解析后的路径（外部路径可同时用 `friendlyStoragePath`，失败时显示 raw）。
- 选择器 `_DownloadDirectoryPickerSheet`：
  - 选项 ListTile（单选图标同现有风格）：
    - 应用私有目录（默认）— 现有 key `download_directory_option_default`
    - 应用私有目录下的自定义子目录 — 现有 key `download_directory_option_subdir`
    - 应用专属外部目录（FluxDown 默认外部位置，无需存储权限）— key `download_directory_option_external_app`
    - 自定义外部目录（真实路径直写，需要存储权限）— key `download_directory_option_external_path`
  - 子目录输入框保持现有行为/key。
  - 外部目录区域（选中 `external_path` 时显示）：
    - 展示当前已选绝对路径（只读卡片/字段）+ 按钮 key `download_directory_choose_external`（「选择目录」/「更换目录」）；
    - 权限/状态提示：打开选择器/切换到外部模式时通过 `DownloadStoragePlatform.instance.getLayout()` 检查 `hasSharedStorageAccess` 与 `requiresAllFilesAccess`；无权限时展示说明条与按钮 key `download_directory_external_permission_button`（Android 11+ 文案「授予所有文件访问权限」，Android 10- 文案「授予存储权限」）；点击调用 `requestSharedStorageAccess()`，并监听 `AppLifecycleState.resumed` + 短延迟重查 `getLayout()` 刷新（不要求通道同步返回授权结果）。授权后自动刷新预览。
    - 说明文案：下载本体直接写入该目录（不保留第二份副本）；公共目录需授权；卸载应用不会自动删除外部公共目录文件；仅影响新下载任务。
  - 保存 `_save`：
    - `external_path`：要求已选择路径；先调用 `DownloadStoragePlatform.instance.prepareDirectory(path)` 重新核验（防权限被撤销/目录被删/TOCTOU），失败用 `AppDialogs.showError` 展示 `LocalStorageException.message` 且不保存；
    - `external_app`：调用 resolver preview/prepare 校验成功才可保存，失败提示且不保存；
    - 持久化顺序：`subdir` → `external_path` → `mode`（mode 最后写，避免半更新状态）；均经 `ConfigService.instance.set(..., source: ConfigChangeSource.user)`，失败 `AppDialogs.showError`；
    - 成功保存外部路径时调用 `setAllowedExternalRoots([canonical])` 同步 FileProvider 根（在写配置成功后或前均可，best-effort，失败仅日志/不阻断保存）；
    - 切换回默认/子目录/应用外部模式时保留 `download.directory.external_path` 值（便于切回记忆，也让旧外部任务仍可打开/分享）；「恢复默认」写 `mode=app_default`、`subdir=''`，不强行清空 external_path。
  - `_buildPreview`：外部模式展示 `resolveForConfig` 的路径；错误/回退显示 warning（`scheme.error`），保持现有 key `download_directory_preview_path` 等。
  - 选择器 key 保持兼容：`download_directory_option_default`、`download_directory_option_subdir`、`download_directory_subdir_field`、`download_directory_save`、`download_directory_reset`。
- 设置页副标题 `下载目录 · ...` 已包含，无需变化；若文案需补充外部目录可保持简洁。

### 5.2 FluxDown 式本地目录选择器（新文件 `lib/page/download/widgets/local_directory_picker_sheet.dart`）

- 作为统一底部弹层由 `AppSheet.showCustom` 打开，返回 `String?`（canonical 外部路径）。
- 支持注入/默认使用 `DownloadStoragePlatform.instance`，实现 `WidgetsBindingObserver` 在 `resumed` 时重查权限并刷新当前目录。
- 状态/交互：
  - 首屏「存储位置」：从 `getLayout()` 取 `volumes` 列表展示（主卷「内部存储」、SD 卡卷 label/path/removable 图标），点击进入该卷根目录；另提供快捷入口：应用专属外部目录、公共 Download 目录（若存在）。
  - 进入目录后：面包屑（基于当前卷根/选择器内置路径段，不越出卷根）、目录列表（`listDirectories`，仅子目录）、空状态、加载中/错误重试状态；返回键回到上一级或存储位置列表。
  - 导航进入前调用 `inspectPath`：
    - `protectedPath == true`：显示「Android/data、Android/obb 等系统保护目录不可选择」提示，不进入、不可选择；
    - `requiresPermission && !hasPermission`：显示授权说明与按钮（文案按 `requiresAllFilesAccess` 区分），点击 `requestSharedStorageAccess()`，回前台后重新 `inspectPath`；未授权前不可选择/不可新建；
    - 不存在路径：向上找最近已存在父目录进入并提示（类似 FluxDown `nearestExistingDirectory`）。
  - 新建文件夹：使用统一 `AppSheet`/`AppDialogs` 输入弹层（不手写 `showDialog`），校验名称后调用 `createDirectory`，成功后进入新目录；错误用 `AppDialogs.showError`。
  - 底部/顶部主操作按钮 key `local_directory_picker_select`（「选择此文件夹」）：调用 `prepareDirectory(currentPath)` 做真实写探针，成功 `Navigator.pop(canonicalPath)`；失败展示错误（`permission_required` 时刷新授权横幅）。
  - 所有阻塞操作显示 `AppLoading` 或禁用按钮，异常捕获不崩溃；路径缺失/超时/无权限均有可重试提示。
- 关键 key 建议：`local_directory_picker_sheet`、`local_directory_picker_select`、`local_directory_picker_new_folder`、`local_directory_picker_permission_button`、`local_directory_picker_retry`、`local_directory_picker_location_<index or path>`、`local_directory_picker_entry_<name>`。

### 5.3 新增/更新 UI 测试

- 更新 `test/download_directory_settings_test.dart`（默认模式断言保持），并新增：
  - 展示 4 个模式选项；
  - 切换 `external_app` 预览/保存并更新 Tile（fake platform layout 指向临时目录或固定路径）；
  - 切换 `external_path` -> 打开本地目录选择器 -> 选目录 -> 新建文件夹（可测）-> 选择 -> 保存 -> `mode/external_path` 正确且 `setAllowedExternalRoots` 被调用；
  - 无存储权限时展示授权按钮，点击调用 `requestSharedStorageAccess`，恢复/刷新后可选；
  - 保护目录/权限被拒/写探针失败时不写入配置并展示错误；
  - 恢复默认保留 external_path，mode/subdir 回默认。
- 更新 `test/download_settings_sheet_test.dart` 中弹层文本/无异常断言；新增 `test/local_directory_picker_test.dart` 覆盖选择器导航、保护目录、权限重试、选择成功/失败。
- 测试中替换 `DownloadStoragePlatform.instance` 并在 tearDown 恢复；不要在默认路径测试触发真实 MethodChannel。

## 6. 影响面检查

- `DownloadDirectoryResolver` -> `RustDownloadService._downloadViaCore` / `startManualDownload` 已统一走 resolver；应用下载、更新、Agent、网页下载都经由 `IDownloadService` 入口，因此新外部目录自动覆盖这些入口。
- `DownloadPaths.resolveSavePath` 的绝对 `saveFileName` 短路保持不变；本地 LLM 等显式绝对路径不读 resolver。
- 安装链路：
  - `InstallManager` / `InstallerBridge` / `AppInstallerChannel` 仍接收真实本地绝对路径；`FileInputStream`（PackageInstaller）、Shizuku `cp`、APK 解析均可读外部路径（拥有 MANAGE/legacy 权限时）；
  - 系统 Intent fallback、打开/分享统一改用 `GStoreFileProvider.getUriForFile`，根由上面的动态白名单覆盖；必须保证配置外部目录已同步进 provider 根（保存时/解析时 best-effort 同步）。
- 下载管理页 `missingFileIds`、删除、清理、详情、安装、更新状态中心均按持久化 `filePath` 真实路径工作，外部目录语义兼容；SD 卡拔出/目录被删会显示「已删除」属预期。
- `ManualDownloadCopyService`、`SafWorkspaceChannel`、`WebDownloadSaver` 保持原样，不受影响。
- 缓存管理页仍按系统公共下载目录扫描，本轮不改（避免与下载中心职责混淆）。
- 备份：`download.directory.mode` / `external_path` 会被自动导出；跨设备恢复后绝对路径/权限可能无效，resolver 解析时校验并回退默认，不阻塞恢复或下载。

## 7. 风险与验证

### 风险

1. `MANAGE_EXTERNAL_STORAGE` 上架合规风险与用户授权路径差异：本轮按用户要求实现 FluxDown 方案，保留默认私有目录，外部路径为显式选择；不得在默认模式/首次启动强制弹权限。
2. Android 10 legacy 存储在不同 ROM 行为差异：`requestLegacyExternalStorage` + 运行时权限需真机验证；失败时 resolver 会回退私有目录并给出 warning。
3. 外部存储卸载/只读/空间不足/SD 卡移除：启动前 `prepareDirectory` 写探针拦截；若运行中失效，Rust 任务失败由现有失败流程处理，不丢任务记录。
4. FileProvider 根同步时机：首次配置保存后、resolver 解析成功后写入 SharedPreferences；进程重启 provider 直接从 SharedPreferences 读取。根外路径明确报错，不再像旧 `<external-path path="."/>` 一样暗放整个主存储。
5. 自定义 Provider 安全：`exported=false` + 单 URI 授权；严格 canonical path 边界与 path segments 校验，拒绝 `.`/`..`/symlink 逃逸；只读服务（insert/update/delete 拒绝）。
6. 配置 schema 改动后必须重建 `libgstore_host.so`，否则运行时 `ConfigApi.list()` 不识别新 key。

### 验证命令（主 Agent 集成阶段执行）

- Rust：`cargo test --manifest-path rust/gstore_core/Cargo.toml config`
- 配置文档断言：`bash scripts/tests/config_docs_assert.sh`
- Flutter 定向测试（使用 Flutter 3.50.1 路径）：
  - `test/config_keys_grouped_test.dart`
  - `test/backup_config_roundtrip_test.dart`
  - `test/download_storage_platform_test.dart`
  - `test/download_directory_resolver_test.dart`
  - `test/download_manual_start_service_test.dart`
  - `test/download_path_parity_test.dart`
  - `test/download_install_api_test.dart`
  - `test/download_settings_sheet_test.dart`
  - `test/download_directory_settings_test.dart`
  - `test/local_directory_picker_test.dart`
- 静态分析：`PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh`
- Kotlin 编译：`cd android && ./gradlew :app:compileReleaseKotlin`（或 `flutter build apk` 阶段验证）
- 因 Rust schema 变更：`./build_android_rust.sh --host-only` 重建 4 ABI `libgstore_host.so`，再 `flutter build apk --release --target-platform android-arm64`
- 完整回归（视时间）：`PATH=... bash scripts/ci/run_flutter_tests.sh gate`
- 真机手工清单（记录未验证项如无设备）：
  1. Android 11+ 默认 `app_default` 下载/安装/打开/分享不受影响；
  2. 选 `external_app` 下载 APK，安装（PackageInstaller / Intent fallback）、打开、分享、重启后仍可打开；
  3. 选 `external_path` 公共 Download 子目录，未授权时被拦并跳「所有文件访问」，授权后选目录/写探针成功；下载 APK 安装/打开/分享成功；
  4. 撤销所有文件访问权限后新任务回退私有目录且有 warning，不崩溃；
  5. Android 10 设备运行时存储权限 + legacy 写入验证；SD 卡卷（如有）选择与下载验证；
  6. 外部文件手动删除后下载管理标记「已删除」，删除任务不误删其他目录；旧任务路径不变。

## 8. 分工与文件所有权（互不重叠）

### Agent 1：配置注册表 + 文档/备份测试

允许修改：
- `rust/gstore_core/src/config/schema.rs`
- `lib/core/config/config_registry.dart`
- `test/fixtures/config_registry_keys.json`
- `test/config_keys_grouped_test.dart`
- `test/backup_config_roundtrip_test.dart`
- `docs/config-architecture.md`

禁止改其他文件。执行 `cargo test --manifest-path rust/gstore_core/Cargo.toml config`、`bash scripts/tests/config_docs_assert.sh`、相关 flutter 配置测试（若环境可用）。

### Agent 2：Android 原生（Manifest + FileProvider + 存储通道）

允许修改/新增：
- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/com/suno2/gstore/GStoreFileProvider.kt`（新增）
- `android/app/src/main/kotlin/com/suno2/gstore/DownloadStorageChannel.kt`（新增）
- `android/app/src/main/kotlin/com/suno2/gstore/MainActivity.kt`
- `android/app/src/main/kotlin/com/suno2/gstore/AppInstallerChannel.kt`
- `android/app/src/main/kotlin/com/suno2/gstore/InstallerBridge.kt`
- 删除 `android/app/src/main/res/xml/file_paths.xml`

禁止改 Dart 文件/其他 Kotlin 文件。完成后至少运行 `cd android && ./gradlew :app:compileReleaseKotlin`（若 Gradle 依赖/环境受限，至少做静态检查并在回报中说明）。

### Agent 3：Dart 存储平台封装 + 目录解析 + 下载服务测试

允许修改/新增：
- `lib/core/download/download_storage_platform.dart`（新增）
- `lib/core/download/download_directory_resolver.dart`
- `lib/core/download/download.dart`
- `lib/core/download/download_paths.dart`
- `lib/core/download/rust/rust_download_service.dart`
- `test/download_storage_platform_test.dart`（新增）
- `test/download_directory_resolver_test.dart`
- `test/download_manual_start_service_test.dart`
- 如确有必要：`test/download_install_api_test.dart`、`test/download_path_parity_test.dart`（仅注释/契约同步）

禁止改 Android/UI 文件。按 4.1 契约实现；因 Agent 4 会依赖此文件 API，请保持上述类名/字段/方法签名不变。完成后跑相关定向测试。

### Agent 4：设置 UI + 本地目录选择器 + UI 测试

允许修改/新增：
- `lib/page/download/download_settings_sheet.dart`
- `lib/page/download/widgets/local_directory_picker_sheet.dart`（新增）
- `lib/page/settings/settings_page.dart`（如无需变更则不改）
- `test/download_directory_settings_test.dart`
- `test/download_settings_sheet_test.dart`
- `test/local_directory_picker_test.dart`（新增）

禁止改 resolver/Android/配置注册表。依赖 Agent 3 定义的 `download_storage_platform.dart` API（按第 4.1 节签名实现，若该文件尚未落盘可先按契约编码，等主 Agent 集成时检查）。完成后跑 UI 定向测试。

## 9. 执行结果

- Agent 1（配置/文档/测试）完成：
  - Rust `schema.rs` / Dart `config_registry.dart` 扩展 `download.directory.mode` 为
    `app_default|app_subdir|external_app|external_path`，新增
    `download.directory.external_path`（默认 `""`，`agentAccessible=false`）；
  - fixture 更新为 58 条，配置/备份测试与 `docs/config-architecture.md` 同步；
  - `cargo test --manifest-path rust/gstore_core/Cargo.toml config` 78 passed；
    `bash scripts/tests/config_docs_assert.sh` PASS（58/58）。
- Agent 2（Android 原生）完成：
  - Manifest 增加 `MANAGE_EXTERNAL_STORAGE`、`WRITE_EXTERNAL_STORAGE maxSdkVersion=29`
    与 `requestLegacyExternalStorage="true"`；
  - 新增动态白名单 `GStoreFileProvider`（替换 AndroidX `FileProvider` 与
    `xml/file_paths.xml`，保留 authority `com.suno2.gstore.fileProvider`），支持应用
    私有/应用专属外部/公共 Download/已配置外部根，严格 canonical 路径校验；
  - 新增 `gstore/local_storage` 通道：存储布局、权限引导、路径检查、目录列举/创建、
    真实写探针、外部根同步，IO 线程 + 超时保护；替换安装/打开/分享全部调用点；
  - `:app:compileReleaseKotlin`、manifest 合并均通过。
- Agent 3（Dart 存储平台与目录解析）完成：
  - 新增 `download_storage_platform.dart`（模型、MethodChannel 实现、错误映射、
    `friendlyStoragePath`）；
  - `DownloadDirectoryResolver` 支持 `external_app`/`external_path`：写探针校验、
    canonical 路径、外部根 best-effort 同步，异常/权限不足/不可写一律回退私有默认目录；
  - 新增/更新 resolvers、通道、手动下载集成测试（77 项通过）。
- Agent 4（设置 UI 与本地目录选择器）完成：
  - 下载设置弹层新增「应用专属外部目录」「自定义外部目录」选项、权限状态/授权引导、
    选择目录入口、保存前重新校验写探针、恢复默认保留 external_path；
  - 新增 FluxDown 式 `LocalDirectoryPickerSheet`（存储位置/卷列表、面包屑、目录浏览、
    新建文件夹、保护目录拦截、权限申请与 resume 刷新、写探针选择）；
  - UI 定向测试（设置弹层 + 选择器）25 项通过。
- 主 Agent 集成验证：
  - 相关 11 个测试文件共 **124 项全部通过**；
  - `scripts/ci/dart_analyze_baseline.sh`：PASS（无新增 findings）；
  - `git diff --check` 通过；
  - 完整测试门禁 `scripts/ci/run_flutter_tests.sh gate`：**6758 项通过**（28 项
    既有环境隔离跳过）；
  - 因 Rust schema 变更，重新执行 `./build_android_rust.sh --host-only` 重建 4 ABI
    `libgstore_host.so`；
  - Release APK 构建成功：`build/app/outputs/flutter-apk/app-release.apk`（87.5MB，
    `android-arm64 --release`）。
- 说明：本轮按 FluxDown 方案实现外部真实路径直写与自定义动态白名单 FileProvider；
  默认模式仍保持应用私有 `app_default`，旧 SAF 副本能力（手动/浏览器下载）保持不动。
  Android 真机权限页/各 ROM 行为、Android 10 legacy 存储、SD 卡目录与自定义 Provider
  安装/分享链路尚未在真机验证，需后续真机回归。
