// 子 Agent 任务卡片：任务列表 / 状态对齐 / 折叠 / 容错 / 详情弹层。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/page/agent/chat_list_view.dart';
import 'package:gstore/page/agent/sub_agent_tasks_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpCard(
    WidgetTester tester,
    AgentMessage message, {
    void Function(BuildContext context, String sessionId, bool live)?
        onOpenSession,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SubAgentTasksCard(
            message: message,
            onOpenSession: onOpenSession,
          ),
        ),
      ),
    ));
    // 运行中的任务行含持续旋转的 loading，不能 pumpAndSettle。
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

  const twoTasks = [
    {
      'agent': 'researcher',
      'name': 'sources',
      'task': '查一下 Genkit 文档里工具调用的写法',
    },
    {
      'agent': 'app_analyst',
      'name': 'compare',
      'task': '对比 F-Droid 与 Play 上的版本差异',
    },
  ];

  testWidgets('运行中显示任务名、agent/name 与执行中状态', (tester) async {
    await pumpCard(
      tester,
      toolMessage(status: AgentToolStatus.running, tasks: twoTasks),
    );

    expect(find.text('子 Agent'), findsOneWidget);
    expect(find.text('2 个任务'), findsOneWidget);
    expect(find.text('执行中'), findsOneWidget);
    expect(find.text('researcher / sources'), findsOneWidget);
    expect(find.text('app_analyst / compare'), findsOneWidget);
    expect(find.textContaining('Genkit 文档'), findsOneWidget);
    expect(find.text('运行中'), findsNWidgets(2));
  });

  testWidgets('完成后按结果行区分成功与失败任务', (tester) async {
    await pumpCard(
      tester,
      toolMessage(
        tasks: twoTasks,
        toolResult: '[子 Agent] 2 个任务，成功 1，失败 1\n'
            '- researcher / sources: ok\n'
            '- app_analyst / compare: 失败：超时',
      ),
    );

    expect(find.text('完成'), findsWidgets); // 头部整体状态 + 成功任务行
    expect(find.text('失败'), findsWidgets); // 头部整体状态 + 失败任务行
    expect(find.text('ok'), findsOneWidget);
    expect(find.text('失败：超时'), findsOneWidget);
    expect(find.text('运行中'), findsNothing);
  });

  testWidgets('超过 3 个任务默认折叠，展开后显示全部', (tester) async {
    final tasks = [
      for (var i = 1; i <= 5; i++)
        {
          'agent': 'researcher',
          'name': 'task$i',
          'task': '第 $i 个子任务',
        },
    ];
    await pumpCard(tester, toolMessage(tasks: tasks));

    expect(find.text('5 个任务'), findsOneWidget);
    expect(find.text('researcher / task3'), findsOneWidget);
    expect(find.text('researcher / task4'), findsNothing);
    expect(find.text('展开全部（5 个）'), findsOneWidget);

    await tester.tap(find.text('展开全部（5 个）'));
    await tester.pump();

    expect(find.text('researcher / task4'), findsOneWidget);
    expect(find.text('researcher / task5'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('tasks 缺失/损坏/类型不符时不崩溃', (tester) async {
    await pumpCard(tester, toolMessage(tasks: null));
    expect(find.text('没有可显示的子任务'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await pumpCard(tester, toolMessage(tasks: 'not-json'));
    expect(find.text('0 个任务'), findsOneWidget);
    expect(find.text('没有可显示的子任务'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await pumpCard(
      tester,
      toolMessage(tasks: [1, 'x', <String, Object?>{}]),
    );
    expect(find.text('0 个任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tasks 为 JSON 字符串时也能解析', (tester) async {
    await pumpCard(
      tester,
      toolMessage(
        tasks: '[{"agent":"researcher","name":"sources","task":"查接口结构"}]',
      ),
    );

    expect(find.text('1 个任务'), findsOneWidget);
    expect(find.text('researcher / sources'), findsOneWidget);
    expect(find.text('查接口结构'), findsOneWidget);
  });

  testWidgets('结果行与任务对不上时显示原始结果摘要', (tester) async {
    await pumpCard(
      tester,
      toolMessage(
        tasks: twoTasks,
        toolResult: '[子 Agent] 1 个任务，成功 1，失败 0\n'
            '- researcher: 单独返回的结果',
      ),
    );

    // app_analyst / compare 找不到对应结果行 → 用原始结果摘要兜底。
    expect(find.text('app_analyst / compare'), findsOneWidget);
    expect(find.text('未返回'), findsOneWidget);
    expect(find.text('researcher: 单独返回的结果'), findsWidgets);
  });

  testWidgets('点击卡片打开统一弹层展示完整结果', (tester) async {
    final message = toolMessage(
      tasks: twoTasks,
      toolResult: '[子 Agent] 2 个任务，成功 2，失败 0\n'
          '- researcher / sources: 完整结果正文\n'
          '- app_analyst / compare: 对比结论',
    );
    await pumpCard(tester, message);

    await tester.tap(find.byKey(SubAgentTasksCard.cardKey(message.id)));
    await tester.pumpAndSettle();

    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.textContaining('完整结果正文'), findsWidgets);
  });

  testWidgets('有子会话索引时任务行点击进入对应会话', (tester) async {
    final message = toolMessage(
      tasks: twoTasks,
      toolResult: '[子 Agent] 2 个任务，成功 2，失败 0\n'
          '- researcher / sources: ok\n'
          '- app_analyst / compare: done\n'
          '\n'
          '[子 Agent 会话]\n'
          '#0: ses_researcher\n'
          '#1: ses_app',
    );
    String? opened;
    await pumpCard(
      tester,
      message,
      onOpenSession: (_, sessionId, live) => opened = sessionId,
    );

    expect(find.byTooltip('查看子 Agent 对话'), findsNWidgets(2));

    await tester.tap(find.text('researcher / sources'));
    await tester.pump();

    expect(opened, 'ses_researcher');
    // 任务行点击不应再弹出原始结果弹层。
    expect(find.byType(SelectableText), findsNothing);
  });

  testWidgets('运行中即可显示会话入口并以 live 模式打开', (tester) async {
    final message = toolMessage(
      status: AgentToolStatus.running,
      tasks: twoTasks,
    );
    message.subAgentSessions = {0: 'ses_live'};
    String? opened;
    bool? openedLive;
    await pumpCard(
      tester,
      message,
      onOpenSession: (_, sessionId, live) {
        opened = sessionId;
        openedLive = live;
      },
    );

    expect(find.text('执行中'), findsOneWidget);
    expect(find.byTooltip('查看子 Agent 对话'), findsOneWidget);

    await tester.tap(find.text('researcher / sources'));
    await tester.pump();

    expect(opened, 'ses_live');
    expect(openedLive, isTrue);
  });

  testWidgets('没有子会话索引时任务行不可进入且不显示入口', (tester) async {
    await pumpCard(
      tester,
      toolMessage(
        tasks: twoTasks,
        toolResult: '[子 Agent] 2 个任务，成功 2，失败 0\n'
            '- researcher / sources: ok\n'
            '- app_analyst / compare: done',
      ),
    );

    expect(find.byTooltip('查看子 Agent 对话'), findsNothing);
  });

  testWidgets('对话列表时间轴内渲染为任务卡片且不报布局错误', (tester) async {
    final tool = toolMessage(
      status: AgentToolStatus.running,
      tasks: twoTasks,
    );
    final notifier = ValueNotifier<List<AgentMessage>>([
      AgentMessage(isUser: true, text: '帮我对比调研一下', turnId: 'turn-1'),
      tool,
    ]);
    final scroll = ScrollController();
    addTearDown(() {
      notifier.dispose();
      scroll.dispose();
    });

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AgentChatListView(
          messages: notifier,
          scrollController: scroll,
          isGenerating: true,
          hasMoreHistory: false,
        ),
      ),
    ));
    await tester.pump();

    expect(find.byType(SubAgentTasksCard), findsOneWidget);
    expect(find.text('researcher / sources'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
