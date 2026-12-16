# AppSheetScaffold v2 三段式脚手架迁移说明

## 核心变更（已由主 Agent 完成）

`lib/core/design/app_sheet.dart` 的 `AppSheetScaffold` 已升级为真正三段式脚手架：

```text
外层弹层（顶部圆角 ClipRRect + Material color=scheme.sheetSurface）
├─ handle（可选）
├─ Header 区域（标题/副标题/icon/headerTrailing 或自定义 header）
├─ Content 区域（默认独立圆角卡片）
│   ├─ contentMargin: 默认 EdgeInsets.symmetric(horizontal: AppSpacing.sm) (8)
│   ├─ ClipRRect: 默认 BorderRadius.all(Radius.circular(AppRadius.lg)) (16)
│   ├─ Material: 默认 scheme.sheetContentSurface（浅主题色卡片）
│   └─ contentPadding: 默认 AppSpacing.allMD (12)
│        => 内容距弹层左右边缘 = 8 + 12 = 20，与标题/操作区 XL 对齐
└─ Footer 区域（actions Wrap 或自定义 footer）
```

新增可选参数：
- `header` / `headerPadding`：自定义整个 Header 区域（优先于 title 等）
- `footer` / `actionsPadding`：自定义 Footer 区域（优先于 actions）
- `contentMargin`：卡片外边距，默认水平 8；传 `EdgeInsets.zero` 可贴弹层边缘
- `contentPadding`：卡片内部 padding，默认 all 12；传 `EdgeInsets.zero` 由内容自行管理
- `contentBackgroundColor`：默认 `scheme.sheetContentSurface`；传 transparent 可仅保留裁切
- `contentBorderRadius`：默认 `AppSheetScaffold.defaultContentBorderRadius` (allLG)
- `contentCard`：默认 `true`；为 `false` 时不套内容卡片（无外边距/背景/内容圆角），用于全宽复杂面板

颜色扩展（`lib/core/design/app_colors.dart`）：
- `scheme.sheetSurface`：外层弹层（header/拖拽条/footer）底色
- `scheme.sheetContentSurface`：内容卡片浅主题色底
- `scheme.dialogSurface`：兼容别名，等同于 `sheetContentSurface`

## 调用方迁移准则

1. **普通表单/确认框/Column/TextField**：直接使用默认卡片，不要额外传 `contentPadding`；默认 8+12=20 与现有 20px 对齐测试一致。
2. **当前 `contentPadding: EdgeInsets.zero` 的调用点**：
   - 若内容里的行已经是 `ListTile(contentPadding: EdgeInsets.zero)`，应移除 scaffold 的 `EdgeInsets.zero`，让默认卡片 padding 生效（否则只剩 8px 外边距，且测试/视觉对齐会变）。
   - 若内容自带外层 Padding（如 `Padding(allLG)` / `ListView(padding: horizontalXL)`），优先移除内部重复水平 padding；若结构复杂（固定头部+独立滚动列表），可考虑 `contentCard: false` 保持原全宽布局。
   - 若内容需要贴卡片边缘（自定义面板/全宽列表），保留 `contentPadding: EdgeInsets.zero`，必要时同时 `contentMargin: EdgeInsets.zero`。
3. **全宽/自带背景的复杂面板**（如 `WebMorePanel`、`WebPageChatSheet`/`AgentSurface`、部分自定义完整面板）：设置 `contentCard: false`，避免卡片叠卡片/圆角冲突。
   - `_WebMorePanel` 的圆角遮罩色需从 `dialogSurface` 改为 `scheme.sheetSurface`（外层背景色），保持遮罩与弹层外底色一致。
4. **自定义 Header/Footer**：只有需要完全替换默认区域时才传 `header`/`footer`，常规标题/右侧按钮继续用 `title`/`subtitle`/`icon`/`headerTrailing`。
5. **避免双重 padding**：卡片背景内的内容不要再套与骨架默认相同的外层水平 padding；ListTile 默认内部 padding 16 与默认卡片 padding 12 叠加会过宽，需按上面规则处理（通常把 ListTile `contentPadding` 设为 0 或让卡片不套 padding）。
6. **不要**修改 `lib/core/design/app_sheet.dart`、`app_colors.dart`、`test/app_sheet_test.dart`（主 Agent 所有）。只 dart format 自己编辑的文件，不要格式化整个目录；不要 git commit/push。
