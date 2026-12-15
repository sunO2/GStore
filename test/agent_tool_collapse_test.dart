import 'dart:io';

import 'package:a2ui_agent/a2ui_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/a2ui_inline.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/design/app_loading.dart';
import 'package:gstore/page/agent/a2ui_inline_card.dart';
import 'package:gstore/page/agent/a2ui_tool_card.dart';
import 'package:gstore/page/agent/chat_list_view.dart';
import 'package:gstore/page/agent/sub_agent_tasks_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpList(
    WidgetTester tester,
    List<AgentMessage> messages, {
    bool settle = true,
  }) async {
    final controller = ScrollController();
    final notifier = ValueNotifier<List<AgentMessage>>(messages);
    addTearDown(controller.dispose);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: notifier,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  group('连续普通工具调用折叠', () {
    testWidgets('≥3 个连续普通工具默认折叠为摘要，可点击展开/收起', (tester) async {
      await pumpList(tester, [
        _userMsg('u1', '找并下载安装应用', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
        _toolMsg('t2', AgentToolType.download, seq: 3),
        _toolMsg('t3', AgentToolType.install, seq: 4),
      ]);

      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.textContaining('已完成'), findsOneWidget);
      expect(find.text('搜索应用'), findsNothing);
      expect(find.text('下载应用'), findsNothing);
      expect(find.text('安装应用'), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('agent-tool-group-summary-t1')),
      );
      await tester.pumpAndSettle();

      expect(find.text('搜索应用'), findsOneWidget);
      expect(find.text('下载应用'), findsOneWidget);
      expect(find.text('安装应用'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('agent-tool-group-summary-t1')),
      );
      await tester.pumpAndSettle();

      expect(find.text('搜索应用'), findsNothing);
      expect(find.text('下载应用'), findsNothing);
      expect(find.text('安装应用'), findsNothing);
    });

    testWidgets('单个/两个普通工具保持原样不折叠', (tester) async {
      await pumpList(tester, [
        _userMsg('u1', '帮我找应用', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
      ]);

      expect(find.textContaining('执行了'), findsNothing);
      expect(find.text('搜索应用'), findsOneWidget);

      await pumpList(tester, [
        _userMsg('u1', '帮我找并下载应用', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
        _toolMsg('t2', AgentToolType.download, seq: 3),
      ]);

      expect(find.textContaining('执行了'), findsNothing);
      expect(find.text('搜索应用'), findsOneWidget);
      expect(find.text('下载应用'), findsOneWidget);
    });

    testWidgets('运行中显示 loading 与当前工具，失败显示错误图标/数量', (tester) async {
      await pumpList(tester, [
        _userMsg('u1', '并行执行', seq: 1),
        _toolMsg(
          't1',
          AgentToolType.search,
          seq: 2,
          status: AgentToolStatus.done,
        ),
        _toolMsg(
          't2',
          AgentToolType.install,
          seq: 3,
          status: AgentToolStatus.running,
        ),
        _toolMsg('t3', AgentToolType.files, seq: 4),
      ], settle: false);

      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.textContaining('执行中'), findsOneWidget);
      expect(find.textContaining('安装应用'), findsOneWidget);
      expect(find.byType(AppLoading), findsWidgets);

      await pumpList(tester, [
        _userMsg('u1', '并行执行', seq: 1),
        _toolMsg(
          't1',
          AgentToolType.search,
          seq: 2,
          status: AgentToolStatus.error,
        ),
        _toolMsg('t2', AgentToolType.install, seq: 3),
        _toolMsg('t3', AgentToolType.files, seq: 4),
      ]);

      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.textContaining('1 个失败'), findsOneWidget);
      expect(find.byIcon(TablerIcons.alert_circle), findsOneWidget);
    });

    testWidgets('确认卡片、子 Agent 任务卡独立展示且切断工具组', (tester) async {
      await pumpList(tester, [
        _userMsg('u1', '执行操作', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
        AgentMessage(
          id: 'c1',
          isUser: false,
          isToolResult: true,
          text: '',
          toolType: AgentToolType.confirm,
          toolStatus: AgentToolStatus.running,
          toolDetail: '确认安装应用？',
          confirmOptions: const ['允许', '取消'],
          turnId: 't1',
          seq: 3,
        ),
        AgentMessage(
          id: 's1',
          isUser: false,
          isToolResult: true,
          text: '',
          toolType: AgentToolType.subagent,
          toolStatus: AgentToolStatus.done,
          toolArgs: const {
            'tasks': [
              {'agent': 'app_search', 'name': '搜索', 'task': '找应用'},
            ],
          },
          toolResult: '- app_search / 搜索: 完成',
          turnId: 't1',
          seq: 4,
        ),
        _toolMsg('t2', AgentToolType.install, seq: 5),
        _toolMsg('t3', AgentToolType.files, seq: 6),
        _toolMsg('t4', AgentToolType.theme, seq: 7),
      ]);

      // 确认卡片保留独立审批交互。
      expect(find.text('确认安装应用？'), findsOneWidget);
      expect(find.text('允许'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      // 子 Agent 任务卡保持独立。
      expect(find.byType(SubAgentTasksCard), findsOneWidget);
      // 确认卡片/子 Agent 卡把普通工具分成两组：t1 单工具不折叠，t2+t3+t4 折叠。
      expect(find.text('搜索应用'), findsOneWidget);
      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.text('安装应用'), findsNothing);
      expect(find.text('文件工作区'), findsNothing);
      expect(find.text('主题设置'), findsNothing);
    });

    testWidgets('A2UI 工具卡片与含内联 A2UI 的文本消息永不折叠', (tester) async {
      final payload = File('assets/a2ui/app_card.json').readAsStringSync();
      await pumpList(tester, [
        _userMsg('u1', '展示界面', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
        AgentMessage(
          id: 'a2ui-tool',
          isUser: false,
          isToolResult: true,
          text: 'UI 已渲染',
          toolType: AgentToolType.a2ui,
          toolStatus: AgentToolStatus.done,
          toolName: AgentService.renderA2uiToolName,
          toolArgs: {'payload': payload},
          toolResult: 'UI 已渲染',
          turnId: 't1',
          seq: 3,
        ),
        AgentMessage(
          id: 'inline-text',
          isUser: false,
          text: '内联界面',
          a2uiMessages: _inlineMessages(),
          a2uiRevision: 1,
          turnId: 't1',
          seq: 4,
        ),
        _toolMsg('t2', AgentToolType.install, seq: 5),
        _toolMsg('t3', AgentToolType.files, seq: 6),
        _toolMsg('t4', AgentToolType.theme, seq: 7),
      ]);

      expect(find.byType(A2uiToolCard), findsOneWidget);
      expect(find.byType(A2uiInlineCard), findsOneWidget);
      // t1 在 A2UI 工具前，单工具不折叠；t2+t3+t4 在 A2UI 后合并。
      expect(find.text('搜索应用'), findsOneWidget);
      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.text('安装应用'), findsNothing);
    });

    testWidgets('配置控件卡片不参与折叠', (tester) async {
      final store = ConfigStore.instance;
      store.resetForTest();
      await store.initialize(storages: <ConfigStorage>[MemoryConfigStorage()]);
      await ConfigService.instance.ensureReady();
      addTearDown(() async {
        await ConfigService.instance.resetForTest();
        store.resetForTest();
      });

      await pumpList(tester, [
        _userMsg('u1', '查询开关', seq: 1),
        AgentMessage(
          id: 'cfg1',
          isUser: false,
          isToolResult: true,
          text: '',
          toolName: 'showConfigSwitch',
          toolType: AgentToolType.config,
          toolStatus: AgentToolStatus.done,
          toolDetail: 'done',
          toolArgs: <String, dynamic>{
            'key': ConfigKeys.downloadMultiSegmentEnabled,
          },
          turnId: 't1',
          seq: 2,
        ),
        _toolMsg('t1', AgentToolType.search, seq: 3),
        _toolMsg('t2', AgentToolType.files, seq: 4),
        _toolMsg('t3', AgentToolType.theme, seq: 5),
      ]);

      expect(find.text('多段下载'), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);
      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.text('搜索应用'), findsNothing);
    });

    testWidgets('普通非工具消息切断工具组并保持时间顺序（不重排）', (tester) async {
      await pumpList(tester, [
        _userMsg('u1', '两步操作', seq: 1),
        _toolMsg('t1', AgentToolType.search, seq: 2),
        _toolMsg('t2', AgentToolType.download, seq: 3),
        AgentMessage(
          id: 'mid',
          isUser: false,
          text: '中间说明',
          turnId: 't1',
          seq: 4,
        ),
        _toolMsg('t3', AgentToolType.install, seq: 5),
        _toolMsg('t4', AgentToolType.files, seq: 6),
        _toolMsg('t5', AgentToolType.theme, seq: 7),
      ]);

      // 文本前的 2 个工具保持独立；文本后的 3 个工具折叠，不能越过文本重排。
      expect(find.text('搜索应用'), findsOneWidget);
      expect(find.text('下载应用'), findsOneWidget);
      expect(find.text('中间说明'), findsOneWidget);
      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);
      expect(find.text('安装应用'), findsNothing);
      expect(find.text('文件工作区'), findsNothing);

      final searchY = tester.getTopLeft(find.text('搜索应用')).dy;
      final textY = tester.getTopLeft(find.text('中间说明')).dy;
      final summaryY = tester
          .getTopLeft(find.byKey(const ValueKey('agent-tool-group-summary-t3')))
          .dy;
      expect(searchY, lessThan(textY));
      expect(textY, lessThan(summaryY));
    });

    testWidgets('展开态不进入内容签名，不导致历史 item 缓存重建', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg('u1', '旧问题', seq: 1),
        _toolMsg('old-t1', AgentToolType.search, turnId: 't0', seq: 2),
        _toolMsg(
          'old-t2',
          AgentToolType.download,
          turnId: 't0',
          seq: 3,
          status: AgentToolStatus.done,
        ),
        _toolMsg(
          'old-t3',
          AgentToolType.install,
          turnId: 't0',
          seq: 4,
          status: AgentToolStatus.done,
        ),
        _userMsg('u2', '新问题', seq: 5),
        _toolMsg('new-t1', AgentToolType.theme, turnId: 't1', seq: 6),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentChatListView(
              messages: messages,
              scrollController: controller,
              isGenerating: false,
              hasMoreHistory: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      final before = state.debugWidgetCacheSnapshot();
      final oldKey = before.keys.firstWhere((k) => k.contains('old-t1'));
      expect(find.textContaining('执行了 3 个工具'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('agent-tool-group-summary-old-t1')),
      );
      await tester.pumpAndSettle();

      final after = state.debugWidgetCacheSnapshot();
      expect(identical(after[oldKey], before[oldKey]), isTrue);
      expect(find.text('搜索应用'), findsOneWidget);
    });
  });

  group('长会话快捷定位（上一条提问）', () {
    testWidgets('有上方提问时显示入口，点击平滑定位到上一条提问', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg('u1', '很久以前的问题', seq: 1),
        AgentMessage(
          id: 'a1',
          isUser: false,
          text: _longReply('旧回复', 20),
          turnId: 't0',
          seq: 2,
        ),
        _userMsg('u2', '上一题', seq: 3),
        AgentMessage(
          id: 'a2',
          isUser: false,
          text: _longReply('最新回复', 30),
          turnId: 't1',
          seq: 4,
        ),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentChatListView(
              messages: messages,
              scrollController: controller,
              isGenerating: false,
              hasMoreHistory: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('上一条提问'), findsOneWidget);
      expect(controller.offset, 0);

      await tester.tap(find.text('上一条提问'));
      await tester.pumpAndSettle();

      expect(controller.offset, greaterThan(0));
      expect(find.text('上一题'), findsOneWidget);
      final top = tester.getTopLeft(find.text('上一题')).dy;
      expect(top, greaterThanOrEqualTo(0));
      expect(top, lessThan(600));
    });

    testWidgets('目标尚未布局时向上翻页定位', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg('u1', '被长回复顶上去的问题', seq: 1),
        AgentMessage(
          id: 'a1',
          isUser: false,
          text: _longReply('超长回复', 120),
          turnId: 't1',
          seq: 2,
        ),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentChatListView(
              messages: messages,
              scrollController: controller,
              isGenerating: false,
              hasMoreHistory: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('上一条提问'), findsOneWidget);
      // 目标提问远在缓存范围之外，初始尚未布局。
      expect(find.text('被长回复顶上去的问题'), findsNothing);

      await tester.tap(find.text('上一条提问'));
      await tester.pumpAndSettle();

      expect(controller.offset, greaterThan(0));
      expect(find.text('被长回复顶上去的问题'), findsOneWidget);
      final top = tester.getTopLeft(find.text('被长回复顶上去的问题')).dy;
      expect(top, greaterThanOrEqualTo(0));
      expect(top, lessThan(600));
    });

    testWidgets('没有视口上方提问时不显示快捷入口', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg('u1', '唯一的问题', seq: 1),
        AgentMessage(
          id: 'a1',
          isUser: false,
          text: '简短回复',
          turnId: 't1',
          seq: 2,
        ),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentChatListView(
              messages: messages,
              scrollController: controller,
              isGenerating: false,
              hasMoreHistory: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('上一条提问'), findsNothing);
    });
  });
}

String _longReply(String prefix, int lines) =>
    List.generate(lines, (i) => '$prefix 第 ${i + 1} 行内容').join('\n\n');

AgentMessage _userMsg(String id, String text, {int seq = 1}) =>
    AgentMessage(id: id, isUser: true, text: text, turnId: 't1', seq: seq);

AgentMessage _toolMsg(
  String id,
  AgentToolType type, {
  String turnId = 't1',
  int seq = 2,
  AgentToolStatus status = AgentToolStatus.done,
}) => AgentMessage(
  id: id,
  isUser: false,
  text: '',
  isToolResult: true,
  toolType: type,
  toolStatus: status,
  toolDetail: 'done',
  turnId: turnId,
  seq: seq,
);

/// 用阶段 B 的解析器把 Express 响应转成内联消息。
List<Map<String, Object?>> _inlineMessages() {
  const raw = '''
<a2ui>
  surface("main")
root = Card(column)
column = Column([title])
title = Text("内联卡片")
</a2ui>''';
  final processor = A2uiInlineService.instance.createProcessor();
  final out = <Map<String, Object?>>[];
  for (final part in processor.parseResponse(raw)) {
    if (part is! A2uiPart) continue;
    for (final message in part.a2ui) {
      out.add(message.toJson().map((k, v) => MapEntry(k.toString(), v)));
    }
  }
  return out;
}
