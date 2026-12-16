import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/fdroid/FdroidRepoDeepLink.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';
import 'package:gstore/core/fdroid/fdroid_repo_auto_sync.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/page/fdroid_repo/add_source_dialog.dart';
import 'package:gstore/page/fdroid_repo/logic.dart';
import 'package:gstore/page/fdroid_repo/view.dart';

/// 仅实现页面逻辑用到的内存服务，避免真实 Rust / 网络依赖。
class _FakeFdroidService implements IFdroidRepoService {
  _FakeFdroidService({List<FdroidSource>? initialSources}) {
    if (initialSources != null) _sources.addAll(initialSources);
  }

  final List<FdroidSource> _sources = [];
  final List<FdroidSource> added = [];
  final List<FdroidSource> updated = [];
  final List<String> deleted = [];
  int loadAllCount = 0;

  @override
  List<FdroidSource> get sources => List<FdroidSource>.unmodifiable(_sources);

  @override
  FdroidSource? get currentSource =>
      _sources.isEmpty ? null : _sources.firstWhere((s) => s.enabled, orElse: () => _sources.first);

  @override
  String identityKeyFor(FdroidSource source) => 'test:${source.id}';

  @override
  String? cachedBaseFor(FdroidSource source) => null;

  @override
  Future<void> ensureBaseFor(FdroidSource source) async {}

  @override
  Future<void> loadRepository({bool forceRefresh = false}) async {}

  @override
  Future<List<Map<String, dynamic>>> searchApps(
    String keyword, {
    int limit = 50,
  }) async =>
      const [];

  @override
  Future<Map<String, dynamic>?> getAppByPackageName(
    String packageName, {
    String? sourceId,
  }) async =>
      null;

  @override
  Future<List<Map<String, dynamic>>> getAllApps() async => const [];

  @override
  Future<int> getAppCount() async => 0;

  @override
  Future<List<FdroidSourceStat>> getStatistics() async => [
        for (final s in _sources)
          FdroidSourceStat(source: s, appCount: 7),
      ];

  @override
  Future<void> switchSource(String sourceId) async {}

  @override
  Future<void> addSource(FdroidSource source) async {
    added.add(source);
    _sources.add(source);
  }

  @override
  Future<void> updateSource(FdroidSource source) async {
    updated.add(source);
    final i = _sources.indexWhere((s) => s.id == source.id);
    if (i >= 0) _sources[i] = source;
  }

  @override
  Future<void> setSourceEnabled(String sourceId, bool enabled) async {
    final i = _sources.indexWhere((s) => s.id == sourceId);
    if (i >= 0) _sources[i] = _sources[i].copyWith(enabled: enabled);
  }

  @override
  Future<int> loadAllEnabled() async {
    loadAllCount++;
    return _sources.length;
  }

  @override
  Future<void> removeSource(String sourceId) async {
    deleted.add(sourceId);
    _sources.removeWhere((s) => s.id == sourceId);
  }

  @override
  Future<void> clearData() async {}
}

class _ManualTimer extends FdroidAutoSyncTimer {
  _ManualTimer(this.duration, this.onTick) : super(() {});

  final Duration duration;
  final void Function() onTick;
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeFdroidService service;
  _ManualTimer? lastTimer;

  setUp(() async {
    await ModuleManager.instance.clear();
    service = _FakeFdroidService();
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    FdroidRepoNotifier.debugPendingDeepLinkReader = null;
    FdroidRepoNotifier.debugRepoMetaLoader =
        (FdroidSource source) async => <String, dynamic>{};
    lastTimer = null;
    FdroidRepoNotifier.debugAutoSyncSchedulerOverride =
        FdroidRepoAutoSyncScheduler(
      loader: () async => 0,
      timerFactory: (duration, tick) {
        final timer = _ManualTimer(duration, tick);
        lastTimer = timer;
        return timer;
      },
    )..resetForTest();
  });

  tearDown(() async {
    FdroidRepoNotifier.debugPendingDeepLinkReader = null;
    FdroidRepoNotifier.debugRepoMetaLoader = null;
    FdroidRepoNotifier.debugAutoSyncSchedulerOverride?.resetForTest();
    FdroidRepoNotifier.debugAutoSyncSchedulerOverride = null;
    await ModuleManager.instance.clear();
  });

  Future<BuildContext> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ),
    );
    return tester.element(find.byType(Scaffold));
  }

  Future<void> pumpRepoPage(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: const FdroidRepoPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('深链消费与确认', () {
    test('start 消费待处理深链但不自动加源；重复 start 可再次消费', () async {
      FdroidRepoDeepLink? pending = const FdroidRepoDeepLink(
        url: 'https://third.example/fdroid/repo',
        fingerprint: 'AABB',
      );
      FdroidRepoNotifier.debugPendingDeepLinkReader = () async {
        final link = pending;
        pending = null;
        return link;
      };

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(fdroidRepoProvider);
      final notifier = container.read(fdroidRepoProvider.notifier);

      await notifier.start();
      expect(service.added, isEmpty, reason: '深链绝不能自动静默加源');

      final first = notifier.takePendingDeepLink();
      expect(first?.url, 'https://third.example/fdroid/repo');
      expect(first?.fingerprint, 'AABB');
      expect(notifier.takePendingDeepLink(), isNull);

      pending = const FdroidRepoDeepLink(
        url: 'http://lan.example/fdroid/repo',
      );
      await notifier.start();
      final second = notifier.takePendingDeepLink();
      expect(second?.url, 'http://lan.example/fdroid/repo');
    });

    testWidgets('确认弹层预填 url/name/fingerprint，用户提交后才保存', (tester) async {
      final context = await pumpHost(tester);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(fdroidRepoProvider);
      final notifier = container.read(fdroidRepoProvider.notifier);

      final future = notifier.confirmDeepLinkSource(
        context,
        const FdroidRepoDeepLink(
          url: 'https://third.example/fdroid/repo',
          fingerprint: 'ABCD',
        ),
      );
      await tester.pumpAndSettle();

      final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields[0].controller!.text, 'https://third.example/fdroid/repo');
      expect(fields[1].controller!.text, 'third.example');
      expect(find.text('AB:CD'), findsOneWidget);
      expect(service.added, isEmpty);

      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      await future;

      expect(service.added, hasLength(1));
      final added = service.added.single;
      expect(added.name, 'third.example');
      expect(added.repoUrl, 'https://third.example/fdroid/repo');
      expect(added.fingerprint, 'ABCD');
      expect(added.priority, 1);
    });

    testWidgets('页面启动后自动弹出深链确认弹层（用户确认前不保存）', (tester) async {
      FdroidRepoDeepLink? pending = const FdroidRepoDeepLink(
        url: 'https://deeplink.example/fdroid/repo',
        fingerprint: 'CAFE',
      );
      FdroidRepoNotifier.debugPendingDeepLinkReader = () async {
        final link = pending;
        pending = null;
        return link;
      };

      await pumpRepoPage(tester);

      expect(find.text('添加 F-Droid 源'), findsOneWidget);
      final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields[0].controller!.text, 'https://deeplink.example/fdroid/repo');
      expect(fields[1].controller!.text, 'deeplink.example');
      expect(service.added, isEmpty);

      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      expect(service.added, hasLength(1));
      expect(service.added.single.fingerprint, 'CAFE');
    });
  });

  group('Archive 地址配置', () {
    test('parseArchiveUrl 校验并归一化 http/https/fdroidrepo(s)', () {
      expect(AddSourceDialog.parseArchiveUrl(''), isNull);
      expect(
        AddSourceDialog.parseArchiveUrl(
          'https://archive.example.com/fdroid/repo/',
        ),
        'https://archive.example.com/fdroid/repo',
      );
      expect(
        AddSourceDialog.parseArchiveUrl(
          'fdroidrepos://archive.example.com/fdroid/repo?fingerprint=AB12',
        ),
        'https://archive.example.com/fdroid/repo',
      );
      expect(
        AddSourceDialog.parseArchiveUrl('fdroidrepo://192.168.1.5:8080/fdroid'),
        'http://192.168.1.5:8080/fdroid',
      );
      expect(AddSourceDialog.parseArchiveUrl('ftp://example.com/repo'), isNull);
      expect(AddSourceDialog.parseArchiveUrl('not a url'), isNull);
    });

    testWidgets('添加源可填写 Archive 地址并随 AddSourceResult 返回', (tester) async {
      AddSourceResult? captured;
      await tester.pumpWidget(
        MaterialApp(
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  captured = await AddSourceDialog.show(ctx);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).first,
        'https://main.example/fdroid/repo',
      );
      await tester.enterText(
        find.byType(TextField).at(2),
        'fdroidrepos://archive.example/fdroid/repo',
      );
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.url, 'https://main.example/fdroid/repo');
      expect(captured!.archiveUrl, 'https://archive.example/fdroid/repo');
    });

    testWidgets('非法 Archive 地址被拦截，不提交', (tester) async {
      AddSourceResult? captured;
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  captured = await AddSourceDialog.show(ctx);
                  done = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).first,
        'https://main.example/fdroid/repo',
      );
      await tester.enterText(find.byType(TextField).at(2), 'ftp://bad.example/x');
      await tester.tap(find.text('添加'));
      await tester.pump();

      expect(done, isFalse);
      expect(captured, isNull);
      expect(find.byType(AddSourceDialog), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('编辑源带入 Archive，保存后写回且支持清空', (tester) async {
      final original = FdroidSource(
        id: 's1',
        name: '源一',
        repoUrl: 'https://main.example/fdroid/repo',
        priority: 2,
        archiveUrl: 'https://old-archive.example/fdroid/repo',
      );
      service._sources.add(original);
      final context = await pumpHost(tester);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(fdroidRepoProvider);
      final notifier = container.read(fdroidRepoProvider.notifier);

      var future = notifier.editSource(context, original);
      await tester.pumpAndSettle();
      var fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(
        fields[2].controller!.text,
        'https://old-archive.example/fdroid/repo',
      );
      await tester.enterText(
        find.byType(TextField).at(2),
        'fdroidrepos://new-archive.example/fdroid/repo',
      );
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      await future;

      expect(service.updated, hasLength(1));
      expect(
        service.updated.last.archiveUrl,
        'https://new-archive.example/fdroid/repo',
      );

      // 再次编辑并清空 Archive 字段
      final updatedSource = service.sources.single;
      future = notifier.editSource(context, updatedSource);
      await tester.pumpAndSettle();
      fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(
        fields[2].controller!.text,
        'https://new-archive.example/fdroid/repo',
      );
      await tester.enterText(find.byType(TextField).at(2), '');
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      await future;

      expect(service.updated, hasLength(2));
      expect(service.updated.last.archiveUrl, isNull);
    });
  });

  group('源优先级与健康展示', () {
    testWidgets('设置优先级弹层更新源并刷新列表；统计展示失败/校验/镜像信息', (tester) async {
      final source = FdroidSource(
        id: 's1',
        name: '源一',
        repoUrl: 'https://main.example/fdroid/repo',
        priority: 5,
      );
      service._sources.add(source);
      FdroidRepoNotifier.debugRepoMetaLoader =
          (FdroidSource s) async => <String, dynamic>{
                'fail_count': 2,
                'last_error': 'timeout',
                'verified': false,
                'mirrors': ['https://mirror.example/repo'],
                'fingerprint': 'AABBCCDDEEFF0011',
              };

      await pumpRepoPage(tester);

      expect(find.textContaining('优先级 5'), findsWidgets);
      expect(find.textContaining('失败 2 次'), findsOneWidget);
      expect(find.textContaining('最近错误：timeout'), findsOneWidget);
      expect(find.textContaining('校验未通过'), findsOneWidget);
      expect(find.textContaining('声明镜像 1 条'), findsOneWidget);

      await tester.ensureVisible(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置优先级'));
      await tester.pumpAndSettle();
      expect(find.text('设置优先级'), findsOneWidget);
      expect(find.text('源：源一'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, '1');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(service.updated, hasLength(1));
      expect(service.updated.single.priority, 1);
      expect(find.textContaining('优先级 1'), findsWidgets);
    });

    test('setSourcePriority 拒绝负数并直接更新 service', () async {
      final source = FdroidSource(
        id: 's1',
        name: '源一',
        repoUrl: 'https://main.example/fdroid/repo',
        priority: 3,
      );
      service._sources.add(source);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(fdroidRepoProvider);
      final notifier = container.read(fdroidRepoProvider.notifier);

      await notifier.setSourcePriority(source, -1);
      expect(service.updated, isEmpty);

      await notifier.setSourcePriority(source, 0);
      expect(service.updated.single.priority, 0);
      expect(notifier.state.sources.single.priority, 0);
    });
  });

  group('自动同步设置入口', () {
    setUp(() async {
      ConfigStore.instance.resetForTest();
      await ConfigStore.instance.initialize(
        storages: <ConfigStorage>[MemoryConfigStorage()],
      );
      ConfigRegistry.registerAll(ConfigService.instance);
      await ConfigService.instance.ensureReady();
    });

    tearDown(() async {
      await ConfigService.instance.resetForTest();
      ConfigStore.instance.resetForTest();
    });

    testWidgets('选择 6 小时后写配置并启停调度器；页面销毁不再停止应用级调度器', (tester) async {
      final scheduler = FdroidRepoNotifier.debugAutoSyncSchedulerOverride!;
      await pumpRepoPage(tester);
      expect(find.textContaining('自动同步：关闭'), findsOneWidget);
      expect(scheduler.isActive, isFalse);

      await tester.tap(find.textContaining('自动同步：关闭'));
      await tester.pumpAndSettle();
      expect(find.text('自动同步'), findsOneWidget);
      expect(find.text('每 6 小时'), findsOneWidget);

      await tester.tap(find.text('每 6 小时'));
      await tester.pumpAndSettle();
      // ConfigService 的 fake 后端由 setUp 注入，widget 测试中让真实异步完成。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();

      final savedHours = await tester.runAsync(
        () => ConfigService.instance.getT<int>(
          ConfigKeys.fdroidAutoSyncIntervalHours,
        ),
      );
      expect(savedHours, 6);
      expect(scheduler.intervalHours, 6);
      expect(scheduler.isActive, isTrue);
      expect(lastTimer?.duration, const Duration(hours: 6));
      expect(find.text('自动同步：每 6 小时'), findsOneWidget);

      // 页面销毁 → notifier 仅解除监听；应用级调度器与定时器继续运行
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(scheduler.isActive, isTrue);
      expect(lastTimer?.cancelled, isFalse);
      scheduler.stop();
      expect(lastTimer?.cancelled, isTrue);
    });
  });
}
