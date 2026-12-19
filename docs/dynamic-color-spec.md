# GStore 动态色规范 · Paperlight（轻纸）

> 规范源：`docs/theme-language-design.md`；关联：`theme.md`、`theme-usage-guide.md`
> 最后更新：2026-12-19

## 概述

本文档定义 GStore 应用的**动态色（Dynamic Color）**系统规范，确保应用能够根据用户壁纸自动适配主题色，同时与 Paperlight（轻纸）主题语言（表面阶梯、状态语义色、发丝描边）保持一致。

---

## 1. 动态色系统

### 1.1 核心概念

**动态色**是 Material 3 引入的色彩系统，能够从用户壁纸中提取主要颜色，并自动生成完整的调色板。

```
用户壁纸 → 提取主色 → 生成 ColorScheme → 注入 ThemeDataBuilder → 应用主题
```

### 1.2 工作原理

1. **颜色提取**：从壁纸中提取 5 个关键颜色
   - Primary（主色）
   - Secondary（次要色）
   - Tertiary（第三色）
   - Error（错误色）
   - Neutral（中性色）

2. **调色板生成**：为每个关键色生成完整色调
   - 生成完整色调等级（M3 tonal palette）
   - 生成亮色和暗色两个变体

3. **语义化映射**：将调色板映射到 UI 组件
   - 表面阶梯（L0-L3 + Input）与容器色
   - 文字色（`onSurface` / `onSurfaceVariant` / 扩展文本色）
   - 边框色 / 描边
   - 状态色（`GStoreStatusColors` ThemeExtension）

### 1.3 技术实现

使用 `dynamic_color` 包提取动态 `ColorScheme`，由 `ThemeDataBuilder` 统一构建亮 / 暗主题（同源）：

```dart
DynamicColorBuilder(
  builder: (lightDynamic, darkDynamic) {
    final config = theme.config;
    return MaterialApp(
      theme: ThemeDataBuilder.buildLightTheme(lightDynamic, config: config),
      darkTheme: ThemeDataBuilder.buildDarkTheme(darkDynamic, config: config),
      themeMode: themeMode,
    );
  },
)
```

统一构建语义：

- 亮 / 暗主题由同一构建逻辑 `ThemeDataBuilder._buildTheme(brightness, config, dynamicColorScheme)` 生成，不再维护两份复制粘贴代码。
- 动态色可用且未开启自定义色时，直接使用系统提取的 `ColorScheme`。
- 自定义色开启时仅覆盖 `primary / secondary / tertiary`，其余角色仍由种子色 / M3 推导。
- 不再维护第二套调色板生成器，确保主题设置页与主主题一致。

### 1.4 默认种子与回退

当动态色不可用（如旧版 Android）或用户关闭自定义色时，回退到默认种子色 **Cobalt `#2563EB`**（不再使用 `Colors.blue`）：

```dart
ColorScheme fallbackColorScheme(Brightness brightness) {
  return ColorScheme.fromSeed(
    seedColor: const Color(0xFF2563EB), // Cobalt：Paperlight 默认种子
    brightness: brightness,
  );
}
```

- 主题设置页预设色卡来自 `AppColorPresets.values`（8 项，首项 / 默认种子为 `#2563EB`）。
- 动态色与自定义色都需保证 `primary / onPrimary` 对比度，`onPrimary` 由 M3 计算，不在页面写死。

---

## 2. ColorScheme 结构

### 2.1 核心调色板

| 调色板 | 说明 | 亮色模式 | 暗色模式 |
|--------|------|---------|---------|
| **primary** | 主色调 | 中等亮度 | 高饱和度 |
| **onPrimary** | 主色上的文字/图标 | 由 M3 计算 | 由 M3 计算 |
| **primaryContainer** | 主色容器 | 淡色 | 深色 |
| **onPrimaryContainer** | 主色容器上的文字 | 深色 | 浅色 |
| **secondary** | 次要色调 | 中等亮度 | 高饱和度 |
| **onSecondary** | 次要色上的文字 | 由 M3 计算 | 由 M3 计算 |
| **secondaryContainer** | 次要色容器 | 淡色 | 深色 |
| **onSecondaryContainer** | 次要色容器上的文字 | 深色 | 浅色 |
| **tertiary** | 第三色调 | 中等亮度 | 高饱和度 |
| **onTertiary** | 第三色上的文字 | 由 M3 计算 | 由 M3 计算 |
| **tertiaryContainer** | 第三色容器 | 淡色 | 深色 |
| **onTertiaryContainer** | 第三色容器上的文字 | 深色 | 浅色 |
| **error** | 错误色 | 红色 | 红色 |
| **onError** | 错误色上的文字 | 由 M3 计算 | 由 M3 计算 |
| **errorContainer** | 错误容器 | 淡红色 | 深红色 |
| **onErrorContainer** | 错误容器上的文字 | 深红色 | 浅红色 |

### 2.2 中性色系

| 调色板 | 说明 | 用途 |
|--------|------|------|
| **surface** | 表面色（M3 基础态） | 深色页面底 / 亮色卡片底（经阶梯访问器） |
| **onSurface** | 表面上的文字 | 主要文字 |
| **onSurfaceVariant** | 表面变体上的文字 | 次要文字、图标、占位符 |
| **surfaceContainerLowest / Low / (default) / High / Highest** | M3 表面容器阶 | 表面阶梯的底层实现 |
| **outline** | 轮廓色 | 边框、分割线 |
| **outlineVariant** | 轮廓变体 | 发丝描边 / 淡分割线 |
| **shadow** | 阴影色 | 仅底部悬浮胶囊 / FAB 投影 |
| **scrim** | 遮罩色 | 模态遮罩（α 0.32） |
| **inverseSurface** | 反转表面 | 反转背景 |
| **onInverseSurface** | 反转表面上的文字 | 反转文字 |
| **inversePrimary** | 反转主色 | 反转主色 |

> 不使用已弃用的 `background / onBackground / surfaceVariant`；页面背景与卡片请使用下方表面阶梯访问器。

### 2.3 容器色系（按深度排序）

| 容器色 | 亮色模式 | 暗色模式 | 使用场景 |
|--------|---------|---------|----------|
| **surfaceContainerLowest** | 最浅 | 最深 | 底层实现：L0 Canvas（亮） |
| **surfaceContainerLow** | 浅 | 深 | 底层实现：L1 卡片（暗）/ L2、L3 |
| **surfaceContainer** | 中等 | 中等 | 标准容器 |
| **surfaceContainerHigh** | 深 | 浅 | 底层实现：输入 / 浮起 / 弹层 |
| **surfaceContainerHighest** | 最深 | 最浅 | 输入填充（Input） |

### 2.4 Paperlight 表面阶梯扩展（页面统一入口）

页面不直接零散选用 `surfaceContainer*`，统一使用 `ColorScheme` 扩展访问器（亮 / 暗自动切换）：

| 层级 | 访问器 | 浅色（Light） | 深色（Dark） | 典型用途 |
|------|--------|---------------|--------------|----------|
| L0 Canvas | `scheme.surfaceCanvas` | `surfaceContainerLowest` | `surface` | Scaffold / AppBar |
| L1 Card | `scheme.surfaceCard` | `surface` | `surfaceContainerLow` | 设置分组、内容卡片 |
| L2 Raised | `scheme.surfaceRaised` | `surfaceContainerLow` | `surfaceContainerHigh` | 卡片内嵌块、底部导航胶囊 |
| L3 Overlay | `scheme.surfaceOverlay` | `surfaceContainerLow` | `surfaceContainerHigh` | 底部弹层外层 |
| Input | `scheme.surfaceContainerHighest` / `inputFill` | `surfaceContainerHighest` | `surfaceContainerHighest` | 输入框、搜索框、Chip |

其他扩展：

| 扩展 | 语义 |
|------|------|
| `sheetSurface` | 底部弹层外层底色（亮 `surface` / 暗 `surfaceContainerLow`） |
| `sheetContentSurface` | 弹层内容卡片底色（亮：`surfaceContainerLow` 叠 primary 6%；暗：`surfaceContainerHigh` 叠 primary 5%） |
| `dialogSurface` | 兼容语义，等同 `sheetContentSurface`（仅加载遮罩 / 全屏预览） |
| `hoverOverlay / focusOverlay / pressedOverlay` | primary α 0.08 / 0.12 / 0.16 |
| `textPrimary / textSecondary / textTertiary / textDisabled` | onSurface / onSurfaceVariant α0.7 / α0.5 / onSurface α0.38 |
| `borderStandard / borderLight / borderFocus / borderError` | 边框色（受 borderStyle 影响的描边请走 `AppBorders`） |

### 2.5 状态语义色扩展（ThemeExtension）

M3 `ColorScheme` 只有 `error`，成功 / 警告 / 信息由 `GStoreStatusColors`（`ThemeExtension<GStoreStatusColors>`）提供，并注册进 `ThemeData.extensions`：

```dart
final status = Theme.of(context).statusColors;

status.success / status.onSuccess / status.successContainer / status.onSuccessContainer
status.warning / status.onWarning / status.warningContainer / status.onWarningContainer
status.info / status.onInfo / status.infoContainer / status.onInfoContainer
// error 复用 scheme.error / errorContainer / onError / onErrorContainer
```

| 语义 | 浅色前景 / 容器 | 深色前景 / 容器 | 使用场景 |
|------|-----------------|-----------------|----------|
| success | `#1E8E5A` / `#E3F5EC` | `#6EDB9E` / `#123B29` | 安装成功、备份完成、校验通过 |
| warning | `#B26A00` / `#FFF1DC` | `#FFB868` / `#3F2A0B` | 风险提示、可更新、降级提醒 |
| info | `#2563EB` / `#E8F0FF` | `#8AB4FF` / `#14294F` | 信息横幅、提示条 |

规则：

- 状态色只用于图标、标签、横幅、进度，不大面积铺底。
- 状态不可只靠颜色传达，必须配图标或文案。
- 旧的静态 `AppColors.successLight / errorLight / warningLight / infoLight` 仅作为 legacy 保留，页面禁止新增使用。

---

## 3. 使用规范

### 3.1 组件配色规则

```
✅ 推荐做法：
- 使用 Theme.of(context).colorScheme / 扩展访问器获取颜色
- 背景按层级使用 surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay
- 状态使用 theme.statusColors（success / warning / info）与 colorScheme.error
- 文字与背景成对使用（surface + onSurface，primaryContainer + onPrimaryContainer）
- 适配亮色与暗色两种模式，测试不同壁纸

❌ 避免问题：
- 硬编码颜色值（Colors.* / Color(0xFF...)）
- 静态旧语义色（AppColors.textPrimary / successLight 等）
- 混用不匹配的色系
- 忽略亮暗模式差异
```

### 3.2 配色决策树

```
需要上色？
├─ 背景 / 表面
│  ├─ 页面底 / AppBar → surfaceCanvas (L0)
│  ├─ 卡片 → surfaceCard (L1)
│  ├─ 卡片内嵌块 / 浮起 → surfaceRaised (L2)
│  ├─ 弹层外层 → surfaceOverlay (L3) / sheetSurface
│  ├─ 弹层内容卡片 → sheetContentSurface
│  └─ 输入框 / 搜索框 / Chip → surfaceContainerHighest / inputFill
│
├─ 文字
│  ├─ 主要 → onSurface / textPrimary
│  ├─ 次要 → onSurfaceVariant / textSecondary
│  ├─ 辅助 → textTertiary
│  └─ 禁用 → textDisabled
│
├─ 交互 / 强调
│  ├─ 主要操作 → primary / onPrimary
│  ├─ 次要操作 → secondary / onSecondary
│  ├─ 强调操作 → tertiary / onTertiary
│  └─ 选中行 → AppSelectionStyle（primaryContainer 铺色 + 左侧指示条）
│
├─ 边框 / 分割线
│  ├─ 卡片 / 弹层 / 胶囊描边 → AppBorders.sideOf(context)（hairline）
│  ├─ 输入框默认态 → AppBorders.inputBorder(context)
│  └─ 淡分割线 → outlineVariant
│
└─ 状态色
   ├─ 成功 → theme.statusColors.success / successContainer
   ├─ 警告 → theme.statusColors.warning / warningContainer
   ├─ 信息 → theme.statusColors.info / infoContainer
   └─ 错误 → colorScheme.error / errorContainer
```

### 3.3 透明度与描边规范

| 场景 | 规则 |
|------|------|
| 卡片 / 弹层 / 胶囊描边 | `AppBorders.sideOf(context)`，宽度与透明度随 `borderStyle`（none / light 0.5px α0.3 / standard 1px α0.6 / bold 1.5px α0.7） |
| 分割线 | `outlineVariant`（亮 α 0.45 / 暗 α 0.28） |
| 输入边框 | 亮 `#CBD2DA` / 暗 `#4A525D`（`AppBorders.inputBorderColor`） |
| 遮罩 | `scrim` α 0.32 |
| 禁用状态 | `onSurface` α 0.38；禁用底 `onSurface` α 0.12 |
| 悬停状态 | `primary` α 0.08（`scheme.hoverOverlay`） |
| 焦点状态 | `primary` α 0.12（`scheme.focusOverlay`） |
| 按下状态 | `primary` α 0.16（`scheme.pressedOverlay`） |

> 不再为暗色单独硬编码边框透明度（旧实现 0.4）；明暗统一使用 `borderStyle` 配置的透明度。

---

## 4. 代码示例

### 4.1 获取颜色

```dart
// ✅ 正确：从主题获取
class MyWidget extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      color: scheme.surfaceCard,
      child: Text(
        'Hello',
        style: theme.textTheme.bodyLarge?.copyWith(
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

// ❌ 错误：硬编码颜色或旧静态语义色
Container(color: Colors.white)
Text('Hello', style: TextStyle(color: Colors.black))
Text('Hello', style: TextStyle(color: AppColors.textPrimary))
```

### 4.2 卡片配色

```dart
// 优先 AppCard / 主题 Card（elevation 0、L1、18 圆角、hairline）
AppCard(
  margin: EdgeInsets.zero,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '标题',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '次要信息',
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ],
  ),
)
```

### 4.3 按钮配色

```dart
// 优先统一组件 / 主题按钮
AppButton(text: '确定', onPressed: onConfirm)
FilledButton(onPressed: onConfirm, child: const Text('确定'))
OutlinedButton(onPressed: onCancel, child: const Text('取消'))

// 需要显式语义时仍走主题令牌（不要写死颜色）
FilledButton(
  style: FilledButton.styleFrom(
    backgroundColor: Theme.of(context).colorScheme.error,
    foregroundColor: Theme.of(context).colorScheme.onError,
  ),
  onPressed: onDelete,
  child: const Text('删除'),
)
```

### 4.4 输入框配色

```dart
// 优先依赖全局 inputDecorationTheme（filled + surfaceContainerHighest + 14 圆角）
TextField(
  decoration: InputDecoration(
    hintText: '请输入...',
    hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  ),
)

// 需要自定义圆角时使用 AppBorders.inputBorder，不写 const OutlineInputBorder()
TextField(
  decoration: InputDecoration(
    filled: true,
    border: AppBorders.inputBorder(
      context,
      borderRadius: AppRadius.allMD,
    ),
  ),
)
```

### 4.5 状态指示

```dart
final theme = Theme.of(context);
final status = theme.statusColors;

// 成功状态
Container(
  padding: AppSpacing.horizontalSM_verticalXS,
  decoration: BoxDecoration(
    color: status.successContainer,
    borderRadius: BorderRadius.circular(AppRadius.sm),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.check_circle, size: AppTypography.iconSM, color: status.success),
      const SizedBox(width: AppSpacing.xs),
      Text(
        '成功',
        style: theme.textTheme.labelMedium?.copyWith(
          color: status.onSuccessContainer,
        ),
      ),
    ],
  ),
)

// 错误状态
Container(
  padding: AppSpacing.horizontalSM_verticalXS,
  decoration: BoxDecoration(
    color: theme.colorScheme.errorContainer,
    borderRadius: BorderRadius.circular(AppRadius.sm),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.error, size: AppTypography.iconSM, color: theme.colorScheme.error),
      const SizedBox(width: AppSpacing.xs),
      Text(
        '错误',
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onErrorContainer,
        ),
      ),
    ],
  ),
)
```

---

## 5. 兼容性与回退

### 5.1 动态色不可用

优先使用动态色；不可用或用户关闭自定义色时回退到默认种子 **Cobalt `#2563EB`**：

```dart
ColorScheme scheme = dynamicScheme ??
    ColorScheme.fromSeed(
      seedColor: const Color(0xFF2563EB),
      brightness: brightness,
    );
```

### 5.2 预设主题色与测试用色

主题设置页预设（`AppColorPresets.values`，8 项）：

| 名称 | 种子色 |
|------|--------|
| 钴蓝（默认） | `#2563EB` |
| 青绿 | `#0D9488` |
| 翠绿 | `#16A34A` |
| 琥珀 | `#D97706` |
| 朱红 | `#DC2626` |
| 玫紫 | `#BE185D` |
| 靛紫 | `#7C3AED` |
| 石墨 | `#475569` |

测试建议覆盖上述不同色调种子以及亮 / 暗两种模式，验证 primary / onPrimary 对比度与表面阶梯协调性。

---

## 6. 最佳实践

### 6.1 设计原则

```
✅ 必须遵守：
- 所有 UI 组件颜色从 Theme.of(context) 获取
- 文字颜色与背景颜色成对使用（surface + onSurface）
- 层级走表面阶梯扩展（surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay）
- 状态色走 theme.statusColors，错误色走 colorScheme.error
- 适配亮色和暗色两种主题，测试不同壁纸
- 选中行使用 AppSelectionStyle 统一视觉

❌ 绝对禁止：
- 硬编码颜色值（Colors.* / Color(0xFF...)）
- 页面使用静态 AppColors.textPrimary / textSecondary / successLight 等旧语义色
- 不匹配的文字/背景组合
- 忽略深色模式
- 使用过时的 Material 2 颜色
```

### 6.2 性能优化

- 在 `build` 中缓存 `Theme.of(context)`、`colorScheme`、`textTheme`，避免重复查找。
- 使用 `const` 构造函数减少重建；弹层内容使用 `RepaintBoundary`（骨架已内置）。
- 底部导航胶囊使用静态近似磨砂（`AppFrostedCapsule`），不使用 `BackdropFilter`。

```dart
class MyWidget extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return Container(
      color: scheme.surfaceCard,
      child: Text('Hello', style: textTheme.bodyLarge),
    );
  }
}
```

### 6.3 调试技巧

开发主题相关页面时可临时通过 `AppThemeConfig(useCustomColors: true, seedColor: ...)` 强制指定种子色，验证不同主题色下的表面阶梯、状态色与对比度；不要直接改页面里的颜色常量。

---

## 7. 检查清单

### 7.1 动态色适配检查

- [ ] 所有组件使用 `Theme.of(context).colorScheme` 或表面阶梯扩展
- [ ] 文字使用对应的 `on*` 颜色（不再使用旧静态语义色）
- [ ] 页面 / 卡片 / 嵌套 / 弹层分别使用 `surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay`
- [ ] 输入框使用 `surfaceContainerHighest` / 全局 `inputDecorationTheme`
- [ ] 边框使用 `AppBorders` / outline / outlineVariant
- [ ] 状态使用 `theme.statusColors`（success / warning / info）与 `colorScheme.error`
- [ ] 亮色、暗色与不同壁纸/预设下颜色协调
- [ ] 无硬编码颜色值，默认回退种子为 `#2563EB`

### 7.2 组件检查

| 组件 | 检查项 |
|------|--------|
| Card | `surfaceCard`，elevation 0，18 圆角，hairline，onSurface 文字 |
| Button | primary/onPrimary 或 outline；圆角 14；零阴影 |
| TextField | `surfaceContainerHighest` 填充，14 圆角，inputBorder/primary 聚焦 |
| BottomSheet | `sheetSurface` 外层 + `sheetContentSurface` 内容卡片，顶部圆角 28 |
| Dialog（仅遮罩/预览） | `dialogSurface`，24 圆角，细边框 |
| Chip | `surfaceContainerHighest` / `primaryContainer`，full 圆角 |
| Snackbar | `AppDialogs` 入口，floating，语义状态图标 |
| Divider | `outlineVariant` |
| AppBar | `surfaceCanvas`，无阴影，左对齐 headlineLarge |

---

## 8. 常见问题

### Q1: 如何在非 Widget 中获取颜色？

不要在非 Widget 层使用 `AppColors.textPrimary` 等旧静态语义色来“模拟主题色”——它们不会随亮暗/动态色切换。推荐做法：

- 服务 / 模型层只保存语义枚举（如状态类型），由 Widget 层映射到 `theme.statusColors` 或 `colorScheme`；
- 必须在非 Widget 处注入颜色时，在 App 启动/主题构建阶段从 `ThemeData` 读取后通过依赖注入传入，不要在业务代码中硬编码。

### Q2: 如何自定义颜色而不破坏动态色？

通过 `AppThemeConfig`（`useCustomColors` / `seedColor` / `primaryColor` / `secondaryColor` / `tertiaryColor`）配置，由 `ThemeDataBuilder` 统一生成；不要直接对局部 `Theme` 做 `copyWith(colorScheme: ...)` 破坏全局一致性。临时调试可使用：

```dart
AppThemeConfig(
  useCustomColors: true,
  seedColor: const Color(0xFF0D9488),
)
```

### Q3: 如何确保深色模式正常工作？

- 使用 `Theme.of(context).brightness` / `colorScheme.brightness` 判断，不硬编码判断。
- 深色底不使用纯黑，正文使用 `onSurface` 而非纯白；浮起层级通过变亮（L1 < L2 < L3）。
- 亮 / 暗都实际渲染检查（可参考设计预览页 `AppDesignPreviewPage`）。

---

## 9. 快速参考

### 9.1 常用颜色映射

| 用途 | 亮色模式 | 暗色模式 | 访问器 |
|------|---------|---------|--------|
| 页面底 | `surfaceContainerLowest` | `surface` | `surfaceCanvas` |
| 卡片 | `surface` | `surfaceContainerLow` | `surfaceCard` |
| 嵌套/浮起 | `surfaceContainerLow` | `surfaceContainerHigh` | `surfaceRaised` |
| 弹层外层 | `surfaceContainerLow` | `surfaceContainerHigh` | `surfaceOverlay` / `sheetSurface` |
| 输入框 | `surfaceContainerHighest` | `surfaceContainerHighest` | `inputFill` |
| 主要文字 | `onSurface` | `onSurface` | `onSurface` |
| 次要文字 | `onSurfaceVariant` | `onSurfaceVariant` | `onSurfaceVariant` |
| 描边 | `outlineVariant`（随 borderStyle） | `outlineVariant`（随 borderStyle） | `AppBorders.sideOf` |
| 成功 / 警告 / 信息 | 状态扩展浅色 | 状态扩展深色 | `theme.statusColors.*` |
| 错误 | `error` / `errorContainer` | `error` / `errorContainer` | `colorScheme.error*` |

### 9.2 颜色选择速查

```
需要背景 / 表面？
├─ 页面底 / AppBar → surfaceCanvas
├─ 卡片 → surfaceCard
├─ 嵌套 / 浮起 → surfaceRaised
├─ 弹层外层 → surfaceOverlay / sheetSurface
├─ 弹层内容卡片 → sheetContentSurface
└─ 输入 / Chip → surfaceContainerHighest / inputFill

需要文字色？
├─ 主要 → onSurface
├─ 次要 → onSurfaceVariant
├─ 辅助 → scheme.textTertiary
└─ 禁用 → scheme.textDisabled

需要强调色？
├─ 主要 → primary
├─ 次要 → secondary
├─ 第三 → tertiary
├─ 成功 / 警告 / 信息 → theme.statusColors
└─ 错误 → error

需要边框色？
├─ 卡片 / 弹层 / 胶囊 → AppBorders.sideOf(context)
├─ 输入框 → AppBorders.inputBorder(context)
└─ 淡分割线 → outlineVariant
```

---

最后更新：2026-12-19（对齐 Paperlight 规范：默认种子 Cobalt #2563EB、表面阶梯扩展、状态色 ThemeExtension）
