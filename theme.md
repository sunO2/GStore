# GStore 设计规范 · Paperlight（轻纸）

> 规范源：`docs/theme-language-design.md`（完整设计依据与验收口径）
> 关联文档：`theme-usage-guide.md`、`docs/dynamic-color-spec.md`
> 快捷准则：`.agents/skills/gstore-paperlight-theme/SKILL.md`

## 概述

**Paperlight（轻纸）** 是 GStore 的统一主题语言：纸感扁平 + 色调分层。

| 关键词 | 含义 | 视觉落点 |
|--------|------|----------|
| **轻盈 Restrained** | 零阴影、零拟物、少装饰 | 发丝级描边 + 色调分层表达层次 |
| **清晰 Legible** | 工具型应用信息密度高 | 收紧字号阶梯、明确主次、数字等宽 |
| **温润 Tactile** | 有纸的柔和，不做冰冷后台 | 低饱和容器色、大圆角卡片与悬浮胶囊 |
| **统一 Coherent** | 一色（动态主题色）贯穿全局 | 所有状态色由语义令牌派生，不散落硬编码 |

**一句话原则：用「色调差 + 发丝线」建立层次，而不是用阴影；强调色只出现在可操作与当前状态上。**

所有开发人员必须遵守本规范。页面只从 `Theme.of(context)` 读取颜色、文字、圆角、间距与动效令牌，不得在页面内另建调色板或硬编码样式。

---

## 1. 扁平化与分层原则

### 1.1 核心原则

```
✅ 遵循原则：
- 默认 elevation = 0，不堆阴影
- 用表面阶梯（L0-L3）+ 发丝描边建立层次
- 强调色（primary）只用于可操作与当前状态
- 大量留白、克制的容器色与圆角
- 亮色/深色同源构建，主题切换即时一致

❌ 避免问题：
- 立体阴影、拟物、玻璃拟态重投影
- 页面内硬编码颜色 / 字号 / 圆角 / 间距
- 渐变色（仅首页顶部允许 primary 4% → 透明氛围渐变）
- 用强调色大面积铺底
- 同一屏出现多套圆角/按钮风格
```

### 1.2 视觉层次

Paperlight 通过以下方式建立视觉层次：

- **色调差**：页面底 L0 → 卡片 L1 → 嵌套/浮起 L2 → 弹层 L3，配合输入填充层
- **发丝描边**：卡片、弹层、胶囊使用 hairline；列表内使用 divider
- **间距**：4px 网格，卡片外边距 12、页面边距 16、卡片内边距 16
- **字号字重**：收紧的字号阶梯与明确的主次字重，而不是阴影

---

## 2. 颜色系统

### 2.1 三层色彩模型

```
种子色 Seed（默认 Cobalt #2563EB）
  └─ Material 3 ColorScheme（primary / secondary / tertiary / surface 阶 / outline / error）
        └─ GStore 语义扩展（surface 阶梯、状态色、交互遮罩）→ ThemeExtension
```

- **唯一来源**：`ColorScheme.fromSeed`（动态色直接使用系统提取的 `ColorScheme`），统一由 `ThemeDataBuilder` 一处构建；亮/暗主题同源。
- **默认种子色**：**Cobalt `#2563EB`**（比纯蓝更沉稳，浅深两态都能得到清晰的 primary / primaryContainer）；动态色可用时优先动态色。
- 自定义色只覆盖 `primary / secondary / tertiary`，其余角色仍由种子色推导。
- 预设主题色见 `AppColorPresets.values`（8 项，默认种子 `#2563EB`）；主题设置页使用预设色卡，不再只依赖全色盘。

### 2.2 表面阶梯（Surface Ladder）

用 4 级表面色 + 输入填充色区分页面 / 卡片 / 嵌套 / 浮层，**不堆阴影**。

| 层级 | 角色 | 访问器（`ColorScheme` 扩展） | 浅色（Light） | 深色（Dark） | 典型用途 |
|------|------|------------------------------|---------------|--------------|----------|
| **L0** | Canvas 页面底 | `surfaceCanvas` | `surfaceContainerLowest` | `surface`（非纯黑） | Scaffold / AppBar 底色 |
| **L1** | Card 卡片 | `surfaceCard` | `surface` | `surfaceContainerLow` | 设置分组、内容卡片 |
| **L2** | Raised 嵌套/浮起 | `surfaceRaised` | `surfaceContainerLow` | `surfaceContainerHigh` | 卡片内嵌块、底部导航胶囊 |
| **L3** | Overlay 弹层 | `surfaceOverlay` | `surfaceContainerLow` | `surfaceContainerHigh` | 底部弹层外层 |
| **Input** | 输入填充 | `surfaceContainerHighest` / `inputFill` | `surfaceContainerHighest` | `surfaceContainerHighest` | 输入框、搜索框、Chip 背景 |

补充规则：

- 页面底不再用 HSL 派生的 `_lightenColor` / `_darkenColor`，避免随动态色偏色与对比不可控；统一走 L0 标准阶。
- 首页可在顶部叠加一层 **primary 4% → 透明** 的 120px 氛围渐变，这是全应用唯一允许的装饰渐变。
- 弹层内容卡片：浅色 `alphaBlend(primary 6%, surfaceContainerLow)`，深色 `alphaBlend(primary 5%, surfaceContainerHigh)`；统一访问器 `sheetSurface`（外层）/ `sheetContentSurface`（内容卡片）/ `dialogSurface`（同内容卡片）。
- 深色模式禁止 `#000000` 纯黑底、禁止纯白 `#FFFFFF` 大面积正文；正文使用 `onSurface`。
- 界面代码中禁止直接零散选用 `surfaceContainer*` 表达层级，统一使用 `surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay`。

### 2.3 描边与分割线

| 令牌 | 浅色 | 深色 | 用途 |
|------|------|------|------|
| `hairline` | `outlineVariant` α 0.55 | `outlineVariant` α 0.35 | 卡片、弹层、胶囊描边（1px，可被 borderStyle 缩放） |
| `divider` | `outlineVariant` α 0.45 | `outlineVariant` α 0.28 | 列表/卡片内分割线 |
| `inputBorder` | 冷灰 `#CBD2DA` | 冷灰 `#4A525D` | 仅输入框默认态（`AppBorders.inputBorder`） |
| `focusRing` | `primary` 2px | `primary` 2px | 输入聚焦、键盘焦点 |

边框风格（`AppBorderStyle`）统一控制边框宽度与透明度，亮暗使用同一配置透明度：

| 风格 | 宽度 | 透明度 | 说明 |
|------|------|--------|------|
| `none` | 0（`BorderStyle.none`） | 0 | 真无边框 |
| `light` | 0.5px | 0.3 | 默认轻细 |
| `standard` | 1px | 0.6 | 标准发丝线 |
| `bold` | 1.5px | 0.7 | 高对比 |

- 页面手绘容器边框一律 `AppBorders.sideOf(context)` / `AppBorders.all(context)`，不要写死宽度；无边框档返回 `BorderStyle.none`。
- 输入框优先依赖全局 `InputDecorationTheme`，自定义圆角时用 `AppBorders.inputBorder(context, borderRadius: ...)`，不要写 `const OutlineInputBorder()`。

### 2.4 文本色

| 等级 | 令牌 | 浅色 | 深色 |
|------|------|------|------|
| Primary | `colorScheme.onSurface` / `textPrimary` | `onSurface`（≈#1B1B1F） | `onSurface`（≈#E6E1E5） |
| Secondary | `colorScheme.onSurfaceVariant` / `textSecondary` | `onSurfaceVariant`（≈#45464F） | `onSurfaceVariant`（≈#C7C5D0） |
| Tertiary / Hint | `colorScheme.textTertiary` | `onSurfaceVariant` α 0.55 | `onSurfaceVariant` α 0.55 |
| Disabled | `colorScheme.textDisabled` | `onSurface` α 0.38 | `onSurface` α 0.38 |
| Accent / Link | `colorScheme.primary` | 随种子 | 随种子 |

- `textTheme` 只负责字号 / 字重 / 行高 / 字距，颜色统一由 `colorScheme` 角色赋值；页面不再出现 `#212121 / #757575 / #9E9E9E / #B2FFFFFF / #80FFFFFF` 等固定值。
- 语义文本色使用 `scheme.onSurface / onSurfaceVariant / textSecondary / textTertiary / textDisabled`，不使用静态 `AppColors.textPrimary` 等旧常量（它们不随亮暗切换）。

### 2.5 状态语义色（ThemeExtension）

M3 `ColorScheme` 只有 `error` 与主/次/第三色，成功/警告/信息通过 `GStoreStatusColors` 扩展注册到 `ThemeData.extensions`：

```dart
@immutable
class GStoreStatusColors extends ThemeExtension<GStoreStatusColors> {
  const GStoreStatusColors({
    required this.success, required this.onSuccess,
    required this.successContainer, required this.onSuccessContainer,
    required this.warning, required this.onWarning,
    required this.warningContainer, required this.onWarningContainer,
    required this.info, required this.onInfo,
    required this.infoContainer, required this.onInfoContainer,
  });
  // ... copyWith / lerp
}
```

访问方式：

```dart
final status = Theme.of(context).statusColors;
status.success / status.onSuccess / status.successContainer / status.onSuccessContainer
status.warning / status.onWarning / status.warningContainer / status.onWarningContainer
status.info / status.onInfo / status.infoContainer / status.onInfoContainer
```

| 语义 | 浅色前景 / 容器 | 深色前景 / 容器 | 使用场景 |
|------|-----------------|-----------------|----------|
| success | `#1E8E5A` / `#E3F5EC` | `#6EDB9E` / `#123B29` | 安装成功、备份完成、校验通过 |
| warning | `#B26A00` / `#FFF1DC` | `#FFB868` / `#3F2A0B` | 风险提示、可更新、降级提醒 |
| info | `#2563EB` / `#E8F0FF` | `#8AB4FF` / `#14294F` | 信息横幅、提示条 |
| error | 复用 `colorScheme.error / errorContainer` | 同 | 破坏性操作、失败 |

规则：

- 状态色只用于**图标、标签、横幅、进度**，不大面积铺满页面。
- 状态不可只靠颜色传达：必须配图标或文案（如「已安装」带对勾）。
- `AppColors.successLight / errorLight / warningLight` 等静态浅色标记为 legacy，禁止在页面新增使用；页面统一读取 `theme.statusColors`。

### 2.6 交互态遮罩

| 状态 | 叠加 | 说明 |
|------|------|------|
| hover | `scheme.hoverOverlay` = `primary` α 0.08 | 外接键鼠/桌面模式 |
| focus | `scheme.focusOverlay` = `primary` α 0.12 | 键盘/焦点可见 |
| pressed | `scheme.pressedOverlay` = `primary` α 0.16 | 走 InkWell 水波纹 |
| selected row | `primaryContainer` 铺色（浅色 α≈0.45 / 深色 α≈0.55） | 列表选中行整行铺色，由 `AppSelectionStyle.wrapRow` 统一实现（整行直角、无对勾、左侧 3px 指示条） |
| scrim | `scrim` α 0.32 | 弹层遮罩 |

---

## 3. 字体系统（Typography）

**字体家族**：默认系统字体；可下载字体通过 `fontFamily` + `textTheme.apply(fontFamily:)` 全局生效；等宽场景（代码、日志、版本号/包名长串）固定 JetBrains Mono。中文始终回退系统字体。

**字号阶梯**（默认 `fontStyle = standard`，`fontScale = 1.0`；`compact 0.94 / spacious 1.08 / large 1.18`，`default_` 为 `standard` 的兼容别名）：

| 角色 | Token | 字号 / 行高 / 字重 | 字距 | 使用场景 |
|------|-------|--------------------|------|----------|
| 大数字/空态主标题 | `displaySmall` | 28 / 1.2 / w700 | -0.3 | 统计数字、About 品牌标题 |
| 页面标题 | `headlineLarge` | 22 / 1.3 / w600 | -0.2 | AppBar 标题（左对齐） |
| 区块大标题 | `headlineMedium` | 18 / 1.35 / w600 | 0 | 首页/设置分组大标题 |
| 卡片标题 | `titleLarge` | 16 / 1.4 / w600 | 0 | 卡片主标题、弹层标题、空态标题 |
| 列表项标题 | `titleMedium` | 15 / 1.4 / w500 | 0 | ListTile 标题、应用名 |
| 小标题 | `titleSmall` | 14 / 1.4 / w600 | 0 | 卡片内配置组标题、章节标题 |
| 正文强调 | `bodyLarge` | 15 / 1.55 / w400 | 0 | 详情正文、README |
| 正文 | `bodyMedium` | 14 / 1.55 / w400 | 0 | 描述文本、表单内容 |
| 辅助说明 | `bodySmall` | 12 / 1.6 / w400 | +0.1 | 副标题、说明、时间戳 |
| 按钮/分段 | `labelLarge` | 14 / 1.3 / w500 | +0.1 | 按钮、Tab、分段标签 |
| 标签/徽章 | `labelMedium` | 12 / 1.3 / w500 | +0.2 | Chip、状态标签 |
| 微标签 | `labelSmall` | 11 / 1.3 / w500 | +0.4 | 角标、版本号、底部导航标签 |

规则：

1. **页面只取 `Theme.of(context).textTheme.*`**；`AppTypography` 仅保留数值常量（`size* / weight* / height* / icon*`）与 `code` 等特殊样式，不再用静态 `AppTypography.titleMedium` 等作为页面文字样式（会绕过 `fontScale` 与字体配置）。
2. 数字场景（下载进度、大小、计时、版本号）统一启用等宽数字 `fontFeatures: [FontFeature.tabularFigures()]`（`AppTypography.tabularFigures`）；可提供 `AppTypography.tabular` 辅助。
3. AppBar 标题必须左对齐、`headlineLarge`（22/1.3/w600）、单行省略；副标题用 `bodySmall`；不使用居中标题。
4. 中文字体行高不低于 1.45（正文类），避免裁切与拥挤。
5. 字号缩放档位通过 `fontStyle` 实现，不再额外叠加与 `MediaQuery.textScaler` 冲突的双重缩放（建议关闭额外 `textScaler` 或限定上限 1.3）。
6. 需要基于主题微调：`Theme.of(context).textTheme.titleLarge?.copyWith(color: scheme.primary)`。
7. 底部导航 label 等自绘文字必须继承 `textTheme.labelSmall`（字体家族与缩放生效），禁止硬编码 `TextStyle(fontSize: 12)`。

---

## 4. 圆角规范（Shape / Radius）

### 4.1 圆角阶梯

| Token | 数值 | 用途 |
|-------|------|------|
| `AppRadius.xs` | 6 | 小徽章、进度条内部块 |
| `AppRadius.sm` | 10 | 小控件、Icon 按钮高亮底、标签容器 |
| `AppRadius.md` | 14 | 输入框、搜索框、按钮、内嵌块 |
| `AppRadius.lg` | 18 | 卡片、主导出/设置卡片 |
| `AppRadius.xl` | 24 | 对话框（仅保留加载遮罩/全屏预览）、浮层内卡片 |
| `AppRadius.xxl` / `sheet` | 28 | 底部弹层顶部圆角 |
| `AppRadius.circle` | 999 | 胶囊：底部导航、Chip、头像、搜索框 |

### 4.2 角色固定

| 角色 | 令牌 | 数值 |
|------|------|------|
| 按钮 | `radiusButton` | `md` = 14 |
| 输入框 | `radiusInput` | `md` = 14 |
| 卡片 | `radiusCard` | `lg` = 18 |
| 卡片内嵌块 | 嵌套圆角 | 12 |
| 底部弹层顶部 | `radiusSheet` | `xxl` = 28 |
| 对话框（仅遮罩/预览） | `radiusDialog` | `xl` = 24 |
| 胶囊 / 头像 / Chip | `circle` | 999 |

### 4.3 圆角风格

通过 `AppRadiusStyle` 乘数统一生效：

| 风格 | 乘数 |
|------|------|
| `square` | 0 |
| `slight` | 0.65 |
| `standard` / `default_` | 1.0 |
| `rounded` | 1.35 |
| `circular` | 1.75 |

- `circle / full` 胶囊圆角始终为 999，不参与缩放。
- 嵌套圆角遵循「内圆角 = 外圆角 - 内边距」：卡片 18 内嵌块建议 12。
- 禁止写死 `BorderRadius.circular(8)` 等裸数值；用 `AppRadius` 令牌（或 `theme` 提供的形状）。`AppButton` 已统一为 `radiusButton`，不再固定 `allSM(8)`。

---

## 5. 间距与布局（Spacing）

基于 **4px 网格**：`AppSpacing.xs(4) sm(8) md(12) lg(16) xl(20) xxl(24) xxxl(32) huge(40) massive(48)`。

### 5.1 布局关键值

| 场景 | 值 |
|------|-----|
| 屏幕左右边距 | 16（`pageHorizontalPadding`） |
| 卡片外边距（分组间） | 12（页面统一 `ListView` 内 padding，卡片默认 `margin: EdgeInsets.zero`） |
| 卡片内边距 | 16（紧凑 12） |
| 章节标题与卡片 | 8 |
| 章节之间 | 24 |
| 卡片内配置组之间 | 16 |
| 标题与描述 | 4 |
| 描述与控件 | 12 |
| 列表行最小高度 / 触控目标 | ≥48 / 44（图标按钮 44） |
| 底部悬浮胶囊避让 | 胶囊 64 + 底边距 12 + 安全区 + 额外 16 |

- `horizontalLG_verticalMD` 已修正为 `horizontal: lg(16), vertical: md(12)`。
- 清理未使用且语义重复的组合 `EdgeInsets`：保留高频组合，其余用 `EdgeInsets.symmetric` 直接写 token。
- 页面/卡片间距使用 `AppSpacing.*` 或 `SizedBox(height: AppSpacing.lg)`，不写裸数字。

### 5.2 卡片内部布局间距规范

| 间距类型 | 常量 | 数值 | 使用场景 |
|---------|------|------|----------|
| 组与组之间 | `cardGroupSpacing` | 16px | 卡片内不同配置组之间的垂直间距 |
| 标题与描述 | `cardTitleDescriptionSpacing` | 4px | 同一组内标题和描述文字之间的间距 |
| 描述与控件 | `cardControlSpacing` | 12px | 描述文字与配置控件（按钮、开关等）之间的间距 |

```
┌─────────────────────────────────┐
│ 卡片内边距: 16px (allLG)        │
│                                 │
│ ┌─ 配置组 1 ─────────────────┐ │
│ │ SwitchListTile (标准样式)    │ │
│ └────────────────────────────┘ │
│ 16px (cardGroupSpacing)         │
│ ┌─ 配置组 2 ─────────────────┐ │
│ │ 标题 (titleSmall / titleMedium)│
│ │ 4px (cardTitleDescriptionSp) │ │
│ │ 描述 (bodySmall, onSurfaceVariant) │
│ │ 12px (cardControlSpacing)    │ │
│ │ [分段式按钮]                 │ │
│ └────────────────────────────┘ │
└─────────────────────────────────┘
```

```dart
import 'package:gstore/core/design/design_tokens.dart';

Card(
  elevation: 0,
  margin: EdgeInsets.zero,
  child: Padding(
    padding: AppSpacing.allLG,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: const Text('导出时包含应用配置'),
          subtitle: const Text('导出备份时同时导出主题、WebDAV 等应用设置'),
          contentPadding: EdgeInsets.zero,
          value: includeAppConfig,
          onChanged: toggleIncludeAppConfig,
        ),
        const SizedBox(height: AppSpacing.cardGroupSpacing),
        Text(
          '恢复方式',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: AppSpacing.cardTitleDescriptionSpacing),
        Text(
          '覆盖模式：清空所有已添加的应用，然后导入备份中的应用',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: AppSpacing.cardControlSpacing),
        SizedBox(
          width: double.infinity,
          child: AppSegmentedButton<RestoreMode>(...),
        ),
        const SizedBox(height: AppSpacing.cardGroupSpacing),
        Row(
          children: [
            Expanded(child: FilledButton(onPressed: save, child: const Text('保存'))),
            const SizedBox(width: AppSpacing.md),
            Expanded(child: OutlinedButton(onPressed: cancel, child: const Text('取消'))),
          ],
        ),
      ],
    ),
  ),
)
```

补充：

- `SwitchListTile` / `ListTile` 在卡片内需要贴合卡片 padding 时使用 `contentPadding: EdgeInsets.zero`，由卡片的 16 内边距接管。
- 需要更强分隔时使用 `Divider(color: scheme.outlineVariant)` 或主题 divider，不额外堆装饰线。

---

## 6. 高度、描边与质感（Elevation）

- **默认 `elevation = 0`**，卡片不投影；层次由表面阶梯 + 发丝描边表达。
- **唯一允许投影的元素**：底部悬浮胶囊与浮动 FAB。统一令牌 `AppShadows.capsuleFor(brightness)`：
  - 浅色：`0 8px 24px rgba(0,0,0,0.10), 0 1px 3px rgba(0,0,0,0.06)`
  - 深色：`0 8px 24px rgba(0,0,0,0.40)`（配 `outlineVariant` α 0.35 描边）
- 磨砂：统一使用静态近似磨砂 `AppFrostedCapsule`，禁止 `BackdropFilter`；底色不透明度 ≥ 0.90 保证可读性。
- 分割线 1px（随 `borderStyle` 缩放），不使用渐隐分割线之外的花哨装饰。

---

## 6.5 纸张纹理背景（PaperGrain）

- L0 画布 `surfaceCanvas` 混入冷中性纸色（浅色 `#F4F5F7` 55% + `surfaceContainerLowest`；深色 `#0B0C0F` 45% + `surface`）。
- 静态颗粒：180×180 高斯噪声瓦片（固定种子），浅色 `Multiply` 黑噪点 3%，深色 `SoftLight` 白噪点 3.5%，`ImageShader` 平铺缓存（`lib/core/design/paper_background.dart`）。
- 模式 `AppPaperTexture`：`canvas`（默认，颗粒在内容之下；根层注入透明 Scaffold/AppBar 主题使页面透出纸纹）/ `overlay`（全局极淡叠加）/ `off`；主题设置页「纸张纹理」可切换。
- 固定头部 / 常驻 Sliver 头使用 `colorScheme.surfaceCanvas`，不要读取 `scaffoldBackgroundColor`（canvas 模式下为透明）。

---

## 7. 动效（Motion）

全应用统一使用唯一动效令牌 **`AppMotion`**（`lib/core/design/app_motion.dart`，同时经 `design_tokens.dart` 导出）；旧的 `AppAnimation` / `AppAnimations` 两套常量已合并移除。

| 令牌 | 时长 | 曲线 | 用途 |
|------|------|------|------|
| `AppMotion.instant` | 100ms | linear / standard | 按压反馈颜色 |
| `AppMotion.fast` | 160ms | standard | 弹层进出、Chip、FadeThrough 开关、图标切换 |
| `AppMotion.medium` | 240ms | standard | 卡片展开/折叠、内容切换、页面转场 |
| `AppMotion.slow` | 360ms | emphasized | Tab 淡入淡出、主题揭示、空态入场 |
| `AppMotion.snackBar` | 2s | — | Snackbar 默认停留 |
| `AppMotion.snackBarShort` | 1s | — | Snackbar 短提示 |

曲线：

- `AppMotion.standard`：`Cubic(0.2, 0.0, 0.0, 1.0)`
- `AppMotion.emphasized`：`Cubic(0.05, 0.7, 0.1, 1.0)`
- `AppMotion.exit`：`Cubic(0.3, 0.0, 1.0, 1.0)`

交互规范：

- 卡片/图标按压：`scale 0.97` + `AppMotion.fast`；列表项用 InkWell 水波纹 + `pressedOverlay`。
- Tab 切换：fade-through（淡出 0→0.5，中点切换，淡入 0.5→1），不使用滑动。
- 主题切换：`ThemeReveal` 圆形揭示从按下点扩散，`AppMotion.slow`；亮度未变时直接切换不播动画。
- 弹层：统一 `AppSheet` 160ms 进入 / 140ms 退出，拖拽跟手；避免同时叠加缩放与淡入。
- 展开/折叠：`AnimatedSize` + `AnimatedRotation(0.5 turn)`，`AppMotion.medium`。
- 尊重系统「移除动画」：`MediaQuery.disableAnimationsOf(context)` 时跳过揭示 / 交叉淡入，直接切换。

---

## 8. 组件规范

### 8.1 页面骨架与 AppBar

- 底色 = L0 Canvas（`scheme.surfaceCanvas`），`elevation 0`、`scrolledUnderElevation 0`，不随滚动变色或加阴影。
- 标题左对齐，`headlineLarge`（22/1.3/w600）；`actions` 图标 24，间距 4；tooltip 必填。
- 首页搜索框：胶囊 44 高，填充 `surfaceContainerHigh` α 0.75（或 `surfaceContainerHighest`），无边框，聚焦时描边 1.5px primary；占位文字 `bodyMedium` + `onSurfaceVariant`。
- 应用内页面标题栏与首页保持一致，不使用居中标题。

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

### 8.2 卡片

- `AppCard` / 主题 `Card`：`elevation: 0`、圆角 `lg(18)`、底色 L1（`surfaceCard`）、描边 `hairline`、`clipBehavior: Clip.antiAlias`、内边距 16；`margin` 由列表统一控制（卡片默认 0）。
- 优先 `AppCard`，避免裸 `Card` 各自写样式。
- 可点击卡片：整卡 InkWell（圆角内裁切），按压不改变卡片底色，仅 Ink 水波纹；`AppCard(onTap: ...)` 已统一。
- 卡片内嵌套信息块用 L2（`surfaceRaised`）/ `surfaceContainerHigh` α 0.5，圆角 12。

```dart
AppCard(
  margin: EdgeInsets.zero,
  onTap: onTap,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('卡片标题', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '描述文本',
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    ],
  ),
)
```

### 8.3 按钮

| 类型 | 外观 | 用途 |
|------|------|------|
| Primary | `FilledButton` / `AppButton(style: primary)`：primary 底 / onPrimary 字；高 44、圆角 14、padding 20×12、`labelLarge` | 主操作（下载、保存、确认） |
| Tonal | `secondaryContainer` 底 / `onSecondaryContainer` 字 | 次要但有强调（批量操作） |
| Outlined / Secondary | 透明底 + `hairline` 描边 + primary 字 | 次要操作（取消、配置） |
| Text | 无底无框 primary 字 | 行内/弹层辅助操作 |
| Danger | `error` 底 / `onError` 字（`AppButton(style: danger)`） | 删除、清空等破坏性确认 |

- 全部零阴影；禁用态：底 `onSurface` α 0.12，字 `onSurface` α 0.38。
- 尺寸：small 高 32 / medium 42 / large 48；弹层底部按钮区：主按钮在右，全宽按钮用于单主操作表单。
- 图标 + 文字间距 8，图标尺寸 18/20。
- 圆角统一 `AppRadius.radiusButton`（14，响应圆角风格），不再出现 8/16 混用。
- 统一使用 `AppButton`（支持 `isDisabled` / `isLoading` / `icon` / `isFullWidth`），或依赖主题的 `FilledButton` / `OutlinedButton` / `TextButton`。

```dart
AppButton(
  text: '保存',
  onPressed: save,
  style: AppButtonStyle.primary,
  isLoading: saving,
  isFullWidth: true,
)
```

### 8.4 输入框与表单

- 全局 `InputDecorationTheme`：`filled: true`、`fillColor = surfaceContainerHighest`、圆角 `md(14)`、默认描边 1px `inputBorder`（浅 `#CBD2DA` / 深 `#4A525D`），聚焦 2px primary，错误 2px error；padding 12；高度 ≥48。
- `labelText` 内嵌浮动标签；`hintText` 用 `bodyMedium` + `onSurfaceVariant`；helper / error 用 `bodySmall`。
- 统一使用 `AppTextField`（`label` / `hint` / `errorText` / `helperText` / `prefixIcon` 等）或依赖全局主题的 `TextField`；特殊胶囊搜索框可自定义为 full 圆角 + 无边框，但填充与图标颜色必须走令牌。
- 开关 / 复选 / 单选：选中用 primary，轨道容器 `surfaceContainerHighest`；Switch 圆角全圆。

| 状态 | 边框色 | 背景色 |
|------|--------|--------|
| 默认 | `inputBorder` | `surfaceContainerHighest` |
| 聚焦 | primary（2px） | `surfaceContainerHighest` |
| 错误 | error（2px，聚焦时） | `surfaceContainerHighest` |
| 禁用 | `inputBorder` α 0.38 | `surfaceContainerHighest` α 0.5 |

### 8.5 分段选择器 / Chip / 徽章

- 分段：统一 `AppSegmentedButton<T>`；外层 `surfaceContainerHighest`、选中段 `primaryContainer` / `onPrimaryContainer`，选中态以底色表达，不画对勾；保留 ≥0.5px 细描边保证无边框档可识别。
- Chip：高 28、full 圆角、`labelMedium`；默认 `surfaceContainerHighest`，选中 `primaryContainer` / `onPrimaryContainer`。
- 角标：`error` 底 + `onError` 字，最小 16×16，`labelSmall`；仅表示未读/可更新数量，不在同一图标叠两种角标。
- 二元紧凑切换可用 `AppPillToggle`；可滚动标签栏用 `AppTabBar`。

```dart
AppSegmentedButton<AppThemeMode>(
  value: themeMode,
  segments: const [
    AppSegment(value: AppThemeMode.system, label: '系统', icon: TablerIcons.brightness_auto),
    AppSegment(value: AppThemeMode.light, label: '浅色', icon: TablerIcons.sun),
    AppSegment(value: AppThemeMode.dark, label: '深色', icon: TablerIcons.moon),
  ],
  onChanged: setThemeMode,
)
```

### 8.6 列表与设置分组

- 列表行：最小高 56（双行）/ 48（单行），文字左对齐；图标 20–22，颜色 `onSurfaceVariant`（选中 primary）。
- 设置页：`章节标题`（`titleSmall` + `onSurfaceVariant`，左 padding 16，底部 8） → 卡片（卡片内部使用 Divider 分隔） → 章节间距 24。
- 选中行：统一 `AppSelectionStyle.wrapRow(context: context, selected: ..., child: ...)`；整行直角铺 `primaryContainer` 低透明度背景 + 左侧 3px 主色指示条，文字/图标转 `primary` 或 `onPrimaryContainer`，不画圆角裁剪、不使用对勾。调用方配合 `Semantics(selected: ...)`。
- 卡片内 `SwitchListTile` / `ListTile` 使用 `contentPadding: EdgeInsets.zero` 时由卡片的 16 内边距接管。

### 8.7 底部弹层（唯一交互弹层形态）

- 顶部圆角 28（`AppRadius.sheet / xxl`），外层底色 L3（`sheetSurface`），`showHandle` 32×4 `outlineVariant`；标题 `titleLarge`（16/1.4/w600）左对齐 + 可选副标题 `bodySmall`；header/footer 固定，内容区限高 80% 内部滚动。
- 内容卡片：圆角 16 + 浅主题色底（`sheetContentSurface`），左右 margin 8、内 padding 12。
- 底部操作：两按钮时 TextButton 取消 + FilledButton 确认（右对齐）；危险操作确认按钮用 `error` 底；单提示用全宽 FilledButton。
- 长内容由骨架自动「限高 + 内部滚动」，**不要**再自己包 `SizedBox` / `SingleChildScrollView` / `ConstrainedBox`（形成嵌套滚动）。内容自带滚动区时传 `scrollable: false`；调整高度用 `maxHeightFactor`。
- **禁止**手写 `AlertDialog` / 手写 `showModalBottomSheet` / 第三方全局对话框 API；统一 `AppDialogs.*` / `AppSheet.show` / `AppSheetScaffold`。
- 例外：**图片全屏预览**（`AppDialogs.showFullscreenPreview`）与**加载遮罩**（`AppDialogs.showLoading`）保留居中 Dialog，它们不是交互框。

统一入口：

| 场景 | API |
|------|-----|
| 确认 / 危险操作 | `AppDialogs.showConfirmSheet(title:, message:, isDangerous: true)` → `bool?` |
| 纯提示（单按钮） | `AppDialogs.showAlertSheet(title:, message:)` |
| 自定义内容 / 表单 | `AppDialogs.showContentSheet(title:, content:, actions:)` 或 `AppSheet.show(...)` |
| 有状态表单（需自身 context 关闭/返回） | `AppSheet.showCustom(...)` + `AppSheetScaffold` |
| 选择列表 | `AppDialogs.showSelectionBottomSheet(...)` |
| 旧调用点（兼容） | `AppDialogs.showDialog(...)`（保留签名，呈现已统一为弹层） |
| 关闭弹层 / 返回结果 | `AppDialogs.popSheet(...)` 或 `Navigator.of(sheetContext).pop(result)` |

```dart
// 确认 / 危险操作（返回 bool?）
final ok = await AppDialogs.showConfirmSheet(
  title: '清空日志',
  message: '确定要清空所有日志吗？',
  confirmText: '清空',
  isDangerous: true,
);

// 提示
await AppDialogs.showAlertSheet(title: '提示', message: '当前没有可用的搜索渠道');

// 自定义内容（长内容自动限高内部滚动）
await AppDialogs.showContentSheet(
  context: context,
  title: '配置镜像',
  subtitle: '选择后可随时修改',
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

### 8.8 底部悬浮导航胶囊

- 高度 64、左右外边距 16、底部安全区 + 12、圆角 `full`；背景 ≈ L2 + 静态近似磨砂（`AppFrostedCapsule`）+ `hairline` 描边；仅此处允许柔和投影 `AppShadows.capsuleFor(brightness)`。
- 4 个目的地：图标 24、文字 `labelSmall`（11/1.2），必须继承主题字体家族与 `fontScale`（由 `textTheme.labelSmall` 派生）；选中图标 primary + `primaryContainer` 胶囊指示底；未选中 `onSurfaceVariant`。
- 切换淡入淡出 360ms（`AppMotion.slow`）；与 AI 输入胶囊同尺寸同位置变形切换（`AppBottomCapsule` 统一尺寸约定）。

### 8.9 反馈：Snackbar / 加载 / 空态

- **Snackbar**：统一入口 `AppDialogs.showSuccess / showError / showWarning / showInfo / showSnackbar`；floating、圆角 14、底色 `surfaceContainerHigh`（或主题 SnackBarTheme）、`bodyMedium` + `onSurface`、左侧状态图标（success / warning / error / info 用 `theme.statusColors` / `scheme.error`）、停留 2s（`AppMotion.snackBar`），操作按钮最多一个。
- **加载**：统一 `AppLoading`（圆形流光），尺寸 `AppLoadingSize.small / medium / large`；按钮内 small 跟随前景色；禁止裸 `CircularProgressIndicator`。
- **空态**：统一 `EmptyState`（图标 48–56 置于 88 圆角方 / 圆形 `primaryContainer` 底内，标题 `titleLarge`，说明 `bodyMedium` + `onSurfaceVariant` 居中，最多一个主按钮）；插画统一单色线稿风格。
- **错误态**：统一 `ErrorState`，重试按钮走主题按钮，不使用静态红色。

### 8.10 代码 / 日志 / 终端

- 独立等宽字体（JetBrains Mono / `AppTypography.code`）；背景为固定深色（不随浅色主题变白）或 `surfaceContainerLowest` 深色变体二选一，作为文档标注的明确例外。
- 行号 `onSurfaceVariant` α 0.6；搜索高亮 warning α 0.35。
- 代码视图统一 `AppCodeView` / `AppMarkdownCodeBlock`，不要在各页自绘代码高亮。

### 8.11 图标与插图

| 用途 | 尺寸 |
|------|------|
| 列表图标 | 20–22 |
| 按钮图标 | 18–20 |
| AppBar 图标 | 24 |
| 大图标 / 空态 | 32–56 |

- 使用 Material Icons / Tabler Icons 统一风格，不混用多套；图标不加阴影/渐变。
- **COLR 彩色字体图标必须用 `ColoredAliIcon` 染色**，直接 `Icon(AliIcon.xxx)` 在夜间模式会发黑不可见。
- 合理硬编码例外：二维码黑白底、代码编辑器语法高亮、渠道品牌色、全屏图片预览固定深色遮罩（均需注释说明）。

---

## 9. 深色模式专属规则

1. 底色不用纯黑，用带主题色调的深灰（`surface`）；浮起层级通过变亮而非变暗（L0 < L1 < L2 < L3）。
2. 正文避免纯白，主文字 `onSurface`（≈#E6E1E5），次要 `onSurfaceVariant`；发丝线与分割线透明度比浅色低约 30–40%。
3. 状态色提高亮度、降低饱和背景（见 2.5 表），禁止浅色模式的浅底直接用于深色。
4. 卡片 / 弹层不使用阴影，深色下靠 `surfaceContainer*` 阶差 + 细描边区分。
5. 图片 / 应用图标背景用 `surfaceContainerHigh`，避免纯白块刺眼。
6. 二维码等必须黑白对比的场景保持白底黑码并加容器圆角与描边，作为明确例外。
7. 亮/暗主题同源构建（`ThemeDataBuilder._buildTheme`），只改一处；边框透明度统一使用 `borderStyle` 配置，不再为暗色硬编码 0.4。

---

## 10. 可访问性与可用性

- 对比度：正文 ≥ 4.5:1，大字号/图标/控件边界 ≥ 3:1；动态色与自定义色下自动校验 primary 上的文字对比（使用 M3 计算的 `onPrimary`）。
- 触控目标 ≥ 44×44 dp；图标按钮可点区域不小于 40，优先 44/48。
- 字体缩放 / 大号风格下文本不溢出：关键行使用 `maxLines` + `ellipsis`，避免固定高度文本容器。
- 动效尊重系统「移除动画」：`MediaQuery.disableAnimationsOf(context)` 时跳过揭示 / 交叉淡入，直接切换。
- 状态不单靠颜色：成功 / 失败 / 警告配图标与文本。
- 键盘/外接设备：焦点可见（`focusOverlay` / `focusRing`），hover 使用 `hoverOverlay`。

---

## 11. 主题配置项与 Paperlight 映射

| 配置 | 选项 | 在 Paperlight 中的语义 |
|------|------|--------------------------|
| 主题模式 | system / light / dark | 保持；亮/暗同源构建 |
| 自定义颜色 | 关闭 = 动态色；开启 = 预设种子或自定义种子/主色 | 预设 8 色见 `AppColorPresets.values`：钴蓝 `#2563EB`（默认）、青绿 `#0D9488`、翠绿 `#16A34A`、琥珀 `#D97706`、朱红 `#DC2626`、玫紫 `#BE185D`、靛紫 `#7C3AED`、石墨 `#475569`；仅覆盖 primary / secondary / tertiary，其余由种子推导 |
| 字体家族 | system / 在线字体 / 等宽（`fontId`） | 保持；`fontFamily` + `textTheme.apply` 全局生效；等宽仅建议代码/日志 |
| 字体风格 | `default_/standard = 1.0`，`compact = 0.94`，`spacious = 1.08`，`large = 1.18` | 默认 `standard(1.0)`（修复旧 0.9 默认问题）；`default_` 为兼容别名 |
| 圆角风格 | square 0 / slight 0.65 / standard 1.0 / rounded 1.35 / circular 1.75 | 乘数统一生效，排除 full 胶囊（始终 999） |
| 边框风格 | none / light(0.5px, 0.3) / standard(1px, 0.6) / bold(1.5px, 0.7) | 明暗统一使用配置透明度，不再暗色硬编码 0.4 |
| 默认种子 | Cobalt `#2563EB` | 动态色不可用或关闭时回退；不使用 `Colors.blue` |

- 颜色唯一来源：`ColorScheme.fromSeed`（动态色优先）；主题设置页与主 Theme 使用同一构建逻辑，不再另建调色板生成器。
- 设置页色卡使用 `AppColorPresets.values`（圆形色点 + 选中环），替换调试风格表单。

---

## 12. 常见组件模板

### 12.1 空状态

```dart
EmptyState(
  icon: TablerIcons.inbox,
  message: '暂无内容',
  actionLabel: '添加应用',
  onActionPressed: onAdd,
)
```

自定义空态时遵循：图标置于 `primaryContainer` 底内，标题 `titleLarge`，说明 `bodyMedium` + `onSurfaceVariant`，最多一个主按钮。

### 12.2 加载状态

```dart
const Center(child: AppLoading(size: AppLoadingSize.medium))
```

按钮内加载：`AppButton(isLoading: true, ...)` 或 `AppLoading(size: AppLoadingSize.small, color: foreground)`。

### 12.3 错误状态

```dart
ErrorState(
  message: errorMessage,
  retryLabel: '重试',
  onRetryPressed: retry,
)
```

### 12.4 状态指示（使用状态语义色扩展）

```dart
final theme = Theme.of(context);
final status = theme.statusColors;
final scheme = theme.colorScheme;

Container(
  padding: AppSpacing.horizontalSM_verticalXS,
  decoration: BoxDecoration(
    color: status.successContainer,
    borderRadius: BorderRadius.circular(AppRadius.sm),
    border: AppBorders.all(context, color: status.success),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(Icons.check_circle, size: AppTypography.iconSM, color: status.success),
      const SizedBox(width: AppSpacing.xs),
      Text(
        '成功',
        style: theme.textTheme.labelMedium?.copyWith(color: status.onSuccessContainer),
      ),
    ],
  ),
)
```

### 12.5 标准卡片

```dart
AppCard(
  margin: EdgeInsets.zero,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('标题', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: AppSpacing.sm),
      Text(
        '内容',
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    ],
  ),
)
```

---

## 13. 弹框与反馈规范（统一底部弹层）

应用内所有弹层（确认框 / 提示框 / 选择器 / 表单）统一使用**底部弹层（BottomSheet）**风格，经 `AppSheetScaffold` 三段式骨架呈现。

### 13.1 显示时机

| 场景 | 使用方式 |
|------|----------|
| 需要确认的普通/危险操作 | `AppDialogs.showConfirmSheet`（危险操作 `isDangerous: true`） |
| 纯提示（单按钮） | `AppDialogs.showAlertSheet` |
| 自定义内容 / 表单 / 详情 | `AppDialogs.showContentSheet` 或 `AppSheet.show` |
| 有状态表单（需要自身 context 关闭/返回） | `AppSheet.showCustom` + `AppSheetScaffold` |
| 选择列表 | `AppDialogs.showSelectionBottomSheet` |
| 轻量反馈（成功/失败/警告/信息） | `AppDialogs.showSuccess / showError / showWarning / showInfo`（Snackbar） |
| 加载遮罩 / 进度 | `AppDialogs.showLoading / showProgress`（居中 Dialog，非交互框） |
| 全屏图片预览 | `AppDialogs.showFullscreenPreview`（居中 Dialog，固定深色遮罩） |

### 13.2 弹层结构

```
┌─────────────────────────────┐
│            ━━ 拖拽条          │  32×4 outlineVariant
│  [icon] 标题 (titleLarge)    │  Header 固定
│         副标题 (bodySmall)    │
│ ┌─────────────────────────┐ │
│ │ 内容卡片 (圆角 16)        │ │  内容超限自动内部滚动
│ │  margin 8 / padding 12  │ │  最大高度 80% 屏高
│ └─────────────────────────┘ │
│                 [取消] [确认] │  Footer 固定（右对齐）
└─────────────────────────────┘
```

- 标题 `titleLarge`（16/1.4/w600）；内容 `bodyMedium`；按钮 `labelLarge`。
- 危险操作确认按钮使用 `error` 底 / `onError` 字；单提示为全宽主按钮。
- 禁用旧弹层写法（手写 `AlertDialog` / `showModalBottomSheet` / 第三方全局对话框）；仅 `AppDialogs` / `AppSheet` 入口。

### 13.3 动画与尺寸

| 弹层/反馈 | 进入 | 退出 | 说明 |
|-----------|------|------|------|
| BottomSheet | 160ms（`AppMotion.fast`） | 140ms | 拖拽跟手；避免叠加缩放+淡入 |
| Snackbar | floating 进入 | 自动消退 | 默认停留 2s（`AppMotion.snackBar`），短提示 1s |
| Loading / 全屏预览 | Dialog 遮罩 | 立即关闭 | 非交互框，居中呈现 |

| 类型 | 最大宽度/高度 | 内边距 |
|------|---------------|--------|
| 底部弹层 | 屏高默认 80%（`maxHeightFactor`） | 内容卡片 margin 8 / padding 12；标题与操作区左右 20 |
| Snackbar | 随屏宽，外边距 16 | 12 |
| Loading Dialog | 内容自适应 | 24 |

---

## 14. 代码质量与 Review 检查清单

### 14.1 UI / 视觉检查

- [ ] 默认 `elevation: 0`，仅底部悬浮胶囊 / FAB 有柔和投影
- [ ] 层级使用 `surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay` 表面阶梯
- [ ] 卡片使用 `AppCard` 或主题 `Card`（圆角 18、L1、hairline、margin 0）
- [ ] 深色模式无纯黑底 / 大面积纯白正文，浮起通过变亮表达
- [ ] 状态色来自 `theme.statusColors`，且状态配图标/文案，不仅靠颜色
- [ ] 选中行使用 `AppSelectionStyle.wrapRow`（整行直角 + 左侧指示条，无对勾）
- [ ] 间距符合 4px 网格（页面 16 / 卡片间 12 / 卡片内 16 / 章节 24）
- [ ] 圆角使用 `AppRadius` 阶梯与角色（按钮/输入 14、卡片 18、弹层 28、胶囊 999）
- [ ] AppBar 标题左对齐 `headlineLarge` 且无滚动阴影
- [ ] 触控目标 ≥ 44，亮/暗两种模式都检查

### 14.2 代码检查

- [ ] 无 `Colors.*` / `Color(0xFF...)` / 静态 `AppColors.textPrimary` 等硬编码（合理例外需注释）
- [ ] 无硬编码字号 / 字重：文字全部来自 `Theme.of(context).textTheme.*`
- [ ] 颜色 / 容器来自 `colorScheme` 或 `theme.statusColors`
- [ ] 圆角 / 间距 / 动效使用 token（`AppRadius` / `AppSpacing` / `AppMotion`）
- [ ] 弹层走 `AppDialogs` / `AppSheet`，不手写 `AlertDialog` / `showModalBottomSheet`
- [ ] 长内容交给 `AppSheetScaffold` 内部滚动，不自行包 `SizedBox` / `SingleChildScrollView`
- [ ] loading 用 `AppLoading`，不直接用 `CircularProgressIndicator`
- [ ] COLR 彩色图标用 `ColoredAliIcon` 染色；图标颜色随主题
- [ ] 日志用 `debugPrint`，不用 `log()`
- [ ] 修改主题相关代码后运行：
  - `bash scripts/ci/dart_analyze_baseline.sh`
  - `bash scripts/ci/run_flutter_tests.sh gate`（或至少相关 `flutter test test/theme_* test/navigation_bar_theme_test.dart test/ws_g_design_system_test.dart test/paperlight_guard_test.dart`）

---

## 15. 快速参考

### 15.1 常用组合

| 组件 | 内边距 | 圆角 | 阴影 |
|------|--------|------|------|
| 标准卡片 | 16 | 18 | 0 |
| 紧凑卡片 | 12 | 18 | 0 |
| 卡片内嵌块 | 12 | 12 | 0 |
| 底部弹层（顶部） | 内容 margin 8 / padding 12 | 28 | 0 |
| 按钮 | 水平 20 / 垂直 12 | 14 | 0 |
| 输入框 | 12 | 14 | 0 |
| 列表项 | 水平 16 / 垂直 8–12 | — | 0 |
| 底部悬浮胶囊 | 左右 16 / 高 64 | 999 | 仅此处允许投影 |

### 15.2 颜色映射速查

| 用途 | 令牌（亮/暗自动适配） |
|------|----------------------|
| 页面底 | `scheme.surfaceCanvas`（L0） |
| 卡片 | `scheme.surfaceCard`（L1） |
| 嵌套 / 浮起 | `scheme.surfaceRaised`（L2） |
| 弹层外层 | `scheme.surfaceOverlay`（L3） / `sheetSurface` |
| 弹层内容卡片 | `scheme.sheetContentSurface`（同 `dialogSurface`） |
| 输入框填充 | `scheme.surfaceContainerHighest` / `inputFill` |
| 主要文字 | `scheme.onSurface` |
| 次要文字 | `scheme.onSurfaceVariant` / `scheme.textSecondary` |
| 辅助文字 | `scheme.textTertiary` |
| 禁用文字 | `scheme.textDisabled` |
| 主操作 | `scheme.primary` / `onPrimary` |
| 状态色 | `theme.statusColors.success / warning / info`（+ `Container` / `onX`） |
| 错误 | `scheme.error / errorContainer / onError / onErrorContainer` |
| 描边 / 分割线 | `AppBorders.sideOf(context)` / `scheme.outlineVariant` |

### 15.3 弹框快速参考

| 组件 | 圆角 | 边框 | 内边距 |
|------|------|------|--------|
| BottomSheet | 28（顶） | 顶部 hairline | 内容卡片 margin 8 / padding 12 |
| Snackbar | 14 | 无 | 12，外边距 16 |
| Loading / 全屏预览 Dialog | 24 | hairline | 24 |

---

最后更新：2026-12-19
