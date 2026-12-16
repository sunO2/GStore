# 请求调试页 UI 与性能优化实施计划

> 基线：请求级 HTTPDNS 配置（域名 → 指定 IPv4 / IPv6）已实现并验证；本计划
> 落地前一轮评审中提出的 UI / 性能优化项。多个 Agent 按文件所有权并行实施。

## 0. 目标与约束

### 目标

- **UI**：网络选项状态可见、编辑器保存/未保存状态清晰、减少头部拥挤、提升
  KV / 历史 / 响应 / 环境 / 规则页的可发现性与窄屏适配。
- **性能**：输入不再触发整页重建；响应 JSON 树虚拟化并缓存派生结果；集合树
  懒加载；KV 重复键检测降为 O(n)；搜索输入防抖；规则开关不再整表闪烁。

### 硬性约束（所有 Agent 必须遵守）

- 遵守根目录 `AGENTS.md` 与 `theme-usage-guide.md`：
  - 颜色 / 字号一律使用 `Theme.of(context)` / 主题令牌，禁止硬编码颜色/字号；
  - 弹层只用统一底部弹层（`AppSheet` / `AppDialogs` / `AppSheetScaffold`），
    禁止 `showDialog` + `AlertDialog` / `Get.defaultDialog` / 手写
    `showModalBottomSheet`；
  - loading 用 `AppLoading`；彩色字体图标用 `ColoredAliIcon`；Snackbar 用
    `AppDialogs.showSuccess/showError`；日志用 `debugPrint`。
- 不修改 `pubspec.yaml` / `pubspec.lock` / 版本号；不触碰 `test/live_refresh_test.dart`。
- 保留已实现的 HTTPDNS 配置代码与测试；不要回退其他 Agent 的改动。
- 不运行 `dart format`（本机默认 formatter 版本与仓库风格不一致，会产生大量
  无关 diff）；按现有文件风格手工保持缩进与换行。
- 不修改不属于自己任务的文件；不修改共享测试文件（见各自任务的文件所有权）。
- 现有测试键（`Key`）与行为语义尽量保持不变，新增交互需补测试。
- 验证工具使用仓库匹配的 Flutter 3.50.1：
  - `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH`
  - 测试：`flutter test --no-pub <files>`
  - 分析：`dart analyze <dirs/files>` 或 `bash scripts/ci/dart_analyze_baseline.sh`

## 1. 并行任务拆分与文件所有权

| Task | Agent | 负责文件（仅这些文件允许修改） | 目标摘要 |
|---|---|---|---|
| T1 | editor | `lib/page/request_debug/request_editor_page.dart`、`request_editor_sheets.dart`、`request_editor_helpers.dart`、`test/request_debug_editor_test.dart` | 编辑器局部重建、网络选项状态徽标、未保存/保存入口、发送中反馈 |
| T2 | response | `lib/page/request_debug/response_viewer.dart`、`test/request_debug_response_test.dart`、`test/request_debug_save_body_test.dart` | 响应查看器头部整理、JSON 树虚拟化与派生结果缓存 |
| T3 | collections | `lib/page/request_debug/collection_section.dart`、`debug_kv_editor.dart`、`cookie_manager_sheet.dart`、`search_sort_bar.dart`、`test/request_debug_kv_editor_test.dart`、`test/request_debug_search_test.dart`、`test/request_debug_cookie_test.dart` | 集合树懒加载、KV 重复检测 O(n)、搜索防抖、Cookie 列表优化 |
| T4 | sections | `lib/page/request_debug/rules_section.dart`、`environment_section.dart`、`request_debug_page.dart`、`test/request_debug_rules_test.dart`、`test/request_debug_page_test.dart`、`test/request_debug_prefill_test.dart` | 规则乐观更新/加载态、环境编辑窄屏适配/复制、工作台头部紧凑化 |
| T5 | history | `lib/page/request_debug/history_section.dart`、`response_diff_view.dart`、`test/request_debug_history_test.dart`、`test/request_debug_history_response_test.dart`、`test/request_debug_response_diff_test.dart` | 历史重发完整还原（认证/Cookie/Body/网络选项）与 loading 态、响应 diff 工具栏/复制/跳转 |

> 共享测试文件（如 `test/request_debug_editor_test.dart`、`save_failure_test.dart`）
> 只由对应所有权 Agent 修改；其他 Agent 如需验证只读运行，不要编辑。

## 2. 各任务验收标准

### T1 编辑器（editor）

- [x] `request_editor_page.dart`：
  - `_dirty` 仅从 `false → true` 时触发一次 `setState`，连续击键不再整页重建；
  - URL 环境预览通过 `ValueListenableBuilder<TextEditingValue>(_url)` 局部刷新；
  - AppBar 标题旁展示「未保存」状态，并提供可达的保存图标按钮（有固定 Key）；
  - 在 URL / 环境预览附近展示当前非默认网络选项摘要（HTTPDNS 条数、跳过 TLS
    危险提示、非默认超时、不跟随重定向、不使用 Cookie jar），窄屏可换行；
  - 发送中底部发送按钮文案/状态明确（如「发送中」），不重复触发 `_send`。
- [x] `request_editor_sheets.dart`：保持网络选项与 HTTPDNS 现有 Key / 校验语义；
  可补充紧凑排版或说明文案优化，但不得回归 HTTPDNS 测试。
- [x] `test/request_debug_editor_test.dart` 增加或更新测试覆盖：
  未保存标记、保存入口、网络选项摘要、HTTPDNS 仍正常。
- [x] 运行 `flutter test --no-pub test/request_debug_editor_test.dart test/request_debug_body_editor_test.dart` 全通过。

### T2 响应查看器（response）

- [x] `_ResponseBodyPane` 缓存美化后的文本、搜索源文本、JSON 折叠区间等派生
  结果（按 `rawText/bodyKind/format/forceRaw` 失效），build 内不再重复
  `tryPrettyJson` / `jsonFoldRegions`。
- [x] JSON 高亮/折叠树改为虚拟化逐行渲染（`ListView.builder` 等），保留现有
  `-tree` / `-gutter` / `-json` / `-num-$i` / `-collapse-$i` / `-text` 测试键与
  搜索、折叠、横向滚动行为；大 JSON 不再一次性构建全部行组件 / spans。
- [x] 头部布局优化：窄屏不拥挤；「格式化 / 原始」保留现有 Key，可移到 Body
  工具区或缩为紧凑控件；二进制占位卡提供复制/保存入口（如已有接口）。
- [x] 运行 `flutter test --no-pub test/request_debug_response_test.dart test/request_debug_save_body_test.dart test/request_debug_save_failure_test.dart` 全通过。

### T3 集合 / KV / Cookie / 搜索（collections）

- [x] `debug_kv_editor.dart`：重复键检测预先统计 `Map<String,int>`，避免每行
  嵌套遍历 O(n²)；显示与测试键保持不变。
- [x] `collection_section.dart`：普通浏览态集合树使用懒加载列表 / 扁平可见行
  （`ListView.builder` / `SliverList`）代替递归 `Column` 全量构建；保留文件夹
  展开/折叠、搜索/排序、排序模式拖拽、跨文件夹拖拽与所有现有 Key。已折叠 /
  未展开子树不构建。排序模式必要时保留原可拖拽实现，但普通态必须懒加载。
- [x] `search_sort_bar.dart` 与各相关搜索：
  - 搜索输入做短防抖（约 120–180ms，可处理清空立即生效）；
  - 保持 `onChanged` 兼容，测试如依赖即时过滤需同步调整到防抖后的语义；
  - 避免无谓重建（可缓存常用样式/密钥）。
- [x] `cookie_manager_sheet.dart`：Cookie 列表避免大列表全量 `Column` 构建，
  尽量改为有界懒加载；保留现有 `cookie-manager-*` Key 与清除/打码/新增语义。
- [x] 运行 `flutter test --no-pub test/request_debug_kv_editor_test.dart test/request_debug_search_test.dart test/request_debug_cookie_test.dart test/request_debug_editor_test.dart`；注意不要编辑 `request_debug_editor_test.dart`，若因集合懒加载导致其失败，先修正实现兼容测试并报告。

### T4 规则 / 环境 / 工作台（sections）

- [x] `request_debug_page.dart`：
  - 顶部 4 分区切换区域更紧凑（减少纵向占用），保持 `request-debug-segment-*`
    等 Key 与切换行为；
  - 保持集合分区导航头动作逻辑与加载态不变。
- [x] `rules_section.dart`：
  - 快捷开关 / 保存 / 删除成功后直接用返回模型更新本地 `_rules`（乐观/局部），
    不再每次重新全量 `_loadRules(silent: true)` 造成闪烁；失败保持原状态并提示；
  - 刷新按钮仍走完整加载；保留现有规则测试 Key 与说明文案语义；
  - 规则头部可适度紧凑化（不删除测试要求的 Key/文案）。
- [x] `environment_section.dart`：
  - 环境编辑弹层变量行在窄屏下自适应（`LayoutBuilder` 等），避免键/值/按钮
    挤压溢出；保留 `request-debug-env-*` Key；
  - 增加复制环境操作（经门面/store 复制的安全实现，沿用统一菜单与确认语义）；
  - 不改变密钥标记与安全存储语义。
- [x] 运行 `flutter test --no-pub test/request_debug_rules_test.dart test/request_debug_page_test.dart test/request_debug_prefill_test.dart test/request_debug_save_failure_test.dart` 全通过（save_failure 只读验证，不编辑）。

### T5 历史 / Diff（history）

- [x] `history_section.dart` 重发完整还原请求：
  - 应用有效认证（`effectiveAuthForRequest` + `applyAuth`）；
  - 合并请求 Cookie（`requestEditorCookieHeader` / `withRequestEditorCookieHeader`）；
  - 按 `bodyKind` 编码请求体（JSON/text/form/binary/multipart 可复用 core
    `body_encoder` 逻辑；无 encoding 时保持原 `body` 路径）；
  - 透传网络选项（已含 `httpDns` / timeout / followRedirects / useCookies / skipTlsVerify）；
  - 修复历史重发丢 auth/cookie/bodyKind 的功能缺陷。
- [x] 历史重发增加逐条进行中状态（busy 集合、按钮/菜单重复触发保护、loading
  使用统一组件），完成后仍只追加一条历史；错误/成功提示保持统一入口。
- [x] 历史列表 UI 优化：状态码徽章/错误高亮更清晰（保持现有 Key 和文案查找兼容）。
- [x] `response_diff_view.dart`：增加顶部摘要栏（新增/删除行数）、复制 diff
  按钮（Clipboard + `AppDialogs.showSuccess`）、可选上一个/下一个差异跳转；
  保留 `response-diff-list` / `response-diff-{kind}-{index}` / `response-diff-empty` Key。
- [x] 运行 `flutter test --no-pub test/request_debug_history_test.dart test/request_debug_history_response_test.dart test/request_debug_response_diff_test.dart test/request_debug_save_failure_test.dart` 全通过（save_failure 只读验证，不编辑）。

## 3. 并行执行与集成

1. 同时启动 5 个 Agent，各自只修改上表归属文件。
2. 每个 Agent 自行运行自己负责的测试与局部 `dart analyze`。
3. 全部完成后主 Agent 统一：
   - 检查 `git diff` 是否有超范围改动 / 冲突 / 硬编码样式；
   - 运行 `PATH=... bash scripts/ci/dart_analyze_baseline.sh`；
   - 运行全部非隔离 `request_debug*` 测试 + 新增 HTTPDNS 网络测试；
   - 如发现问题按所有权直接修复后重新验证。

## 4. 暂不在本轮实施（需单独评估）

- 将 1900+ 行 `request_editor_page.dart` / `response_viewer.dart` 大规模拆分文件
  （高风险，先通过局部重建与组件拆分降低复杂度）。
- store 落盘 debounce / isolate 化：`RequestDebugStore.save()` 已有单飞合并
  语义，进一步异步化需评估 atomic rename、密钥编码与测试 fake-async 兼容性。
- 新依赖 / 版本升级 / `material_ui` import 全仓迁移（按 AGENTS.md 另行排期）。
