# GStore 主题语言设计规范 · Paperlight（轻纸）

> 版本：v1.0（设计提案，未改动现有代码）
> 适用范围：全应用浅色 / 深色主题、动态色与自定义色、组件与页面视觉
> 关联文档：`theme.md`、`theme-usage-guide.md`、`docs/dynamic-color-spec.md`

---

## 0. 设计定位

**Paperlight（轻纸）** 是一套「纸感扁平 + 色调分层」的移动端工具型设计语言：

| 关键词 | 含义 | 视觉落点 |
|--------|------|----------|
| **轻盈 Restrained** | 零阴影、零拟物、少装饰 | 发丝级描边 + 色调分层表达层次 |
| **清晰 Legible** | 工具型应用信息密度高 | 收紧字号阶梯、明确主次、数字等宽 |
| **温润 Tactile** | 有纸的柔和，不做冰冷后台 | 低饱和容器色、大圆角卡片与悬浮胶囊 |
| **统一 Coherent** | 一色（动态主题色）贯穿全局 | 所有状态色由语义令牌派生，不散落硬编码 |

**一句话原则：用「色调差 + 发丝线」建立层次，而不是用阴影；强调色只出现在可操作与当前状态上。**

---

## 1. 现状审计（可优化点）

> 行号基于审计时工作区文件；`✔` 为已做得好、应保留的部分。

### P0 · 正确性 / 一致性问题

| # | 问题 | 位置 | 影响 |
|---|------|------|------|
| 1 | 默认 `fontStyle` 为 `compact`（缩放 0.9），与枚举注释「default_ 默认」矛盾 | `app_theme_config.dart:86` | 首次启动全应用字号比设计令牌小 10% |
| 2 | `horizontalLG_verticalMD` 实际 vertical 用了 `xs(4)` 而非 `md(12)` | `app_spacing.dart:104` | 全局 `ListTile` 内容内边距比预期少 8px |
| 3 | `navigationBarTheme.labelTextStyle` 直接 `TextStyle(fontSize: 12)`，未继承 `fontFamily` / 字重 | `theme_data_builder.dart:336,651` | 切换在线字体后底部导航文字不跟随字体；且绕过 `fontScale` |
| 4 | `ColorSchemeGenerator` 与 `ThemeDataBuilder` 两套色板生成逻辑，前者无任何调用 | `app_theme_config.dart:314`、`theme_data_builder.dart:238` | 主题设置页与主 Theme 可能生成不同 ColorScheme |
| 5 | 暗色 `borderOpacity` 被硬编码为 `0.4`，忽略用户 `borderStyle` 配置 | `theme_data_builder.dart:576` | 边框风格档位在暗色下部分失效 |
| 6 | 亮/暗 `buildLightTheme` / `buildDarkTheme` 近 850 行复制粘贴，已出现漂移（dialog/sheet 底色不同） | `theme_data_builder.dart:230-855` | 每次调整需改两处，易再生不一致 |
| 7 | `AppButton` 圆角固定 `AppRadius.allSM(8)`，全局按钮主题用 `AppRadius.lg(16)` | `app_button.dart:185` | 同一屏可能同时出现 8 与 16 圆角按钮，且不响应圆角风格 |

### P1 · 设计系统执行力

| # | 问题 | 数据 | 建议 |
|---|------|------|------|
| 8 | 绕过 `TextTheme` 直接用静态 `AppTypography.*` | **977 处**（含 632 处原生 `Card(` 只用了 40 处 `AppCard`） | 静态样式只保留数值常量；页面统一 `Theme.of(context).textTheme`，否则 `fontStyle` 缩放与自定义字体家族不生效 |
| 9 | 模板里仍硬编码 `Colors.*`（45 处）与 `Color(0x...)`（约 40 处） | `installed_apps/view.dart`、`qr_tool/view.dart`、`theme_settings_page.dart` 等 | 状态色进 `ThemeExtension`；图片/二维码黑白属合理例外需注释说明 |
| 10 | `AppColors` 静态色板（`textPrimary/successLight/…`）不随亮暗切换；`successColor` 恒返回 `primary` | `app_colors.dart:36-110,489` | 收敛为「品牌/渠道常量 + 常量色」，语义色走主题扩展 |
| 11 | 两套动画令牌并存且时长冲突：`AppAnimation.fast=200`、`AppAnimations.fast=150` | `app_animation.dart` / `app_animations.dart` | 合并为一套 `AppMotion`，删除另一套 |
| 12 | 文档与实现漂移：文档写页面底=`surfaceContainerLowest`、卡片=`surface`；实现是 `_lightenColor(secondaryContainer,0.4)` 派生页面底、卡片= `surface` | `theme.md` vs `theme_data_builder.dart:287,306` | 以本规范第 2 节表面阶梯为准，回写旧文档 |
| 13 | `AppTypography` 未定义「等宽数字」；动态数据（大小、进度、版本号）跳动 | — | 数字场景启用 `fontFeatures: [FontFeature.tabularFigures()]` |
| 14 | AppBar 标题 `headlineLarge` = 20sp / `height 1.5` / w600 | `theme_data_builder.dart:69-75,296` | 行高过大导致 AppBar 视觉偏松，改为 22/1.3 w600 更利落 |

### ✔ 值得保留

- 全部弹层已统一为底部弹层骨架 `AppSheetScaffold`（三段式 + 限高内部滚动），方向正确。
- 零阴影扁平策略、M3 动态色优先、自定义色/字体/圆角/边框风格可配置，用户个性化能力强。
- 底部悬浮胶囊导航 + 静态近似磨砂（避免 BackdropFilter 掉帧）是很好的性能/视觉平衡。
- 主题切换圆形揭示动画（`ThemeReveal`）有记忆点，应保留并纳入动效规范。
- 弹层内容区用「浅主题色叠加 6%」区分层级，已接近 Paperlight 的色调分层思路。

---

## 2. 色彩系统

### 2.1 三层色彩模型

```
种子色 Seed
  └─ Material 3 ColorScheme（primary / secondary / tertiary / surface 阶 / outline / error）
        └─ GStore 语义扩展（surface 阶梯、状态色、交互遮罩）→ ThemeExtension
```

- **唯一来源**：`ColorScheme.fromSeed`（动态色直接使用系统提取的 `ColorScheme`），删除重复生成器，统一由 `ThemeDataBuilder._buildTheme(brightness, ...)` 一处构建。
- **默认种子色**：`Cobalt #2563EB`（比 `Colors.blue` 更沉稳，浅深两态都能得到清晰 primary 容器色）；动态色可用时优先动态色。
- 自定义色仅覆盖 `primary / secondary / tertiary`，其余角色仍由种子色推导。

### 2.2 表面阶梯（Surface Ladder）

用 4 级色调区分页面 / 卡片 / 嵌套 / 浮层，**不堆阴影**。

| 层级 | 角色 | 浅色（Light） | 深色（Dark） | 典型用途 |
|------|------|---------------|--------------|----------|
| **L0** | Canvas 页面底 | `surfaceContainerLowest` | `surface`（≈#141318，非纯黑） | Scaffold / AppBar 底色 |
| **L1** | Card 卡片 | `surface` | `surfaceContainerLow` | 设置分组、内容卡片 |
| **L2** | Raised 嵌套/浮起 | `surfaceContainerLow` | `surfaceContainerHigh` | 卡片内嵌块、Snackbar、底部导航胶囊 |
| **L3** | Overlay 弹层 | `surfaceContainerLow` | `surfaceContainerHigh` | 底部弹层外层 |
| **Input** | 输入填充 | `surfaceContainerHighest` | `surfaceContainerHighest` | 输入框、搜索框、Chip 背景 |

补充规则：
- 页面底不再用 `_lightenColor(secondaryContainer, 0.4)` / `_darkenColor(..., 0.72)` 的 HSL 派生法：它随动态色可能偏色、且与 M3 表面阶对比不可控。改为 L0 标准阶；首页可在顶部叠加一层 **primary 4% → 透明** 的 120px 氛围渐变，作为唯一允许的装饰渐变。
- 弹层内容卡片保留现有思路：浅色 `alphaBlend(primary 6%, surfaceContainerLow)`，深色 `alphaBlend(primary 5%, surfaceContainerHigh)`。
- 深色模式禁止 `#000000` 纯黑底、禁止纯白 `#FFFFFF` 大面积正文；正文使用 `onSurface`。

### 2.3 描边与分割线

| 令牌 | 浅色 | 深色 | 用途 |
|------|------|------|------|
| `hairline` | `outlineVariant` α 0.55 | `outlineVariant` α 0.35 | 卡片、弹层、胶囊描边（1px，可被 borderStyle 缩放） |
| `divider` | `outlineVariant` α 0.45 | `outlineVariant` α 0.28 | 列表/卡片内分割线 |
| `inputBorder` | 冷灰 `#CBD2DA`（保留现有令牌） | 冷灰 `#4A525D` | 仅输入框默认态 |
| `focusRing` | `primary` 2px | `primary` 2px | 输入聚焦、键盘焦点 |

### 2.4 文本色

| 等级 | 令牌 | 浅色 | 深色 |
|------|------|------|------|
| Primary | `onSurface` | ≈#1B1B1F | ≈#E6E1E5 |
| Secondary | `onSurfaceVariant` | ≈#45464F | ≈#C7C5D0 |
| Tertiary / Hint | `onSurfaceVariant` α 0.55 | — | — |
| Disabled | `onSurface` α 0.38 | — | — |
| Accent / Link | `primary` | 随种子 | 随种子 |

> 删除 `theme_data_builder.dart` 中硬编码的 `#212121 / #757575 / #9E9E9E / #B2FFFFFF / #80FFFFFF`，全部改从 `ColorScheme` 取；`textTheme` 只负责字号/字重/行高，颜色统一由 `colorScheme` 角色赋值。

### 2.5 状态语义色（ThemeExtension）

M3 `ColorScheme` 只有 `error` 与主/次/第三色，成功/警告/信息需要显式扩展，保证亮暗与动态色下都可读：

```dart
@immutable
class GStoreStatusColors extends ThemeExtension<GStoreStatusColors> {
  const GStoreStatusColors({
    required this.success, required this.onSuccess, required this.successContainer, required this.onSuccessContainer,
    required this.warning, required this.onWarning, required this.warningContainer, required this.onWarningContainer,
    required this.info, required this.onInfo, required this.infoContainer, required this.onInfoContainer,
  });
  // ... copyWith / lerp
}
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
- `AppColors` 的 `successLight/errorLight/warningLight` 等静态浅色标记为 legacy，禁止在页面新增使用。

### 2.6 交互态遮罩

| 状态 | 叠加 | 说明 |
|------|------|------|
| hover | `primary` α 0.08 | 外接键鼠/桌面模式 |
| focus | `primary` α 0.12 | 键盘/焦点可见 |
| pressed | `primary` α 0.16 | 走 InkWell 水波纹 |
| selected row | `primaryContainer` α 0.45（浅）/ 0.55（深） | 列表选中行整行铺色 |
| scrim | `scrim` α 0.32 | 弹层遮罩 |

---

## 3. 字体系统（Typography）

**字体家族**：默认系统字体；可下载字体通过 `fontFamily` + `textTheme.apply(fontFamily:)` 全局生效；等宽场景（代码、日志、版本号/包名长串）固定 JetBrains Mono。中文始终回退系统字体。

**字号阶梯**（默认 `fontScale = 1.0`，即 `AppFontStyle.default_ / standard`；`compact 0.94 / spacious 1.08 / large 1.18`）：

| 角色 | Token | 字号 / 行高 / 字重 | 字距 | 使用场景 |
|------|-------|--------------------|------|----------|
| 大数字/空态主标题 | `displaySmall` | 28 / 1.2 / w700 | -0.3 | 统计数字、About 品牌标题 |
| 页面标题 | `headlineLarge` | 22 / 1.3 / w600 | -0.2 | AppBar 标题（替代现 20/1.5） |
| 区块大标题 | `headlineMedium` | 18 / 1.35 / w600 | 0 | 首页分组标题 |
| 卡片标题 | `titleLarge` | 16 / 1.4 / w600 | 0 | 卡片主标题、弹层标题 |
| 列表项标题 | `titleMedium` | 15 / 1.4 / w500 | 0 | ListTile 标题、应用名 |
| 小标题 | `titleSmall` | 14 / 1.4 / w600 | 0 | 卡片内配置组标题 |
| 正文强调 | `bodyLarge` | 15 / 1.55 / w400 | 0 | 详情正文、README |
| 正文 | `bodyMedium` | 14 / 1.55 / w500(弱) | 0 | 描述文本、表单内容 |
| 辅助说明 | `bodySmall` | 12 / 1.6 / w400 | +0.1 | 副标题、说明、时间戳 |
| 按钮/分段 | `labelLarge` | 14 / 1.3 / w500 | +0.1 | 按钮、Tab、分段标签 |
| 标签/徽章 | `labelMedium` | 12 / 1.3 / w500 | +0.2 | Chip、状态标签 |
| 微标签 | `labelSmall` | 11 / 1.3 / w500 | +0.4 | 角标、版本号、分组小标题 |

规则：
1. **页面只取 `Theme.of(context).textTheme.*`**；`AppTypography` 仅保留数值常量（`size* / weight* / height* / icon*`）与 `code` 等特殊样式。
2. 数字场景（下载进度、大小、计时）统一 `fontFeatures: [FontFeature.tabularFigures()]`，避免跳动；可提供 `AppTypography.tabular` 辅助。
3. AppBar 标题必须左对齐、`headlineLarge`、单行省略；副标题用 `bodySmall`。
4. 中文字体行高不低于 1.45，避免裁切与拥挤。
5. 字号缩放档位通过 `fontStyle` 实现，不再额外提供与 `MediaQuery.textScaler` 冲突的双重缩放（建议关闭额外 `textScaler` 或限定上限 1.3）。

---

## 4. 形状系统（Shape / Radius）

| Token | 数值 | 用途 |
|-------|------|------|
| `xs` | 6 | 小徽章、进度条内部块 |
| `sm` | 10 | 小控件、Icon 按钮高亮底、标签容器 |
| `md` | 14 | 输入框、搜索框、次级按钮、内嵌块 |
| `lg` | 18 | 卡片、主按钮、Snackbar |
| `xl` | 24 | 对话框（仅保留加载遮罩）、浮层内卡片 |
| `sheet` | 28 | 底部弹层顶部圆角（替换现 `xl=20`） |
| `full` | 999 | 胶囊：底部导航、Chip、头像、搜索框 |

- 圆角风格映射改为乘数且带上下限：`square 0`、`slight 0.65`、`standard 1.0`、`rounded 1.35`、`circular 1.75`；`full` 始终 999。
- 组件角色固定：按钮 `md(14)` → 输入 `md(14)` → 卡片 `lg(18)` → 底部弹层 `sheet(28)` → 胶囊 `full`。替换 `AppButton` 的 `allSM(8)` 与全局主题 `lg(16)` 的不一致。
- 嵌套圆角遵循「内圆角 = 外圆角 - 内边距」：卡片 18 内嵌块建议 12。

---

## 5. 间距与布局（Spacing）

4px 基准网格，保留 `AppSpacing.xs(4) sm(8) md(12) lg(16) xl(20) xxl(24) xxxl(32) huge(40)`。

| 场景 | 值 |
|------|-----|
| 屏幕左右边距 | 16 |
| 卡片外边距（分组间） | 12（页面统一 `ListView` 内 padding，卡片不再各自 margin） |
| 卡片内边距 | 16（紧凑 12） |
| 章节标题与卡片 | 8 |
| 章节之间 | 24 |
| 卡片内配置组之间 | 16 |
| 标题与描述 | 4 |
| 描述与控件 | 12 |
| 列表行最小高度 / 触控目标 | ≥48 / 44（图标按钮 44） |
| 底部悬浮胶囊避让 | 胶囊 64 + 底边距 12 + 安全区 + 额外 16 |

修复：`horizontalLG_verticalMD` 改为 `vertical: md(12)`；清理未使用且语义重复的组合 EdgeInsets（保留高频组合即可，其余用 `EdgeInsets.symmetric` 直接写 token）。

---

## 5.5 纸张纹理背景（PaperGrain）

参考 FluxDown Android（`FluxGrain` / `FluxCanvas`）的极简纸感方案：

- **颗粒**：180×180 ARGB 确定性高斯噪声瓦片（固定种子 `0x5EED`；两个均匀随机数求平均近似高斯），浅色黑噪点 / 深色白噪点；以 `ImageShader` 平铺（1 纹素 = 1dp），按明暗各缓存一次，绝不逐帧计算噪声。
- **混合**：浅色 `Multiply` + 标准强度约 3%；深色 `SoftLight` + 标准强度约 3.5%。瓦片保存 0.9 归一化噪声，实际强度由 `PaperGrainPainter` 的 Paint alpha 调制。
- **强度调节**：`AppThemeConfig.paperTextureIntensity`（0~2，默认 1.0）经 `PaperTextureThemeData` ThemeExtension 传入纸纹图层与路由纸面；主题设置「纸张纹理」提供 0~200% 强度滑块、实时预览色块与「恢复标准强度」按钮，拖动即时预览、松手保存。
- **纸基色**：冷中性纸色混合动态色，避免暖黄与主题强调色冲突——亮色 55% `#F4F5F7` + 45% `surfaceContainerLowest`，暗色 45% `#0B0C0F` + 55% `surface`。
- **层级模式**（`AppPaperTexture`，主题设置可切换）：
  - `canvas`（默认）：纸纹在内容之下（FluxDown 风格）；根层渲染纸基色 + 颗粒，并对子树注入透明 Scaffold/AppBar 主题；卡片/文字保持干净锐利。每个路由通过 `SlidePageTransitionsBuilder` 自动包一层不透明 `PaperPageSurface`（纸基色 + 颗粒），避免转场期间新页透明而透出旧页；新增自定义路由转场时需同样包裹（或不用透明页面）。
  - `overlay`：纸纹以极淡强度叠加在所有内容之上，卡片与弹层也带一点纸感。
  - `off`：关闭。
- **性能**：`PaperGrainOverlay` 用 `IgnorePointer + RepaintBoundary` 隔离静态层；不引入图片资源、不使用 `BackdropFilter`；位于 `ThemeReveal` 捕获边界内以保证换肤揭示一致。
- 页面固定头部/常驻 sliver 头禁止读取 `Theme.of(context).scaffoldBackgroundColor`（canvas 模式下为透明），统一改用 `colorScheme.surfaceCanvas`。

---

## 6. 高度、描边与质感（Elevation）

- **默认 elevation = 0**，卡片不投影；层次由表面阶梯 + 发丝描边表达。
- **唯一允许投影的元素**：底部悬浮胶囊与浮动 FAB。投影令牌：
  - 浅色：`0 8px 24px rgba(0,0,0,0.10), 0 1px 3px rgba(0,0,0,0.06)`
  - 深色：`0 8px 24px rgba(0,0,0,0.40)`（配 `outlineVariant` α 0.35 描边）
- 磨砂：继续使用静态近似磨砂（`AppFrostedCapsule`），不使用 `BackdropFilter`；底色不透明度 ≥ 0.90 保证可读性。
- 分割线 1px（随 borderStyle 缩放），不使用渐隐分割线之外的花哨装饰。

---

## 7. 动效（Motion）

合并 `AppAnimation` / `AppAnimations` 为唯一 `AppMotion`：

| 令牌 | 时长 | 曲线 | 用途 |
|------|------|------|------|
| `instant` | 100ms | linear/standard | 按压反馈颜色 |
| `fast` | 160ms | standard | 弹层进出、Chip、FadeThrough 开关、图标切换 |
| `medium` | 240ms | standard | 卡片展开/折叠、内容切换、页面转场 |
| `slow` | 360ms | emphasized | Tab 淡入淡出、主题揭示、空态入场 |
| `snackBar` | 2s（短 1s） | — | Snackbar 停留 |

曲线：
- Standard：`Cubic(0.2, 0.0, 0.0, 1.0)`
- Emphasized：`Cubic(0.05, 0.7, 0.1, 1.0)`
- Exit：`Cubic(0.3, 0.0, 1.0, 1.0)`

交互规范：
- 卡片/图标按压：`scale 0.97` + `fast`；列表项用 InkWave + `pressedOverlay`。
- Tab 切换：fade-through（淡出 0→0.5，中点切换，淡入 0.5→1），不使用滑动。
- 主题切换：`ThemeReveal` 圆形揭示从按下点扩散，`slow`；亮度未变时直接切换不播动画。
- 弹层：统一 `AppSheet` 160ms/140ms，拖拽跟手；避免同时叠加缩放与淡入。
- 展开/折叠：`AnimatedSize` + `AnimatedRotation(0.5 turn)`，`medium`。

---

## 8. 组件规范

### 8.1 AppBar
- 底色 = L0 Canvas，`elevation 0`、`scrolledUnderElevation 0`，不随滚动变色或加阴影。
- 标题左对齐，`headlineLarge`（22/1.3/w600）；`actions` 图标 24，间距 4；tooltip 必填。
- 首页搜索框：胶囊 44 高，填充 `surfaceContainerHigh` α 0.75，无边框，聚焦时描边 1.5px primary；占位文字 `bodyMedium` onSurfaceVariant。
- 应用内页面标题栏与首页保持一致，不使用居中标题。

### 8.2 卡片
- `Card` / `AppCard`：elevation 0、圆角 `lg(18)`、底色 L1、描边 `hairline`、`clipBehavior: antiAlias`、内边距 16；`margin` 由列表统一控制（卡片默认 0）。
- 可点击卡片：整卡 InkWell（圆角内裁切），按压不改变卡片底色，仅 Ink 水波纹。
- 卡片内嵌套信息块用 L2 / `surfaceContainerHigh` α 0.5，圆角 12。

### 8.3 按钮
| 类型 | 外观 | 用途 |
|------|------|------|
| Primary | `FilledButton` 样式：primary 底 / onPrimary 字；高 44、圆角 14、padding 20×12、`labelLarge` | 主操作（下载、保存、确认） |
| Tonal | `secondaryContainer` 底 / `onSecondaryContainer` 字 | 次要但有强调（批量操作） |
| Outlined | 透明底 + `hairline` 描边 + primary 字 | 次要操作（取消、配置） |
| Text | 无底无框 primary 字 | 行内/弹层辅助操作 |
| Danger | `error` 底 / `onError` 字 | 删除、清空等破坏性确认 |
- 全部零阴影；禁用态：底 `onSurface` α 0.12，字 `onSurface` α 0.38。
- 尺寸：small 高 32 / medium 42 / large 48；弹层底部按钮区：主按钮在右，全宽按钮用于单主操作表单。
- 图标 + 文字间距 8，图标尺寸 18/20。

### 8.4 输入框与表单
- 全局 `InputDecorationTheme`：`filled: true`、`fillColor = surfaceContainerHighest`、圆角 `md(14)`、默认描边 1px `inputBorder`（浅 `#CBD2DA` / 深 `#4A525D`），聚焦 2px primary，错误 2px error；padding 12；高度 ≥48。
- `labelText` 内嵌浮动标签；`hintText` 用 `bodyMedium` + onSurfaceVariant；helper/error 用 `bodySmall`。
- 特殊胶囊搜索框（首页/发现页）可自定义为 full 圆角 + 无边框，但填充与图标颜色必须走令牌。
- 开关/复选/单选：选中用 primary，轨道容器 `surfaceContainerHighest`；Switch 圆角全圆。

### 8.5 分段选择器 / Chip / 徽章
- 分段：外层 `surfaceContainerHighest` 圆角 12、高 40，选中段 `surface` + `onSurface`（或 `secondaryContainer` + `onSecondaryContainer`），选中态以底色表达，不画对勾；保留 0.5px 细描边保证无边框档可识别。
- Chip：高 28、full 圆角、`labelMedium`；默认 `surfaceContainerHighest`，选中 `primaryContainer` / `onPrimaryContainer`。
- 角标：`error` 底 + `onError` 字，最小 16×16，`labelSmall`；仅表示未读/可更新数量，不在同一图标叠两种角标。

### 8.6 列表与设置分组
- 列表行：最小高 56（双行）/ 48（单行），文字左对齐；图标 20–22，颜色 onSurfaceVariant（选中 primary）。
- 设置页：`章节标题`（`titleSmall` onSurfaceVariant，左 padding 16，底部 8） → 卡片（未选卡片内部使用 Divider 分隔） → 章节间距 24。
- 选中行：整行 `primaryContainer` α 0.45 铺色，文字/图标转 `onPrimaryContainer` 或 primary，不画圆角裁剪（保持现有矩形行高亮）。
- 卡片内 `SwitchListTile` / `ListTile` 使用 `contentPadding: EdgeInsets.zero` 时由卡片的 16 内边距接管。

### 8.7 底部弹层（唯一弹层形态）
- 顶部圆角 28，外层底色 L3，`showHandle` 32×4 `outlineVariant`；标题 `titleLarge`（16/1.4/w600）左对齐 + 可选副标题 `bodySmall`；header/footer 固定，内容区限高 80% 内部滚动。
- 内容卡片：圆角 16 + 浅主题色底（见 2.2），左右 margin 8、内 padding 12。
- 底部操作：两按钮时 TextButton 取消 + FilledButton 确认（右对齐）；危险操作确认按钮用 error 底；单提示用全宽 FilledButton。
- 禁止 `Get.defaultDialog` / 手写 `AlertDialog` / 手写 `showModalBottomSheet`；仅图片全屏预览与 `AppLoading` 遮罩保留居中 Dialog。

### 8.8 底部悬浮导航胶囊
- 高度 64、左右外边距 16、底部安全区 + 12、圆角 `full`；背景 ≈ L2 + 静态近似磨砂 + `hairline` 描边；仅此处允许柔和投影。
- 4 个目的地：图标 24、文字 `labelSmall`（11/1.2），必须继承主题字体家族与 `fontScale`（修复现有硬编码）。选中图标 primary + `primaryContainer` 胶囊指示底；未选中 onSurfaceVariant。
- 切换淡入淡出 360ms；与 AI 输入胶囊同尺寸同位置变形切换（保持 `AppBottomCapsule` 约定）。

### 8.9 反馈：Snackbar / 加载 / 空态
- Snackbar：floating、圆角 14、底色 `surfaceContainerHigh`、`bodyMedium` onSurface、左侧状态图标（success/warning/error/info 用语义色）、停留 2s；操作按钮最多一个。
- 加载：统一 `AppLoading`（圆形流光），按钮内 small 尺寸跟随前景色；禁止裸 `CircularProgressIndicator`。
- 空态：48–56 图标置于 88 圆角方/圆形 `primaryContainer` 底内，标题 `titleLarge`，说明 `bodyMedium` onSurfaceVariant 居中，最多一个主按钮；插画统一单色线稿风格。

### 8.10 代码 / 日志 / 终端
- 独立等宽字体（JetBrains Mono）；背景为固定深色（不随浅色主题变白）或 `surfaceContainerLowest` 深色变体二选一，需在文档中标注例外；行号 `onSurfaceVariant` α 0.6；搜索高亮 warning α 0.35。

---

## 9. 深色模式专属规则

1. 底色不用纯黑，用带主题色调的深灰（`surface`）；浮起层级通过变亮而非变暗（L1 < L2 < L3）。
2. 正文避免纯白，主文字 `onSurface`（≈#E6E1E5），次要 `onSurfaceVariant`；发丝线与分割线透明度比浅色低约 30–40%。
3. 状态色提高亮度、降低饱和背景（见 2.5 表），禁止浅色模式的浅底直接用于深色。
4. 卡片/弹层不使用阴影，深色下靠 `surfaceContainer*` 阶差 + 细描边区分。
5. 图片/应用图标背景用 `surfaceContainerHigh`，避免纯白块刺眼。
6. 二维码等必须黑白对比的场景保持白底黑码并加容器圆角与描边，作为明确例外。

---

## 10. 可访问性与可用性

- 对比度：正文 ≥ 4.5:1，大字号/图标/控件边界 ≥ 3:1；动态色与自定义色下需自动校验 primary 上的文字对比（必要时使用 `onPrimary` 由 M3 计算）。
- 触控目标 ≥ 44×44 dp；图标按钮可点区域不小于 40，优先 44/48。
- 字体缩放/大号风格下文本不溢出：关键行使用 `maxLines` + `ellipsis`，避免固定高度文本容器。
- 动效尊重系统「移除动画」：`MediaQuery.disableAnimationsOf(context)` 时跳过揭示/交叉淡入，直接切换。
- 状态不单靠颜色：成功/失败/警告配图标与文本。

---

## 11. 与现有主题配置项的映射

| 配置 | 选项 | 在 Paperlight 中的语义 |
|------|------|--------------------------|
| 主题模式 | system / light / dark | 保持 |
| 自定义颜色 | 关闭=动态色；开启=种子色（推荐档位 8 色：钴蓝 #2563EB、青绿 #0D9488、翠绿 #16A34A、琥珀 #D97706、朱红 #DC2626、玫紫 #BE185D、靛紫 #7C3AED、石墨 #475569）；消除「主色/次色/三色」直选导致的协调问题（可保留高级项） |
| 字体家族 | system / 在线中文字体 / 等宽 | 保持；等宽仅建议代码/日志，全局使用需提示可读性 |
| 字体风格 | default_/standard=1.0，compact=0.94，spacious=1.08，large=1.18 | 默认改为 `standard(1.0)`，修复 0.9 默认问题 |
| 圆角风格 | square 0 / slight 0.65 / standard 1.0 / rounded 1.35 / circular 1.75 | 统一乘数并排除 full 胶囊 |
| 边框风格 | none / light(0.5px,0.3) / standard(1px,0.6) / bold(1.5px,0.7) | 明暗统一使用配置透明度，不再暗色硬编码 0.4 |

---

## 12. 落地路线（建议按阶段实施）

### P0 · 修缺陷（低风险，独立提交）
1. `app_theme_config.dart`：默认 `fontStyle` 改为 `standard`；`ColorSchemeGenerator` 删除或改为唯一入口。
2. `app_spacing.dart`：修正 `horizontalLG_verticalMD` 的 vertical。
3. `theme_data_builder.dart`：合并亮暗构建为 `_buildTheme(Brightness, config, dynamicColorScheme)`；修复暗色 `borderOpacity`；导航栏 `labelTextStyle` 改为 `textTheme.labelSmall` 派生；移除硬编码文字色 / fontSize。

### P1 · 令牌层
4. `AppColors` 新增 `GStoreStatusColors` 扩展并注册进 `ThemeDataBuilder.extensions`；清理页面 `Colors.*` 状态色。
5. 新增表面阶梯访问器（如 `ColorScheme.surfaceCanvas / surfaceCard / surfaceRaised / surfaceOverlay`），替换页面零散 `surfaceContainer*` 选择与 `_lighten/_darkenColor`。
6. 统一动效令牌 `AppMotion`，替换旧两套；统一圆角令牌与组件角色，修复 `AppButton` 圆角、底部弹层 28 圆角、AppBar 标题 22/1.3。

### P2 · 组件与页面
7. 让 `AppCard` 成为默认卡片入口（逐步替换 632 处原生 `Card`，优先设置页/首页/下载/Agent 卡片）。
8. 清理 977 处静态 `AppTypography.*`：页面向 `textTheme` 迁移，优先首页应用卡片、设置页、下载详情弹层、Mine 页。
9. 主题设置页重做：预设色卡（圆形色点 + 选中环）、模式/字体/圆角/边框的实时预览卡片，替换当前偏调试风格的表单。
10. 逐页视觉走查：首页（搜索框胶囊、应用宫格、空白态）、发现页、详情页、设置页、Agent 对话页。

### P3 · 文档与门禁
11. 将 `theme.md` / `theme-usage-guide.md` / `docs/dynamic-color-spec.md` 与本文对齐，删除过时的 `Get.snackbar` / `Get.bottomSheet` 示例。
12. 新增静态检查测试：
    - `test/theme_tokens_test.dart`：默认 fontStyle=1.0、亮暗主题同源、状态色扩展注册、导航文字继承字体家族、`horizontalLG_verticalMD` 值。
    - 约束页面不新增 `Colors.` 硬编码（白名单：二维码、代码高亮、渠道品牌色）。
13. 设计系统预览页（debug/实验室）：集中展示色板、字阶、圆角、按钮、输入、弹层，方便回归验收。
