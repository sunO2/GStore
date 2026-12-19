// ignore_for_file: deprecated_member_use
// AgentChatListView 历史分页前置优化（增量 prepend）与顶部加载区测试。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/design/app_loading.dart';
import 'package:gstore/page/agent/chat_list_view.dart';

void main() {
  group('头部 prepend 增量同步', () {
    testWidgets('prepend 更早历史时旧 item 保持同一 widget identity，新历史渲染在顶部',
        (tester) async {
      final controller = ScrollController();
      final current = <AgentMessage>[
        _userMsg(id: 'u1', text: '当前问题一', seq: 10),
        _agentMsg(id: 'a1', text: '当前回复一', turnId: 't1', seq: 11),
        _userMsg(id: 'u2', text: '当前问题二', seq: 12),
        _agentMsg(id: 'a2', text: '当前回复二', turnId: 't2', seq: 13),
      ];
      final older = <AgentMessage>[
        _userMsg(id: 'u0', text: '更早问题一', seq: 1),
        _agentMsg(id: 'a0', text: '更早回复一', turnId: 't0', seq: 2),
      ];
      final messages = ValueNotifier<List<AgentMessage>>(current);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(_app(
        messages: messages,
        controller: controller,
      ));
      await tester.pump();

      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      final before = state.debugWidgetCacheSnapshot();
      for (final key in ['u1', 'timeline_a1', 'u2', 'timeline_a2']) {
        expect(before.containsKey(key), isTrue, reason: '初始 item 应已构建：$key');
      }

      // 模拟异步历史分页：仅头部 prepend 更早消息，旧消息实例原样位于尾部。
      messages.value = [...older, ...current];
      await tester.pump();

      final after = state.debugWidgetCacheSnapshot();
      // 旧 item 全部复用同一 widget 实例（未被重建）。
      for (final entry in before.entries) {
        expect(after.containsKey(entry.key), isTrue,
            reason: '旧 item 不应被清理：${entry.key}');
        expect(
          identical(after[entry.key], entry.value),
          isTrue,
          reason: '旧 item 应复用缓存实例（零重建）：${entry.key}',
        );
      }
      // 新历史条目进入缓存并正常渲染。
      expect(after.containsKey('u0'), isTrue);
      expect(after.containsKey('timeline_a0'), isTrue);
      expect(find.text('更早问题一'), findsOneWidget);
      expect(find.text('更早回复一'), findsOneWidget);
      expect(find.text('当前问题一'), findsOneWidget);
      expect(find.text('当前回复二'), findsOneWidget);

      // visual 顺序：更早历史在当前历史的上方（Y 更小）。
      final olderY = tester.getTopLeft(find.text('更早问题一')).dy;
      final currentY = tester.getTopLeft(find.text('当前问题一')).dy;
      expect(olderY, lessThan(currentY),
          reason: 'prepend 的历史消息应位于视觉顶部');
      expect(tester.takeException(), isNull);
    });

    testWidgets('同 turn 跨 prepend 边界时保守回退全量分组，不拆成两个时间轴',
        (tester) async {
      final controller = ScrollController();
      // 旧列表以非用户消息开头（同一回合的后半段）。
      final messages = ValueNotifier<List<AgentMessage>>([
        _agentMsg(id: 'a2', text: '同回合后半段', turnId: 't1', seq: 3),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(_app(
        messages: messages,
        controller: controller,
      ));
      await tester.pump();

      messages.value = [
        _userMsg(id: 'u1', text: '同回合问题', seq: 1),
        _agentMsg(id: 'a1', text: '同回合前半段', turnId: 't1', seq: 2),
        messages.value.first,
      ];
      await tester.pump();

      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      final cache = state.debugWidgetCacheSnapshot();
      // 全量分组后同一 turn 合并为一个时间轴（key 取首条 a1），旧 timeline_a2 被清理。
      expect(cache.containsKey('timeline_a1'), isTrue);
      expect(cache.containsKey('timeline_a2'), isFalse);
      expect(find.text('同回合问题'), findsOneWidget);
      expect(find.text('同回合前半段'), findsOneWidget);
      expect(find.text('同回合后半段'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('非 prepend 路径（追加 / 流式更新）保持正常', () {
    testWidgets('追加最新消息保留旧 item 缓存并渲染在底部', (tester) async {
      final controller = ScrollController();
      final u1 = _userMsg(id: 'u1', text: '问题一', seq: 1);
      final a1 = _agentMsg(id: 'a1', text: '回复一', turnId: 't1', seq: 2);
      final messages = ValueNotifier<List<AgentMessage>>([u1, a1]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(_app(
        messages: messages,
        controller: controller,
      ));
      await tester.pump();
      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      final before = state.debugWidgetCacheSnapshot();

      messages.value = [
        u1,
        a1,
        _userMsg(id: 'u2', text: '问题二', seq: 3),
        _agentMsg(id: 'a2', text: '回复二', turnId: 't2', seq: 4),
      ];
      await tester.pump();

      final after = state.debugWidgetCacheSnapshot();
      for (final entry in before.entries) {
        expect(identical(after[entry.key], entry.value), isTrue,
            reason: '历史 item 不应重建：${entry.key}');
      }
      expect(after.containsKey('timeline_a2'), isTrue);
      expect(find.text('回复二'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('回复二')).dy,
        greaterThan(tester.getTopLeft(find.text('回复一')).dy),
        reason: '追加的最新消息应在视觉底部',
      );
    });

    testWidgets('流式更新仅重建变化条目', (tester) async {
      final controller = ScrollController();
      final u1 = _userMsg(id: 'u1', text: '问题', seq: 1);
      final a1 = _agentMsg(id: 'a1', text: '初', turnId: 't1', seq: 2);
      final messages = ValueNotifier<List<AgentMessage>>([u1, a1]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);

      await tester.pumpWidget(_app(
        messages: messages,
        controller: controller,
      ));
      await tester.pump();
      final state = tester.state<AgentChatListViewState>(
        find.byType(AgentChatListView),
      );
      final before = state.debugWidgetCacheSnapshot();

      a1.text = '初 加上流式内容';
      messages.value = List.of(messages.value);
      await tester.pump();

      final after = state.debugWidgetCacheSnapshot();
      expect(identical(after['u1'], before['u1']), isTrue);
      expect(identical(after['timeline_a1'], before['timeline_a1']), isFalse);
      expect(find.text('初 加上流式内容'), findsOneWidget);
    });
  });

  group('顶部加载区域', () {
    Future<ValueNotifier<List<AgentMessage>>> pumpLoader(
      WidgetTester tester, {
      required bool hasMoreHistory,
      required bool isLoadingHistory,
      VoidCallback? onLoadMore,
      double textScale = 1.0,
      Size? surfaceSize,
    }) async {
      if (surfaceSize != null) {
        tester.view.physicalSize = surfaceSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      final controller = ScrollController();
      final messages = ValueNotifier<List<AgentMessage>>([
        _userMsg(id: 'u1', text: '问题', seq: 1),
        _agentMsg(id: 'a1', text: '回复', turnId: 't1', seq: 2),
      ]);
      addTearDown(controller.dispose);
      addTearDown(messages.dispose);
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          );
        },
        home: Scaffold(
          body: AgentChatListView(
            messages: messages,
            scrollController: controller,
            isGenerating: false,
            hasMoreHistory: hasMoreHistory,
            isLoadingHistory: isLoadingHistory,
            onLoadMore: onLoadMore,
          ),
        ),
      ));
      await tester.pump();
      return messages;
    }

    testWidgets('加载中显示固定区域 loading 文案且点击不触发 onLoadMore',
        (tester) async {
      var taps = 0;
      await pumpLoader(
        tester,
        hasMoreHistory: true,
        isLoadingHistory: true,
        onLoadMore: () => taps++,
      );

      expect(find.text('正在加载更早消息…'), findsOneWidget);
      expect(find.text('加载更早消息'), findsNothing);
      expect(find.byType(AppLoading), findsOneWidget);

      await tester.tap(find.text('正在加载更早消息…'), warnIfMissed: false);
      await tester.pump();
      expect(taps, 0, reason: '加载中不可重复回调 onLoadMore');
    });

    testWidgets('非加载且 hasMoreHistory 显示可点击文案并触发 onLoadMore',
        (tester) async {
      var taps = 0;
      await pumpLoader(
        tester,
        hasMoreHistory: true,
        isLoadingHistory: false,
        onLoadMore: () => taps++,
      );

      expect(find.text('加载更早消息'), findsOneWidget);
      expect(find.text('正在加载更早消息…'), findsNothing);
      expect(find.byType(AppLoading), findsNothing);

      await tester.tap(find.text('加载更早消息'));
      await tester.pump();
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('onLoadMore 为空时点击安全', (tester) async {
      await pumpLoader(
        tester,
        hasMoreHistory: true,
        isLoadingHistory: false,
        onLoadMore: null,
      );

      expect(find.text('加载更早消息'), findsOneWidget);
      await tester.tap(find.text('加载更早消息'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('无更多且非加载时不显示加载文案', (tester) async {
      await pumpLoader(
        tester,
        hasMoreHistory: false,
        isLoadingHistory: false,
      );

      expect(find.text('加载更早消息'), findsNothing);
      expect(find.text('正在加载更早消息…'), findsNothing);
      expect(find.byType(AppLoading), findsNothing);
    });

    testWidgets('窄屏 + 大字体下加载态和可点击态均不溢出', (tester) async {
      await pumpLoader(
        tester,
        hasMoreHistory: true,
        isLoadingHistory: true,
        onLoadMore: () {},
        textScale: 2.0,
        surfaceSize: const Size(320, 640),
      );
      expect(find.text('正在加载更早消息…'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpLoader(
        tester,
        hasMoreHistory: true,
        isLoadingHistory: false,
        onLoadMore: () {},
        textScale: 2.0,
        surfaceSize: const Size(320, 640),
      );
      expect(find.text('加载更早消息'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Widget _app({
  required ValueNotifier<List<AgentMessage>> messages,
  required ScrollController controller,
}) {
  return MaterialApp(
    home: Scaffold(
      body: AgentChatListView(
        messages: messages,
        scrollController: controller,
        isGenerating: false,
        hasMoreHistory: false,
      ),
    ),
  );
}

AgentMessage _userMsg({required String id, required String text, int seq = 1}) =>
    AgentMessage(id: id, isUser: true, text: text, seq: seq);

AgentMessage _agentMsg({
  required String id,
  required String text,
  String? turnId,
  int seq = 2,
}) =>
    AgentMessage(
      id: id,
      isUser: false,
      text: text,
      seq: seq,
      turnId: turnId,
    );
