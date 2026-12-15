import 'dart:io';

import 'package:a2ui_agent/a2ui_agent.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/a2ui_inline.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/page/agent/a2ui_inline_card.dart';
import 'package:gstore/page/agent/a2ui_tool_card.dart';
import 'package:gstore/page/agent/chat_list_view.dart';

/// 自绘消息列表核心行为测试：
/// 1. reverse 列表顺序：index 0 = 底部最新
/// 2. 流式更新：消息内容变化可见（item 缓存 + 签名 diff）
/// 3. 新增消息出现在底部
void main() {
  group('消息顺序（reverse 列表）', () {
    testWidgets('最新消息在底部渲染', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'old', text: '最早'),
        _userMsg(id: 'mid', text: '中间'),
        _userMsg(id: 'new', text: '最新'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      // reverse 列表：最新消息在视觉底部（Y 坐标最大）
      final oldY = tester.getTopLeft(find.text('最早')).dy;
      final newY = tester.getTopLeft(find.text('最新')).dy;
      expect(newY, greaterThan(oldY), reason: 'reverse 列表最新消息应在底部（Y 更大）');
    });

    testWidgets('空消息显示欢迎页', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('GStore AI 助手'), findsOneWidget);
    });
  });

  group('签名 diff（item 级更新）', () {
    testWidgets('流式更新后内容可见，历史消息保留', (tester) async {
      final controller = ScrollController();
      final m1 = _userMsg(id: 'm1', text: '用户问题');
      final a1 = _agentMsg(id: 'a1', text: '初始回复');
      final messages = ValueNotifier<List<AgentMessage>>([m1, a1]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('用户问题'), findsOneWidget);
      expect(find.text('初始回复'), findsOneWidget);

      // 流式更新：a1 文本变长（模拟 chunk 到达——消息对象可变字段变化）
      a1.text = '初始回复 加上更多内容';
      messages.value = List.of(messages.value);
      await tester.pump();

      expect(find.text('初始回复 加上更多内容'), findsOneWidget);
      expect(find.text('用户问题'), findsOneWidget);
    });

    testWidgets('新增助手回复出现在消息列表底部', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'm1', text: '问题'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      messages.value = [
        _userMsg(id: 'm1', text: '问题'),
        _agentMsg(id: 'a1', text: '回复'),
      ];
      await tester.pump();

      expect(find.text('问题'), findsOneWidget);
      expect(find.text('回复'), findsOneWidget);
      final qY = tester.getTopLeft(find.text('问题')).dy;
      final aY = tester.getTopLeft(find.text('回复')).dy;
      expect(aY, greaterThan(qY));
    });

    testWidgets('未变化的 item 不重建（缓存实例保持同一 identity）', (tester) async {
      final controller = ScrollController();
      final m1 = _userMsg(id: 'm1', text: '问题');
      final a1 = _agentMsg(
          id: 'a1', text: '```dart\nvoid main(){}\n```', turnId: 't1');
      final messages = ValueNotifier<List<AgentMessage>>([m1, a1]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      // 拿到 State 检查内部缓存
      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      // 通过公开的调试 getter 读取缓存（测试专用）
      final cachedBefore = state.debugWidgetCacheSnapshot();
      // 单条 agent 消息被 _groupTimeline 收进 turnMsgs → key 为 timeline_ 前缀
      final a1Key = cachedBefore.keys.firstWhere((k) => k.contains('a1'));

      // 流式更新：新增一条助手回复（历史 a1 未变化）
      messages.value = [
        m1,
        a1,
        _agentMsg(id: 'a2', text: '新增回复', turnId: 't2'),
      ];
      await tester.pump();

      // 历史 a1 的 widget 缓存实例应保持同一 identity（未重建）
      final cachedAfter = state.debugWidgetCacheSnapshot();
      final a1AfterKey = cachedAfter.keys.firstWhere((k) => k.contains('a1'));
      expect(identical(cachedAfter[a1AfterKey], cachedBefore[a1Key]), isTrue,
          reason: 'item 缓存：历史消息未变化不应重建（否则 markdown 重复解析）');
      // 新增 a2 进入缓存
      expect(cachedAfter.keys.any((k) => k.contains('a2')), isTrue);
      expect(find.text('新增回复'), findsOneWidget);
    });
  });

  group('流式 UI 挂起（uiPaused 冻结/恢复）', () {
    /// 挂一个固定消息列表，返回 messages 控制器
    Future<ValueNotifier<List<AgentMessage>>> pump(
      WidgetTester tester,
      ScrollController controller,
      bool uiPaused,
    ) async {
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'm1', text: '用户问题'),
        _agentMsg(id: 'a1', text: '初始回复', turnId: 't1'),
      ]);
      addTearDown(messages.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            uiPaused: uiPaused,
          ),
        ),
      ));
      await tester.pump();
      return messages;
    }

    testWidgets('挂起时 chunk 更新不上屏（内容冻结）', (tester) async {
      final controller = ScrollController();
      final messages = await pump(tester, controller, true); // uiPaused=true

      // 初始渲染正常
      expect(find.text('初始回复'), findsOneWidget);

      // 流式更新：a1 文本变长（模拟 chunk 到达）
      final a1 = messages.value[1];
      a1.text = '初始回复 加上更多内容';
      messages.value = List.of(messages.value);
      await tester.pump();

      // 挂起态：UI 冻结，不显示新内容
      expect(find.text('初始回复'), findsOneWidget,
          reason: '挂起时 chunk 只进数据不更新 UI（读历史零打扰）');
      expect(find.text('初始回复 加上更多内容'), findsNothing);
    });

    testWidgets('解除挂起（uiPaused=true→false）后一次性渲染积攒内容', (tester) async {
      final controller = ScrollController();
      final messages = await pump(tester, controller, true); // 先挂起

      // 挂起期间 chunk 累积
      final a1 = messages.value[1];
      a1.text = '初始回复 加上大量积攒的内容';
      messages.value = List.of(messages.value);
      await tester.pump();
      expect(find.text('初始回复 加上大量积攒的内容'), findsNothing, reason: '挂起期间不上屏');

      // 解除挂起（重建 widget 传 uiPaused=false）
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            uiPaused: false,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('初始回复 加上大量积攒的内容'), findsOneWidget,
          reason: '解除挂起后一次性渲染积攒的 chunk');
    });

    testWidgets('挂起时新增消息也不上屏，解除后出现', (tester) async {
      final controller = ScrollController();
      final messages = await pump(tester, controller, true);

      // 挂起期间新增一条回复
      messages.value = [
        messages.value[0],
        messages.value[1],
        _agentMsg(id: 'a2', text: '新增回复', turnId: 't2'),
      ];
      await tester.pump();
      expect(find.text('新增回复'), findsNothing, reason: '挂起时新增消息不上屏');

      // 解除挂起
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            uiPaused: false,
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('新增回复'), findsOneWidget);
    });
  });

  group('流式 UI 挂起可监听（uiPausedListenable）与列表 key 复用', () {
    testWidgets('listen 挂起时内容冻结，恢复后一次性上屏', (tester) async {
      final controller = ScrollController();
      final pause = ValueNotifier<bool>(false);
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '问题'),
        _agentMsg(id: 'a1', text: '初始回复', turnId: 't1'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(pause.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            uiPausedListenable: pause,
          ),
        ),
      ));
      await tester.pump();

      final a1 = messages.value[1];
      a1.text = '初始回复 第一段';
      messages.value = List.of(messages.value);
      await tester.pump();
      expect(find.text('初始回复 第一段'), findsOneWidget);

      // 挂起：后续 chunk 不上屏
      pause.value = true;
      await tester.pump();
      a1.text = '初始回复 第一段 第二段';
      messages.value = List.of(messages.value);
      await tester.pump();
      expect(find.text('初始回复 第一段 第二段'), findsNothing);

      // 恢复：积攒内容一次性渲染
      pause.value = false;
      await tester.pump();
      expect(find.text('初始回复 第一段 第二段'), findsOneWidget);
    });

    testWidgets('列表使用 key + findChildIndexCallback（插入/删除不按位置错配）',
        (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '问题'),
        _agentMsg(id: 'a1', text: '回复', turnId: 't1'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
          ),
        ),
      ));
      await tester.pump();

      final list = tester.widget<ListView>(find.byType(ListView));
      final delegate = list.childrenDelegate as SliverChildBuilderDelegate;
      expect(delegate.findChildIndexCallback, isNotNull);
    });

    testWidgets('生成结束只重建最新活跃回合，旧历史 item 缓存保持同一实例',
        (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '第一轮'),
        _agentMsg(id: 'a1', text: '第一轮回复', turnId: 't1'),
        _userMsg(id: 'u2', text: '第二轮'),
        _agentMsg(id: 'a2', text: '第二轮回复', turnId: 't2'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      Widget app({required bool generating}) => MaterialApp(
            home: Scaffold(
              body: AgentChatListView(
                messages: messages,
                scrollController: controller,
                isGenerating: generating,
                hasMoreHistory: false,
              ),
            ),
          );

      await tester.pumpWidget(app(generating: true));
      await tester.pump();

      final state =
          tester.state<AgentChatListViewState>(find.byType(AgentChatListView));
      final before = state.debugWidgetCacheSnapshot();
      final oldTurnKey = before.keys.firstWhere((k) => k.contains('a1'));
      final activeKey = before.keys.firstWhere((k) => k.contains('a2'));

      await tester.pumpWidget(app(generating: false));
      await tester.pump();

      final after = state.debugWidgetCacheSnapshot();
      expect(
        identical(after[oldTurnKey], before[oldTurnKey]),
        isTrue,
        reason: '旧回合不应因新回合生成态变化而重建',
      );
      expect(
        identical(after[activeKey], before[activeKey]),
        isFalse,
        reason: '最新活跃回合的 streaming 态变化必须重建生效',
      );
    });
  });

  testWidgets('生成中高频 chunk 合并更新，最终文本不丢', (tester) async {
    final controller = ScrollController();
    final messages = ValueNotifier<List<AgentMessage>>([
      _userMsg(id: 'u1', text: '问题'),
      _agentMsg(id: 'a1', text: 'a', turnId: 't1'),
    ]);
    addTearDown(controller.dispose);
    addTearDown(messages.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AgentChatListView(
          messages: messages,
          scrollController: controller,
          isGenerating: true,
          hasMoreHistory: false,
        ),
      ),
    ));
    await tester.pump();

    // 80ms 窗口内的多个 chunk 只触发一次 UI 更新。
    messages.value = [
      messages.value[0],
      _agentMsg(id: 'a1', text: 'ab', turnId: 't1'),
    ];
    await tester.pump(const Duration(milliseconds: 20));
    messages.value = [
      messages.value[0],
      _agentMsg(id: 'a1', text: 'abc', turnId: 't1'),
    ];
    await tester.pump(const Duration(milliseconds: 120));

    expect(find.text('abc'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('可点击建议', () {
    testWidgets('最新回合末尾的建议渲染为按钮，点击发送祈使句', (tester) async {
      final controller = ScrollController();
      final sent = <String>[];
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: 'Termux 最新版？'),
        _agentMsg(
          id: 'a1',
          text: '最新版是 0.119.0-beta.2。\n'
              '建议：帮我下载 Termux|查看 Termux 详情',
          turnId: 't1',
        ),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            onSendExample: sent.add,
          ),
        ),
      ));
      await tester.pump();

      expect(find.text('帮我下载 Termux'), findsOneWidget);
      expect(find.text('查看 Termux 详情'), findsOneWidget);

      await tester.tap(find.text('帮我下载 Termux'));
      expect(sent, ['帮我下载 Termux']);
    });

    testWidgets('生成中不显示建议', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '继续'),
        _agentMsg(
          id: 'a1',
          text: '稍等。\n建议：帮我下载 Termux',
          turnId: 't1',
        ),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: true,
            hasMoreHistory: false,
            onSendExample: (_) {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('帮我下载 Termux'), findsNothing);
    });

    testWidgets('历史回合不显示建议（只对最后一条生效）', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '第一轮'),
        _agentMsg(
          id: 'a1',
          text: '第一轮回复。\n建议：帮我下载 Termux',
          turnId: 't1',
        ),
        _userMsg(id: 'u2', text: '第二轮'),
        _agentMsg(id: 'a2', text: '第二轮回复。', turnId: 't2'),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            onSendExample: (_) {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('帮我下载 Termux'), findsNothing);
    });
  });

  group('A2UI 卡片布局', () {
    testWidgets('renderA2ui 卡片高度撑开，后续步骤不重叠', (tester) async {
      final payload = File('assets/a2ui/app_card.json').readAsStringSync();
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '用卡片展示 Termux'),
        _toolMsg(
          id: 't1',
          toolArgs: {'payload': payload},
          turnId: 'turn-a2ui',
        ),
        _agentMsg(id: 'a1', text: '已渲染', turnId: 'turn-a2ui', seq: 4),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            onSendExample: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(A2uiToolCard), findsOneWidget);
      expect(tester.takeException(), isNull);
      final cardBottom = tester.getBottomLeft(find.byType(A2uiToolCard)).dy;
      final textTop = tester.getTopLeft(find.text('已渲染')).dy;
      expect(textTop, greaterThanOrEqualTo(cardBottom),
          reason: 'A2UI 卡片不能压住后续步骤');
    });

    testWidgets('内联 A2UI 卡片撑开高度，后续步骤不重叠', (tester) async {
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '用表单帮我筛选应用'),
        _agentMsg(
          id: 'a1',
          text: '',
          turnId: 'turn-inline',
          seq: 2,
          a2uiMessages: _inlineMessages(),
        ),
        _agentMsg(id: 'a2', text: '已生成表单', turnId: 'turn-inline', seq: 4),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            onSendExample: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(A2uiInlineCard), findsOneWidget);
      expect(tester.takeException(), isNull);
      final cardBottom = tester.getBottomLeft(find.byType(A2uiInlineCard)).dy;
      final textTop = tester.getTopLeft(find.text('已生成表单')).dy;
      expect(textTop, greaterThanOrEqualTo(cardBottom),
          reason: '内联 A2UI 卡片不能压住后续步骤');
    });

    testWidgets('列表模板在时间轴里不会触发 intrinsic 尺寸异常', (tester) async {
      final payload = File('assets/a2ui/results_list.json').readAsStringSync();
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '列出应用'),
        _toolMsg(
          id: 't1',
          toolArgs: {'payload': payload},
          turnId: 'turn-list',
        ),
        _agentMsg(id: 'a1', text: '列表已渲染', turnId: 'turn-list', seq: 4),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: false,
            onSendExample: (_) {},
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(A2uiToolCard), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.text('Termux'), findsOneWidget);
    });
  });
}

AgentMessage _userMsg({required String id, required String text}) =>
    AgentMessage(id: id, isUser: true, text: text, seq: 1);

AgentMessage _agentMsg(
        {required String id,
        required String text,
        String? turnId,
        int seq = 2,
        List<Map<String, Object?>>? a2uiMessages}) =>
    AgentMessage(
      id: id,
      isUser: false,
      text: text,
      seq: seq,
      turnId: turnId,
      a2uiMessages: a2uiMessages,
      a2uiRevision: a2uiMessages?.length ?? 0,
    );

/// 用阶段 B 的解析器把 Express 响应转成内联消息。
List<Map<String, Object?>> _inlineMessages() {
  const raw = '''
<a2ui>
surface("main")
root = Card(column)
column = Column([title, btn])
title = Text("筛选应用")
btn = Button(btnLabel, action=Event("filter"))
btnLabel = Text("开始筛选")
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

AgentMessage _toolMsg({
  required String id,
  required Map<String, dynamic> toolArgs,
  String? turnId,
}) =>
    AgentMessage(
      id: id,
      isUser: false,
      text: 'UI 已渲染',
      isToolResult: true,
      toolType: AgentToolType.a2ui,
      toolStatus: AgentToolStatus.done,
      toolName: AgentService.renderA2uiToolName,
      toolArgs: toolArgs,
      toolResult: 'UI 已渲染',
      turnId: turnId,
      seq: 3,
    );
