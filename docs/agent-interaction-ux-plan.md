# AI 助手页交互体验优化方案（P0 / P1）

> 背景：上一轮已完成消息列表 item 缓存、签名 diff、流式 80ms 合并、手势挂起
> 冻结 UI、keyed ListView + findChildIndexCallback、时间轴去 IntrinsicHeight 等
> 基础性能优化。本方案聚焦下一步"感知最强、风险可控"的交互优化，共 7 项。

## 目标与范围

- 保持现有流式生成、确认卡片、A2UI、工具卡片、子 Agent、会话切换与安全审批
  语义不变。
- 所有新增 UI 使用 `Theme.of(context)` 主题令牌、统一底部弹层/动画规范，不硬编码
  颜色/字号；遵守仓库 `AGENTS.md`。
- 不修改 `pubspec.yaml` 版本号，不新增第三方依赖（优先使用 Flutter 内置
  `AnimatedSize` / `AnimatedSwitcher` / `AnimatedRotation` / `AnimatedOpacity`）。

## 详细任务

### P0-1 流式结束时代码块平滑展开

- 问题：流式期间未闭合/流式代码块使用 compact 等宽文本，生成结束时切换为完整
  `AppMarkdownCodeBlock`（顶栏、语言标签、粗 padding、限高），高度可能瞬间跳变。
- 方案：
  - 在 `lib/page/agent/markdown_message.dart` 将代码块渲染包进统一动画容器，
    对 compact ↔ full 切换使用 `AnimatedSize`（约 160–180ms，`Curves.easeOutCubic`，
    `alignment: Alignment.topCenter` + `ClipRect`），避免结束瞬间高度突变。
  - 保持 compact 判定规则不变（`streaming || hasUnclosedCodeBlock(text)`），不改变
    未闭合代码块防暴涨逻辑。
- 验收：
  - 流式未闭合时高度线性增长、无卡片骨架暴涨；
  - 生成结束切换完整代码卡片时存在连续高度过渡，不出现单帧跳变/溢出；
  - 代码复制/语言标签/只读高亮能力保持不变。

### P0-2 上翻阅读时的"正在回复 / 有新内容"状态提示

- 问题：用户在历史中间挂起流式 UI 后，只看到"回到底部"按钮，不知道 AI 是否仍在
  回复、是否有新内容积攒。
- 方案：
  - `AgentNotifier` 增加轻量可监听状态（如 `ValueNotifier`/派生状态），区分：
    - 挂起且有流式生成：显示"AI 正在回复…"；
    - 挂起期间有新消息/文本增长且生成已结束/等待查看：显示"有新内容"；
    - 无新内容：保持普通"回到底部"样式。
    - 避免每 chunk 触发整页重建：状态只在布尔/阶段变化时通知。
  - `view.dart` 的回底按钮扩展为带文案/状态点的胶囊或圆形按钮 + 小标签，严格
    使用主题色令牌；点击行为仍为解除挂起 + 回底并展示积攒内容。
- 验收：
  - 上翻挂起期间有新输出时出现"AI 正在回复…"或"有新内容"提示；
  - 点击回底后提示消失、内容完整一次性显示；
  - 流式期间不因状态通知重建输入栏/整页（保持最近性能优化）。

### P0-3 回到底部时保留"跟随"预期与按钮平滑显隐

- 问题：回底按钮显隐和回底跳转需要更平滑，避免按钮闪现或瞬跳。
- 方案：
  - 保留现有显隐滞后阈值（`kReattachTolerance` / `kScrollDragSlop`），按钮容器
    增加 `AnimatedSwitcher`/`AnimatedScale`/`AnimatedOpacity` 平滑出现/消失。
  - `jumpToLatest` 在列表已挂载且距离较远时使用短时长 `animateTo(0)`（约
    180–220ms，`Curves.easeOutCubic`），距离很近（或测试/无客户端）时保留
    `jumpTo(0)` 即时语义；点击后清除挂起/上翻标记，恢复自动跟随。
  - 注意与手势状态机：动画期间用户再次按下应能取消/不抢夺滚动。
- 验收：
  - 按钮出现/消失有平滑过渡，不反复闪烁；
  - 点击回底平滑滚动到最新，随后流式输出恢复自动跟随；
  - 滚动策略既有测试全部通过，新增状态/动画测试。

### P1-4 Markdown 分块稳定渲染（长回复流式优化）

- 问题：流式每个合并窗口都会重新解析整段 Markdown，长回复（多段/列表/表格/
  代码块）有重复解析与高度波动成本。
- 方案：
  - 新增纯函数/辅助模块（建议 `lib/page/agent/markdown_blocks.dart`）把流式文本
    切分为：
    - **已完成稳定块**：在围栏代码块之外、顶层块边界处闭合的段落/列表/表格/代码块；
    - **末尾可变块**：最后仍可能继续增长的文本。
  - `AgentMarkdownMessage` 在流式期间按块缓存已稳定块的渲染结果（text + 样式依赖
    签名），后续 chunk 只重建末尾可变块；非流式/结束后保持原有完整 Markdown 渲染，
    不改变复制/链接/表格/图片/A2UI 行为。
  - 必须保证块拼接后的视觉内容等价，不误切未闭合代码块/表格/引用块/连续列表；
    样式/主题/尺寸变化（`didChangeDependencies`）时清空块缓存。
- 验收：
  - 长文本逐 chunk 流式追加后最终文本完整、无丢字/错位；
  - 稳定块缓存命中（后续 chunk 不重建已完成块 widget/MarkdownBody）；
  - 未闭合代码块、列表、表格、引用块切分正确，有纯函数单测与 widget 回归测试。

### P1-5 思考/工具/子 Agent 卡片展开收起动画

- 问题：思考折叠块、子 Agent 任务卡等瞬时展开会撑高列表，视觉上突兀。
- 方案：
  - 新增可复用折叠展开组件（建议
    `lib/page/agent/widgets/expandable_section.dart`，使用 `AnimatedSize` +
    `ClipRect`，可选 `AnimatedRotation` 箭头），全部使用主题令牌。
  - `AgentReasoningBlock`（`step_text.dart`）展开/收起使用动画；标题栏
    「思考中… / 思考过程」、转圈、手动展开后保持行为不变。
  - `SubAgentTasksCard`（`sub_agent_tasks_card.dart`）任务行区域支持平滑展开/收起
    （例如任务较多时默认展示摘要行并提供"展开全部 n 个任务"；保留整卡点击查看
    详情弹层与子会话跳转语义，不破坏现有测试）。
  - 工具详情继续使用统一 `AppSheet` 底部弹层；连续普通工具调用的折叠摘要由
    P1-6 实现，避免重复。
- 验收：
  - 展开/收起有平滑高度动画，无 RenderFlex 溢出/异常；
  - 思考块、子 Agent 卡片原有文案、点击、跳转、详情弹层行为保持不变。

### P1-6 长会话连续工具调用折叠与快速定位

- 问题：同一回合连续多个工具调用占据大量高度；长会话回看时缺少快速定位。
- 方案：
  - 在 `lib/page/agent/chat_list_view.dart` 的时间轴渲染中，将**连续普通工具调用**
    合并为摘要步骤（例如「执行了 N 个工具 · 最新/失败状态」），点击/点击箭头展开
    查看各工具胶囊；使用 `AnimatedSize` 平滑展开。以下特殊工具**不得折叠**：
    确认卡片（安全审批）、A2UI 渲染卡片、子 Agent 任务卡、配置控件卡片；保留其
    独立展示与审批交互。
  - 工具摘要状态展示：执行中显示 loading/当前工具，全部完成显示完成态，失败
    显示错误图标与数量；单工具调用保持原样不折叠。
  - 长会话快速定位：在 `AgentChatListView` 叠加轻量快捷导航（不改变现有布局：
    右下角"回到底部"仍由 P0-2/P0-3 负责），提供「上一条提问」定位入口：优先
    通过用户消息锚点平滑滚动到当前视口上方的上一条用户提问；目标尚未布局时
    向上翻页定位。按需显隐，不遮挡输入栏/回底按钮。
- 验收：
  - 连续普通工具调用（≥2 或 ≥3，按实现说明固定阈值）默认折叠为摘要，可展开；
  - 确认卡片/A2UI/子 Agent/配置控件永不进入折叠组；
  - 上一条提问可平滑定位，历史回看可用；列表 key 缓存与 findChildIndexCallback
    复用逻辑保持正确。

### P1-7 流式期间输入草稿与选中态保护

- 问题：用户边看流式回复边编辑输入草稿，或长按选择历史文本时，不应因流式刷新
  丢失焦点/文本或被自动恢复打断。
- 方案：
  - 确保 `view.dart` 输入区在流式 chunk / `isGenerating` 变化时保持同一
    `TextEditingController`、`FocusNode` 与草稿内容，不因消息更新清空/失焦；
    生成中继续允许编辑下一轮草稿（发送按钮仍为停止按钮，不得误发送）。
  - 在 `logic.dart` 手势状态机补充**长按/选择保护**：手指按下即挂起 UI；若按住
    时间较长且未滑动（长按选择文本/触发选择菜单），松手后短暂保持挂起（定时器，
    约 1–1.5s，期间 UI 不更新不跳动，下一次按下/滑动/回底/按钮操作可取消并恢复），
    普通点按仍立即恢复，保持现有滚动测试语义。
  - 挂起保护定时器在 `dispose` / 用户重新交互 / 发送消息时正确取消，避免写已
    销毁状态或 UI 永久冻结。
- 验收：
  - 生成期间输入框草稿和焦点保持；
  - 长按后松手不会立刻恢复流式重排打断选择菜单，随后自动或点击恢复；
  - 点按立即恢复、滚动/回底状态机既有测试全部通过。

## 并发子 Agent 拆分（按文件所有权隔离，避免写冲突）

> 4 个子 Agent 并发执行，各自仅修改自己的文件白名单；如需跨文件能力先在
> 自己的文件中提供，不得编辑他人文件。完成后由主 Agent 统一审查、跑门禁、
> 修复集成问题并提交。

| 子 Agent | 负责项 | 独占文件 |
| --- | --- | --- |
| A · Markdown | P0-1、P1-4 | `lib/page/agent/markdown_message.dart`、新增 `lib/page/agent/markdown_blocks.dart`、`test/agent_markdown_stream_test.dart`、新增 `test/agent_markdown_blocks_test.dart` |
| B · 滚动/输入 | P0-2、P0-3、P1-7 | `lib/page/agent/logic.dart`、`lib/page/agent/view.dart`、新增 `lib/page/agent/widgets/scroll_to_bottom_button.dart`、`test/agent_scroll_policy_test.dart`、新增 `test/agent_scroll_ux_test.dart` |
| C · 卡片动画 | P1-5 | `lib/page/agent/step_text.dart`、`lib/page/agent/sub_agent_tasks_card.dart`、新增 `lib/page/agent/widgets/expandable_section.dart`、`test/agent_step_text_test.dart`、新增 `test/agent_subagent_card_animation_test.dart` |
| D · 时间轴/定位 | P1-6 | `lib/page/agent/chat_list_view.dart`、新增 `lib/page/agent/widgets/quick_jump_bar.dart`（可选）、`test/agent_chat_list_view_test.dart`、新增 `test/agent_tool_collapse_test.dart` |

接口约定：
- 不改动现有公开构造参数含义；新增参数必须可选带默认值。
- `AgentChatListView` 保持 `AgentSurface` / `SubAgentSessionPage` 既有调用兼容。
- 子 Agent 修改后至少运行自身定向测试/`dart analyze` 相关文件；若受其他并发
  编辑造成瞬时编译错误，记录后由主 Agent 统一修复验证。

## 最终验证门禁

1. 定向测试：
   - `test/agent_markdown_stream_test.dart`、`test/agent_markdown_blocks_test.dart`
   - `test/agent_scroll_policy_test.dart`、`test/agent_scroll_ux_test.dart`
   - `test/agent_step_text_test.dart`、`test/agent_subagent_card_animation_test.dart`
   - `test/agent_chat_list_view_test.dart`、`test/agent_tool_collapse_test.dart`
   - `test/agent_surface_test.dart`、`test/agent_delegate_tasks_test.dart`
   - `test/agent_send_stop_button_test.dart`、`test/agent_keyboard_inset_test.dart`
2. 静态分析基线门禁：
   `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh --baseline docs/qa-baseline.json`
    要求 `new findings: 0`。
3. 全量测试门禁：
   `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/run_flutter_tests.sh gate --no-pub`
4. 按需构建 release APK（改动仅 Dart UI，如果用户需要再构建）。
