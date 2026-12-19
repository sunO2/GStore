import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/core.dart';
import 'package:shared_preferences/shared_preferences.dart';

AgentSession _sessionWithTurns(
  String id,
  int turns, {
  String prefix = '',
}) {
  final messages = <SessionMessage>[];
  var seq = 1;
  var time = 1700000000000;
  for (var i = 0; i < turns; i++) {
    messages.add(SessionMessage(
      isUser: true,
      text: '$prefix用户 $i',
      time: time++,
      seq: seq++,
    ));
    messages.add(SessionMessage(
      isUser: false,
      text: '$prefix助手 $i',
      time: time++,
      seq: seq++,
    ));
  }
  return AgentSession(id: id, title: '会话 $id', messages: messages);
}

Future<AgentService> _createService({
  required List<AgentSession> sessions,
  required String currentSessionId,
}) async {
  SharedPreferences.setMockInitialValues({
    'agent_sessions': jsonEncode([for (final s in sessions) s.toJson()]),
    'agent_current_session_id': currentSessionId,
  });
  final service = AgentService();
  addTearDown(service.dispose);
  await service.initialize(); // 未配置模型也会加载会话历史
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);
  });

  test('初始分页状态正确，异步加载立即置 loading 且并发调用只加载一页', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    // 7 回合 = 14 条，初始仅加载最近 5 回合 = 10 条。
    expect(service.messages.value, hasLength(10));
    expect(service.messages.value.first.text, '用户 2');
    expect(service.loadedHistoryCount, 10);
    expect(service.hasMoreHistory, isTrue);
    expect(service.historyPagination.value.hasMore, isTrue);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.historyPagination.value.loadedCount, 10);

    final before = List<AgentMessage>.of(service.messages.value);
    final beforeTail = service.messages.value.last;

    final first = service.loadMoreHistoryAsync();
    // 第一个 await 之前同步置位 loading / paginating，消息尚未变化。
    expect(service.historyPagination.value.isLoading, isTrue);
    expect(service.historyPagination.value.hasMore, isTrue);
    expect(service.historyPagination.value.loadedCount, 10);
    expect(service.isPaginatingHistory, isTrue);
    expect(service.messages.value, hasLength(before.length));

    // 并发第二次调用直接返回空且不产生第二次加载。
    final second = service.loadMoreHistoryAsync();
    expect(await second, isEmpty);

    final older = await first;
    expect(older, hasLength(2));
    expect(older.map((m) => m.text), ['用户 1', '助手 1']);
    expect(service.messages.value, hasLength(12));
    expect(
      service.messages.value.take(older.length).map((m) => m.text),
      older.map((m) => m.text),
    );
    // 已有消息对象引用保持稳定。
    expect(identical(service.messages.value.last, beforeTail), isTrue);
    expect(service.loadedHistoryCount, 12);
    expect(service.hasMoreHistory, isTrue);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.historyPagination.value.hasMore, isTrue);
    expect(service.historyPagination.value.loadedCount, 12);
    expect(service.isPaginatingHistory, isFalse);
  });

  test('加载到最后一页后 hasMore 变为 false，再次加载返回空', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    expect(await service.loadMoreHistoryAsync(), hasLength(2));
    expect(service.hasMoreHistory, isTrue);
    expect(service.historyPagination.value.hasMore, isTrue);

    final last = await service.loadMoreHistoryAsync();
    expect(last.map((m) => m.text), ['用户 0', '助手 0']);
    expect(service.messages.value, hasLength(14));
    expect(service.messages.value.first.text, '用户 0');
    expect(service.hasMoreHistory, isFalse);
    expect(service.historyPagination.value.hasMore, isFalse);
    expect(service.historyPagination.value.loadedCount, 14);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.isPaginatingHistory, isFalse);

    final extra = service.loadMoreHistoryAsync();
    expect(await extra, isEmpty);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.historyPagination.value.hasMore, isFalse);
    expect(service.messages.value, hasLength(14));
  });

  test('同步 loadMoreHistory 保持原语义并同步更新 historyPagination', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    final older = service.loadMoreHistory();
    expect(older.map((m) => m.text), ['用户 1', '助手 1']);
    expect(service.messages.value, hasLength(12));
    expect(service.messages.value.first.text, '用户 1');
    expect(service.loadedHistoryCount, 12);
    expect(service.historyPagination.value.loadedCount, 12);
    expect(service.historyPagination.value.hasMore, isTrue);
    expect(service.historyPagination.value.isLoading, isFalse);

    final older2 = service.loadMoreHistory();
    expect(older2.map((m) => m.text), ['用户 0', '助手 0']);
    expect(service.messages.value, hasLength(14));
    expect(service.loadedHistoryCount, 14);
    expect(service.hasMoreHistory, isFalse);
    expect(service.historyPagination.value.loadedCount, 14);
    expect(service.historyPagination.value.hasMore, isFalse);
    expect(service.historyPagination.value.isLoading, isFalse);

    expect(service.loadMoreHistory(), isEmpty);
    expect(service.historyPagination.value.isLoading, isFalse);
  });

  test('异步加载期间 messages 通知时 isPaginatingHistory 为 true，结束后恢复', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    var notifications = 0;
    var sawPaginating = false;
    service.messages.addListener(() {
      notifications++;
      if (service.isPaginatingHistory) sawPaginating = true;
    });

    final states = <AgentHistoryPagination>[];
    service.historyPagination.addListener(() {
      states.add(service.historyPagination.value);
    });

    final older = await service.loadMoreHistoryAsync();
    expect(older, isNotEmpty);
    expect(notifications, 1);
    expect(sawPaginating, isTrue);
    expect(service.isPaginatingHistory, isFalse);

    expect(
      states.any((s) => s.isLoading && s.hasMore && s.loadedCount == 10),
      isTrue,
    );
    expect(states.last.isLoading, isFalse);
    expect(states.last.loadedCount, 12);
  });

  test('异步加载期间切换会话：丢弃旧结果且不污染新会话', () async {
    final service = await _createService(
      sessions: [
        _sessionWithTurns('s-a', 7, prefix: 'A-'),
        _sessionWithTurns('s-b', 2, prefix: 'B-'),
      ],
      currentSessionId: 's-a',
    );
    expect(service.messages.value.first.text, 'A-用户 2');

    final load = service.loadMoreHistoryAsync();
    expect(service.historyPagination.value.isLoading, isTrue);

    await service.switchSession('s-b');
    final older = await load;
    expect(older, isEmpty);

    expect(service.currentSessionId, 's-b');
    expect(service.messages.value.map((m) => m.text), [
      'B-用户 0',
      'B-助手 0',
      'B-用户 1',
      'B-助手 1',
    ]);
    expect(service.historyPagination.value.hasMore, isFalse);
    expect(service.historyPagination.value.loadedCount, 4);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.isPaginatingHistory, isFalse);
  });

  test('异步加载期间清空当前会话：丢弃旧结果并复位分页状态', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    final load = service.loadMoreHistoryAsync();
    expect(service.historyPagination.value.isLoading, isTrue);

    await service.clearCurrentSession();
    final older = await load;
    expect(older, isEmpty);

    expect(service.messages.value, isEmpty);
    expect(service.hasMoreHistory, isFalse);
    expect(service.loadedHistoryCount, 0);
    expect(service.historyPagination.value.hasMore, isFalse);
    expect(service.historyPagination.value.loadedCount, 0);
    expect(service.historyPagination.value.isLoading, isFalse);
    expect(service.isPaginatingHistory, isFalse);
  });

  test('异步加载期间 dispose：安全返回空且不写已销毁 notifier', () async {
    final service = await _createService(
      sessions: [_sessionWithTurns('s-a', 7)],
      currentSessionId: 's-a',
    );

    final load = service.loadMoreHistoryAsync();
    service.dispose();
    expect(await load, isEmpty);
    expect(() => service.dispose(), returnsNormally);
  });
}
