import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_batch_coordinator.dart';
import 'package:gstore/core/update/update_facade.dart';
import 'package:gstore/core/update/update_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 更新 / 安装流程重构契约回归测试。
///
/// 覆盖 docs/update-install-flow-refactor-plan.md 约定的端到端契约：
/// - InstallQueue 严格串行、同 key 去重、launched 等待核心终态、启动恢复；
/// - UpdateBatchCoordinator 批量下载后经 InstallQueue 串行安装与状态流。

class _FakeInstallManager implements InstallManager {
  final List<String> installTaskCalls = <String>[];
  final Map<String, Completer<void>> gates = <String, Completer<void>>{};
  final Map<String, (InstallOutcome, InstallMethod)> results =
      <String, (InstallOutcome, InstallMethod)>{};

  @override
  Future<(InstallOutcome, InstallMethod)> installTask(
    String moduleTaskId,
    String filePath, {
    bool force = false,
  }) async {
    installTaskCalls.add(moduleTaskId);
    final gate = gates[moduleTaskId];
    if (gate != null) await gate.future;
    return results[moduleTaskId] ??
        (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  Future<(InstallOutcome, InstallMethod)> installApk(
    String filePath, {
    bool moduleInstall = false,
    bool force = false,
  }) async {
    installTaskCalls.add('apk:$filePath');
    return results[filePath] ??
        (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeUpdateBackend implements UpdateBackend {
  final List<String> markUpdatedCalls = <String>[];
  bool markUpdatedResult = true;

  @override
  Future<bool> markUpdated(String appId) async {
    markUpdatedCalls.add(appId);
    return markUpdatedResult;
  }

  @override
  Future<List<AppUpdateInfo>> check({required bool force}) async => const [];

  @override
  Future<List<AppUpdateInfo>> run() async => const [];

  @override
  Future<List<AppUpdateInfo>> list() async => const [];

  @override
  Future<AppUpdateInfo?> checkApp(String appId, {String? channelCode}) async =>
      null;

  @override
  Future<bool> hasUpdate(String appId) async => false;

  @override
  Future<int> count() async => 0;

  @override
  Future<bool> cacheValid() async => false;
}

/// 假下载服务：记录提交的下载，并通过 `watchAll` 任务流驱动进度/终态。
class _FakeDownloadService implements IDownloadService {
  final StreamController<DownloadTask> _all =
      StreamController<DownloadTask>.broadcast();
  final Map<String, DownloadTask> _byId = <String, DownloadTask>{};
  final Map<String, DownloadTask> byAppId = <String, DownloadTask>{};
  final List<String> downloadCalls = <String>[];
  int _nextId = 100;

  void emitStatus(
    String appId,
    DownloadStatusEnum status, {
    int? received,
    String? error,
  }) {
    final current = byAppId[appId]!;
    final next = current.copyWith(
      status: status,
      received: received ?? current.received,
      error: error,
    );
    byAppId[appId] = next;
    final id = next.id;
    if (id != null) _byId['$id'] = next;
    _all.add(next);
  }

  Future<void> close() => _all.close();

  @override
  Future<DownloadTask> download(
    String appid,
    String appName,
    String version,
    String url,
    String fileName, {
    int? downloadSize,
    bool breakPoint = true,
    String? saveFileName,
    bool forceDownload = false,
    bool installAfterDownload = true,
  }) async {
    downloadCalls.add(appid);
    final id = _nextId++;
    final task = DownloadTask(
      id: id,
      moduleTaskId: 'module-$appid',
      appId: appid,
      appName: appName,
      version: version,
      fileName: fileName,
      url: url,
      filePath: '/tmp/$fileName',
      total: 100,
      received: 0,
      status: DownloadStatusEnum.queued,
      speedBps: 0,
      etaSec: null,
      error: null,
      segments: null,
      installAfterDownload: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    byAppId[appid] = task;
    _byId['$id'] = task;
    return task;
  }

  @override
  Future<DownloadTask?> getTask(int id) async => _byId['$id'];

  @override
  Stream<DownloadTask> watchAll() => _all.stream;

  @override
  Stream<DownloadTask> watch(int id) => _all.stream.where((t) => t.id == id);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeInstallBackend implements InstallBackend {
  String status = 'pending';
  List<InstallStart> pending = const <InstallStart>[];
  Object? pendingError;

  final List<String> getCalls = <String>[];

  @override
  Future<InstallRecord?> get(String moduleTaskId) async {
    getCalls.add(moduleTaskId);
    return InstallRecord(
      moduleTaskId: moduleTaskId,
      appId: 'com.example.app',
      status: status,
      method: 'shizuku',
    );
  }

  @override
  Future<List<InstallStart>> pendingRequests() async {
    final error = pendingError;
    if (error != null) throw error;
    return pending;
  }

  @override
  Future<InstallStart> install(String moduleTaskId) async =>
      InstallStart(record: await _record(moduleTaskId));

  Future<InstallRecord> _record(String moduleTaskId) async => InstallRecord(
        moduleTaskId: moduleTaskId,
        appId: 'com.example.app',
        status: status,
        method: 'shizuku',
      );

  @override
  Future<InstallResultAck> reportResult(InstallReport report) async =>
      InstallResultAck(
        sessionId: report.sessionId,
        status: report.status,
        changed: true,
      );

  @override
  Future<List<String>> takeEvents() async => const <String>[];

  @override
  Future<void> uninstall(String packageName) async {}

  @override
  Future<void> launch(String packageName) async {}
}

InstallRequest _request(String moduleTaskId, String apkPath) => InstallRequest(
      moduleTaskId: moduleTaskId,
      sessionId: 'session-$moduleTaskId',
      packageName: 'com.example.$moduleTaskId',
      versionName: '2.0.0',
      apkPath: apkPath,
      method: 'shizuku',
      variant: const InstallVariant(
        abi: 'arm64-v8a',
        url: 'https://example.test/app.apk',
        fallbackChain: <String>[],
      ),
    );

DownloadInfo _downloadFor(String appId, {String? version}) => DownloadInfo(
      url: 'https://example.test/$appId.apk',
      name: '$appId.apk',
      size: 100,
      version: version ?? '2.0.0',
    );

AppUpdateInfo _updateInfo(String appId, {String channelId = 'github'}) {
  final download = _downloadFor(appId);
  return AppUpdateInfo(
    channelId: channelId,
    appId: appId,
    appName: 'App $appId',
    packageName: appId,
    installedVersion: '1.0.0',
    latestVersion: '2.0.0',
    latestDownload: download,
    downloadCandidates: <DownloadInfo>[download],
  );
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('waitFor timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeInstallManager manager;
  late _FakeInstallBackend backend;
  late _FakeUpdateBackend updateBackend;
  late UpdateManagerService updateState;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    manager = _FakeInstallManager();
    backend = _FakeInstallBackend();
    updateBackend = _FakeUpdateBackend();
    updateState = UpdateManagerService();
    ModuleManager.instance.bind<InstallManager>(manager);
    ModuleManager.instance.bind<UpdateManagerService>(updateState);
    UpdateFacade.backendOverride = updateBackend;
    InstallFacade.installBackendForTest(backend);
    InstallQueue.pollInterval = const Duration(milliseconds: 5);
    InstallQueue.terminalWaitTimeout = const Duration(seconds: 2);
  });

  tearDown(() async {
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    DownloadTaskWatcher.instance.dispose();
    ModuleManager.instance.unbind<InstallManager>();
    InstallManager.resetForTest();
    InstallFacade.resetForTest();
    UpdateFacade.backendOverride = null;
    ModuleManager.instance.unbind<UpdateManagerService>();
    ModuleManager.instance.unbindByType(IDownloadService);
  });

  group('InstallQueue 契约', () {
    test('严格串行：第一个任务完成前不会调用第二个 installTask', () async {
      final gate = Completer<void>();
      manager.gates['task-1'] = gate;

      final first = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-1',
        filePath: '/tmp/1.apk',
        appName: '应用一',
        appId: 'com.example.one',
      );
      final second = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-2',
        filePath: '/tmp/2.apk',
        appName: '应用二',
        appId: 'com.example.two',
      );

      await _waitFor(() => manager.installTaskCalls.isNotEmpty);
      expect(manager.installTaskCalls, <String>['task-1']);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        manager.installTaskCalls,
        <String>['task-1'],
        reason: '第二个安装任务必须等待第一个完成',
      );

      gate.complete();
      expect(await first, InstallOutcome.installed);
      expect(await second, InstallOutcome.installed);
      await InstallQueue.instance.waitUntilIdle();

      expect(manager.installTaskCalls, <String>['task-1', 'task-2']);
      expect(
        InstallQueue.instance.itemFor(moduleTaskId: 'task-1')?.status,
        InstallFlowStatus.installed,
      );
      expect(
        InstallQueue.instance.itemFor(moduleTaskId: 'task-2')?.status,
        InstallFlowStatus.installed,
      );
    });

    test('同 key 重复 enqueue 复用同一 Future 且只调用一次 installTask', () async {
      final gate = Completer<void>();
      manager.gates['task-dup'] = gate;

      final first = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-dup',
        filePath: '/tmp/dup.apk',
      );
      final duplicate = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-dup',
        filePath: '/tmp/dup.apk',
      );
      expect(identical(first, duplicate), isTrue);

      await _waitFor(() => manager.installTaskCalls.isNotEmpty);
      gate.complete();
      final results = await Future.wait(<Future<InstallOutcome?>>[
        first,
        duplicate,
      ]);
      await InstallQueue.instance.waitUntilIdle();

      expect(results, <InstallOutcome?>[
        InstallOutcome.installed,
        InstallOutcome.installed,
      ]);
      expect(manager.installTaskCalls, <String>['task-dup']);
    });

    test('launched 后等待核心终态才放行下一个任务', () async {
      manager.results['task-launch'] =
          (InstallOutcome.launched, InstallMethod.shizuku);
      final statuses = <InstallFlowStatus>[];
      final sub = InstallQueue.instance.updates.listen((item) {
        if (item.moduleTaskId == 'task-launch') statuses.add(item.status);
      });

      final launchFuture = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-launch',
        filePath: '/tmp/launch.apk',
        appName: '待确认应用',
        appId: 'com.example.launch',
      );
      final nextFuture = InstallQueue.instance.enqueue(
        moduleTaskId: 'task-next',
        filePath: '/tmp/next.apk',
      );

      await _waitFor(() => backend.getCalls.contains('task-launch'));
      await _waitFor(
        () =>
            InstallQueue.instance
                .itemFor(moduleTaskId: 'task-launch')
                ?.status ==
            InstallFlowStatus.waitingUser,
      );

      // 核心仍是 pending：轮询继续，且第二个任务尚未开始。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(backend.getCalls.length, greaterThan(1));
      expect(manager.installTaskCalls, <String>['task-launch']);

      // 核心落定为 installed → 队列结束等待并放行下一个。
      backend.status = 'installed';
      expect(await launchFuture, InstallOutcome.installed);
      expect(await nextFuture, InstallOutcome.installed);
      await InstallQueue.instance.waitUntilIdle();
      await sub.cancel();

      expect(manager.installTaskCalls, <String>['task-launch', 'task-next']);
      expect(statuses, contains(InstallFlowStatus.installing));
      expect(statuses, contains(InstallFlowStatus.waitingUser));
      expect(statuses.last, InstallFlowStatus.installed);
    });

    test('recoverPendingOnStartup 将 pendingRequests 重新入队', () async {
      backend.pending = <InstallStart>[
        InstallStart(
          record: const InstallRecord(
            moduleTaskId: 'rec-1',
            appId: 'com.example.rec1',
            status: 'pending',
            method: 'shizuku',
            sessionId: 'session-rec-1',
          ),
          request: _request('rec-1', '/tmp/rec-1.apk'),
        ),
        InstallStart(
          record: const InstallRecord(
            moduleTaskId: 'rec-2',
            appId: 'com.example.rec2',
            status: 'pending',
            method: 'shizuku',
            sessionId: 'session-rec-2',
          ),
          request: _request('rec-2', '/tmp/rec-2.apk'),
        ),
      ];

      final count = await InstallQueue.instance.recoverPendingOnStartup();
      expect(count, 2);

      await InstallQueue.instance.waitUntilIdle();

      expect(
        manager.installTaskCalls,
        <String>['rec-1', 'rec-2'],
      );
      final item = InstallQueue.instance.itemFor(moduleTaskId: 'rec-1');
      expect(item?.source, InstallQueueSource.recovery);
      expect(item?.status, InstallFlowStatus.installed);
    });

    test('recoverPendingOnStartup 失败时返回 0 且不抛出', () async {
      backend.pendingError = StateError('core unavailable');

      expect(
        await InstallQueue.instance.recoverPendingOnStartup(),
        0,
      );
      expect(manager.installTaskCalls, isEmpty);
    });
  });

  group('UpdateBatchCoordinator 契约', () {
    late _FakeDownloadService downloadService;

    setUp(() {
      downloadService = _FakeDownloadService();
      ModuleManager.instance.bindByType(IDownloadService, downloadService);
    });

    tearDown(() async {
      await downloadService.close();
    });

    test('两个应用下载完成后经 InstallQueue 串行安装并推进状态流', () async {
      final first = _updateInfo('com.example.first');
      final second = _updateInfo('com.example.second');
      updateState.debugSetState(updateList: <AppUpdateInfo>[first, second]);
      // 第一个应用走系统安装器 launched → 等待核心终态；第二个为同步安装成功。
      manager.results['module-${first.appId}'] =
          (InstallOutcome.launched, InstallMethod.shizuku);

      final firstKey = updateSelectionKey(first);
      final secondKey = updateSelectionKey(second);
      final phases = <String, List<UpdateFlowPhase>>{};
      final sub =
          UpdateBatchCoordinator.instance.stateStream.listen((tasks) {
        for (final key in <String>[firstKey, secondKey]) {
          final task = tasks[key];
          if (task == null) continue;
          final seen = phases.putIfAbsent(key, () => <UpdateFlowPhase>[]);
          if (seen.isEmpty || seen.last != task.phase) seen.add(task.phase);
        }
      });
      addTearDown(sub.cancel);

      final run = UpdateBatchCoordinator.instance.updateAll(<UpdateBatchRequest>[
        UpdateBatchRequest(info: first, download: first.latestDownload),
        UpdateBatchRequest(info: second, download: second.latestDownload),
      ]);

      await _waitFor(() => downloadService.byAppId.length == 2);
      downloadService.emitStatus(
        first.appId,
        DownloadStatusEnum.downloading,
        received: 40,
      );
      downloadService.emitStatus(
        second.appId,
        DownloadStatusEnum.downloading,
        received: 50,
      );
      await _waitFor(
        () =>
            UpdateBatchCoordinator.instance.taskForKey(firstKey)?.phase ==
                UpdateFlowPhase.downloading &&
            UpdateBatchCoordinator.instance.taskForKey(secondKey)?.phase ==
                UpdateFlowPhase.downloading,
      );

      downloadService.emitStatus(
        first.appId,
        DownloadStatusEnum.completed,
        received: 100,
      );
      downloadService.emitStatus(
        second.appId,
        DownloadStatusEnum.completed,
        received: 100,
      );

      await _waitFor(
        () =>
            manager.installTaskCalls.isNotEmpty &&
            UpdateBatchCoordinator.instance.taskForKey(firstKey)?.phase ==
                UpdateFlowPhase.waitingUser,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        manager.installTaskCalls,
        <String>['module-${first.appId}'],
        reason: '第一个应用等待系统确认时，第二个应用不得并发安装',
      );
      expect(
        UpdateBatchCoordinator.instance.taskForKey(secondKey)?.phase,
        isNot(UpdateFlowPhase.installing),
      );

      backend.status = 'installed';
      final result = await run.timeout(const Duration(seconds: 5));
      expect(result.success, 2);
      expect(result.failed, 0);
      expect(result.cancelled, 0);

      await _waitFor(
        () =>
            UpdateBatchCoordinator.instance.taskForKey(firstKey) == null &&
            UpdateBatchCoordinator.instance.taskForKey(secondKey) == null,
      );
      expect(
        manager.installTaskCalls,
        <String>['module-${first.appId}', 'module-${second.appId}'],
      );
      expect(
        updateBackend.markUpdatedCalls,
        containsAll(<String>[first.appId, second.appId]),
      );
      expect(updateState.updateList, isEmpty);

      expect(
        phases[firstKey],
        containsAll(<UpdateFlowPhase>[
          UpdateFlowPhase.downloading,
          UpdateFlowPhase.awaitingInstall,
          UpdateFlowPhase.installing,
          UpdateFlowPhase.waitingUser,
          UpdateFlowPhase.reconciling,
        ]),
      );
      expect(
        phases[secondKey],
        containsAll(<UpdateFlowPhase>[
          UpdateFlowPhase.downloading,
          UpdateFlowPhase.awaitingInstall,
          UpdateFlowPhase.installing,
          UpdateFlowPhase.reconciling,
        ]),
      );
      expect(
        phases[firstKey]!.contains(UpdateFlowPhase.failed),
        isFalse,
      );
      expect(
        phases[secondKey]!.contains(UpdateFlowPhase.failed),
        isFalse,
      );
    });

    test('页面订阅取消（模拟 dispose）不影响 coordinator 完成', () async {
      final info = _updateInfo('com.example.page-dispose');
      updateState.debugSetState(updateList: <AppUpdateInfo>[info]);

      final pageSub =
          UpdateBatchCoordinator.instance.stateStream.listen((_) {});
      final future = UpdateBatchCoordinator.instance.updateApp(
        info: info,
        download: info.latestDownload,
      );
      await _waitFor(() => downloadService.byAppId.containsKey(info.appId));

      // 模拟更新页 provider 销毁：只取消页面侧订阅。
      await pageSub.cancel();

      downloadService.emitStatus(
        info.appId,
        DownloadStatusEnum.downloading,
        received: 20,
      );
      downloadService.emitStatus(
        info.appId,
        DownloadStatusEnum.completed,
        received: 100,
      );

      await future.timeout(const Duration(seconds: 5));

      expect(manager.installTaskCalls, <String>['module-${info.appId}']);
      expect(updateBackend.markUpdatedCalls, contains(info.appId));
      expect(updateState.updateList, isEmpty);
      expect(UpdateBatchCoordinator.instance.tasks, isEmpty);
    });

    test('paused / cancelled 保留流程状态且不触发失败提示', () async {
      final originalDebugPrint = debugPrint;
      final logs = <String>[];
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);

      final pausedInfo = _updateInfo('com.example.paused');
      final cancelledInfo = _updateInfo('com.example.cancelled');
      updateState.debugSetState(
        updateList: <AppUpdateInfo>[pausedInfo, cancelledInfo],
      );

      final pausedFuture = UpdateBatchCoordinator.instance.updateApp(
        info: pausedInfo,
        download: pausedInfo.latestDownload,
      );
      await _waitFor(() => downloadService.byAppId.containsKey(pausedInfo.appId));
      downloadService.emitStatus(
        pausedInfo.appId,
        DownloadStatusEnum.paused,
        received: 10,
      );
      await pausedFuture.timeout(const Duration(seconds: 3));
      final pausedTask =
          UpdateBatchCoordinator.instance.taskForKey(updateSelectionKey(pausedInfo));
      expect(pausedTask?.phase, UpdateFlowPhase.paused);
      expect(pausedTask?.isFailed, isFalse);
      expect(pausedTask?.errorMessage, isNull);

      final cancelledFuture = UpdateBatchCoordinator.instance.updateApp(
        info: cancelledInfo,
        download: cancelledInfo.latestDownload,
      );
      await _waitFor(
        () => downloadService.byAppId.containsKey(cancelledInfo.appId),
      );
      downloadService.emitStatus(
        cancelledInfo.appId,
        DownloadStatusEnum.cancelled,
        received: 10,
      );
      await cancelledFuture.timeout(const Duration(seconds: 3));
      final cancelledTask = UpdateBatchCoordinator.instance
          .taskForKey(updateSelectionKey(cancelledInfo));
      expect(cancelledTask?.phase, UpdateFlowPhase.cancelled);
      expect(cancelledTask?.isFailed, isFalse);
      expect(cancelledTask?.errorMessage, isNull);

      expect(manager.installTaskCalls, isEmpty);
      expect(updateBackend.markUpdatedCalls, isEmpty);
      expect(
        logs.where(
          (line) => line.contains('更新失败') || line.contains('安装失败'),
        ),
        isEmpty,
      );
    });
  });
}
