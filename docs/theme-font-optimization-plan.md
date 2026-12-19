# 主题输入框边框统一 + 在线中文字体方案实施计划

> 依据用户确认：默认字体使用**系统字体**；**不内置任何字体二进制**（不增加 APK 体积）；所有可下载公共字体均必须支持中文（不提供仅西文的 Ubuntu 单独字体选项）；下载后持久化并应用到全局主题；主题设置增加字体选项卡片 + 下载按钮 + 进度/状态。

## 决策与边界

1. **默认字体**：`fontId = 'system'`（ThemeDataBuilder 不设置 fontFamily，走平台系统字体）。
2. **字体全部在线下载**：不在 `pubspec.yaml` 注册字体文件、不向 `assets/` 添加 `.ttf/.otf`。字体文件下载到应用私有目录 `getApplicationSupportDirectory()/fonts/<fontId>/`，通过 `FontLoader` 运行时注册，重启后从本地文件重新加载。
3. **字体清单全部中文可用**（来自 Google Fonts 仓库，均为 SIL OFL 1.1，固定 HTTPS URL + 文件大小 + SHA-256 校验）：
   - `noto_sans_sc`：Noto Sans SC（思源黑体，UI 推荐）
   - `noto_serif_sc`：Noto Serif SC（思源宋体，阅读/标题）
   - `zcool_xiaowei`：ZCOOL XiaoWei（站酷小薇，中文风格化）
   （Agent B 需实际下载校验 URL / 大小 / SHA-256 后写入清单；不提交字体二进制。）
4. **输入框边框**：新增浅色/深色全局输入框边框语义色，统一进入 `ThemeDataBuilder` 的 `InputDecorationTheme`；清理替换散落的硬编码/default 黑边（`const OutlineInputBorder()` 等），保留特殊组件（代码编辑器、胶囊搜索框等）的有意定制。
5. **不改变**：应用版本号、现有 `AppFontStyle` 字号缩放枚举语义（新增独立字体家族字段，和字号风格并存）。

## 文件所有权与并行分工

### Agent A：输入框边框令牌 + 全仓硬编码边框清理（独占）
拥有文件：
- `lib/core/design/app_colors.dart`
- `lib/core/design/app_borders.dart`
- `lib/core/design/app_text_field.dart`
- `lib/core/design/app_editable_field.dart`
- `lib/page/download/widgets/download_add_sheet.dart`
- 所有包含 `OutlineInputBorder` 的其它 `lib/page/**` / `lib/core/**` 文件（**除外**：`lib/core/theme/theme_data_builder.dart`、`lib/page/settings/theme_settings_page.dart`，由 B/C 负责；`lib/core/theme/app_theme_config.dart` 由 B 负责；font 相关新文件）
- 测试：新建 `test/app_input_border_tokens_test.dart`，必要时更新受影响测试（如 `test/download_add_sheet_test.dart` 的边框断言）

接口契约（Agent B 在 `theme_data_builder.dart` 使用）：
```dart
// app_colors.dart
static const Color inputBorderLight = Color(0xFFCBD2DA);
static const Color inputBorderDark  = Color(0xFF4A525D);

// app_borders.dart（供页面显式自定义边框时使用；无自定义时优先让全局 theme 生效）
static Color inputBorderColor(BuildContext context); // 按 brightness 返回上面两色之一
static OutlineInputBorder inputBorder(
  BuildContext context, {
  BorderRadiusGeometry? borderRadius,
  Color? color,
  double? width,
});
```
实现：
1. `AppColors` 新增上述浅色/深色输入框边框常量（以及必要注释，明确只用于输入框，不替换卡片边框）。
2. `AppBorders` 新增 `inputBorderColor` / `inputBorder`，遵循主题 brightness 和现有 `borderStyle`（none 时 `BorderSide.none`）；保留现有卡片边框 API 行为不变。
3. 全局审计替换：
   - 用 grep 列出全部 `OutlineInputBorder` / `const OutlineInputBorder` / `InputDecoration(border: ...)`；对仅设置默认 `border: const OutlineInputBorder()` 的地方直接删除显式 border/改为主题默认，或改用 `AppBorders.inputBorder(context)`；对自定义圆角/聚焦/错误边框改为使用 `AppBorders.inputBorderColor` / `AppBorders.inputBorder` 令牌，不得再出现默认黑色边框。
   - 重点清理 `app_editable_field.dart` 的 4 处 `const OutlineInputBorder()`；`app_text_field.dart` 统一使用主题令牌；`download_add_sheet.dart` 本地 `_sheetInputDecoration` 改用 `AppBorders.inputBorderColor`（保持柔和不刺眼）。
   - 检查并清理输入框相关硬编码颜色（`Colors.*`、`AppColors.border*`、`Color(0x...)`），对 `AppColors.codeEditorBorder` 这类有意代码编辑器色保留并在报告列出；`theme_settings_page.dart` 由 Agent C 负责不碰。
4. 测试：`app_input_border_tokens_test.dart` 验证浅/深主题 `ThemeDataBuilder` 全局 `inputDecorationTheme` 的 enabled/focused/error/disabled 边框色分别使用 `inputBorderLight`/`inputBorderDark`、`primary`、`error`、禁用透明度；验证 helper 在 light/dark 返回对应色；验证代表性页面/组件不再使用默认黑色 `const OutlineInputBorder`。
5. 注意：不要破坏 `AppBorders.sideOf` 现有卡片边框语义与 `other_pages_border_theme_test`；不要修改 `theme_data_builder.dart`（Agent B 按契约接入令牌）。

### Agent B：字体目录 / 下载管理 / 主题配置与主题生成（独占）
拥有文件：
- 新建 `lib/core/theme/app_font_catalog.dart`
- 新建 `lib/core/theme/app_font_manager.dart`
- `lib/core/theme/app_theme_config.dart`
- `lib/core/theme/theme_config_normalizer.dart`
- `lib/core/theme/theme_data_builder.dart`
- `lib/core/theme/theme_state_store.dart`
- `lib/core/theme/theme_provider.dart`
- `lib/core/theme/theme_controller.dart`
- `lib/main.dart`
- 可选：`lib/core/core.dart`（仅补 export，如需要）
- 测试：`test/theme_config_test.dart`、`test/theme_state_store_test.dart`、`test/theme_provider_test.dart`、`test/theme_config_normalizer_test.dart`、`test/theme_registry_degrade_test.dart`（适配新字体字段），新建 `test/app_font_catalog_test.dart`、`test/app_font_manager_test.dart`
- **不要**修改 `lib/page/settings/theme_settings_page.dart`（Agent C 负责）、`pubspec.yaml`、`assets/`（不内置字体）

固定接口契约：
1. `app_font_catalog.dart`：
```dart
class AppFontOption {
  final String id;              // 'system' | 'noto_sans_sc' | 'noto_serif_sc' | 'zcool_xiaowei'
  final String displayName;     // 系统默认 / Noto Sans SC（思源黑体）...
  final String? family;         // null = system；下载字体的 Flutter fontFamily（如 'NotoSansSC'）
  final String description;
  final String licenseName;     // '系统字体' / 'SIL OFL 1.1'
  final String? licenseUrl;
  final bool downloadable;      // system=false
  final String? url;            // 下载 URL（固定 HTTPS）
  final String? fileName;       // 本地保存文件名
  final int? sizeBytes;         // 下载大小（展示用）
  final String? sha256;         // 下载后校验（小写 hex）
  final String previewText;
}

class AppFontCatalog {
  static const String systemFontId = 'system';
  static const List<AppFontOption> options; // system + 3 个中文字体
  static AppFontOption byId(String? id); // 未知 id → system
  static String? familyFor(String? id); // system/未知返回 null
}
```
- Agent B 实际用 curl 下载三个候选字体到临时目录（不要提交二进制到仓库）核对文件大小和 SHA-256，并确认 URL 为可访问的固定 HTTPS 地址；将准确 URL/大小/SHA-256 写进 catalog。字体名使用 Google Fonts 官方 family 名；全部支持中文，许可证 SIL OFL 1.1 + 许可证 URL。
2. `app_font_manager.dart`：
```dart
class AppFontManager extends ChangeNotifier {
  AppFontManager({http.Client? client, Future<Directory> Function()? supportDirProvider});
  static AppFontManager get instance; // 惰性单例
  @visibleForTesting static AppFontManager? debugOverride; // getter 优先返回 override，便于 UI 测试
  @visibleForTesting static set debugOverride(AppFontManager? value);

  Future<void> initialize(); // 幂等；标记/扫描本地已下载字体，不发起网络
  bool isInstalled(String fontId); // bundle(none)+本地文件存在且大小/sha有效？至少文件存在
  bool isDownloading(String fontId);
  double? downloadProgress(String fontId); // 0.0..1.0，进行中
  String? downloadError(String fontId);
  Future<bool> downloadFont(String fontId); // 下载→临时文件→校验大小/SHA-256→原子 rename→FontLoader 注册→notify；失败清理临时文件并记录 error
  Future<void> ensureFontLoaded(String fontId); // 幂等注册本地字体到 FontLoader；已加载/系统字体直接返回
  Future<void> deleteFont(String fontId); // 删除本地字体文件（若当前正在用由 UI 切回系统）
  @visibleForTesting Future<void> resetForTest();
}
```
- 下载实现：`http`（已有依赖）或 `HttpClient`；超时、流式读取 progress；文件保存到 `getApplicationSupportDirectory()/fonts/<id>/<fileName>`（测试可注入目录）；SHA-256 用 `crypto`；校验失败/不完整/非 2xx 均失败；下载过程禁止重复触发；dispose/取消安全；HTTP URL 仅来自 catalog，不接受外部任意 URL；可应用现有 GitHub 代理（`resolveDownloadUrl`/`DownloadLinkUtils`? 若使用 raw.githubusercontent.com 可考虑 `resolveDownloadUrl(url, autoProxy: true)` 可选；至少失败可重试并提示网络原因）。`FontLoader(family)` 的 `addFont(Future<ByteData>)` 注册；启动/应用时如果字未加载则回退系统字体。
- 不缓存未安装/损坏文件为已下载；本地已存在且通过 size+sha 校验时复用；删除后从 `_loadedFonts` 移除或下次重建。
3. `AppThemeConfig`：
   - 新增 `final String fontId;` 默认 `AppFontCatalog.systemFontId`（`'system'`）；
   - 构造/`fromJson`（缺省 `'system'`，未知 id 归一化 system）/`toJson`（输出 `'fontId'`）/`copyWith`/`==`/`hashCode`；不要改变已有 `fontStyle` 字段语义；更新既有配置 JSON 测试 fixture/断言（只改本 agent 权限内测试）。
   - `ThemeConfigNormalizer.normalizeJson`/parse 保留 `fontId`（非法类型回落 system 或让 parse 保留旧值，定义清晰并测试）。
   - `ThemeStateStore.setFontId(String fontId)`、`ThemeController.setFontId`、`ThemeNotifier.setFontId`、`ThemeController`/`ThemeProvider` 同步；`setCustomColorTheme` 等构造 `AppThemeConfig` 的地方保留当前 `fontId`。
4. `ThemeDataBuilder`：
   - 在 `inputDecorationTheme`（light & dark 两处）使用 Agent A 契约中的 `AppColors.inputBorderLight` / `AppColors.inputBorderDark`；enabled/border 使用对应色；focused 使用 `colorScheme.primary`；error 使用 `colorScheme.error`；disabled 使用对应色半透明；保留 `borderNone` (`BorderStyle.none` → `BorderSide.none`)、`borderWidth`/`radiusScale` 配置和 fillColor。
   - 依据 `config.fontId` 解析 `fontFamily = AppFontCatalog.familyFor(config.fontId)`；`_buildTextTheme` 返回后 `.apply(fontFamily: fontFamily)`（或所有 TextStyle 设置 fontFamily）；ThemeData 设置 `fontFamily`（null 时不覆盖，保留系统字体）；确保 light/dark 均生效。
5. `main.dart`：
   - 在 `_AppRoot` 中解析 theme 时触发已选下载字体加载（`AppFontManager.instance.ensureFontLoaded(theme.config.fontId)`，幂等、失败只日志、不阻塞首帧）；监听 `AppFontManager.instance`（ListenableBuilder/AnimatedBuilder）在字体加载/下载完成后触发 MaterialApp 重建使全局字体生效；不得因字体加载阻塞启动或无网络崩溃。
6. 测试：字体目录（system 默认、三个字体均有中文、URL/SHA 格式/大小）、下载管理器（注入临时目录/mock http client/流 progress/校验失败/重复下载/缓存/删除/字体加载，测试不访问真实网络）、配置 JSON 默认 system/旧配置兼容/toJson、ThemeStateStore/provider/controller `setFontId`、ThemeDataBuilder light/dark input 边框 token + fontFamily 生效/系统默认无 fontFamily、normalizer 未知 id 回退 system。修复受影响主题测试。

### Agent C：主题设置页字体选项卡片 + 下载按钮 UI + 测试（独占）
拥有文件：
- `lib/page/settings/theme_settings_page.dart`
- 新建 `lib/page/settings/widgets/font_settings_section.dart`（可选，或直接页面内）
- 测试：新建 `test/theme_settings_font_test.dart`，必要时更新 `test/other_pages_border_theme_test.dart`/`test/theme_registry_degrade_test.dart`? 最好不碰 B 的测试；只改自己新增测试
- 不修改 core/theme 文件、main.dart、pubspec.yaml、input border 相关文件

依赖契约（Agent B 提供，按此编码）：
- `AppFontCatalog.options/byId/familyFor`、`AppFontOption` 字段；
- `AppFontManager.instance` / `debugOverride`、`isInstalled/isDownloading/downloadProgress/downloadError/downloadFont/ensureFontLoaded/deleteFont`，`ChangeNotifier`；
- `ThemeNotifier.setFontId(String)`；`AppThemeConfig.fontId` 默认 `'system'`。

实现：
1. `ThemeSettingsPage` 在「字体风格」之前（或同一「字体」大区块内）新增「字体」选项卡片：
   - 使用 `ListenableBuilder(listenable: AppFontManager.instance, ...)` 监听字体下载/加载状态；
   - 遍历 `AppFontCatalog.options`（系统默认 + 3 个中文在线字体）；
   - 每个字体项展示：
     - 名称、简介/风格说明、许可证（如 SIL OFL 1.1）、下载大小（格式化，如 MB）；
     - 字体预览文案（`previewText`，中文示例，如「永远相信美好的事情即将发生」；已安装/当前系统可用 `TextStyle(fontFamily: option.family)` 预览，未安装用默认字体并加提示）；
     - trailing 状态/操作：
       - 当前选中：check 图标 + 文案「使用中」
       - 已下载未选中：`TextButton`/`OutlinedButton`「使用」→ `notifier.setFontId(option.id)` + 提示；
       - 未下载：`FilledButton.tonalIcon`「下载」按钮（key 含 font id，如 `theme_font_download_${id}`）；下载中显示 `AppLoading`/进度百分比与 `LinearProgressIndicator`、禁用重复点击；下载失败显示错误并允许重试；
       - 系统默认项：无下载按钮，label「系统」/ 使用中/使用；
       - 已下载项可提供删除 icon（可选）或至少下载后可切换；删除需确认并若当前使用中切回 system。
     - 点击下载：`await AppFontManager.instance.downloadFont(option.id)`；成功后 `await notifier.setFontId(option.id)` 自动应用 + `AppDialogs.showSuccess('已下载并应用字体...')`；失败 `AppDialogs.showError`；捕获异常避免页面崩溃；下载过程 UI 实时更新进度。
   - 许可证/来源说明：卡片底部小字提示字体来自公开开源仓库（SIL OFL 1.1），仅按需下载不增加安装包体积；可点击查看许可证名称/链接（可使用 `AppDialogs.showAlertSheet` 展示名称/链接，不弹裸 showDialog）。
   - 选择系统默认/使用已下载字体时持久化叫 `notifier.setFontId`；保存后重启自动从本地加载（Agent B 保证）。
2. 可选：在「字体风格」卡片下方保留现有字号风格选择不变，避免测试回归；新增字体区块不影响既有主题设置布局与大字体/窄屏。
3. 测试 `test/theme_settings_font_test.dart`：
   - 绑定 `ThemeController` / theme module online，渲染 `ThemeSettingsPage`；使用 `AppFontManager.debugOverride` 注入 fake manager（不访问网络/磁盘）；
   - 验证字体区块展示系统默认 + 中文在线字体（每个都含中文字样/大小/许可证）、默认选中 system、下载按钮存在且 key 唯一；
   - 点击下载：fake 返回进行中/成功，验证进度/loading、成功后自动 `setFontId`（通过注入 fake theme store 或调用后检查 provider 状态 if possible），失败显示错误、重新下载可用；
   - 已下载字体显示「使用」并可切换；系统默认切回；删除/确认如实现；
   - 320/360dp + 2x 大字体不溢出；不触发 `pumpAndSettle` 无限动画（AppLoading 可能无限，控制 pump 时间）；必要 reset debugOverride。
4. 使用 Flutter 3.50.1 工具路径运行测试；若 B 尚未完成导致编译错误说明。

### Agent D（主 Agent）：集成验收
- 整合 A/B/C 接口；修复 `theme_data_builder.dart` 与 A tokens 的衔接、字体下载服务与 UI、main 启动加载。
- 运行 Flutter 3.50.1 相关测试：`test/app_input_border_tokens_test.dart`、`test/app_font_catalog_test.dart`、`test/app_font_manager_test.dart`、`test/theme_settings_font_test.dart`、`test/theme_config_test.dart`、`test/theme_state_store_test.dart`、`test/theme_provider_test.dart`、`test/theme_config_normalizer_test.dart`、`test/other_pages_border_theme_test.dart`、`test/download_add_sheet_test.dart` 及受影响页面测试。
- `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh` → new findings 0；`git diff --check`。
- 检查没有把任何字体二进制加到 git/package；仅代码/元数据/license 链接。

## 验收标准
- [x] 全局浅色/深色输入框边框颜色集中定义并接入 `ThemeDataBuilder`；全仓默认黑边硬编码清理完成，特殊边框保留且有说明。
- [x] 默认系统字体，不增加字体 asset/APK 体积；无 Ubuntu 仅西文字体作为中文全局选项。
- [x] 字体选项卡片展示系统默认 + 3 个中文公共字体，含名称/简介/许可证/大小/中文预览/下载按钮。
- [x] 点击下载后真实流式下载（可 mock）、进度展示、SHA/大小校验、失败重试、下载完成自动应用到全局并持久化；重启可加载本地已下载字体。
- [x] 全仓相关测试与静态分析门禁通过。

## 执行结果（2026-12-19）

- **Agent A（输入框边框）**：新增 `AppColors.inputBorderLight = 0xFFCBD2DA` / `inputBorderDark = 0xFF4A525D`；`AppBorders.inputBorderColor/inputBorder` 按 light/dark 与 borderStyle 返回主题侧；`AppTextField`/`AppEditableField`/`download_add_sheet` 及全仓页面清理 68 处缺省黑边 `OutlineInputBorder`，胶囊搜索框/无边框输入/代码编辑器固定深色/ColorPicker 保留为例外并说明。新增 `app_input_border_tokens_test.dart`。
- **Agent B（字体核心）**：默认 `fontId='system'`（不内置任何字体资产）；新增 `AppFontCatalog`（系统 + Noto Sans SC 17.7MB / Noto Serif SC 25.1MB / ZCOOL XiaoWei 6.3MB，均中文、SIL OFL 1.1、固定 raw URL + 实测大小 + SHA-256）；新增 `AppFontManager`（流式下载、权限/非 HTTPS 拒绝、大小+SHA-256 校验、临时文件原子 rename、FontLoader 注册、缓存复用/损坏恢复、并发保护、进度/错误/删除）；`AppThemeConfig/ThemeStateStore/ThemeProvider/ThemeController` 增加 fontId；`ThemeDataBuilder` 接入输入框令牌与 fontFamily；`_AppRoot` 监听字体加载并重建主题。
- **Agent C（主题设置 UI）**：新增 `FontSettingsSection`，在主题设置「字体」区块展示系统默认 + 3 个中文在线字体、中文预览、许可证、大小、下载按钮/进度/loading/失败重试、自动应用、使用/删除/切回系统、许可证弹层；新增 `theme_settings_font_test.dart`。
- **验证**：相关主题/边框/字体/下载测试 **115 passed**；`PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh` → **PASS（new findings 0）**；`git diff --check` 通过。
- **说明/残余**：字体下载默认直连 `raw.githubusercontent.com`（未自动套 GitHub 代理），若失败可重试；URL 使用 `main` 分支并带 SHA-256 校验，上游若更新字体文件会导致校验失败，后续可改为锁定 commit；删除本地字体后引擎会话内已注册 fontFamily 无法完全卸载，UI 已切回系统字体且重启不再加载；未重新构建 APK。

## 后续调整：在线字体改为西文字体 + GitHub 代理前缀（2026-12-19）

按用户反馈，原中文字体列表不再保留，可选在线字体调整为：

- `ubuntu` / Ubuntu：Ubuntu Font Licence 1.0，351,884 B
- `jetbrains_mono` / JetBrains Mono（IntelliJ IDEA 代码字体）：SIL OFL 1.1，187,208 B
- `roboto` / Roboto：SIL OFL 1.1，488,584 B
- `inter` / Inter：SIL OFL 1.1，876,576 B

默认仍为 `system` 系统字体，不内置字体二进制；西文字体中文由系统字体回退显示。`AppFontManager` 下载前通过 `getProxy()` + `applyProxyIfNeeded()` 自动拼接已配置的 GitHub 代理前缀，空代理直连，已带前缀不重复拼接。相关目录/管理器/设置页测试更新并新增代理前缀用例，116 项相关测试通过；`dart_analyze_baseline.sh` PASS（new findings 0）。
