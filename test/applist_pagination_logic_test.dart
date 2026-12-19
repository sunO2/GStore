/// Guards the second-page pagination append path of `ApplistNotifier`:
///  * the successful append and `isLoadingMore: false` land in ONE state commit
///    (no intermediate `apps=40 && isLoadingMore=true` notification);
///  * `categories` keeps the exact same List instance when page 1 introduces no
///    new category, and updates when it does;
///  * `updateStates` preserves old apps' flags and only queries UpdateManager
///    for the newly appended rows, while keeping keys complete;
///  * error / empty-page paths still reset `isLoadingMore` to false.
library;

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/page/home/tab/applist/logic.dart';
import 'package:gstore/page/home/tab/applist/state.dart';

import 'support/discovery_facade_seams.dart';

AggregatedAppInfo _row(int i, {List<String>? category}) => AggregatedAppInfo(
  addedAppInfo: AddedAppInfo(
    id: i + 1,
    channelId: i.isEven ? 'fdroid' : 'github',
    appId: 'com.app.$i',
    addTime: 1000 + i,
  ),
  appInfo: AppSummary(
    appId: 'com.app.$i',
    name: 'com.app.$i',
    user: '',
    repositories: '',
    icon: '',
    des: '',
    category: category,
  ),
  channel: i.isEven ? ChannelType.fdroid : ChannelType.github,
  channelCode: i.isEven ? 'fdroid' : 'github',
);

AppUpdateInfo _updateInfo(String appId) => AppUpdateInfo(
  channelId: 'fdroid',
  appId: appId,
  appName: appId,
  packageName: appId,
  installedVersion: '1.0.0',
  latestVersion: '2.0.0',
  latestDownload: DownloadInfo(
    url: 'https://example.com/$appId.apk',
    name: '$appId.apk',
  ),
);

class _PagedBackend implements AddedAppsBackend {
  _PagedBackend({required this.rows});

  final List<AggregatedAppInfo> rows;
  int pageCalls = 0;
  bool throwOnPage = false;
  bool returnEmpty = false;

  /// When set, `page()` waits for it before answering.
  Completer<void>? gate;

  @override
  Future<(List<AggregatedAppInfo>, int)> page({
    required int offset,
    required int limit,
  }) async {
    pageCalls++;
    final g = gate;
    if (g != null) await g.future;
    if (throwOnPage) throw StateError('page failed (test)');
    final total = rows.length;
    if (returnEmpty) return (<AggregatedAppInfo>[], total);
    if (offset >= total || limit <= 0) {
      return (<AggregatedAppInfo>[], total);
    }
    final end = math.min(offset + limit, total);
    return (rows.sublist(offset, end), total);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'unexpected backend call: ${invocation.memberName}',
  );
}

/// Boots an `ApplistNotifier` in its own container. Without an
/// `IAggregateService` bound, `_init` short-circuits and never auto-loads.
Future<(ApplistNotifier, ProviderContainer)> _boot() async {
  final notifier = ApplistNotifier();
  final container = ProviderContainer(
    overrides: [applistProvider.overrideWith(() => notifier)],
  );
  container.read(applistProvider);
  container.listen(applistProvider, (_, __) {});
  await pumpEventQueue();
  return (notifier, container);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await ModuleManager.instance.clear();
  });

  tearDown(() async {
    AddedAppsFacade.backendOverride = null;
    await ModuleManager.instance.clear();
  });

  test('第二页成功追加与 isLoadingMore=false 在同一次 state 提交中', () async {
    final backend = _PagedBackend(rows: [for (var i = 0; i < 40; i++) _row(i)]);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);

    await notifier.loadAggregatedApps();
    expect(notifier.state.apps, hasLength(20));
    expect(notifier.state.isLoadingMore, isFalse);

    final transitions = <ApplistState>[];
    container.listen(applistProvider, (_, next) => transitions.add(next));

    final gate = Completer<void>();
    backend.gate = gate;
    final more = notifier.loadMoreApps();
    await pumpEventQueue();

    // Trigger start still emits one isLoadingMore=true notification.
    expect(transitions, hasLength(1));
    expect(transitions.single.isLoadingMore, isTrue);
    expect(transitions.single.apps, hasLength(20));

    gate.complete();
    await more;
    await pumpEventQueue();

    expect(
      transitions,
      hasLength(2),
      reason:
          'append + isLoadingMore=false must be one commit (no third notify)',
    );
    expect(transitions[1].apps, hasLength(40));
    expect(transitions[1].isLoadingMore, isFalse);
    expect(
      transitions.where((s) => s.apps.length == 40 && s.isLoadingMore),
      isEmpty,
      reason: 'must not emit an intermediate appended state with loading=true',
    );
    expect(notifier.state.apps, hasLength(40));
    expect(notifier.state.isLoadingMore, isFalse);
  });

  test('第二页未引入新分类时 categories 复用旧 List 引用', () async {
    final rows = [
      for (var i = 0; i < 20; i++) _row(i, category: const ['Tools']),
      for (var i = 20; i < 40; i++) _row(i, category: const ['Tools']),
    ];
    final backend = _PagedBackend(rows: rows);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);

    await notifier.loadAggregatedApps();
    final oldCategories = notifier.state.categories;
    expect(oldCategories, ['Tools']);

    await notifier.loadMoreApps();
    expect(notifier.state.apps, hasLength(40));
    expect(
      identical(oldCategories, notifier.state.categories),
      isTrue,
      reason: 'same sorted category content must keep the old List instance',
    );
  });

  test('第二页引入新分类时 categories 更新', () async {
    final rows = [
      for (var i = 0; i < 20; i++) _row(i, category: const ['Tools']),
      for (var i = 20; i < 40; i++) _row(i, category: const ['Games']),
    ];
    final backend = _PagedBackend(rows: rows);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);

    await notifier.loadAggregatedApps();
    final oldCategories = notifier.state.categories;
    expect(oldCategories, ['Tools']);

    await notifier.loadMoreApps();
    expect(notifier.state.apps, hasLength(40));
    expect(notifier.state.categories, ['Games', 'Tools']);
    expect(identical(oldCategories, notifier.state.categories), isFalse);
  });

  test('追加时保留旧 apps 的 updateStates 并为新 apps 补齐键值', () async {
    final oldManager = UpdateManagerService()
      ..debugSetState(updateList: [_updateInfo('com.app.0')]);
    ModuleManager.instance.bind<UpdateManagerService>(oldManager);
    ModuleManager.instance.bindByType(IAggregateService, RecordingAggregate());

    final backend = _PagedBackend(rows: [for (var i = 0; i < 40; i++) _row(i)]);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);
    await pumpEventQueue();

    expect(notifier.state.apps, hasLength(20));
    expect(notifier.state.updateStates['com.app.0'], isTrue);

    // Swap the manager state without notifying the old stream: the old app
    // flag must come from state.updateStates, while page-1 rows are queried
    // against the current manager.
    final newManager = UpdateManagerService()
      ..debugSetState(updateList: [_updateInfo('com.app.35')]);
    ModuleManager.instance.bind<UpdateManagerService>(newManager);

    await notifier.loadMoreApps();
    expect(notifier.state.apps, hasLength(40));

    final states = notifier.state.updateStates;
    expect(
      states['com.app.0'],
      isTrue,
      reason: 'old app flags are preserved, not re-queried on append',
    );
    expect(states['com.app.35'], isTrue, reason: 'new app queried');
    expect(states['com.app.20'], isFalse);
    for (final app in notifier.state.apps) {
      expect(
        states.containsKey(app.appInfo.appId),
        isTrue,
        reason: 'updateStates must cover every loaded app id',
      );
    }
  });

  test('第二页异常时 isLoadingMore 回到 false 且不推进/丢行', () async {
    final backend = _PagedBackend(rows: [for (var i = 0; i < 40; i++) _row(i)]);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);

    await notifier.loadAggregatedApps();
    backend.throwOnPage = true;
    await notifier.loadMoreApps();

    expect(notifier.state.isLoadingMore, isFalse);
    expect(notifier.state.apps, hasLength(20));
    expect(
      notifier.hasMore,
      isTrue,
      reason: 'failed page must not advance cursor',
    );
  });

  test('第二页返回空时 isLoadingMore 回到 false 且对齐总数', () async {
    final backend = _PagedBackend(rows: [for (var i = 0; i < 40; i++) _row(i)]);
    AddedAppsFacade.backendOverride = backend;
    final (notifier, container) = await _boot();
    addTearDown(container.dispose);

    await notifier.loadAggregatedApps();
    backend.returnEmpty = true;
    await notifier.loadMoreApps();

    expect(notifier.state.isLoadingMore, isFalse);
    expect(notifier.state.apps, hasLength(20));
    expect(
      notifier.hasMore,
      isFalse,
      reason: 'empty page aligns _loadedOffset with total to avoid loops',
    );
  });
}
