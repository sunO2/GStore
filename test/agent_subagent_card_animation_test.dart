// 子 Agent 任务卡片展开/收起动画回归测试。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/page/agent/sub_agent_tasks_card.dart';
import 'package:gstore/page/agent/widgets/expandable_section.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpCard(
    WidgetTester tester,
    AgentMessage message, {
    void Function(BuildContext context, String sessionId, bool live)?
    onOpenSession,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SubAgentTasksCard(
              message: message,
              onOpenSession: onOpenSession,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  AgentMessage toolMessage({
    AgentToolStatus status = AgentToolStatus.done,
    Object? tasks,
    String? toolResult,
  }) {
    return AgentMessage(
      isUser: false,
      text: '',
      isToolResult: true,
      toolType: AgentToolType.subagent,
      toolName: 'delegateTasks',
      toolStatus: status,
      toolArgs: {'tasks': tasks},
      toolResult: toolResult,
    );
  }

  List<Map<String, String>> buildTasks(int count) => [
    for (var i = 1; i <= count; i++)
      {'agent': 'researcher', 'name': 'task$i', 'task': '第 $i 个子任务'},
  ];

  String buildResult(int count) => [
    '[子 Agent] $count 个任务，成功 $count，失败 0',
    for (var i = 1; i <= count; i++) '- researcher / task$i: ok',
  ].join('\n');

  const twoTasks = [
    {'agent': 'researcher', 'name': 'sources', 'task': '查一下 Genkit 文档里工具调用的写法'},
    {
      'agent': 'app_analyst',
      'name': 'compare',
      'task': '对比 F-Droid 与 Play 上的版本差异',
    },
  ];

  testWidgets('少量任务（2 个）完整显示且不出现展开按钮', (tester) async {
    final message = toolMessage(tasks: twoTasks);
    await pumpCard(tester, message);

    expect(find.text('researcher / sources'), findsOneWidget);
    expect(find.text('app_analyst / compare'), findsOneWidget);
    expect(find.textContaining('展开全部'), findsNothing);
    expect(find.text('收起'), findsNothing);
    expect(find.byType(ExpandableSection), findsNothing);
  });

  testWidgets('超过 3 个任务默认折叠，展开/收起高度平滑动画', (tester) async {
    final message = toolMessage(
      tasks: buildTasks(5),
      toolResult: buildResult(5),
    );
    await pumpCard(tester, message);

    final card = find.byKey(SubAgentTasksCard.cardKey(message.id));
    expect(find.text('researcher / task3'), findsOneWidget);
    expect(find.text('researcher / task4'), findsNothing);
    expect(find.text('researcher / task5'), findsNothing);
    expect(find.text('展开全部（5 个）'), findsOneWidget);

    final section = find.byType(ExpandableSection);
    expect(section, findsOneWidget);
    expect(
      find.descendant(of: section, matching: find.byType(AnimatedSize)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: section, matching: find.byType(ClipRect)),
      findsOneWidget,
    );
    final collapsedCardHeight = tester.getSize(card).height;

    await tester.tap(find.text('展开全部（5 个）'));
    await tester.pump();
    // 展开按钮的点击不应误触整卡详情弹层。
    expect(find.byType(SelectableText), findsNothing);
    expect(find.text('researcher / task4'), findsOneWidget);
    expect(find.text('researcher / task5'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 40));
    final expandingCardHeight = tester.getSize(card).height;
    expect(expandingCardHeight, greaterThan(collapsedCardHeight));

    await tester.pumpAndSettle();
    final expandedCardHeight = tester.getSize(card).height;
    expect(expandedCardHeight, greaterThan(expandingCardHeight));

    await tester.tap(find.text('收起'));
    await tester.pump();
    expect(find.text('researcher / task4'), findsNothing);
    await tester.pump(const Duration(milliseconds: 40));
    final collapsingCardHeight = tester.getSize(card).height;
    expect(collapsingCardHeight, lessThan(expandedCardHeight));

    await tester.pumpAndSettle();
    expect(tester.getSize(card).height, collapsedCardHeight);
    expect(find.text('展开全部（5 个）'), findsOneWidget);
  });

  testWidgets('展开后的任务行仍可点击进入对应子会话', (tester) async {
    final tasks = buildTasks(5);
    final message = toolMessage(
      tasks: tasks,
      toolResult:
          '${buildResult(5)}\n\n[子 Agent 会话]\n'
          '#0: ses0\n#1: ses1\n#2: ses2\n#3: ses3\n#4: ses4',
    );
    String? opened;
    bool? live;
    await pumpCard(
      tester,
      message,
      onOpenSession: (_, sessionId, isLive) {
        opened = sessionId;
        live = isLive;
      },
    );

    await tester.tap(find.text('展开全部（5 个）'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('researcher / task5'));
    await tester.pump();

    expect(opened, 'ses4');
    expect(live, isFalse);
    // 任务行点击只进子会话，不打开详情弹层。
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets('整卡点击打开详情与运行中/失败状态文案保持', (tester) async {
    final failed = toolMessage(
      tasks: twoTasks,
      toolResult:
          '[子 Agent] 2 个任务，成功 1，失败 1\n'
          '- researcher / sources: ok\n'
          '- app_analyst / compare: 失败：超时',
    );
    await pumpCard(tester, failed);

    expect(find.text('失败'), findsWidgets);
    expect(find.text('失败：超时'), findsOneWidget);

    await tester.tap(find.byKey(SubAgentTasksCard.cardKey(failed.id)));
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.textContaining('失败：超时'), findsWidgets);

    final running = toolMessage(
      status: AgentToolStatus.running,
      tasks: twoTasks,
    );
    await pumpCard(tester, running);
    expect(find.text('执行中'), findsOneWidget);
    expect(find.text('运行中'), findsNWidgets(2));
  });
}
