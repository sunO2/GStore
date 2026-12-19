import 'package:flutter/foundation.dart' show ValueListenable;
// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/module/app_modules.dart';
import 'package:gstore/page/agent/agent_surface.dart';
import 'package:gstore/page/agent/chat_list_view.dart';
import 'package:gstore/page/agent/logic.dart';
import 'package:gstore/page/agent/view.dart';

/// AI 助手页历史分页（页面触发/加载状态/透传）回归测试：
/// 1. 顶部历史预取阈值随屏高自适应并 clamp；
/// 2. AgentSurface 透传 isLoadingHistory 且默认 false；
/// 3. AgentPage 响应 historyPagination 状态变化（loading/hasMore）；
/// 4. 顶部加载走异步路径、同步连点防重入，加载后保持滚动位置且状态更新。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> setupModules({Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues(prefs);
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);
    // AgentModelStore 是跨用例单例；重置避免沿用上一用例的订阅/串行链
    AgentModelStore.resetForTest();

    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(
      storages: [MemoryConfigStorage(), MemoryConfigStorage()],
    );
    ConfigRegistry.registerAll(ConfigService.instance);

    final manager = ModuleManager.instance;
    manager.injectContext(
      ModuleContext(
        config: ConfigService.instance,
        bindService: (type, impl) => manager.bindByType(type, impl),
        unbindService: (type) => manager.unbindByType(type),
        manager: manager,
      ),
    );
    await manager.registerModule(_StubModule('config'));
    await manager.registerModule(_StubModule('channel'));
    await manager.registerModule(AgentToolsModule());
    await manager.initializeModule('agent_tools');
  }

  /// 生成可被 AgentSessionStore 读取的多回合历史会话。
  Map<String, Object> seedLongSession({
    required int turns,
    String id = 'long-session',
  }) {
    const baseTime = 1700000000000;
    final messages = <SessionMessage>[];
    for (var i = 0; i < turns; i++) {
      messages.add(
        SessionMessage(
          isUser: true,
          text: '第 $i 轮问题\n${List.filled(6, '问题细节$i').join('\n')}',
          time: baseTime + i * 2,
          seq: i * 2,
        ),
      );
      messages.add(
        SessionMessage(
          isUser: false,
          text: '第 $i 轮回答\n${List.filled(8, '回答内容$i').join('\n')}',
          time: baseTime + i * 2 + 1,
          seq: i * 2 + 1,
          turnId: 'turn-$i',
        ),
      );
    }
    final session = AgentSession(
      id: id,
      title: '长会话',
      createdAt: baseTime,
      updatedAt: baseTime + turns * 2,
      messages: messages,
    );
    return {
      'agent_sessions': jsonEncode([session.toJson()]),
      'agent_current_session_id': id,
    };
  }

  Future<void> pumpAgentPage(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        // 每个用例用全新 root key，避免测试框架跨用例复用 AgentPage State
        child: MaterialApp(key: UniqueKey(), home: const AgentPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 泵若干帧等待异步分页完成（service 让出 event loop / 批次构建）。
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxPumps = 40,
  }) async {
    for (var i = 0; i < maxPumps; i++) {
      if (condition()) return;
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(condition(), isTrue, reason: '等待异步分页结果超时');
  }

  group('顶部历史预取阈值', () {
    test('随屏高自适应并按 400~800 clamp', () {
      expect(agentHistoryPrefetchExtent(300), 400);
      expect(agentHistoryPrefetchExtent(500), 400);
      expect(agentHistoryPrefetchExtent(800), closeTo(640, 1e-9));
      expect(agentHistoryPrefetchExtent(1000), 800);
      expect(agentHistoryPrefetchExtent(2000), 800);
    });
  });

  group('AgentSurface isLoadingHistory 透传', () {
    testWidgets('传入 true 透传到 AgentChatListView，默认 false', (tester) async {
      final controller = _FakeAgentSessionController(
        messages: [
          AgentMessage(id: 'u1', isUser: true, text: '用户问题', seq: 1),
        ],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapSurface(
          AgentSurface(
            controller: controller,
            hasMoreHistory: true,
            isLoadingHistory: true,
            onLoadMore: () {},
          ),
        ),
      );
      await tester.pump();

      var list = tester.widget<AgentChatListView>(
        find.byType(AgentChatListView),
      );
      expect(list.hasMoreHistory, isTrue);
      expect(list.isLoadingHistory, isTrue);
      // 加载中顶部 loader 展示 loading 文案（列表短时顶部槽位可见）
      expect(find.text('正在加载更早消息…'), findsOneWidget);
      expect(find.text('加载更早消息'), findsNothing);

      // 默认不加载历史：isLoadingHistory=false
      await tester.pumpWidget(
        _wrapSurface(AgentSurface(controller: controller)),
      );
      await tester.pump();

      list = tester.widget<AgentChatListView>(find.byType(AgentChatListView));
      expect(list.hasMoreHistory, isFalse);
      expect(list.isLoadingHistory, isFalse);
    });
  });

  group('AgentPage 历史分页状态与触发', () {
    testWidgets('historyPagination 变化响应式更新 hasMore/loading', (tester) async {
      await setupModules(prefs: seedLongSession(turns: 10));
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await pumpAgentPage(tester, container);
      await pumpUntil(tester, () => svc.messages.value.isNotEmpty);

      expect(svc.loadedHistoryCount, 10, reason: '初始加载最近 5 个完整回合');
      expect(svc.hasMoreHistory, isTrue);
      final pagination = svc.historyPagination.value;
      expect(pagination.hasMore, isTrue);
      expect(pagination.isLoading, isFalse);
      expect(pagination.loadedCount, 10);

      var list = tester.widget<AgentChatListView>(
        find.byType(AgentChatListView),
      );
      expect(list.hasMoreHistory, isTrue);
      expect(list.isLoadingHistory, isFalse);

      // 模拟 service 发布加载中状态：页面无需整页重建即可响应
      svc.historyPagination.value = pagination.copyWith(isLoading: true);
      await tester.pump();
      list = tester.widget<AgentChatListView>(find.byType(AgentChatListView));
      expect(list.isLoadingHistory, isTrue);

      // 恢复真实状态
      svc.historyPagination.value = pagination;
      await tester.pump();
      list = tester.widget<AgentChatListView>(find.byType(AgentChatListView));
      expect(list.isLoadingHistory, isFalse);
    });

    testWidgets('顶部点击异步加载：防同步重入且加载后状态更新', (tester) async {
      await setupModules(prefs: seedLongSession(turns: 15));
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await pumpAgentPage(tester, container);
      await pumpUntil(tester, () => svc.messages.value.isNotEmpty);

      expect(svc.loadedHistoryCount, 10);
      expect(svc.historyPagination.value.hasMore, isTrue);

      final before = svc.loadedHistoryCount;
      final list = tester.widget<AgentChatListView>(
        find.byType(AgentChatListView),
      );
      // 同一帧连续触发两次：第二次应被 loading/分页守卫忽略
      list.onLoadMore!();
      expect(
        svc.historyPagination.value.isLoading,
        isTrue,
        reason: 'loadMoreHistoryAsync 调用瞬间同步置位 loading',
      );
      list.onLoadMore!();

      await pumpUntil(tester, () => svc.loadedHistoryCount > before);
      // 等 finally 的下一帧复位页面守卫
      await tester.pump();
      await tester.pump();

      expect(svc.loadedHistoryCount, before + 2, reason: '一次只加载一个用户回合');
      expect(svc.messages.value.length, before + 2);
      final after = svc.historyPagination.value;
      expect(after.isLoading, isFalse);
      expect(after.hasMore, isTrue);
      expect(after.loadedCount, before + 2);

      // 守卫复位后可继续加载下一页
      final nextBefore = svc.loadedHistoryCount;
      tester
          .widget<AgentChatListView>(find.byType(AgentChatListView))
          .onLoadMore!();
      await pumpUntil(tester, () => svc.loadedHistoryCount > nextBefore);
      await tester.pump();
      expect(svc.loadedHistoryCount, nextBefore + 2);
    });

    testWidgets('滚动到顶部触发异步加载：更新 hasMore 且保持滚动位置', (tester) async {
      await setupModules(prefs: seedLongSession(turns: 6));
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await pumpAgentPage(tester, container);
      await pumpUntil(tester, () => svc.messages.value.isNotEmpty);

      expect(svc.loadedHistoryCount, 10);
      expect(svc.historyPagination.value.hasMore, isTrue);

      final notifier = container.read(agentProvider.notifier);
      final scroll = notifier.scrollController;
      expect(scroll.hasClients, isTrue);
      expect(scroll.position.maxScrollExtent, greaterThan(0));

      // 滚动到 reverse 列表顶部（最早消息）→ 帧后触发加载
      final topOffset = scroll.position.maxScrollExtent;
      scroll.jumpTo(topOffset);
      await pumpUntil(tester, () => svc.loadedHistoryCount > 10);
      await tester.pump();
      await tester.pump();

      // 最后 1 个旧回合加载完毕 → hasMore 响应式变 false
      expect(svc.loadedHistoryCount, 12);
      expect(svc.hasMoreHistory, isFalse);
      final pagination = svc.historyPagination.value;
      expect(pagination.hasMore, isFalse);
      expect(pagination.isLoading, isFalse);
      expect(pagination.loadedCount, 12);

      final list = tester.widget<AgentChatListView>(
        find.byType(AgentChatListView),
      );
      expect(list.hasMoreHistory, isFalse);
      expect(list.isLoadingHistory, isFalse);

      // 更早消息 prepend 到视觉顶部：offset 不变即保持视觉位置，
      // 不得被拽回底部（offset 0）
      expect(scroll.position.pixels, closeTo(topOffset, 1.0));
      expect(scroll.position.pixels, greaterThan(0));
    });
  });
}

Widget _wrapSurface(Widget child) => MaterialApp(
      home: Scaffold(body: child),
    );

/// 无依赖桩模块（补齐 agent_tools 的 config/channel 依赖声明）
class _StubModule extends AppModule {
  _StubModule(this.moduleName);

  @override
  final String moduleName;
}

/// 最小 AgentSessionController fake：仅用于 AgentSurface 透传测试。
class _FakeAgentSessionController implements AgentSessionController {
  _FakeAgentSessionController({List<AgentMessage>? messages})
      : messagesNotifier = ValueNotifier<List<AgentMessage>>(
          messages ?? <AgentMessage>[],
        );

  final ValueNotifier<List<AgentMessage>> messagesNotifier;
  final ValueNotifier<bool> busyNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<AgentSessionTokenStats> tokensNotifier =
      ValueNotifier<AgentSessionTokenStats>(AgentSessionTokenStats.empty);
  final ValueNotifier<AgentWorkspaceInfo?> workspaceNotifier =
      ValueNotifier<AgentWorkspaceInfo?>(null);
  final ValueNotifier<bool> fileAccessNotifier = ValueNotifier<bool>(false);

  bool _disposed = false;

  @override
  String get id => owner.key;

  @override
  AgentProfile get profile => AgentProfiles.assistant;

  @override
  String? get lastInitializeError => null;

  @override
  AgentOwner get owner => const AgentOwner('assistant', 'fake');

  @override
  ValueListenable<List<AgentMessage>> get messages => messagesNotifier;

  @override
  ValueListenable<bool> get busy => busyNotifier;

  @override
  ValueListenable<AgentSessionTokenStats> get sessionTokens => tokensNotifier;

  @override
  ValueListenable<AgentWorkspaceInfo?> get currentWorkspace =>
      workspaceNotifier;

  @override
  ValueListenable<bool> get fileAccessEnabled => fileAccessNotifier;

  @override
  AgentSession? get currentSession => null;

  @override
  String? get currentSessionId => null;

  @override
  AgentSessionStore? get sessionStore => null;

  @override
  AgentWorkspaceService get workspaceService => AgentWorkspaceService();

  @override
  bool get isInitialized => true;

  @override
  bool get isBusy => busyNotifier.value;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<void> send(
    String text, {
    String? displayText,
    bool addUserMessage = true,
  }) async {}

  @override
  void stop() {
    busyNotifier.value = false;
  }

  @override
  void resolveConfirmation(String msgId, String choice) {}

  @override
  Future<AgentSession> newSession() async => throw UnimplementedError();

  @override
  Future<void> switchSession(String id) async {}

  @override
  Future<bool> compactSession() async => false;

  @override
  void setFileAccessEnabled(bool enabled) {
    fileAccessNotifier.value = enabled;
  }

  @override
  void restoreConversation(List<AgentMessage> messages) {
    messagesNotifier.value = List<AgentMessage>.of(messages);
  }

  @override
  void clearConversation() {
    messagesNotifier.value = <AgentMessage>[];
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    messagesNotifier.dispose();
    busyNotifier.dispose();
    tokensNotifier.dispose();
    workspaceNotifier.dispose();
    fileAccessNotifier.dispose();
  }
}
