# 下载目录配置 Phase 1 实施计划

日期：2026-12-22
状态：执行中（多 agent 并行）
依据：`docs/download-directory-setting-research.md`

## 范围（Phase 1）

实现研究报告中风险最低、可立即落地的能力：

- 新增全局下载目录配置：
  - `download.directory.mode`：`app_default`（默认） / `app_subdir`
  - `download.directory.subdir`：应用私有 `files/` 下的安全相对子目录
- 默认行为不变：未配置 / 配置非法时仍落到 `getApplicationSupportDirectory()`。
- 所有下载入口（应用下载、更新、Agent、手动下载、网页下载）统一通过
  `RustDownloadService` → `DownloadDirectoryResolver` 解析落盘目录。
- 下载设置弹层新增「存储 → 下载目录」配置入口，设置页下载设置入口副标题同步更新。
- 旧任务不迁移、不搬文件，仅影响新任务。
- 不实现 SAF `content://` 直写、公共 Downloads 直写、`MANAGE_EXTERNAL_STORAGE`、
  Phase 2 完成副本复制（保持研究结论中的后续项）。

## 接口契约

### 1. 配置 key（Agent 1）

Rust `rust/gstore_core/src/config/schema.rs` 与 Dart
`lib/core/config/config_registry.dart` 新增并在两侧保持一致：

- `ConfigKeys.downloadDirectoryMode = 'download.directory.mode'`
  - type: string
  - default: `'app_default'`
  - enumValues: `['app_default', 'app_subdir']`
  - agentAccessible: false
  - category: download
  - 中文描述：`下载目录模式：app_default=应用私有目录 app_subdir=应用私有目录下的自定义子目录`
  - 英文描述：`Download directory mode: app_default (app private directory) / app_subdir (custom subdirectory under app private directory)`
- `ConfigKeys.downloadDirectorySubdir = 'download.directory.subdir'`
  - type: string
  - default: `''`
  - agentAccessible: false
  - category: download
  - 中文描述：`自定义下载子目录（仅 app_subdir 模式生效，位于应用私有目录内）`
  - 英文描述：`Custom download subdirectory under the app private directory (used when mode=app_subdir)`

同步更新 `test/fixtures/config_registry_keys.json`（由 Rust schema 重新生成）与
`test/config_keys_grouped_test.dart`（条目数 55 → 57、spot check）。

### 2. `DownloadDirectoryResolver`（Agent 2）

新增 `lib/core/download/download_directory_resolver.dart`（由
`lib/core/download/download.dart` 导出）：

```dart
enum DownloadDirectoryMode { appDefault, appSubdir }

@immutable
class DownloadDirectoryValidation {
  const DownloadDirectoryValidation({
    required this.valid,
    required this.normalizedSubdir,
    this.error,
  });
  final bool valid;
  final String normalizedSubdir;
  final String? error;
}

@immutable
class ResolvedDownloadDirectory {
  const ResolvedDownloadDirectory({
    required this.baseDir,
    required this.mode,
    required this.subdir,
    this.usedFallback = false,
    this.warning,
  });
  final String baseDir;
  final DownloadDirectoryMode mode;
  final String subdir;
  final bool usedFallback;
  final String? warning;
}

class DownloadDirectoryResolver {
  DownloadDirectoryResolver({
    Future<Directory> Function()? baseDirProvider,
    Future<String?> Function(String key)? configReader,
  });

  static final DownloadDirectoryResolver instance = DownloadDirectoryResolver();

  /// 读取配置并解析最终目录（确保目录存在；非法/不可用时回退默认目录）。
  Future<ResolvedDownloadDirectory> resolve();

  /// 用显式 mode/subdir 计算（供 UI 预览/校验），不读配置。
  Future<ResolvedDownloadDirectory> resolveForConfig({
    required String mode,
    String subdir = '',
  });

  /// 校验子目录：trim；禁止空、绝对路径（以 / 开头）、`..`/`.` 路径段、
  /// 反斜杠、空段、控制字符；合法时返回规范化后的相对路径。
  static DownloadDirectoryValidation validateSubdir(String raw);
}
```

行为要点：

- `resolve()` 读取 `ConfigKeys.downloadDirectoryMode` /
  `ConfigKeys.downloadDirectorySubdir`；读取异常/未知 mode/非法 subdir → 回退
  `getApplicationSupportDirectory()`（`usedFallback: true`, `warning` 说明原因）。
- 合法 `app_subdir`：`Directory(p.normalize(p.join(base.path, normalized)))`
  递归创建；解析后必须 `p.isWithin(base.path, finalPath)`；创建失败回退默认并带 warning。
- `app_default`：直接返回 base dir（`subdir` 空，忽略已保存 subdir）。
- 默认 baseDirProvider 为 `getApplicationSupportDirectory`；测试可注入临时目录与
  configReader（无需初始化 ConfigService）。
- `RustDownloadService._downloadViaCore`：
  - `saveFileName` 为绝对路径时保持短路（不读 resolver/path_provider，保证既有测试契约）；
  - 否则用 `resolved.baseDir` 作为 `CoreDownloadBuilder.build` 的 `docsDir`。
- `RustDownloadService.startManualDownload`：使用 `resolved.baseDir` 经
  `DownloadPaths.resolveSavePath` 解析并保留现有绝对路径/目录注入优先级。
- `DownloadPaths.resolveSavePath` 现有契约与 fixture 不变，仅更新注释。

### 3. UI（Agent 3）

- `lib/page/download/download_settings_sheet.dart`：
  - 新增「存储」分组（位于「传输」之后、「网络」之前）；
  - 新增 `_DownloadDirectoryTile`（外层 `ConfigReactive` 监听
    `{ConfigKeys.downloadDirectoryMode, ConfigKeys.downloadDirectorySubdir}`）：
    - 标题「下载目录」；副标题展示当前模式与解析后的路径；
    - 点击打开统一 `AppSheet` 选择器：
      - `应用私有目录（默认）`（mode=app_default）
      - `应用私有目录下的自定义子目录`（mode=app_subdir，输入框输入相对子目录）
      - 实时校验显示错误；展示解析后的完整路径预览；
      - 说明：仅影响新下载任务、旧任务保留原路径；目录位于应用私有 `files/` 内，
        APK 可正常安装；
      - 「保存」写 ConfigService（`ConfigChangeSource.user`），失败用
        `AppDialogs.showError`；成功后关闭选择器；
      - 「恢复默认」写回 `app_default` + 清空 subdir；
    - 关键 key：`download_directory_tile`、`download_directory_option_default`、
      `download_directory_option_subdir`、`download_directory_subdir_field`、
      `download_directory_save`、`download_directory_reset`；
  - 子标题可更新为「传输、存储与代理设置」。
- `lib/page/settings/settings_page.dart`：
  - `_buildDownloadSection` 的 subtitle 更新为包含「下载目录」，例如
    `下载目录 · 多段下载 · 并发数 · 仅 WiFi · 重试次数 · GitHub 代理`。
- 主题令牌规范：不硬编码颜色/字号，使用 Theme/AppTypography/AppSpacing，
  弹层/提示使用 AppSheet/AppDialogs。

## 文件所有权

### Agent 1：配置注册表
- `rust/gstore_core/src/config/schema.rs`
- `lib/core/config/config_registry.dart`
- `test/fixtures/config_registry_keys.json`
- `test/config_keys_grouped_test.dart`
- 如其它配置相关测试硬编码条目数，按需更新（先 grep）

### Agent 2：目录解析与下载服务接入
- 新增 `lib/core/download/download_directory_resolver.dart`
- `lib/core/download/download.dart`（追加 export）
- `lib/core/download/download_paths.dart`（仅更新注释如需）
- `lib/core/download/rust/rust_download_service.dart`
- 新增 `test/download_directory_resolver_test.dart`
- 如集成测试受影响可更新 `test/download_manual_start_service_test.dart` /
  `test/download_path_parity_test.dart`

### Agent 3：下载设置 UI / 设置页入口
- `lib/page/download/download_settings_sheet.dart`
- `lib/page/settings/settings_page.dart`
- 更新 `test/download_settings_sheet_test.dart`
- 新增 `test/download_directory_settings_test.dart`

## 验收

- `PATH=.../flutter-3.50.1/bin:$PATH dart analyze` 涉及文件无新增 error/warning；
- 定向测试：
  - `test/config_keys_grouped_test.dart`
  - `test/download_directory_resolver_test.dart`
  - `test/download_path_parity_test.dart`
  - `test/download_manual_start_service_test.dart`
  - `test/download_settings_sheet_test.dart`
  - `test/download_directory_settings_test.dart`
  - `test/download_install_api_test.dart`
- Rust：`cargo test --manifest-path rust/gstore_core/Cargo.toml` 相关配置测试通过；
- 主 agent 最后重编 `gstore_host` native libs（`./build_android_rust.sh --host-only`）并构建 APK 验证。

## 执行结果

- Agent 1（配置注册表）完成：Rust `schema.rs` / Dart `config_registry.dart` 新增
  `download.directory.mode`（app_default/app_subdir）与 `download.directory.subdir`，
  fixture 更新 57 条，配置/备份相关测试通过。
- Agent 2（目录解析与下载接入）完成：`DownloadDirectoryResolver` 实现默认目录/私有子目录/
  非法与异常回退并接入 `RustDownloadService` 的应用下载/手动下载；定向测试（含 resolver
  15 项与集成/路径 parity）54 项通过。
- Agent 3（设置 UI）完成：下载设置弹层新增「存储 → 下载目录」（默认/自定义子目录/实时校验
  预览/恢复默认），设置页下载设置副标题同步更新；12 项 UI 测试通过。
- 主 agent 集成验证：
  - 配置/目录/下载/备份相关定向测试 126 项全部通过；
  - `scripts/ci/dart_analyze_baseline.sh`：无新增 findings；
  - 因 Rust 配置注册表变更，执行 `./build_android_rust.sh --host-only` 重编 4 ABI
    `libgstore_host.so`；
  - Release APK 构建成功。Phase 2（SAF 自选文件夹完成副本）按研究结论暂不实施。
