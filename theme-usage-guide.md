# 主题系统使用指南 · Paperlight（轻纸）

> 规范源：`docs/theme-language-design.md`；完整设计规范：`theme.md`
> 快捷准则：`.agents/skills/gstore-paperlight-theme/SKILL.md`
> 最后更新：2026-12-19

## 概述

GStore 采用 **Paperlight（轻纸）** 主题语言：用「色调差 + 发丝描边」建立层次，默认零阴影；强调色只用于可操作与当前状态。

所有文字样式、颜色、圆角、间距与动效都已集成到 Flutter 主题系统中，**自动适配亮色 / 深色主题**，无需在页面中硬编码。

---

## 核心原则

### ✅ 正确做法：使用 Theme.of(context) 与主题令牌

```dart
// 文字样式 - 自动适配亮暗与字号缩放
Text('应用名称', style: Theme.of(context).textTheme.titleMedium)
Text('应用描述', style: Theme.of(context).textTheme.bodyMedium)

// 颜色 - 自动适配主题
final theme = Theme.of(context);
final scheme = theme.colorScheme;
Container(color: scheme.surfaceCard)
Text('文字', style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant))

// 状态色 - ThemeExtension
final status = theme.statusColors;
Icon(Icons.check_circle, color: status.success)
```

### ❌ 错误做法：硬编码或绕过主题

```dart
// 不要这样！不会自动适配主题 / 字号缩放 / 字体配置
Text('应用名称', style: AppTypography.titleMedium) // 静态 TextStyle 绕过 textTheme
Text('应用描述', style: TextStyle(color: AppColors.textSecondary)) // 旧语义色不随亮暗切换
Container(color: Colors.blue) // 硬编码颜色
Container(color: Color(0xFF2196F3)) // 硬编码颜色
Text('标题', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)) // 硬编码字号/字重
```

> 说明：`AppColors` 仅保留品牌 / 渠道常量、二维码等特殊固定色与透明度常量；**语义色一律从 `colorScheme` / `theme.statusColors` 获取**，页面不再使用静态 `AppColors.textPrimary / textSecondary / success / warning` 等旧语义色。

---

## 文字样式映射表（Paperlight 新规格）

默认 `fontStyle = standard`（`fontScale = 1.0`）；`compact 0.94 / spacious 1.08 / large 1.18`。

| 使用场景 | 主题样式 Token | 字号 / 行高 / 字重 | 颜色角色 |
|---------|---------------|--------------------|----------|
| **大数字 / 空态主标题** | `displaySmall` | 28 / 1.2 / w700 | `onSurface` |
| **页面标题（AppBar，左对齐）** | `headlineLarge` | 22 / 1.3 / w600 | `onSurface` |
| **区块大标题** | `headlineMedium` | 18 / 1.35 / w600 | `onSurface` |
| **卡片标题 / 弹层标题** | `titleLarge` | 16 / 1.4 / w600 | `onSurface` |
| **列表项标题 / 应用名** | `titleMedium` | 15 / 1.4 / w500 | `onSurface` |
| **小标题 / 卡片配置组** | `titleSmall` | 14 / 1.4 / w600 | `onSurface` / `onSurfaceVariant` |
| **正文强调（详情 / README）** | `bodyLarge` | 15 / 1.55 / w400 | `onSurface` |
| **正文 / 描述 / 表单内容** | `bodyMedium` | 14 / 1.55 / w400 | `onSurfaceVariant` / `onSurface` |
| **辅助说明 / 时间** | `bodySmall` | 12 / 1.6 / w400 | `onSurfaceVariant` |
| **按钮 / 分段标签** | `labelLarge` | 14 / 1.3 / w500 | 随按钮前景色 |
| **Chip / 状态标签** | `labelMedium` | 12 / 1.3 / w500 | 随组件语义色 |
| **角标 / 微标签 / 导航标签** | `labelSmall` | 11 / 1.3 / w500 | `onSurfaceVariant` |

补充：

- 数字（大小、进度、金额、版本号）启用等宽数字：`AppTypography.tabularFigures`（`FontFeature.tabularFigures()`）。
- 代码 / 日志 / 包名长串使用等宽字体（`AppTypography.code` 或主题 code 样式 / `AppCodeView`）。
- AppBar 标题由主题 `appBarTheme` 统一配置为左对齐 `headlineLarge`，页面直接 `AppBar(title: const Text('标题'))` 即可。
- 基于主题微调：`Theme.of(context).textTheme.titleLarge?.copyWith(color: scheme.primary)`。

---

## 颜色使用

### 表面阶梯（Surface Ladder）

页面不再零散选用 `surfaceContainer*`，统一使用 `ColorScheme` 扩展访问器：

| 层级 | 访问器 | 浅色 | 深色 | 用途 |
|------|--------|------|------|------|
| L0 页面底 | `scheme.surfaceCanvas` | `surfaceContainerLowest` | `surface` | Scaffold / AppBar |
| L1 卡片 | `scheme.surfaceCard` | `surface` | `surfaceContainerLow` | 设置分组、内容卡片 |
| L2 嵌套/浮起 | `scheme.surfaceRaised` | `surfaceContainerLow` | `surfaceContainerHigh` | 卡片内嵌块、底部导航胶囊 |
| L3 弹层 | `scheme.surfaceOverlay` | `surfaceContainerLow` | `surfaceContainerHigh` | 底部弹层外层 |
| 输入填充 | `scheme.surfaceContainerHighest` / `inputFill` | `surfaceContainerHighest` | `surfaceContainerHighest` | 输入框、搜索框、Chip |
| 弹层外层 / 内容卡片 | `scheme.sheetSurface` / `sheetContentSurface` | 见实现 | 见实现 | 弹层骨架 |
| 对话框内容区（兼容） | `scheme.dialogSurface` | 同 `sheetContentSurface` | 同 | 加载遮罩 / 全屏预览 |

### 文本色与语义色

```dart
final theme = Theme.of(context);
final scheme = theme.colorScheme;

scheme.onSurface              // 主要文字（深色 ≈#E6E1E5，非纯白）
scheme.onSurfaceVariant       // 次要文字
scheme.textPrimary            // 同 onSurface
scheme.textSecondary          // onSurfaceVariant α 0.7
scheme.textTertiary           // onSurfaceVariant α 0.5
scheme.textDisabled           // onSurface α 0.38

scheme.primary / onPrimary / primaryContainer / onPrimaryContainer
scheme.secondary / secondaryContainer / tertiary / tertiaryContainer
scheme.error / errorContainer / onError / onErrorContainer
scheme.outline / outlineVariant
scheme.hoverOverlay / focusOverlay / pressedOverlay
scheme.borderStandard / borderLight / borderFocus / borderError
```

**状态语义色**（`GStoreStatusColors` `ThemeExtension`）：

```dart
final status = Theme.of(context).statusColors;

status.success / status.onSuccess / status.successContainer / status.onSuccessContainer
status.warning / status.onWarning / status.warningContainer / status.onWarningContainer
status.info / status.onInfo / status.infoContainer / status.onInfoContainer
// error 直接复用 colorScheme.error / errorContainer
```

- 状态色只用于图标、标签、横幅、进度；状态需同时配图标或文案（不可只靠颜色传达）。
- 禁止使用 `AppColors.successLight / errorLight / warningLight / infoLight` 等静态浅色（legacy，不随亮暗切换）。
- 默认种子色为 **Cobalt `#2563EB`**；动态色可用时优先动态色；自定义色预设见 `AppColorPresets.values`（8 项）。

### 交互遮罩与选中态

| 状态 | 令牌 |
|------|------|
| hover | `scheme.hoverOverlay`（primary α 0.08） |
| focus | `scheme.focusOverlay`（primary α 0.12） |
| pressed | `scheme.pressedOverlay`（primary α 0.16） |
| 选中行 | `AppSelectionStyle.wrapRow(context: context, selected: ..., child: ...)`（整行直角 `primaryContainer` 铺色 + 左侧 3px 指示条，无对勾） |
| 遮罩 | `scheme.scrim` α 0.32 |

### 亮色 / 深色文本对照（参考）

| 等级 | 亮色 | 深色 | 获取方式 |
|------|------|------|----------|
| 主要文字 | `onSurface`（≈#1B1B1F） | `onSurface`（≈#E6E1E5） | `scheme.onSurface` |
| 次要文字 | `onSurfaceVariant`（≈#45464F） | `onSurfaceVariant`（≈#C7C5D0） | `scheme.onSurfaceVariant` |
| 辅助 / 禁用 | `textTertiary` / `textDisabled` | 同左 | `scheme.textTertiary` / `scheme.textDisabled` |

> 不要在页面写死 `#212121 / #757575 / #9E9E9E / #FFFFFF` 等历史色值。

---

## 圆角 / 间距 / 动效令牌变化

### 圆角（`AppRadius`）

新阶梯：`xs 6 / sm 10 / md 14 / lg 18 / xl 24 / xxl(sheet) 28 / circle 999`

| 角色 | 令牌 | 值 |
|------|------|----|
| 按钮 | `AppRadius.radiusButton` | 14 |
| 输入框 | `AppRadius.radiusInput` | 14 |
| 卡片 | `AppRadius.radiusCard` | 18 |
| 卡片内嵌块 | 12 | — |
| 底部弹层顶部 | `AppRadius.radiusSheet` | 28 |
| 对话框（遮罩/预览） | `AppRadius.radiusDialog` | 24 |
| 胶囊 / Chip / 头像 | `AppRadius.circle` | 999 |

圆角风格乘数：`square 0 / slight 0.65 / standard 1.0 / rounded 1.35 / circular 1.75`（`circle` 始终 999）。
优先用 `AppRadius.allXS/allSM/allMD/allLG/allXL/allXXL/allCircle` 或按角色取圆角，不写裸 `BorderRadius.circular(8)`。

### 间距（`AppSpacing`，4px 网格）

`xs 4 / sm 8 / md 12 / lg 16 / xl 20 / xxl 24 / xxxl 32 / huge 40 / massive 48`

- 页面左右边距 16（`pageHorizontalPadding`）
- 卡片间外边距 12（列表统一 padding，卡片默认 `margin: EdgeInsets.zero`）
- 卡片内边距 16（紧凑 12）
- 章节标题 ↔ 卡片 8；章节之间 24
- 卡片内配置组之间 16（`cardGroupSpacing`）；标题 ↔ 描述 4（`cardTitleDescriptionSpacing`）；描述 ↔ 控件 12（`cardControlSpacing`）
- 列表行最小高度 ≥48（双行 56）；触控目标 ≥44
- `horizontalLG_verticalMD` 已修正为 vertical `md(12)`

### 高度与描边

- 默认 `elevation: 0`；仅底部悬浮胶囊 / FAB 允许柔和投影（`AppShadows.capsuleFor(brightness)`）。
- 磨砂使用 `AppFrostedCapsule`，禁止 `BackdropFilter`。
- 手绘边框一律 `AppBorders.sideOf(context)` / `AppBorders.all(context)`，宽度与透明度响应 `borderStyle`（none / light 0.5px α0.3 / standard 1px α0.6 / bold 1.5px α0.7）。
- 输入框优先依赖全局 `inputDecorationTheme`；自定义时用 `AppBorders.inputBorder(context, borderRadius: ...)`。

### 动效（`AppMotion`）

| 令牌 | 时长 | 用途 |
|------|------|------|
| `AppMotion.instant` | 100ms | 按压反馈颜色 |
| `AppMotion.fast` | 160ms | 弹层进出、Chip、图标切换 |
| `AppMotion.medium` | 240ms | 卡片展开、内容切换、页面转场 |
| `AppMotion.slow` | 360ms | Tab 淡入淡出、主题揭示、空态入场 |
| `AppMotion.snackBar` | 2s | Snackbar 默认停留 |
| `AppMotion.snackBarShort` | 1s | Snackbar 短提示 |

曲线：`AppMotion.standard` / `AppMotion.emphasized` / `AppMotion.exit`。旧的 `AppAnimation` / `AppAnimations` 已合并移除，页面不再使用。

---

## 常见使用场景

### 1. 应用列表项

```dart
// ✅ 正确
ListTile(
  title: Text(
    app.name,
    style: Theme.of(context).textTheme.titleMedium,
  ),
  subtitle: Text(
    app.des,
    style: Theme.of(context).textTheme.bodyMedium,
  ),
)

// ❌ 错误
ListTile(
  title: Text(
    app.name,
    style: AppTypography.titleMedium.copyWith(
      color: AppColors.textPrimary,
    ),
  ),
  subtitle: Text(
    app.des,
    style: TextStyle(fontSize: 14, color: Colors.grey[600]),
  ),
)
```

### 2. 详情页

```dart
// ✅ 正确
final theme = Theme.of(context);
Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(detail.name, style: theme.textTheme.headlineMedium),
    const SizedBox(height: AppSpacing.sm),
    Text(
      detail.description,
      style: theme.textTheme.bodyLarge?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
  ],
)

// ❌ 错误
Column(
  children: [
    Text(
      detail.name,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: Colors.black,
      ),
    ),
    const SizedBox(height: 8),
    Text(
      detail.description,
      style: TextStyle(fontSize: 14, color: Colors.grey[600]),
    ),
  ],
)
```

### 3. 标签和徽章

```dart
// ✅ 正确
Chip(
  label: Text(
    version,
    style: Theme.of(context).textTheme.labelMedium?.copyWith(
      color: Theme.of(context).colorScheme.onPrimaryContainer,
    ),
  ),
  backgroundColor: Theme.of(context).colorScheme.primaryContainer,
)

// ❌ 错误
Container(
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
  decoration: BoxDecoration(
    color: Colors.blue.withAlpha(130),
    borderRadius: BorderRadius.circular(8),
  ),
  child: Text(
    version,
    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Colors.white),
  ),
)
```

### 4. 按钮

```dart
// ✅ 正确 - 统一组件 / 主题按钮
AppButton(text: '下载', onPressed: download)
FilledButton(onPressed: download, child: const Text('下载'))
OutlinedButton(onPressed: cancel, child: const Text('取消'))

// ❌ 错误 - 自定义硬编码样式
ElevatedButton(
  onPressed: download,
  style: ElevatedButton.styleFrom(
    backgroundColor: Colors.blue,
    foregroundColor: Colors.white,
  ),
  child: const Text('下载', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
)
```

### 5. 卡片与状态

```dart
// ✅ 正确：AppCard + 状态色扩展
AppCard(
  margin: EdgeInsets.zero,
  child: Row(
    children: [
      Icon(Icons.check_circle, color: Theme.of(context).statusColors.success),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: Text(
          '已安装',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).statusColors.onSuccessContainer,
              ),
        ),
      ),
    ],
  ),
)
```

---

## Material 内置组件

以下组件会自动使用主题样式，无需额外设置：

```dart
AppBar()           // appBarTheme：左对齐 headlineLarge，无滚动阴影
Card()             // cardTheme：elevation 0、L1 底色、18 圆角、hairline
ListTile()         // listTileTheme
FilledButton()     // filledButtonTheme
OutlinedButton()   // outlinedButtonTheme
TextButton()       // textButtonTheme
TextField()        // inputDecorationTheme（filled + surfaceContainerHighest + 14 圆角）
Chip()             // chipTheme
SnackBar()         // snackBarTheme（优先经 AppDialogs 显示）
NavigationBar()    // navigationBarTheme
Dialog()           // dialogTheme（仅加载遮罩 / 全屏预览使用）
```

```dart
// ✅ 简洁写法 - 自动使用主题样式
AppBar(title: const Text('标题')) // 底色由主题定义（L0），无需手写 backgroundColor
FilledButton(onPressed: onSave, child: const Text('保存'))
TextField(decoration: InputDecoration(hintText: '请输入...'))
```

---

## 统一组件入口

| 场景 | 统一入口 | 禁止 |
|------|----------|------|
| 确认 / 危险操作 | `AppDialogs.showConfirmSheet(...)`（`isDangerous: true`）→ `bool?` | 手写 `AlertDialog` / `showDialog` / 第三方全局对话框 |
| 纯提示（单按钮） | `AppDialogs.showAlertSheet(...)` | 手写 `AlertDialog` |
| 自定义内容 / 表单 / 选择弹层 | `AppDialogs.showContentSheet(...)` / `AppSheet.show(...)` | 手写 `showModalBottomSheet` |
| 有状态表单（需自身 context 关闭/返回） | `AppSheet.showCustom(...)` + `AppSheetScaffold` | 自行套 `SizedBox` / `SingleChildScrollView` |
| 选择列表 | `AppDialogs.showSelectionBottomSheet(...)` | 手写底部列表弹层 |
| 旧调用点兼容 | `AppDialogs.showDialog(...)`（保留签名，呈现已统一为底部弹层） | 新增调用不要再用旧 API |
| 成功 / 失败 / 警告 / 信息 Snackbar | `AppDialogs.showSuccess / showError / showWarning / showInfo` | 直接拼接 `SnackBar` / 第三方 snackbar |
| 加载中 | `AppLoading(size: AppLoadingSize.*)` | `CircularProgressIndicator` |
| 空态 / 错误态 | `EmptyState` / `ErrorState` | 页面各写一套 |
| 按钮 | `AppButton`（支持 primary / secondary / text / danger、size、loading、disabled） | 手写固定圆角/颜色 |
| 输入框 | `AppTextField` 或依赖全局主题的 `TextField` | 写死 `OutlineInputBorder()` / 颜色 |
| 分段 / 药丸切换 / 标签栏 | `AppSegmentedButton` / `AppPillToggle` / `AppTabBar` | 裸 `SegmentedButton` 无统一样式 |
| 选中行 | `AppSelectionStyle.wrapRow(...)` | 自绘圆角选中块 / 对勾 |
| 卡片 | `AppCard` / 主题 `Card` | 手写阴影 / 固定圆角 |
| COLR 彩色字体图标 | `ColoredAliIcon` | 直接 `Icon(AliIcon.xxx)` |

```dart
// 确认框（返回 bool?）
final ok = await AppDialogs.showConfirmSheet(
  title: '清空日志',
  message: '确定要清空所有日志吗？',
  confirmText: '清空',
  isDangerous: true, // 危险操作 → 确认按钮红色
);

// 自定义内容（内容过长会自动内部滚动，按钮区固定底部）
await AppDialogs.showContentSheet<void>(
  context: context,
  title: '配置镜像',
  content: Column(children: [/* ... */]),
  actions: [
    TextButton(
      onPressed: () => AppDialogs.popSheet(context: context),
      child: const Text('取消'),
    ),
    FilledButton(onPressed: save, child: const Text('保存')),
  ],
);
```

> 长内容自动「限高（默认屏高 80%）+ 内部滚动」：**不要**再自己包 `SizedBox` / `SingleChildScrollView` / `ConstrainedBox`，否则形成嵌套滚动。需要调整高度用 `maxHeightFactor`；内容自带滚动区时传 `scrollable: false`。
> 例外：**图片全屏预览**（`AppDialogs.showFullscreenPreview`）与**加载遮罩**（`AppDialogs.showLoading` / `showProgress`）仍用居中 Dialog，它们不是交互框。

---

## 主题配置项与 Paperlight 映射

主题配置由 `AppThemeConfig` 描述，经 `ThemeDataBuilder` 统一构建（亮/暗同源）；主题设置页实时预览。

| 配置项 | 选项 / 默认 | Paperlight 语义 |
|--------|-------------|------------------|
| 主题模式 | `system` / `light` / `dark`（默认 system） | 保持；亮暗主题共用构建逻辑 |
| 动态色 | 优先使用系统壁纸动态色 | `dynamic_color` 提取的 `ColorScheme` 直接使用 |
| 自定义颜色 | 关闭 = 动态色；开启 = 预设 / 自定义种子 | `AppColorPresets.values` 8 项：钴蓝 `#2563EB`（默认）、青绿 `#0D9488`、翠绿 `#16A34A`、琥珀 `#D97706`、朱红 `#DC2626`、玫紫 `#BE185D`、靛紫 `#7C3AED`、石墨 `#475569`；只覆盖 primary/secondary/tertiary |
| 默认种子 / 回退 | Cobalt `#2563EB` | 动态色不可用或关闭时使用；不再回退到 `Colors.blue` |
| 字体家族 | `fontId`（默认 `system`） | 下载字体经 `fontFamily` + `textTheme.apply` 全局生效；等宽仅建议代码/日志 |
| 字体风格 | `default_ / standard = 1.0`（默认 `standard`），`compact = 0.94`，`spacious = 1.08`，`large = 1.18` | 页面字号整体缩放；`default_` 为兼容别名 |
| 圆角风格 | `square 0 / slight 0.65 / standard 1.0 / rounded 1.35 / circular 1.75` | 乘数作用于圆角阶梯；`circle` 胶囊始终 999 |
| 边框风格 | `none / light(0.5px, α0.3) / standard(1px, α0.6) / bold(1.5px, α0.7)` | 明暗统一使用配置透明度 |

> 颜色唯一来源：`ColorScheme.fromSeed`（动态色优先）；不要在其他地方另建调色板生成逻辑。

---

## 响应式主题切换

当用户切换主题（模式 / 颜色 / 字体 / 圆角 / 边框）时，使用 `Theme.of(context)` 的所有组件会**自动更新**，无需额外代码：

```dart
Text('自动适配主题', style: Theme.of(context).textTheme.titleMedium)
```

主题切换动画由 `ThemeReveal` 圆形揭示统一处理（`AppMotion.slow`）；系统开启「移除动画」时直接切换。

---

## 自定义样式扩展

```dart
// ✅ 基于主题样式扩展
Text(
  '自定义样式',
  style: Theme.of(context).textTheme.titleMedium?.copyWith(
    color: Theme.of(context).colorScheme.primary,
  ),
)

// ❌ 完全自定义（绕过主题）
Text(
  '自定义样式',
  style: TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w500,
    color: Colors.blue,
  ),
)
```

---

## 检查清单

在 Code Review 时检查以下要点：

- [ ] 所有文字使用 `Theme.of(context).textTheme.*`（无静态 `AppTypography.*`、无硬编码字号 / 字重）
- [ ] 所有颜色使用 `Theme.of(context).colorScheme.*`、`theme.statusColors.*` 或表面阶梯扩展
- [ ] 没有硬编码 `Colors.*`（合理例外：二维码黑白、代码高亮、品牌色、全屏预览遮罩，需注释）
- [ ] 没有硬编码 `Color(0xFF...)`
- [ ] 没有使用旧静态语义色 `AppColors.textPrimary / textSecondary / successLight` 等
- [ ] 圆角用 `AppRadius` 阶梯与角色，边框用 `AppBorders`，间距用 `AppSpacing`，动效用 `AppMotion`
- [ ] 弹层使用 `AppDialogs.showConfirmSheet / showAlertSheet / showContentSheet` 或 `AppSheet.show`，而非手写 `AlertDialog` / `showModalBottomSheet`
- [ ] 长内容交给 `AppSheetScaffold` 内部滚动，未自行包裹 `SizedBox` / `SingleChildScrollView`
- [ ] loading 使用 `AppLoading`，不直接用 `CircularProgressIndicator`
- [ ] COLR 彩色字体图标用 `ColoredAliIcon` 染色
- [ ] 亮色 / 深色都验证；触控目标 ≥44；状态不仅靠颜色

---

## 迁移指南

### 从硬编码迁移到主题

#### 迁移前

```dart
Text(
  '应用名称',
  style: TextStyle(
    fontSize: 16,
    fontWeight: FontWeight.w600,
    color: Colors.black,
  ),
)
```

#### 迁移后

```dart
Text(
  '应用名称',
  style: Theme.of(context).textTheme.titleMedium,
)
```

### 批量替换参考（新字号）

| 查找 | 替换为 |
|------|--------|
| `TextStyle(fontSize: 22, fontWeight: FontWeight.w600)` | `Theme.of(context).textTheme.headlineLarge` |
| `TextStyle(fontSize: 18, fontWeight: FontWeight.w600)` | `Theme.of(context).textTheme.headlineMedium` |
| `TextStyle(fontSize: 16, fontWeight: FontWeight.w600)` | `Theme.of(context).textTheme.titleLarge` |
| `TextStyle(fontSize: 15, fontWeight: FontWeight.w500)` | `Theme.of(context).textTheme.titleMedium` |
| `TextStyle(fontSize: 14, fontWeight: FontWeight.w500)` | `Theme.of(context).textTheme.labelLarge` / `titleSmall` |
| `TextStyle(fontSize: 14)` | `Theme.of(context).textTheme.bodyMedium` |
| `TextStyle(fontSize: 12)` | `Theme.of(context).textTheme.bodySmall` |
| `color: Colors.black` | `color: Theme.of(context).colorScheme.onSurface` |
| `color: Colors.grey[600]` | `color: Theme.of(context).colorScheme.onSurfaceVariant` |
| `AppColors.textSecondary` | `Theme.of(context).colorScheme.onSurfaceVariant` |
| `AppColors.success / successLight` | `Theme.of(context).statusColors.success / successContainer` |

---

## 纸张纹理背景（PaperGrain）

- 纸纹由 `PaperBackdrop`（`main.dart` 根部）、`PaperGrainOverlay`、`PaperGrainTile`（`lib/core/design/paper_background.dart`）统一提供，页面无需重复绘制。
- `AppThemeConfig.paperTexture` 可设 `off / canvas / overlay`（主题设置页「纸张纹理」），默认 `canvas`。
- 页面背景用 `colorScheme.surfaceCanvas`（已混入冷纸色）；需要不透明固定头部时用 `colorScheme.surfaceCanvas`，不要用 `scaffoldBackgroundColor`（canvas 模式下为透明）。
- 禁止在页面内硬编码颗粒、噪声、`BackdropFilter`，也不要逐帧生成纹理。

## 总结

### 记住这四点

1. **文字样式用 TextTheme**
   ```dart
   Theme.of(context).textTheme.titleMedium
   ```
2. **颜色用 ColorScheme / 表面阶梯 / statusColors**
   ```dart
   Theme.of(context).colorScheme.surfaceCard
   Theme.of(context).statusColors.success
   ```
3. **形态与动效用令牌**
   ```dart
   AppRadius.allLG / AppSpacing.lg / AppMotion.fast
   ```
4. **交互统一入口**
   ```dart
   AppDialogs / AppSheet / AppLoading / AppButton / AppCard / ColoredAliIcon
   ```

### 优势

- ✅ 自动适配亮色 / 深色主题
- ✅ 零硬编码、支持自定义字体 / 圆角 / 边框与字号缩放
- ✅ 统一 Paperlight 视觉语言与交互入口
- ✅ 易于维护、支持主题热切换与圆形揭示动画

---

最后更新：2026-12-19（Paperlight 主题规范对齐）
