---
name: gstore-paperlight-theme
description: >-
  GStore Paperlight（轻纸）主题语言与 UI 设计系统规范。开发或修改任何 Flutter 页面、组件、弹层、主题配置、颜色/字体/圆角/动效时使用。覆盖颜色令牌、表面阶梯、状态色 ThemeExtension、字体阶梯、圆角/间距/高度、动效、AppBar/卡片/按钮/输入/列表/底部弹层/导航胶囊/反馈组件规范、亮暗模式与可访问性检查清单。Triggers on: GStore 主题、主题风格、UI 设计、design system、Paperlight、ThemeDataBuilder、AppColors、AppTypography、AppRadius、AppSpacing、AppCard、AppButton、AppSheet、主题设置页、深色模式、动态色、圆角风格、边框风格。
metadata:
  last_modified: 2026-12-19
---

# GStore Paperlight（轻纸）主题开发指南

> 完整规范与设计依据见 `docs/theme-language-design.md`；本 skill 是开发时的快捷准则。
> 核心原则：**用「色调差 + 发丝描边」建立层次，不用阴影；强调色只出现在可操作与当前状态上。**

## 何时使用

- 新增/修改任何页面 UI、组件、底部弹层、Snackbar、空态、加载态
- 修改主题配置（颜色、字体、圆角、边框、动态色、深浅色）
- Code Review 检查硬编码颜色/字号/圆角/间距
- 调整 `lib/core/theme/**` 或 `lib/core/design/**`

## 禁止事项（硬性）

1. 禁止硬编码颜色：`Colors.blue`、`Color(0xFF...)`、`AppColors.textSecondary` 等（合理例外：二维码黑白、代码高亮、渠道品牌色，需注释）。
2. 禁止硬编码字号/字重：页面一律 `Theme.of(context).textTheme.*`，不直接用 `AppTypography.titleMedium` 等静态 TextStyle（会绕过 `fontScale` 与字体配置）。
3. 禁止绕过全局圆角/边框：用 `AppRadius` / `AppBorders.sideOf(context)`，手绘容器边框不写死宽度。
4. 禁止弹层旧写法：`Get.defaultDialog`、手写 `AlertDialog`、手写 `showModalBottomSheet`；统一 `AppDialogs.*` / `AppSheet.show` / `AppSheetScaffold`。
5. 禁止裸 `CircularProgressIndicator`：用 `AppLoading`。
6. 禁止 `log()`：用 `debugPrint`。
7. 禁止绕过 `AppSheetScaffold` 的限高滚动自己套 `SizedBox` / `SingleChildScrollView`。

## 令牌速查

### 颜色

```dart
final theme = Theme.of(context);
final scheme = theme.colorScheme;

scheme.primary / onPrimary / primaryContainer / onPrimaryContainer
scheme.surface / onSurface / onSurfaceVariant / outline / outlineVariant / error
scheme.surfaceCanvas   // L0 页面底：light=surfaceContainerLowest, dark=surface
scheme.surfaceCard     // L1 卡片：light=surface, dark=surfaceContainerLow
scheme.surfaceRaised   // L2 嵌套/浮起：light=surfaceContainerLow, dark=surfaceContainerHigh
scheme.surfaceOverlay  // L3 弹层：light=surfaceContainerLow, dark=surfaceContainerHigh
theme.statusColors.success / warning / info (+ onX / xContainer / onXContainer)
scheme.hoverOverlay / focusOverlay / pressedOverlay
scheme.borderStandard / borderLight / borderFocus / borderError
scheme.textPrimary / textSecondary / textTertiary / textDisabled
scheme.sheetSurface / sheetContentSurface
```

- 状态色来自 `GStoreStatusColors`（`ThemeExtension`），禁止再用 `AppColors.successLight` 等静态浅色。
- 深色底色不纯黑、正文不纯白；浮起层级是变亮而非变暗。
- 选中行：`AppSelectionStyle.wrapRow(selected: ...)`，整行直角铺 `primaryContainer`，不加圆角/对勾。

### 字体（由 `ThemeDataBuilder` 写入 TextTheme）

| 用途 | Token |
|------|-------|
| AppBar 页面标题（左对齐） | `headlineLarge` |
| 区块大标题 | `headlineMedium` |
| 卡片/弹层标题 | `titleLarge` |
| 列表项标题、应用名 | `titleMedium` |
| 卡片内配置组标题 | `titleSmall` |
| 正文/详情 | `bodyLarge` |
| 描述/表单内容 | `bodyMedium` |
| 副标题/说明/时间 | `bodySmall` |
| 按钮/分段 | `labelLarge` |
| Chip/状态标签 | `labelMedium` |
| 角标/微标签 | `labelSmall` |

- 数字（大小、进度、金额）使用等宽数字 `AppTypography.tabularFigures`。
- 代码/日志/包名长串用等宽字体（`AppTypography.code` 或主题 code 样式）。
- 需要基于主题微调：`textTheme.titleLarge?.copyWith(color: scheme.primary)`。

### 圆角

`AppRadius.xs 6 / sm 10 / md 14 / lg 18 / xl 24 / xxl/sheet 28 / circle 999`

角色固定：按钮 `md(14)`、输入 `md(14)`、卡片 `lg(18)`、内嵌块 12、底部弹层顶部 `sheet(28)`、胶囊/头像/Chip `circle`。
圆角风格通过 `AppRadiusStyle` 乘数生效（square 0 / slight 0.65 / standard 1.0 / rounded 1.35 / circular 1.75）。

### 间距（4px 网格）

屏幕左右 16、卡片间 12、卡片内 16（紧凑 12）、章节之间 24、章节标题↔卡片 8、卡片内配置组之间 16、标题↔描述 4、描述↔控件 12、触控目标 ≥44（列表行 ≥48/56）。
使用 `AppSpacing.*` / `SizedBox(height: AppSpacing.lg)`，不写裸数字。

### 纸张纹理（PaperGrain / PaperBackdrop）

- 纸纹 API：`lib/core/design/paper_background.dart`（经 `design_tokens.dart` 导出）。
  - `PaperGrainTile`：180×180 确定性高斯噪声瓦片（种子 `0x5EED`），浅色黑噪点 / 深色白噪点；`ImageShader` 平铺，1 纹素 = 1dp，按明暗全进程缓存一次。
  - `PaperGrainPainter`：浅色 `BlendMode.multiply`（强度 0.03）、深色 `BlendMode.softLight`（0.035）；`shouldRepaint` 只比较 brightness。
  - `PaperGrainOverlay`：`IgnorePointer + RepaintBoundary` 静态叠层，禁止逐帧生成噪声。
  - `PaperBackdrop`：放在 `MaterialApp.builder` 的 `RepaintBoundary` 捕获边界内（`main.dart` 已接入）。
- 纸张纹理强度由 `AppThemeConfig.paperTextureIntensity` 控制（0~2，默认 1.0；0=关闭颗粒、1=标准、2=最强），经 `PaperTextureThemeData`（ThemeExtension）传递给 `PaperGrainOverlay`/`PaperPageSurface`；主题设置「纸张纹理」提供强度滑块（拖动实时预览，松手持久化）。`PaperGrainTile` 保存 0.9 归一化噪声，强度仅在绘制时通过 `PaperGrainPainter` 的 Paint alpha 调制，调节强度无需重建瓦片缓存。
- 模式由 `AppThemeConfig.paperTexture`（`AppPaperTexture`）控制，可在主题设置「纸张纹理」切换：
  - `off`：无纸纹；
  - `canvas`（默认）：纸基色 + 颗粒在内容之下（FluxDown 风格）；会向子树注入透明 Scaffold/AppBar 主题，页面透出纸纹；**新页面不要用 `Theme.of(context).scaffoldBackgroundColor` 作为固定头部底色，改用 `colorScheme.surfaceCanvas`**（否则透明后滚动内容会透出）；路由转场由 `SlidePageTransitionsBuilder` 自动用 `PaperPageSurface` 给每个页面包不透明纸面（防止转场透视旧页）；若新增自定义转场（不走 `pageTransitionsTheme`）且页面为孩子，需自行包 `PaperPageSurface`；
  - `overlay`：颗粒极淡叠加在全内容之上。
- `ColorScheme.surfaceCanvas` 已混入冷中性纸色：浅色 55% `#F4F5F7` + `surfaceContainerLowest`；深色 45% `#0B0C0F` + `surface`。
- 纸纹颜色/强度/瓦片尺寸只允许在 `paper_background.dart` 维护，禁止在页面里硬编码颗粒或 `BackdropFilter`。

### 高度与动效

- 默认 `elevation: 0`。仅底部悬浮胶囊/FAB 允许 `AppShadows.capsuleFor(brightness)`。
- 磨砂用 `AppFrostedCapsule`（静态近似），禁止 `BackdropFilter`。
- 动效统一 `AppMotion`：`instant 100ms / fast 160ms / medium 240ms / slow 360ms`；曲线 `standard / emphasized / exit`。
- 按压：scale 0.97 + `AppMotion.fast`；Tab 切换 fade-through；主题切换 `ThemeReveal` 圆形揭示；尊重 `MediaQuery.disableAnimationsOf(context)`。

## 组件配方

### 页面骨架
```dart
Scaffold(
  appBar: AppBar(title: const Text('标题')), // 主题已配置左对齐 headlineLarge
  body: ListView(
    padding: AppSpacing.pageVerticalPadding, // 页面统一左右 16
    children: [
      _sectionHeader(context, '分组'),
      Card(child: ...), // 卡片 margin 默认 0，由列表 padding 控制
      const SizedBox(height: AppSpacing.xxl),
    ],
  ),
)
```
设置页分组标题：`titleSmall` + `scheme.onSurfaceVariant` + 左右 16 + 底部 8。
列表卡片内 `ListTile` / `SwitchListTile` 若需要贴合卡片 padding：`contentPadding: EdgeInsets.zero`。

### 卡片
优先 `AppCard` 或主题 `Card`（均走 `cardTheme`：0 阴影、`lg` 圆角、L1 底色、hairline 描边、抗锯齿裁剪）。
可点击卡片：整卡 InkWell；内嵌信息块用 `surfaceContainerHigh` α 0.5 + 圆角 12。

### 按钮
主操作 `FilledButton`（或 `AppButton(style: primary)`）；次要 `OutlinedButton`；辅助 `TextButton`；破坏性 `AppButton(style: danger)`。零阴影，中等高 42–44，圆角 14，图标间距 8。

### 输入框
优先直接依赖全局 `inputDecorationTheme`（filled + `surfaceContainerHighest` + 圆角 14 + 输入边框令牌）；自定义圆角时用 `AppBorders.inputBorder(context, borderRadius: ...)`，不要写 `const OutlineInputBorder()`。胶囊搜索框允许 `circle` 圆角无边框，填充/图标仍需走主题色。

### 底部弹层
```dart
// 确认/危险操作
final ok = await AppDialogs.showConfirmSheet(
  title: '清空日志', message: '确定要清空所有日志吗？', confirmText: '清空', isDangerous: true,
);
// 提示
await AppDialogs.showAlertSheet(title: '提示', message: '...');
// 自定义内容（长内容自动限高内部滚动）
await AppDialogs.showContentSheet(title: '配置镜像', content: ..., actions: [...]);
```
需要自身 context 关闭的表单用 `AppSheet.showCustom` + `AppSheetScaffold`。

### 反馈
- 成功/失败/提示：`AppDialogs.showSuccess / showError / showWarning / showInfo`。
- 加载：`AppLoading(size: AppLoadingSize.small)`。
- 空态：图标置于 `primaryContainer` 底内，标题 `titleLarge`，说明 `bodyMedium` onSurfaceVariant，最多一个主按钮。

### 图标
Material/Tabler 图标 20–24；COLR 彩色字体图标必须用 `ColoredAliIcon`（夜间可见）；`AliIcon` 不可直接 `Icon()`。

### 导航胶囊
底部悬浮胶囊高度 64、左右 16、底部安全区 + 12、全圆角、`AppFrostedCapsule`、`AppBottomCapsule` 统一尺寸；选中 `primary` + `primaryContainer` 指示底，未选中 `onSurfaceVariant`；label 必须继承 `textTheme.labelSmall`（字体家族与缩放生效）。

## 主题配置与自定义色

- `AppThemeConfig` 默认 `fontStyle = AppFontStyle.standard`（scale 1.0）；`default_` 为兼容别名映射 1.0。
- 字体风格 scale：default_/standard 1.0、compact 0.94、spacious 1.08、large 1.18。
- 圆角风格乘数：square 0、slight 0.65、standard 1.0、rounded 1.35、circular 1.75（full 胶囊永远 999）。
- 边框风格：none / light(0.5px, α0.3) / standard(1px, α0.6) / bold(1.5px, α0.7)；亮暗统一使用配置透明度。
- 预设颜色在 `AppColorPresets.values`（8 个主题色），主题设置页色卡使用它，不再使用 `FlutterColorPicker` 全色盘作为唯一入口。
- 颜色唯一来源：`ColorScheme.fromSeed`（动态色优先），不得在页面/Builder 中另建一套调色板逻辑。

## 开发检查清单

- [ ] 没有 `Colors.*` / `Color(0xFF...)` / 静态 `AppColors.*` 状态色
- [ ] 文字全部来自 `Theme.of(context).textTheme.*`
- [ ] 颜色/容器来自 `colorScheme` 或 `theme.statusColors`
- [ ] 圆角/间距/动效使用 token
- [ ] 弹层走 `AppDialogs` / `AppSheet`
- [ ] loading 用 `AppLoading`；图标色随主题（COLR 用 `ColoredAliIcon`）
- [ ] 亮色与深色都检查；触控目标 ≥44；状态不仅靠颜色
- [ ] 修改主题相关代码后运行：
  - `bash scripts/ci/dart_analyze_baseline.sh`
  - `bash scripts/ci/run_flutter_tests.sh gate`（或至少相关 `flutter test test/theme_* test/navigation_bar_theme_test.dart test/ws_g_design_system_test.dart`）
