/// Agent A 下载管理 Provider/状态/动作/服务寻址优化回归测试。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/catalog/catalog_facade.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/model/AppSummary.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/ModuleManager.dart' show RustModuleInstance;
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:mockito/mockito.dart';

DownloadTask _task(
  int? id, {
  String? moduleTaskId,
  String appId = 'com.example.app',
  String appName = '示例',
  String version = '1.0.0',
  String fileName = 'app.apk',
  String? filePath,
  String url = 'https://example.test/app.apk',
  int total = 100,
  int received = 0,
  DownloadStatusEnum status = DownloadStatusEnum.paused,
  int speedBps = 0,
  int? etaSec,
  String? error,
  String resourceId = '',
  String resourceVersion = '',
  String kind = '',
  int retries = 0,
  String? expectedSha256,
  String? actualSha256,
  String? failKind,
  String? queueReason,
  Map<String, String> headers = const {},
  int lastStartedAt = 0,
  DateTime? createdAt,
  DateTime? updatedAt,
}) {
  return DownloadTask(
    id: id,
    moduleTaskId: moduleTaskId,
    appId: appId,
    appName: appName,
    version: version,
    fileName: fileName,
    url: url,
    filePath: filePath ?? '/tmp/does-not-exist-$id-$fileName',
    total: total,
    received: received,
    status: status,
    speedBps: speedBps,
    etaSec: etaSec,
    error: error,
    segments: null,
    headers: headers,
    installAfterDownload: false,
    lastStartedAt: lastStartedAt,
    createdAt: createdAt ?? DateTime.fromMillisecondsSinceEpoch(1000),
    updatedAt: updatedAt ?? DateTime.fromMillisecondsSinceEpoch(1000),
    retries: retries,
    kind: kind,
    resourceId: resourceId,
    resourceVersion: resourceVersion,
    expectedSha256: expectedSha256,
    actualSha256: actualSha256,
    failKind: failKind,
    queueReason: queueReason,
  );
}

class _FakeDownloadService implements IDownloadService {
  _FakeDownloadService([Iterable<DownloadTask> tasks = const []])
      : _tasks = List<DownloadTask>.of(tasks);

  final List<DownloadTask> _tasks;
  int listTasksCalls = 0;
  Completer<List<DownloadTask>>? listGate;
  Object? listError;
  int watchAllCalls = 0;
  final List<int> watchCalls = <int>[];
  final List<String> taskCalls = <String>[];
  final List<String> legacyCalls = <String>[];
  final Map<String, Object> errors = <String, Object>{};
  void Function(String action, DownloadTask task)? hook;
  final StreamController<DownloadTask> _watchAll =
      StreamController<DownloadTask>.broadcast();

  String keyOf(DownloadTask task) =>
      task.moduleTaskId ?? (task.id == null ? 'null' : 'id:${task.id}');

  Future<void> dispose() => _watchAll.close();

  void _checkError(String action, String key) {
    final specific = errors['$action:$key'];
    final general = errors[action];
    final error = specific ?? general;
    if (error != null) throw error;
  }

  DownloadTask _replace(DownloadTask original, DownloadTask next) {
    final index = _tasks.indexWhere((t) =>
        t.id == original.id && t.moduleTaskId == original.moduleTaskId);
    if (index >= 0) {
      _tasks[index] = next;
      return next;
    }
    return original;
  }

  void _remove(DownloadTask original) {
    _tasks.removeWhere((t) =>
        t.id == original.id && t.moduleTaskId == original.moduleTaskId);
  }

  Future<void> _taskAction(
    String action,
    DownloadTask task,
    void Function() apply,
  ) async {
    final key = keyOf(task);
    taskCalls.add('$action:$key');
    hook?.call(action, task);
    _checkError(action, key);
    apply();
  }

  void emit(DownloadTask task) {
    final index = _tasks.indexWhere((t) => t.id == task.id);
    if (index >= 0) _tasks[index] = task;
    _watchAll.add(task);
  }

  @override
  Future<List<DownloadTask>> listTasks() async {
    listTasksCalls++;
    final gate = listGate;
    if (gate != null) {
      return List<DownloadTask>.of(await gate.future);
    }
    final error = listError;
    if (error != null) throw error;
    return List<DownloadTask>.of(_tasks);
  }

  @override
  Stream<DownloadTask> watchAll() {
    watchAllCalls++;
    return _watchAll.stream;
  }

  @override
  Stream<DownloadTask> watch(int id) {
    watchCalls.add(id);
    return const Stream<DownloadTask>.empty();
  }

  @override
  Future<DownloadTask?> getTask(int id) async =>
      _tasks.where((t) => t.id == id).firstOrNull;

  Future<void> pauseTask(DownloadTask task) => _taskAction(
        'pause',
        task,
        () => _replace(
          task,
          task.copyWith(status: DownloadStatusEnum.paused),
        ),
      );

  Future<void> resumeTask(DownloadTask task) => _taskAction(
        'resume',
        task,
        () => _replace(
          task,
          task.copyWith(status: DownloadStatusEnum.downloading),
        ),
      );

  Future<void> cancelTask(DownloadTask task) => _taskAction(
        'cancel',
        task,
        () => _replace(
          task,
          task.copyWith(status: DownloadStatusEnum.cancelled),
        ),
      );

  Future<void> retryTask(DownloadTask task) => _taskAction(
        'retry',
        task,
        () => _replace(
          task,
          task.copyWith(status: DownloadStatusEnum.downloading),
        ),
      );

  Future<void> restartTask(DownloadTask task) => _taskAction(
        'restart',
        task,
        () => _replace(
          task,
          task.copyWith(status: DownloadStatusEnum.downloading),
        ),
      );

  Future<void> removeTask(DownloadTask task) => _taskAction(
        'remove',
        task,
        () => _remove(task),
      );

  @override
  Future<void> pause(int id) async => legacyCalls.add('pause:$id');
  @override
  Future<void> resume(int id) async => legacyCalls.add('resume:$id');
  @override
  Future<void> cancel(int id) async => legacyCalls.add('cancel:$id');
  @override
  Future<void> retry(int id) async => legacyCalls.add('retry:$id');
  @override
  Future<void> restart(int id) async => legacyCalls.add('restart:$id');
  @override
  Future<void> remove(int id) async => legacyCalls.add('remove:$id');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCatalogBackend implements CatalogBackend {
  final Map<String, Completer<AppSummary?>> completers =
      <String, Completer<AppSummary?>>{};
  final Map<String, AppSummary?> results = <String, AppSummary?>{};
  final Set<String> failOnce = <String>{};
  final List<String> requested = <String>[];
  final Map<String, int> calls = <String, int>{};
  int active = 0;
  int maxActive = 0;

  AppSummary _summary(String appId, {String? name}) => AppSummary(
        appId: appId,
        name: name ?? '应用 $appId',
        user: '',
        repositories: '',
        icon: '',
        des: '',
      );

  Completer<AppSummary?> gate(String appId) =>
      completers.putIfAbsent(appId, Completer<AppSummary?>.new);

  void setResult(String appId, AppSummary? summary) {
    results[appId] = summary;
  }

  @override
  Future<AppSummary?> getApp(String appId) async {
    requested.add(appId);
    calls[appId] = (calls[appId] ?? 0) + 1;
    active++;
    if (active > maxActive) maxActive = active;
    try {
      final completer = completers[appId];
      if (completer != null && !completer.isCompleted) {
        return await completer.future;
      }
      if (failOnce.remove(appId)) {
        throw Exception('catalog fail $appId');
      }
      return results.containsKey(appId) ? results[appId] : _summary(appId);
    } finally {
      active--;
    }
  }

  void complete(String appId, {AppSummary? summary}) {
    gate(appId).complete(summary ?? _summary(appId));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(
  _FakeDownloadService service, {
  CatalogBackend? catalog,
}) {
  ModuleManager.instance.bind<IDownloadService>(service);
  return ProviderContainer(
    overrides: [
      if (catalog != null)
        downloadCatalogFacadeProvider.overrideWithValue(
          CatalogFacade(frb: catalog),
        ),
    ],
  );
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _FakeModuleHandle extends Mock implements ModuleHandle {}

class _FakeRustModuleInstance extends Mock implements RustModuleInstance {}

class _FakeFacadeBackend implements DownloadBackend {
  final List<String> calls = <String>[];
  final StreamController<rust.DownloadTaskDto> events =
      StreamController<rust.DownloadTaskDto>.broadcast();

  void _record(String value) => calls.add(value);

  @override
  Future<int> start(rust.DownloadStartRequest request) async => 1;
  @override
  Future<List<rust.DownloadTaskDto>> list() async => const [];
  @override
  Future<rust.DownloadTaskDto?> get(String moduleTaskId) async => null;
  @override
  Future<void> pause(String moduleTaskId) async => _record('pause:$moduleTaskId');
  @override
  Future<void> resume(String moduleTaskId) async =>
      _record('resume:$moduleTaskId');
  @override
  Future<void> cancel(String moduleTaskId) async =>
      _record('cancel:$moduleTaskId');
  @override
  Future<void> retry(String moduleTaskId) async =>
      _record('retry:$moduleTaskId');
  @override
  Future<void> restart(String moduleTaskId) async =>
      _record('restart:$moduleTaskId');
  @override
  Future<void> remove(String moduleTaskId) async =>
      _record('remove:$moduleTaskId');
  @override
  Stream<rust.DownloadTaskDto> watchAll() => events.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Future<Set<int>> Function(List<(int, String)>) originalScanner;
  late Future<void> Function(List<String>) originalDeleteBatch;

  setUp(() async {
    await ModuleManager.instance.clear();
    originalScanner = DownloadManagerNotifier.scanMissingFiles;
    originalDeleteBatch = DownloadManagerNotifier.deleteFilesBatch;
  });

  tearDown(() async {
    DownloadManagerNotifier.scanMissingFiles = originalScanner;
    DownloadManagerNotifier.deleteFilesBatch = originalDeleteBatch;
    DownloadFacade.backendOverride = null;
    RustDownloadService.instance.resetCoreReadyForTest();
    ModuleBootstrap.instance.debugReset();
    await ModuleManager.instance.clear();
  });

  group('DownloadPageState 契约与回退计算', () {
    test('默认字段兼容手工构造，effective* 缺缓存自动计算', () {
      final completed = _task(
        1,
        appId: 'com.example.a',
        status: DownloadStatusEnum.completed,
        received: 100,
      );
      final failed = _task(
        2,
        appId: 'com.example.b',
        status: DownloadStatusEnum.failed,
      );
      final state = DownloadPageState(
        groups: [
          [completed],
          [failed],
        ],
        latestGroups: [
          [completed],
          [failed],
        ],
      );

      expect(state.hasLoaded, isTrue);
      expect(state.isLoading, isFalse);
      expect(state.batchBusy, isFalse);
      expect(state.errorMessage, isNull);

      expect(state.effectiveGroupKeys, [
        downloadGroupKey(completed),
        downloadGroupKey(failed),
      ]);
      expect(state.groupFor(downloadGroupKey(completed)), [completed]);
      expect(state.groupFor('missing'), isEmpty);
      expect(state.effectiveOverview.completed, 1);
      expect(state.effectiveOverview.failed, 1);
      expect(state.effectiveOverview.totalTasks, 2);
      expect(state.effectiveFilterCounts[DownloadFilter.all], 2);
      expect(state.effectiveFilterCounts[DownloadFilter.completed], 1);
      expect(state.effectiveFilterCounts[DownloadFilter.failed], 1);
      expect(state.effectiveFilterCounts[DownloadFilter.downloading], 0);
      final summary = state.groupSummaryFor(downloadGroupKey(completed));
      expect(summary.total, 1);
      expect(summary.completed, 1);

      final withError = state.copyWith(
        isLoading: true,
        errorMessage: 'boom',
        batchBusy: true,
      );
      expect(withError.errorMessage, 'boom');
      expect(withError.isLoading, isTrue);
      expect(withError.batchBusy, isTrue);
      expect(withError.copyWith(errorMessage: null).errorMessage, isNull);
    });
  });

  group('加载 / 错误 / 生命周期', () {
    test('初始 hasLoaded=false；首次加载经历 loading 后成功置位', () async {
      final tasks = [
        _task(1, appId: '', resourceId: 'res', status: DownloadStatusEnum.paused),
      ];
      final service = _FakeDownloadService(tasks);
      final gate = Completer<List<DownloadTask>>();
      service.listGate = gate;
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);

      expect(container.read(downloadManagerProvider).hasLoaded, isFalse);
      expect(container.read(downloadManagerProvider).isLoading, isFalse);

      final future = notifier.load();
      await pumpEventQueue();
      expect(container.read(downloadManagerProvider).isLoading, isTrue);
      expect(container.read(downloadManagerProvider).hasLoaded, isFalse);

      service.listGate = null;
      gate.complete(tasks);
      await future;

      final state = container.read(downloadManagerProvider);
      expect(state.isLoading, isFalse);
      expect(state.hasLoaded, isTrue);
      expect(state.errorMessage, isNull);
      expect(state.groups.expand((g) => g), hasLength(1));
    });

    test('首次加载失败不抛异常并给出 errorMessage；重试成功清空错误', () async {
      final service = _FakeDownloadService([
        _task(1, appId: '', resourceId: 'res'),
      ]);
      service.listError = Exception('list failed');
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);

      await notifier.load();
      var state = container.read(downloadManagerProvider);
      expect(state.hasLoaded, isFalse);
      expect(state.isLoading, isFalse);
      expect(state.errorMessage, isNotNull);
      expect(state.errorMessage, contains('list failed'));

      service.listError = null;
      await notifier.loadTasks(force: true);
      state = container.read(downloadManagerProvider);
      expect(state.hasLoaded, isTrue);
      expect(state.errorMessage, isNull);
      expect(state.groups.expand((g) => g), hasLength(1));
    });

    test('已加载后刷新失败保留旧数据并设置 errorMessage', () async {
      final service = _FakeDownloadService([
        _task(1, appId: '', resourceId: 'res'),
      ]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);

      await notifier.load();
      expect(container.read(downloadManagerProvider).groups, isNotEmpty);

      service.listError = Exception('refresh failed');
      await notifier.loadTasks(force: true);
      final state = container.read(downloadManagerProvider);
      expect(state.hasLoaded, isTrue);
      expect(state.isLoading, isFalse);
      expect(state.groups.expand((g) => g), hasLength(1));
      expect(state.errorMessage, contains('refresh failed'));

      service.listError = null;
      await notifier.loadTasks();
      expect(container.read(downloadManagerProvider).errorMessage, isNull);
    });

    test('dispose 后异步加载完成不再写 state 且不抛异常', () async {
      final service = _FakeDownloadService([
        _task(1, appId: '', resourceId: 'res'),
      ]);
      final gate = Completer<List<DownloadTask>>();
      service.listGate = gate;
      addTearDown(service.dispose);
      final container = _container(service);
      final notifier = container.read(downloadManagerProvider.notifier);
      final future = notifier.load();
      await pumpEventQueue();

      container.dispose();
      service.listGate = null;
      gate.complete([
        _task(1, appId: '', resourceId: 'res'),
      ]);
      await expectLater(future, completes);
    });

    test('setFilter 相同筛选 no-op；切换只发布一次', () async {
      final service = _FakeDownloadService([
        _task(1, appId: 'a', status: DownloadStatusEnum.failed),
        _task(2, appId: 'b', status: DownloadStatusEnum.completed, received: 100),
      ]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      var emissions = 0;
      final sub = container.listen(downloadManagerProvider, (_, __) {
        emissions++;
      });
      addTearDown(sub.close);

      notifier.setFilter(DownloadFilter.all);
      expect(emissions, 0);

      notifier.setFilter(DownloadFilter.failed);
      expect(emissions, 1);
      final state = container.read(downloadManagerProvider);
      expect(state.groups.expand((g) => g).map((t) => t.id), [1]);

      notifier.setFilter(DownloadFilter.failed);
      expect(emissions, 1);
    });

    test('相同 missing 集合不重复发布 state', () async {
      final completed = _task(
        1,
        appId: 'com.example.done',
        status: DownloadStatusEnum.completed,
        received: 100,
        filePath: '/tmp/does-not-exist-missing.apk',
      );
      final service = _FakeDownloadService([completed]);
      addTearDown(service.dispose);
      DownloadManagerNotifier.scanMissingFiles = (entries) async => <int>{1};
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await _waitUntil(
        () => container.read(downloadManagerProvider).missingFileIds.contains(1),
      );

      var emissions = 0;
      final sub = container.listen(downloadManagerProvider, (_, __) {
        emissions++;
      });
      addTearDown(sub.close);

      await notifier.load();
      await pumpEventQueue();
      expect(container.read(downloadManagerProvider).missingFileIds, {1});
      expect(emissions, 0);
    });
  });

  group('派生缓存引用稳定与 _onTaskUpdate', () {
    test('无变化刷新不发布 state；只更新变化组并复用其它组引用', () async {
      final a1 = _task(
        1,
        appId: 'com.example.a',
        status: DownloadStatusEnum.downloading,
        received: 10,
        speedBps: 100,
      );
      final a2 = _task(
        2,
        appId: 'com.example.a',
        status: DownloadStatusEnum.paused,
        fileName: 'a2.apk',
      );
      final b1 = _task(
        3,
        appId: 'com.example.b',
        status: DownloadStatusEnum.paused,
        fileName: 'b1.apk',
      );
      final service = _FakeDownloadService([a1, a2, b1]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      final initial = container.read(downloadManagerProvider);
      final keyA = downloadGroupKey(a1);
      final keyB = downloadGroupKey(b1);
      expect(initial.orderedGroupKeys, [keyA, keyB]);
      expect(initial.groupsByKey[keyA], isNotNull);
      expect(initial.overviewCache, isNotNull);
      expect(initial.filterCountsCache, isNotNull);
      expect(initial.groupSummariesCache, isNotNull);
      final oldGroupA = initial.groupFor(keyA);
      final oldGroupB = initial.groupFor(keyB);
      final oldSummaryA = initial.groupSummaryFor(keyA);
      final oldSummaryB = initial.groupSummaryFor(keyB);
      final oldOverview = initial.overviewCache;
      final oldCounts = initial.filterCountsCache;
      final oldKeys = initial.orderedGroupKeys;
      expect(oldGroupA, hasLength(2));

      var emissions = 0;
      final sub = container.listen(downloadManagerProvider, (_, __) {
        emissions++;
      });
      addTearDown(sub.close);

      await notifier.loadTasks();
      await pumpEventQueue();
      expect(emissions, 0, reason: '无变化刷新不得发布 state');

      // 仅更新组 A 内任务进度/速度。
      final updatedA1 = a1.copyWith(received: 50, speedBps: 999);
      service.emit(updatedA1);
      await _waitUntil(
        () =>
            container.read(downloadManagerProvider).groupFor(keyA).first.received ==
            50,
      );
      expect(emissions, 1);

      final next = container.read(downloadManagerProvider);
      expect(identical(next.groupFor(keyB), oldGroupB), isTrue,
          reason: '未变化组 B 的列表引用必须保持');
      expect(identical(next.groupSummaryFor(keyB), oldSummaryB), isTrue,
          reason: '未变化组 B 的摘要引用必须保持');
      expect(identical(next.groupSummaryFor(keyA), oldSummaryA), isFalse,
          reason: '变化组 A 的摘要应重算');
      expect(identical(next.filterCountsCache, oldCounts), isTrue,
          reason: '仅进度变化不改变筛选计数，应复用旧 Map');
      expect(identical(next.orderedGroupKeys, oldKeys), isTrue);
      expect(identical(next.overviewCache, oldOverview), isFalse);
      expect(next.overviewCache!.totalSpeedBps, 999);
      expect(identical(next.groupsByKey[keyB], oldGroupB), isTrue);
      // 组 A 列表已更新，组 A 摘要字段反映新进度。
      expect(next.groupFor(keyA).first.received, 50);
    });

    test('missingFileIds 变化只重算受影响分组摘要', () async {
      final doneA = _task(
        1,
        appId: 'com.example.a',
        status: DownloadStatusEnum.completed,
        received: 100,
        filePath: '/tmp/does-not-exist-a.apk',
      );
      final doneB = _task(
        2,
        appId: 'com.example.b',
        status: DownloadStatusEnum.completed,
        received: 100,
        filePath: '/tmp/does-not-exist-b.apk',
      );
      final service = _FakeDownloadService([doneA, doneB]);
      addTearDown(service.dispose);
      DownloadManagerNotifier.scanMissingFiles = (entries) async => <int>{2};
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await _waitUntil(
        () => container.read(downloadManagerProvider).missingFileIds.contains(2),
      );

      final state = container.read(downloadManagerProvider);
      final keyA = downloadGroupKey(doneA);
      final keyB = downloadGroupKey(doneB);
      expect(state.groupSummaryFor(keyA).deleted, 0);
      expect(state.groupSummaryFor(keyB).deleted, 1);
    });

    test('_sameTask 覆盖新字段；仅 updatedAt 变化不重建，新字段变化触发更新',
        () async {
      final base = _task(
        1,
        appId: 'com.example.same',
        status: DownloadStatusEnum.failed,
        fileName: 'same.apk',
      );
      final service = _FakeDownloadService([base]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      var emissions = 0;
      final sub = container.listen(downloadManagerProvider, (_, __) {
        emissions++;
      });
      addTearDown(sub.close);

      // 仅 updatedAt 变化：忽略，不发布 state。
      service.emit(base.copyWith(updatedAt: DateTime.fromMillisecondsSinceEpoch(9999)));
      await pumpEventQueue();
      expect(emissions, 0);

      final enriched = base.copyWith(
        moduleTaskId: 'module-1',
        retries: 3,
        kind: 'res',
        resourceId: 'res-1',
        resourceVersion: '2.0',
        expectedSha256: 'expected',
        actualSha256: 'actual',
        failKind: 'network',
        queueReason: 'busy',
        headers: const {'X-Test': '1'},
      );
      service.emit(enriched);
      await _waitUntil(
        () =>
            container.read(downloadManagerProvider).groups.first.first.moduleTaskId ==
            'module-1',
      );
      expect(emissions, 1);
      final task = container.read(downloadManagerProvider).groups.first.first;
      expect(task.retries, 3);
      expect(task.kind, 'res');
      expect(task.resourceId, 'res-1');
      expect(task.resourceVersion, '2.0');
      expect(task.expectedSha256, 'expected');
      expect(task.actualSha256, 'actual');
      expect(task.failKind, 'network');
      expect(task.queueReason, 'busy');
      expect(task.headers, {'X-Test': '1'});
    });

    test('分组键避免空 appId 合并与下划线碰撞', () async {
      final t1 = _task(
        1,
        appId: '',
        resourceId: 'r1',
        resourceVersion: '1',
        fileName: 'a.bin',
      );
      final t2 = _task(
        2,
        appId: '',
        resourceId: 'r2',
        resourceVersion: '1',
        fileName: 'b.bin',
      );
      final t3 = _task(
        3,
        appId: 'a_1',
        version: '2',
        fileName: 'c.apk',
      );
      final t4 = _task(
        4,
        appId: 'a',
        version: '1_2',
        fileName: 'd.apk',
      );
      final service = _FakeDownloadService([t1, t2, t3, t4]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      final state = container.read(downloadManagerProvider);
      expect(state.groups, hasLength(4));
      expect(
        state.orderedGroupKeys.toSet(),
        {downloadGroupKey(t1), downloadGroupKey(t2), downloadGroupKey(t3), downloadGroupKey(t4)},
      );
    });
  });

  group('单任务动作任务态寻址', () {
    test('provider 动作调用 *Task 方法并使用 moduleTaskId', () async {
      final task1 = _task(
        1,
        moduleTaskId: 'uuid-1',
        status: DownloadStatusEnum.downloading,
      );
      final task2 = _task(
        2,
        moduleTaskId: 'uuid-2',
        status: DownloadStatusEnum.paused,
        fileName: 'b.apk',
      );
      final task3 = _task(
        null,
        moduleTaskId: 'uuid-only',
        status: DownloadStatusEnum.paused,
        fileName: 'c.apk',
      );
      final service = _FakeDownloadService([task1, task2, task3]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      await notifier.pauseDownload(task1);
      await notifier.resumeDownload(task2);
      await notifier.retryDownload(task2);
      await notifier.restartDownload(task2);
      await notifier.cancelDownload(task3);
      await notifier.deleteDownload(task3, deleteFile: false);

      expect(service.legacyCalls, isEmpty,
          reason: 'provider 应改用任务态方法，而不是传裸 id');
      expect(service.taskCalls, containsAll(<String>[
        'pause:uuid-1',
        'resume:uuid-2',
        'retry:uuid-2',
        'restart:uuid-2',
        'cancel:uuid-only',
        'remove:uuid-only',
      ]));
      expect(service.watchCalls, isEmpty);
    });

    test('删除顺序：remove 成功后才删文件；remove 失败不提前删文件', () async {
      final dir = await Directory.systemTemp.createTemp('gstore_order_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final path = '${dir.path}/order.apk';
      final file = File(path)..writeAsStringSync('apk');
      final task = _task(
        10,
        status: DownloadStatusEnum.completed,
        fileName: 'order.apk',
        filePath: path,
      );
      final service = _FakeDownloadService([task]);
      addTearDown(service.dispose);
      var existedDuringRemove = false;
      service.hook = (action, _) {
        if (action == 'remove') {
          existedDuringRemove = file.existsSync();
        }
      };
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownload(task);
      expect(existedDuringRemove, isTrue,
          reason: 'remove 调用时文件应仍存在，不能提前删除');
      expect(file.existsSync(), isFalse);

      // remove 失败：文件保留。
      final path2 = '${dir.path}/fail.apk';
      final file2 = File(path2)..writeAsStringSync('apk');
      final task2 = _task(
        11,
        status: DownloadStatusEnum.completed,
        fileName: 'fail.apk',
        filePath: path2,
      );
      service._tasks.add(task2);
      service.errors['remove:id:11'] = Exception('remove failed');
      await notifier.deleteDownload(task2);
      expect(file2.existsSync(), isTrue,
          reason: 'remove 失败时绝不能提前删除文件');
    });

    testWidgets('服务动作泛异常给出用户可见错误', (tester) async {
      final path = await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('gstore_err_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final p = '${dir.path}/err.apk';
        File(p).writeAsStringSync('apk');
        return p;
      });
      final task = _task(
        30,
        status: DownloadStatusEnum.completed,
        fileName: 'err.apk',
        filePath: path!,
      );
      final service = _FakeDownloadService([task]);
      addTearDown(service.dispose);
      service.errors['remove:id:30'] = Exception('remove failed');
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));
      await notifier.deleteDownload(task);
      await tester.pump();
      expect(find.textContaining('删除记录失败'), findsOneWidget);
      expect(File(path).existsSync(), isTrue);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('RustDownloadService 任务寻址', () {
    late _FakeFacadeBackend backend;

    void configureModuleSeams() {
      ModuleBootstrap.instance.debugConfigure(
        ensureOverride: (
          String module, {
          required bool allowDownload,
          ModuleProgressCallback? onProgress,
        }) async =>
            true,
        loadOverride: (String module) async => _FakeModuleHandle(),
        factoryOverride: (ModuleHandle handle) async =>
            _FakeRustModuleInstance(),
        delayOverride: (Duration duration) async {},
      );
    }

    setUp(() {
      backend = _FakeFacadeBackend();
      DownloadFacade.backendOverride = backend;
      RustDownloadService.instance.resetCoreReadyForTest();
      ModuleBootstrap.instance.debugReset();
      configureModuleSeams();
    });

    tearDown(() async {
      DownloadFacade.backendOverride = null;
      RustDownloadService.instance.resetCoreReadyForTest();
      ModuleBootstrap.instance.debugReset();
      await backend.events.close();
    });

    test('优先使用 moduleTaskId，缺失才回退 id 字符串', () async {
      final task = _task(7, moduleTaskId: 'uuid-7');
      final legacy = _task(8);
      final svc = RustDownloadService.instance;

      await svc.pauseTask(task);
      await svc.resumeTask(task);
      await svc.cancelTask(task);
      await svc.retryTask(task);
      await svc.restartTask(task);
      await svc.removeTask(task);

      // 经 IDownloadService 静态类型（扩展默认入口）同样路由到实现类任务方法。
      final IDownloadService asInterface = svc;
      await asInterface.pauseTask(legacy);

      expect(backend.calls, <String>[
        'pause:uuid-7',
        'resume:uuid-7',
        'cancel:uuid-7',
        'retry:uuid-7',
        'restart:uuid-7',
        'remove:uuid-7',
        'pause:8',
      ]);
    });

    test('moduleTaskId 与 id 均缺失时抛明确 StateError', () async {
      final empty = _task(null);
      await expectLater(
        RustDownloadService.instance.pauseTask(empty),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('批量操作', () {
    test('pauseAll 受控并发统计真实成功/失败、batchBusy 置位并只刷新一次',
        () async {
      final tasks = [
        _task(1, status: DownloadStatusEnum.downloading, fileName: '1.apk'),
        _task(2, status: DownloadStatusEnum.downloading, fileName: '2.apk'),
        _task(3, status: DownloadStatusEnum.downloading, fileName: '3.apk'),
      ];
      final service = _FakeDownloadService(tasks);
      addTearDown(service.dispose);
      service.errors['pause:id:2'] = Exception('pause failed');
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();
      final listBaseline = service.listTasksCalls;

      var sawBatchBusy = false;
      final sub = container.listen(downloadManagerProvider, (_, next) {
        if (next.batchBusy) sawBatchBusy = true;
      });
      addTearDown(sub.close);

      await notifier.pauseAll();

      expect(sawBatchBusy, isTrue);
      expect(container.read(downloadManagerProvider).batchBusy, isFalse);
      expect(service.taskCalls, hasLength(3));
      expect(service.listTasksCalls, listBaseline + 2,
          reason: '批量前读取一次任务 + 结束后 loadTasks 仅一次刷新');
      final state = container.read(downloadManagerProvider);
      final statusById = {
        for (final t in state.groups.expand((g) => g)) t.id: t.status,
      };
      expect(statusById[1], DownloadStatusEnum.paused);
      expect(statusById[2], DownloadStatusEnum.downloading);
      expect(statusById[3], DownloadStatusEnum.paused);
    });

    testWidgets('批量失败给出真实计数且用户可见', (tester) async {
      final tasks = [
        _task(1, status: DownloadStatusEnum.downloading, fileName: '1.apk'),
        _task(2, status: DownloadStatusEnum.downloading, fileName: '2.apk'),
      ];
      final service = _FakeDownloadService(tasks);
      addTearDown(service.dispose);
      service.errors['pause:id:2'] = Exception('pause failed');
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));
      await notifier.pauseAll();
      await tester.pump();
      expect(find.text('暂停完成：成功 1 个，失败 1 个'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    test('retryAllFailed 成功后重置 watch 一次并统计失败', () async {
      final tasks = [
        _task(1, status: DownloadStatusEnum.failed, fileName: '1.apk'),
        _task(2, status: DownloadStatusEnum.failed, fileName: '2.apk'),
        _task(3, status: DownloadStatusEnum.failed, fileName: '3.apk'),
      ];
      final service = _FakeDownloadService(tasks);
      addTearDown(service.dispose);
      service.errors['retry:id:3'] = Exception('retry failed');
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      expect(service.watchAllCalls, 1);
      final listBaseline = service.listTasksCalls;

      await notifier.retryAllFailed();

      expect(service.taskCalls.where((c) => c.startsWith('retry:')), hasLength(3));
      expect(service.watchAllCalls, 2,
          reason: '有成功重试任务时批量后只重建一次 watch');
      expect(service.listTasksCalls, listBaseline + 2);
      final state = container.read(downloadManagerProvider);
      final statusById = {
        for (final t in state.groups.expand((g) => g)) t.id: t.status,
      };
      expect(statusById[1], DownloadStatusEnum.downloading);
      expect(statusById[2], DownloadStatusEnum.downloading);
      expect(statusById[3], DownloadStatusEnum.failed);
    });

    test('clearCompleted 支持保留/删除文件，并统计 remove 失败', () async {
      final dir = await Directory.systemTemp.createTemp('gstore_clear_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final keepPath = '${dir.path}/keep.apk';
      final delPath = '${dir.path}/del.apk';
      final failPath = '${dir.path}/fail.apk';
      File(keepPath).writeAsStringSync('k');
      File(delPath).writeAsStringSync('d');
      File(failPath).writeAsStringSync('f');

      final keep = _task(
        1,
        status: DownloadStatusEnum.completed,
        fileName: 'keep.apk',
        filePath: keepPath,
        received: 100,
      );
      final del = _task(
        2,
        status: DownloadStatusEnum.completed,
        fileName: 'del.apk',
        filePath: delPath,
        received: 100,
      );
      final fail = _task(
        3,
        status: DownloadStatusEnum.completed,
        fileName: 'fail.apk',
        filePath: failPath,
        received: 100,
      );
      final service = _FakeDownloadService([keep, del, fail]);
      addTearDown(service.dispose);
      service.errors['remove:id:3'] = Exception('remove failed');
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.clearCompleted();
      expect(File(keepPath).existsSync(), isFalse);
      expect(File(delPath).existsSync(), isFalse);
      expect(File(failPath).existsSync(), isTrue,
          reason: 'remove 失败任务的用户文件不应被删除');
      final state = container.read(downloadManagerProvider);
      expect(state.groups.expand((g) => g).map((t) => t.id), [3]);

      // deleteFile:false 仅删除记录保留文件。
      final keep2Path = '${dir.path}/keep2.apk';
      File(keep2Path).writeAsStringSync('k2');
      final keep2 = _task(
        4,
        status: DownloadStatusEnum.completed,
        fileName: 'keep2.apk',
        filePath: keep2Path,
        received: 100,
      );
      service._tasks.add(keep2);
      service.errors.clear();
      await notifier.load();
      await notifier.clearCompleted(deleteFile: false);
      expect(File(keep2Path).existsSync(), isTrue);
      expect(
        container
            .read(downloadManagerProvider)
            .groups
            .expand((g) => g)
            .map((t) => t.id),
        isEmpty,
      );
    });

    test('deleteDownloadsByAppId 取消活动任务、remove、按选项删文件', () async {
      final dir = await Directory.systemTemp.createTemp('gstore_appdel_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final activePath = '${dir.path}/active.apk';
      final donePath = '${dir.path}/done.apk';
      final otherPath = '${dir.path}/other.apk';
      File(activePath).writeAsStringSync('a');
      File(donePath).writeAsStringSync('d');
      File(otherPath).writeAsStringSync('o');

      final active = _task(
        1,
        appId: 'com.example.target',
        status: DownloadStatusEnum.downloading,
        fileName: 'active.apk',
        filePath: activePath,
      );
      final done = _task(
        2,
        appId: 'com.example.target',
        status: DownloadStatusEnum.completed,
        fileName: 'done.apk',
        filePath: donePath,
        received: 100,
      );
      final other = _task(
        3,
        appId: 'com.example.other',
        status: DownloadStatusEnum.paused,
        fileName: 'other.apk',
        filePath: otherPath,
      );
      final service = _FakeDownloadService([active, done, other]);
      addTearDown(service.dispose);
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownloadsByAppId('com.example.target');

      final cancelIdx = service.taskCalls.indexOf('cancel:id:1');
      final removeActiveIdx = service.taskCalls.indexOf('remove:id:1');
      final removeDoneIdx = service.taskCalls.indexOf('remove:id:2');
      expect(cancelIdx, greaterThanOrEqualTo(0));
      expect(removeActiveIdx, greaterThan(cancelIdx));
      expect(removeDoneIdx, greaterThanOrEqualTo(0));
      expect(service.taskCalls, isNot(contains('remove:id:3')));
      expect(File(activePath).existsSync(), isFalse);
      expect(File(donePath).existsSync(), isFalse);
      expect(File(otherPath).existsSync(), isTrue);
      expect(
        container
            .read(downloadManagerProvider)
            .groups
            .expand((g) => g)
            .map((t) => t.id),
        [3],
      );

      // deleteFile:false 保留文件但移除记录。
      final other2 = _task(
        4,
        appId: 'com.example.keepfile',
        status: DownloadStatusEnum.completed,
        fileName: 'other.apk',
        filePath: otherPath,
        received: 100,
      );
      service._tasks.add(other2);
      await notifier.load();
      await notifier.deleteDownloadsByAppId(
        'com.example.keepfile',
        deleteFile: false,
      );
      expect(File(otherPath).existsSync(), isTrue);
      expect(service.taskCalls, contains('remove:id:4'));
    });

    testWidgets('clearAll 确认文案明确取消任务+删除文件与记录，并执行清理',
        (tester) async {
      final dir = Directory.systemTemp.createTempSync('gstore_clearall_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final activePath = '${dir.path}/active.apk';
      final donePath = '${dir.path}/done.apk';
      File(activePath).writeAsStringSync('a');
      File(donePath).writeAsStringSync('d');
      final active = _task(
        1,
        status: DownloadStatusEnum.downloading,
        fileName: 'active.apk',
        filePath: activePath,
      );
      final done = _task(
        2,
        status: DownloadStatusEnum.completed,
        fileName: 'done.apk',
        filePath: donePath,
        received: 100,
      );
      final service = _FakeDownloadService([active, done]);
      addTearDown(service.dispose);
      // widget 测试 fake-async 下用同步删除接缝，避免真实 I/O isolate 调度挂起。
      DownloadManagerNotifier.deleteFilesBatch = (paths) async {
        for (final path in paths) {
          final file = File(path);
          if (file.existsSync()) file.deleteSync();
          final temp = File('$path.temp');
          if (temp.existsSync()) temp.deleteSync();
        }
      };
      final container = _container(service);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));

      // clearAll 删除文件走真实 dart:io / isolate，widget 测试 fake-async 需在
      // runAsync 中启动与等待；确认弹层仍由 fake 区 pump/tap 驱动。
      late Future<void> future;
      await tester.runAsync(() async {
        future = notifier.clearAll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('确认清空'), findsWidgets);
      expect(find.textContaining('取消所有活动下载任务'), findsOneWidget);
      expect(find.textContaining('删除已下载的文件与记录'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '确认清空'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => future);

      expect(service.taskCalls, contains('cancel:id:1'));
      expect(service.taskCalls, contains('remove:id:1'));
      expect(service.taskCalls, contains('remove:id:2'));
      expect(File(activePath).existsSync(), isFalse);
      expect(File(donePath).existsSync(), isFalse);
      expect(service.listTasksCalls, 3);
      await tester.pumpWidget(const SizedBox());
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('应用信息缓存 / 预取', () {
    test('并发 getAppInfo 共享同一查询；失败不缓存，summary null 才缓存 null',
        () async {
      final catalog = _FakeCatalogBackend();
      final service = _FakeDownloadService([
        _task(1, appId: ''),
      ]);
      addTearDown(service.dispose);
      final container = _container(service, catalog: catalog);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      await pumpEventQueue();

      final f1 = notifier.getAppInfo('app-a');
      final f2 = notifier.getAppInfo('app-a');
      await _waitUntil(() => catalog.calls['app-a'] == 1);
      expect(catalog.requested.where((id) => id == 'app-a'), hasLength(1));
      catalog.complete('app-a');
      final r1 = await f1;
      final r2 = await f2;
      expect(r1?.name, '应用 app-a');
      expect(identical(r1, r2), isTrue);
      expect(container.read(downloadManagerProvider).appInfoCache['app-a'],
          isNotNull);

      // 失败不缓存，可重试。
      catalog.failOnce.add('app-b');
      expect(await notifier.getAppInfo('app-b'), isNull);
      expect(
        container.read(downloadManagerProvider).appInfoCache.containsKey('app-b'),
        isFalse,
      );
      catalog.complete('app-b');
      final retried = await notifier.getAppInfo('app-b');
      expect(retried?.name, '应用 app-b');
      expect(catalog.calls['app-b'], 2);

      // summary == null 才缓存 null；后续不再查询。
      catalog.setResult('app-null', null);
      expect(await notifier.getAppInfo('app-null'), isNull);
      expect(
        container.read(downloadManagerProvider).appInfoCache.containsKey('app-null'),
        isTrue,
      );
      final callsBefore = catalog.calls['app-null'];
      expect(await notifier.getAppInfo('app-null'), isNull);
      expect(catalog.calls['app-null'], callsBefore);
    });

    test('prefetch 受控并发、只查新增 appId，全部完成后一次更新缓存', () async {
      final catalog = _FakeCatalogBackend();
      final appIds = [for (var i = 0; i < 6; i++) 'app-$i'];
      for (final appId in appIds) {
        catalog.gate(appId);
      }
      final service = _FakeDownloadService([
        for (var i = 0; i < appIds.length; i++)
          _task(
            i + 1,
            appId: appIds[i],
            fileName: 'f$i.apk',
            status: DownloadStatusEnum.paused,
          ),
      ]);
      addTearDown(service.dispose);
      final container = _container(service, catalog: catalog);
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);

      await notifier.load();
      await _waitUntil(() => catalog.requested.length == 4);
      await pumpEventQueue();
      expect(catalog.requested.length, 4,
          reason: '预取并发受限，不应一次发出全部 6 个查询');
      expect(catalog.active, 4);
      expect(catalog.maxActive, lessThanOrEqualTo(4));

      var emissions = 0;
      final sub = container.listen(downloadManagerProvider, (_, __) {
        emissions++;
      });
      addTearDown(sub.close);

      for (final appId in appIds) {
        catalog.complete(appId);
      }
      await _waitUntil(
        () => container.read(downloadManagerProvider).appInfoCache.length == 6,
      );
      await pumpEventQueue();
      expect(catalog.maxActive, lessThanOrEqualTo(4));
      expect(emissions, 1, reason: '预取完成后只应发布一次 appInfoCache 更新');
      expect(catalog.calls.values.every((count) => count == 1), isTrue);

      // 再次加载已缓存的 appId 不重复查询。
      final requestedBefore = catalog.requested.length;
      await notifier.loadTasks(force: true);
      await pumpEventQueue();
      expect(catalog.requested.length, requestedBefore);
    });
  });
}
