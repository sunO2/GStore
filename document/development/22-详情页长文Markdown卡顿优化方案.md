# 详情页长文 Markdown 渲染卡顿优化方案

> 入口：应用详情 → 详细介绍（`ReadmeSection` / `ReadmeSliverSection`）。
> 关联文件：`lib/page/detail/widgets.dart`、`lib/page/detail/view.dart`、
> `lib/page/agent/markdown_blocks.dart`（分块规则参考）、
> `lib/core/utils/unit.dart`（HTML 图片转换）、`flutter_markdown_plus`。

## 1. 现状与问题

### 1.1 当前渲染链路

```text
DetailPage
  → CustomScrollView
      → SliverPadding(allLG)
          → SliverList(children: [Header, AppInfoSection, DownloadsSection, ReadmeSection...])
              → ReadmeSection
                  → SectionCard
                      → _ScreenshotGallery
                      → MarkdownBody(data: 全篇 README)
                          → Column(全部标题/段落/列表/表格/代码块/图片...)
```

`ReadmeSection` 目前做了几项局部优化：

- `_ready`：`addPostFrameCallback` 延后一帧再构建 `MarkdownBody`；
- `compute(convertHtmlImgsToMarkdown, raw)`：HTML `<img>` 转换放到 isolate；
- `_cachedBody`：按（转换结果, ThemeData identity）复用已构建的 `MarkdownBody` 整树。

但对长 README，这些优化仍无法避免核心成本集中在 UI 主线程。

### 1.2 卡顿根因

1. **README 是外层 `SliverList` 里的单个巨型 child**
   - `SliverList` 只提供 section 级懒构建，不提供 README 内部块级懒构建；
   - `MarkdownBody` 内部是一个包含全篇块的 `Column`，进入缓存范围后整棵构建、整棵布局；
   - 没有 chunk 级 `RepaintBoundary`，滚动重绘范围大。

2. **Markdown 解析 + Widget 构建同步在 UI isolate**
   - `flutter_markdown_plus` 的 `_MarkdownWidgetState._parseMarkdown()` 在
     `didChangeDependencies` / `didUpdateWidget` 中同步执行：
     `LineSplitter → md.Document.parseLines → MarkdownBuilder.build`，一次性创建全篇块；
   - `_ready` 只是把整篇解析推迟到下一帧，下一帧仍会被整篇解析阻塞；
   - `compute` 只转换 HTML 图片，不处理 Markdown 解析。

3. **`selectable: true` 导致每段一个 `SelectableText.rich`**
   - `flutter_markdown_plus` 在 `selectable: true` 时对每个文本块调用
     `SelectableText.rich`（内部带 EditableText/选区/焦点等状态）；
   - 长文数百上千个文本块会显著膨胀 Widget/Element 树和触摸/选区开销；
   - 长文场景默认全篇可选中性价比极低。

4. **重型代码块同步初始化**
   - 每个 `pre` 块都会立即创建 `AppMarkdownCodeBlock` → `AppCodeView` →
     `CodeLineEditingController` + `re_editor` 只读编辑器 + 高亮/行号状态；
   - 屏幕外代码块也在解析/构建阶段被创建。

5. **图片同步开始加载**
   - `_ReadmeImage` → `AppImage.initState` 直接 `_load()`；
   - 整棵 Markdown 树构建时，屏幕外的 README 图片/SVG 徽章也会并发触发加载、
     SVG 文本修正/编译、解码和 `setState`。

6. **缓存失效与额外 loading 步骤**
   - `_cachedRaw` 未在 `initState` 初始化；首次挂载后 parent rebuild 可能误判 raw 变化，
     清空 `_convertedMarkdown` / `_cachedBody` 并重新 `compute`；
   - 短 README 也被强制走 isolate 转换与 loading 占位帧；
   - 缓存粒度只有“整棵 MarkdownBody”，没有“预处理结果/分块结果”缓存。

7. **`_FadeSlideIn` 包裹超大 README**
   - 对整篇长 README 做 Fade + Slide 动画可能产生大范围 opacity layer/saveLayer，
     在非渐进式渠道整块挂载时增加光栅化成本。

## 2. 优化目标

- 进入含长 README（数十 KB~数百 KB）的详情页时，不再出现数百 ms 的主线程
  解析/构建阻塞；
- README 内部按块懒构建：只构建视口附近 chunk；
- 已构建的 chunk 在页面 rebuild / 滚动返回后不重复解析；
- 短 README 不引入额外 loading 闪烁；
- 保留标题、截图、表格、代码块、图片、链接点击等既有视觉和行为语义；
- 可选中/复制能力按需提供，不默认让全篇变成大量 `SelectableText`。

## 3. 总体方案

```text
原始 README
  │
  ▼  (compute isolate，长文本；短文本同步快路径)
prepareReadmeDocument(raw)
  1. convertHtmlImgsToMarkdown(raw)
  2. 按安全 Markdown 顶层块边界切分 chunks
  ▼
List<String> chunks（例如每块 4~8KB 或 10~20 个块）
  │
  ▼  仅首屏/视口附近 chunk 被构建
ReadmeSliverSection
  ├─ 卡片 header（标题/图标/复制全文/选择文本）
  ├─ SliverList.builder
  │    └─ ReadmeChunkView(chunkText)   ← 只解析这一小段 Markdown
  │         ├─ RepaintBoundary
  │         ├─ MarkdownBody(selectable: false)
  │         ├─ code builder: 小代码块正常 AppMarkdownCodeBlock；
  │         │                 超大代码块先轻量预览，点击展开再创建重型编辑器
  │         └─ image builder: 仅当前可见 chunk 内图片被构建/加载
  └─ 卡片 footer（底部圆角/边框收尾）
```

### 3.1 后台预处理与安全分块

新增 `lib/page/detail/readme_blocks.dart`（纯 Dart、可在 compute isolate 中执行）：

```dart
class ReadmePreparedDocument {
  const ReadmePreparedDocument({
    required this.converted,
    required this.chunks,
  });

  /// convertHtmlImgsToMarkdown 后的完整文本
  final String converted;

  /// 安全分块后的 chunk 原文切片；chunks.join() == converted
  final List<String> chunks;
}

/// compute 兼容顶层函数：HTML 图片转换 + 安全分块
ReadmePreparedDocument prepareReadmeDocument(String raw);

/// 仅分块（便于单测/复用）
List<String> splitReadmeMarkdown(
  String markdown, {
  int targetChars = 6000,
  int maxBlocksPerChunk = 16,
});
```

分块规则：

- 只在顶层 Markdown 块边界切（空行分隔），不切进：
  - fenced code block（``` / ~~~，含未闭合）；缩进代码块；
  - 连续列表（ul/ol/嵌套列表项）；
  - 连续 blockquote；
  - 表格（表头/分隔行/数据行）；
  - HTML 块 / `<details>` / `<summary>` 结构；
- 支持 CRLF / LF；保留原始换行与空白，`chunks.join() == converted`；
- 单个超长块（超长代码块/超大表格）不强行切开，单独成为一个 chunk；
- 空白/空串返回空 chunks；
- 目标大小超限时允许超出单块大小，不破坏语法。

参考：`lib/page/agent/markdown_blocks.dart` 的流式分块规则，但需补齐
README 场景的表格、HTML、CRLF、嵌套列表、段落等情况并补单测。

### 3.2 预处理缓存与短文本快路径

新增 `lib/page/detail/readme_preparation_cache.dart`：

- 进程级有界 LRU 缓存（例如最多 8 份 raw 文档），命中直接复用
  `ReadmePreparedDocument`；
- 同一 raw 的并发 `prepare` 复用同一个 Future（单飞）；
- 短文本同步快路径：`raw.length <= shortThreshold`（例如 16KB）时直接同步调用
  `prepareReadmeDocument`，不走 isolate、不额外占位；
- 长文本走 `compute(prepareReadmeDocument, raw)`；
- 测试可 `clearForTest()` / 查看准备次数计数器。

### 3.3 README 块级 Sliver 渲染

新增/重构 `lib/page/detail/readme_view.dart`，从 `widgets.dart` 抽离 README 相关
渲染代码（`widgets.dart` 保留 export 以免破坏外部 import）：

- `ReadmeSection`：保持原有公开签名（box 版本，主要用于已有测试/独立使用场景）；
- `ReadmeSliverSection`：供详情页 `CustomScrollView.slivers` 使用：

```dart
class ReadmeSliverSection extends StatefulWidget {
  const ReadmeSliverSection({
    super.key,
    required this.info,
    this.onLinkTap,
    this.loading = false,
  });
}
```

- `ReadmeSliverSection` 返回 `SliverMainAxisGroup` + `DecoratedSliver`
  （若 SDK 不支持 `DecoratedSliver`，用等价的分块容器拼接圆角/边框）：
  - 卡片 header：保持原「详细介绍」标题/图标，显示复制全文/选择文本操作；
  - `SliverList.builder` 构建 chunks；
  - 每个 `ReadmeChunkView` 包裹 `RepaintBoundary`，仅解析当前 chunk 的
    `MarkdownBody`；
  - 卡片底部收尾保证圆角连续；
  - `loading: true` 渲染与原 `ReadmeSection(loading: true)` 一致的轻量占位。

#### 交互/选择策略

- 默认 `MarkdownBody(selectable: false)`，消除每段 `SelectableText.rich`；
- header 提供“复制全文”（复制 `converted`）和“选择文本”切换：
  - 点击选择文本后，chunk 用 `selectable: true` 或经验证更轻的方案渲染，
    再次点击退出；默认不开启；
- 添加可访问 tooltip；不破坏现有 SectionCard 视觉。

#### 大代码块延迟重型渲染

- 小/普通代码块（默认阈值内）保持 `AppMarkdownCodeBlock`，既有测试语义不变；
- 超大代码块（例如超过阈值行数/字节数，阈值集中可调）先渲染轻量等宽文本预览 +
  “展开代码（N 行）”按钮，点击后才创建 `AppMarkdownCodeBlock`/`re_editor`；
- 所有 chunk 均懒构建后，屏幕外代码块本身不会再提前实例化。

#### 缓存修复

- `_cachedRaw` 在 `initState` 时由 widget 当前 readme 初始化；
- raw 不变时 parent rebuild / loading 状态变化不重新准备、不重建 chunks；
- 转换/准备带 epoch 保护，旧异步结果不回写新 raw；
- `MarkdownStyleSheet` 按主题缓存复用；所有 chunk 传递同一 styleSheet 实例，
  避免 `MarkdownBody.didUpdateWidget` 因 styleSheet identity 变化重解析；
- 暴露测试计数：`debugReadmeChunkBuildCount`、`resetReadmeDebugCounters()` 等。

### 3.4 详情页接入

`lib/page/detail/view.dart`：

- 将非 README 区（header、AppInfo、downloads、developer/changelog/permissions 等）
  继续放在 `SliverPadding + SliverList`；
- README 区替换为 `SliverPadding(horizontal: AppSpacing.lg, sliver: ReadmeSliverSection(...))`，
  不再作为外层 `SliverList` 的单个 child；
- 长 README 不再包整块 `_FadeSlideIn`（或仅保留 header/占位的小范围淡入）；
- 保持 section 顺序与现有测试约定不变（基础区块 → downloads → readme）；
- 注意：当前工作区 `view.dart` 存在用户未提交的头部 3D 徽章改动，只修改
  README/sliver 装配区域，不得回滚/覆盖其他改动。

### 3.5 性能与回归测试

新增/扩充：

- `test/readme_blocks_test.dart`：分块边界、完整性、`chunks.join()`、fenced code、
  列表、引用、表格、HTML、CRLF、超长单块、空输入；
- `test/readme_preparation_cache_test.dart`：LRU、单飞、短文本快路径、缓存复用；
- `test/detail_readme_section_test.dart` 扩充：短文本无 loading、长文本缓存复用、
  默认非 SelectableText、选择切换、复制全文、大代码块延迟展开；
- `test/detail_readme_sliver_test.dart`：sliver 块懒构建、滚动按需构建、loading/
  内容切换、与详情页 section 顺序兼容；
- `test/readme_long_markdown_performance_test.dart`：合成超长 Markdown，断言首屏
  只构建少量 chunk、滚动后增量构建、parent rebuild 不重新准备/解析。

基准验证（真机 profile + DevTools Timeline）：

- 记录优化前后进入详情页和滚动长 README 的 build/layout/raster 长帧数量；
- 目标：长文滚动帧 build/layout 只与可见 chunk 相关；进入页面无长时间同步
  parse 阻塞；短 README 无 loading 闪烁。

## 4. 分派与文件归属

并行拆分为 5 个子任务，避免文件冲突：

1. **分块与预处理**：`lib/page/detail/readme_blocks.dart`、
   `test/readme_blocks_test.dart`；
2. **README 渲染器（box + sliver）**：`lib/page/detail/readme_view.dart`、
   `lib/page/detail/widgets.dart`（抽离并 export）、对应渲染测试；
3. **详情页 sliver 接入**：`lib/page/detail/view.dart`、
   `test/detail_readme_sliver_test.dart`；
4. **预处理缓存控制器**：`lib/page/detail/readme_preparation_cache.dart`、
   `test/readme_preparation_cache_test.dart`；
5. **长文性能回归测试**：`test/readme_long_markdown_performance_test.dart`；
   待 1-4 接口落地后统一跑通。

通知/依赖接口以各子任务提示词中的契约为准。所有子任务不改版本号、不提交 git、
不改与任务无关的用户未提交改动。

## 5. 风险与兜底

- 分块边界若误判会改变 Markdown 渲染结果（例如表格/列表被截断）：通过完整
  原文拼接断言 + 关键语法单测 + 现有 `detail_readme_section_test` 回归覆盖；
- `SliverMainAxisGroup` / `DecoratedSliver` API 版本兼容：先确认当前 Flutter
  3.50 可用，必要时以分块容器样式拼接实现同等视觉；
- 选择文本体验：默认关闭后通过 header 按钮显式开启；若需要长按选择，可后续
  评估用 `SelectionArea` 替代逐块 `SelectableText`；
- 超大单块（单代码块/单表格）无法安全切分：给出延迟重型代码块渲染和后续
  表格折叠扩展点；
- 性能测试不依赖不稳定 wall-clock 断言，优先用构建计数/懒加载结构断言。
