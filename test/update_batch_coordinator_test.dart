import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/service/badge_service.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_batch_coordinator.dart';
import 'package:gstore/core/update/update_facade.dart';
import 'package:gstore/core/update/update_manager.dart';
import 'package:gstore/page/update/logic.dart';
import 'package:shared_preferences/shared_preferences.dart';

DownloadInfo _dl(String name) => DownloadInfo(
      url: 'https://example.com/$name',
      name: name,
      size: 1000,
      version: '2.0.0',
    );

AppUpdateInfo _info(
  String appId, {
  String channelId = 'github',
  String appName = '示例应用',
}) =>
    AppUpdateInfo(
      channelId: channelId,
      appId: appId,
      appName: appName,
      packageName: appId,
      installedVersion: '1.0.0',
      latestVersion: '2.0.0',
      latestDownload: _dl('$appId.apk'),
    );

class _FakeUpdateBackend implements UpdateBackend {
  bool markUpdatedResult = true;
  final List<String> markUpdatedCalls = <String>[];
  Completer<void>? markUpdatedGate;
  Object? markUpdatedError;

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
  Future<bool> markUpdated(String appId) async {
    markUpdatedCalls.add(appId);
    final gate = markUpdatedGate;
    if (gate != null) await gate.future;
    final error = markUpdatedError;
    if (error != null) throw error;
    return markUpdatedResult;
  }

  @override
  Future<bool> hasUpdate(String appId) async => false;

  @override
  Future<int> count() async => 0;

  @override
  Future<bool> cacheValid() async => false;
}

class _FakeInstallBackend implements InstallBackend {
  String status = 'pending';
  String? error;
  final List<String> getCalls = <String>[];

  @override
  Future<InstallRecord?> get(String moduleTaskId) async {
    getCalls.add(moduleTaskId);
    return InstallRecord(
      moduleTaskId: moduleTaskId,
      appId: 'com.example.app',
      status: status,
      method: 'shizuku',
      error: error,
    );
  }

  @override
  Future<List<InstallStart>> pendingRequests() async => const <InstallStart>[];

  @override
  Future<InstallStart> install(String moduleTaskId) async => InstallStart(
        record: InstallRecord(
          moduleTaskId: moduleTaskId,
          appId: 'com.example.app',
          status: status,
          method: 'shizuku',
          error: error,
        ),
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

class _FakeInstallManager implements InstallManager {
  final List<String> installTaskCalls = <String>[];
  final List<bool> installTaskForces = <bool>[];
  final Map<String, (InstallOutcome, InstallMethod)> results =
      <String, (InstallOutcome, InstallMethod)>{};

  @override
  Future<(InstallOutcome, InstallMethod)> installTask(
    String moduleTaskId,
    String filePath, {
    bool force = false,
  }) async {
    installTaskCalls.add(moduleTaskId);
    installTaskForces.add(force);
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
    return (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  Future<int> consumeInstallRequests() async => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDownloadService implements IDownloadService {
  _FakeDownloadService({
    Map<String, DownloadStatusEnum>? initialStatusByAppId,
    Map<String, String>? moduleTaskIdByAppId,
  })  : initialStatusByAppId =
            initialStatusByAppId ?? <String, DownloadStatusEnum>{},
        moduleTaskIdByAppId = moduleTaskIdByAppId ?? <String, String>{};

  final Map<String, DownloadStatusEnum> initialStatusByAppId;
  final Map<String, String> moduleTaskIdByAppId;
  final StreamController<DownloadTask> _controller =
      StreamController<DownloadTask>.broadcast();
  final List<String> downloadFileNames = <String>[];
  final Map<int, DownloadTask> _latestById = <int, DownloadTask>{};
  final Map<String, int> _idByAppId = <String, int>{};
  final List<DownloadTask> createdTasks = <DownloadTask>[];
  int _nextId = 100;
  int watchAllCalls = 0;
  int watchCalls = 0;

  DownloadTask taskForApp(String appId) =>
      createdTasks.firstWhere((task) => task.appId == appId);

  void emit(DownloadTask task) {
    final id = task.id;
    if (id != null) _latestById[id] = task;
    _controller.add(task);
  }

  Future<void> dispose() => _controller.close();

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
    downloadFileNames.add(fileName);
    final id = _idByAppId.putIfAbsent(appid, () => ++_nextId);
    final status = initialStatusByAppId[appid] ?? DownloadStatusEnum.queued;
    final task = DownloadTask(
      id: id,
      moduleTaskId: moduleTaskIdByAppId[appid],
      appId: appid,
      appName: appName,
      version: version,
      fileName: fileName,
      url: url,
      filePath: '/tmp/$fileName',
      total: 100,
      received: status == DownloadStatusEnum.completed ? 100 : 0,
      status: status,
      speedBps: 0,
      etaSec: null,
      error: status == DownloadStatusEnum.failed ? 'network error' : null,
      segments: null,
      installAfterDownload: installAfterDownload,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    createdTasks.add(task);
    _latestById[id] = task;
    return task;
  }

  @override
  Future<DownloadTask> downloadWithContext(
    DownloadRequest request,
    String appid,
    String appName,
    String version,
    String fileName, {
    bool breakPoint = true,
    String? saveFileName,
    bool installAfterDownload = true,
  }) {
    return download(
      appid,
      appName,
      version,
      request.url,
      fileName,
      installAfterDownload: installAfterDownload,
    );
  }

  @override
  Future<DownloadTask?> getTask(int id) async => _latestById[id];

  @override
  Future<List<DownloadTask>> listTasks() async => _latestById.values.toList();

  @override
  Stream<DownloadTask> watch(int id) {
    watchCalls++;
    return const Stream<DownloadTask>.empty();
  }

  @override
  Stream<DownloadTask> watchAll() {
    watchAllCalls++;
    return _controller.stream;
  }

  @override
  Future<void> pause(int id) async {}

  @override
  Future<void> resume(int id) async {}

  @override
  Future<void> cancel(int id) async {}

  @override
  Future<void> retry(int id) async {}

  @override
  Future<void> restart(int id) async {}

  @override
  Future<void> remove(int id) async {}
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

Future<void> _pumpHost(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: const Scaffold(body: SizedBox.expand()),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeUpdateBackend updateBackend;
  late _FakeInstallBackend installBackend;
  late _FakeInstallManager installManager;
  late _FakeDownloadService downloadService;
  late UpdateManagerService updateManagerService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    InstallQueue.pollInterval = const Duration(milliseconds: 5);
    InstallQueue.terminalWaitTimeout = const Duration(seconds: 2);

    updateBackend = _FakeUpdateBackend();
    UpdateFacade.backendOverride = updateBackend;
    installBackend = _FakeInstallBackend();
    InstallFacade.backendOverride = installBackend;
    InstallManager.installFacadeForTest = null;

    installManager = _FakeInstallManager();
    ModuleManager.instance.bind<InstallManager>(installManager);

    updateManagerService = UpdateManagerService();
    ModuleManager.instance.bind<UpdateManagerService>(updateManagerService);
    ModuleManager.instance.bind<BadgeService>(BadgeService());
    downloadService = _FakeDownloadService();
  });

  tearDown(() async {
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    await downloadService.dispose();
    UpdateFacade.backendOverride = null;
    InstallFacade.backendOverride = null;
    InstallFacade.resetForTest();
    InstallManager.resetForTest();
    await ModuleManager.instance.clear();
  });

  test('下载完成 → InstallQueue 安装 → markUpdated 移除 flow 与更新项', () async {
    final github = _info('com.example.app', channelId: 'github', appName: '示例应用');
    final fdroid = _info('com.example.app', channelId: 'fdroid', appName: '示例应用');
    updateManagerService.debugSetState(
      updateList: [github, fdroid],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      moduleTaskIdByAppId: {'com.example.app': 'mod-1'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    final key = updateSelectionKey(github);
    final future = UpdateBatchCoordinator.instance.updateApp(
      info: github,
      download: github.latestDownload,
    );

    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.downloading,
    );
    final initial = downloadService.taskForApp(github.appId);
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.downloading,
      received: 50,
    ));
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.completed,
      received: 100,
    ));

    await future.timeout(const Duration(seconds: 3));
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key) == null,
    );

    expect(downloadService.watchCalls, 0,
        reason: '不得为每个应用调用 service.watch(id)');
    expect(downloadService.watchAllCalls, 1,
        reason: '全局只建立一条 watchAll 订阅');
    expect(installManager.installTaskCalls, ['mod-1']);
    expect(installManager.installTaskForces, [false],
        reason: '自动更新不得 force 覆盖安装（否则绕过核心会话）');
    expect(
      InstallQueue.instance.itemFor(moduleTaskId: 'mod-1')?.status,
      InstallFlowStatus.installed,
    );
    expect(updateBackend.markUpdatedCalls, [github.appId]);
    // 复合键移除：只移除 github 渠道，同 appId 的 fdroid 保留
    expect(updateManagerService.updateList.map((e) => e.channelId), ['fdroid']);
  });

  test('页面销毁后 coordinator 任务仍继续完成', () async {
    final info = _info('com.example.page', appName: '页面应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      moduleTaskIdByAppId: {info.appId: 'mod-page'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    final container = ProviderContainer();
    final sub = container.listen(updateProvider, (_, __) {});
    // 触发 provider 初始化并同步 updateList
    container.read(updateProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final notifier = container.read(updateProvider.notifier);
    expect(notifier.state.updateList, hasLength(1));

    final key = updateSelectionKey(info);
    final running = notifier.updateApp(info);
    await _waitFor(
      () => downloadService.createdTasks.isNotEmpty &&
          UpdateBatchCoordinator.instance.taskForKey(key)?.downloadTask != null,
    );

    // 模拟用户离开更新页：页面 provider 销毁，仅取消本页订阅
    sub.close();
    container.dispose();

    final initial = downloadService.taskForApp(info.appId);
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.downloading,
      received: 30,
    ));
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.completed,
      received: 100,
    ));

    await running.timeout(const Duration(seconds: 3));
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key) == null,
    );

    expect(updateBackend.markUpdatedCalls, [info.appId]);
    expect(updateManagerService.updateList, isEmpty);
    expect(downloadService.downloadFileNames, ['com.example.page.apk']);
  });

  testWidgets('paused/cancelled：保留更新项且不提示“更新失败”', (tester) async {
    await _pumpHost(tester);
    final pausedInfo = _info('com.example.paused', appName: '暂停应用');
    final cancelInfo = _info('com.example.cancel', appName: '取消应用');
    updateManagerService.debugSetState(
      updateList: [pausedInfo, cancelInfo],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {
        pausedInfo.appId: DownloadStatusEnum.paused,
        cancelInfo.appId: DownloadStatusEnum.cancelled,
      },
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    final pausedKey = updateSelectionKey(pausedInfo);
    final cancelKey = updateSelectionKey(cancelInfo);
    await UpdateBatchCoordinator.instance.updateApp(
      info: pausedInfo,
      download: pausedInfo.latestDownload,
    );
    expect(
      UpdateBatchCoordinator.instance.taskForKey(pausedKey)?.phase,
      UpdateFlowPhase.paused,
    );

    await UpdateBatchCoordinator.instance.updateApp(
      info: cancelInfo,
      download: cancelInfo.latestDownload,
    );
    expect(
      UpdateBatchCoordinator.instance.taskForKey(cancelKey)?.phase,
      UpdateFlowPhase.cancelled,
    );

    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.textContaining('更新失败'), findsNothing);
    expect(
      UpdateBatchCoordinator.instance.taskForKey(pausedKey)?.isFailed,
      isFalse,
    );
    expect(
      UpdateBatchCoordinator.instance.taskForKey(cancelKey)?.isFailed,
      isFalse,
    );
    expect(updateManagerService.updateList, hasLength(2),
        reason: '暂停/取消后保留更新项');
  });

  test('waitingUser 阶段状态与终态推进', () async {
    final info = _info('com.example.wait', appName: '等待确认应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      moduleTaskIdByAppId: {info.appId: 'mod-wait'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);
    installManager.results['mod-wait'] =
        (InstallOutcome.launched, InstallMethod.shizuku);

    final key = updateSelectionKey(info);
    final future = UpdateBatchCoordinator.instance.updateApp(
      info: info,
      download: info.latestDownload,
    );
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.downloading,
    );
    final initial = downloadService.taskForApp(info.appId);
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.downloading,
      received: 10,
    ));
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.completed,
      received: 100,
    ));

    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.waitingUser,
    );
    final waiting = UpdateBatchCoordinator.instance.taskForKey(key)!;
    expect(waiting.isWaitingUser, isTrue);
    expect(waiting.isActive, isTrue);
    expect(waiting.installOutcome, InstallOutcome.launched);
    expect(installBackend.getCalls, contains('mod-wait'));

    installBackend.status = 'installed';
    await future.timeout(const Duration(seconds: 3));
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key) == null,
    );
    expect(updateBackend.markUpdatedCalls, [info.appId]);
  });

  test('用户取消安装（USER_REJECTED）→ 立即结束为 cancelled 而非 failed', () async {
    final info = _info('com.example.cancel-install', appName: '取消安装应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      moduleTaskIdByAppId: {info.appId: 'mod-cancel-install'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);
    installManager.results['mod-cancel-install'] =
        (InstallOutcome.launched, InstallMethod.system);

    final key = updateSelectionKey(info);
    final future = UpdateBatchCoordinator.instance.updateApp(
      info: info,
      download: info.latestDownload,
    );
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.downloading,
    );
    final initial = downloadService.taskForApp(info.appId);
    downloadService.emit(initial.copyWith(
      status: DownloadStatusEnum.completed,
      received: 100,
    ));
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.waitingUser,
    );

    installBackend
      ..status = 'denied'
      ..error = 'CORE_E_INSTALL_USER_REJECTED: aborted by user';
    await future.timeout(const Duration(seconds: 3));

    final flow = UpdateBatchCoordinator.instance.taskForKey(key);
    expect(flow?.phase, UpdateFlowPhase.cancelled);
    expect(flow?.isFailed, isFalse);
    expect(updateManagerService.updateList, hasLength(1),
        reason: '取消安装保留更新项');
    expect(updateBackend.markUpdatedCalls, isEmpty);
  });

  testWidgets('批量更新汇总成功/失败数量且抑制单条提示', (tester) async {
    await _pumpHost(tester);
    final okInfo = _info('com.example.ok', appName: '成功应用');
    final failInfo = _info('com.example.fail', appName: '失败应用');
    updateManagerService.debugSetState(
      updateList: [okInfo, failInfo],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {
        okInfo.appId: DownloadStatusEnum.completed,
        failInfo.appId: DownloadStatusEnum.failed,
      },
      moduleTaskIdByAppId: {okInfo.appId: 'mod-ok'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    final result = await UpdateBatchCoordinator.instance.updateAll([
      UpdateBatchRequest(info: okInfo, download: okInfo.latestDownload),
      UpdateBatchRequest(info: failInfo, download: failInfo.latestDownload),
    ]);

    expect(result.success, 1);
    expect(result.failed, 1);
    expect(result.cancelled, 0);
    expect(installManager.installTaskCalls, ['mod-ok']);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('成功 1 个'), findsOneWidget);
    expect(find.textContaining('失败 1 个'), findsOneWidget);
    expect(find.textContaining('取消 1 个'), findsNothing);
    expect(find.textContaining('更新失败，请重试'), findsNothing);
  });

  testWidgets('InstallManager 不可用：警告并保留更新项', (tester) async {
    await _pumpHost(tester);
    ModuleManager.instance.unbind<InstallManager>();
    final info = _info('com.example.noinstall', appName: '无安装模块应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {info.appId: DownloadStatusEnum.completed},
      moduleTaskIdByAppId: {info.appId: 'mod-noinstall'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    await UpdateBatchCoordinator.instance.updateApp(
      info: info,
      download: info.latestDownload,
    );
    await tester.pump();

    final flow =
        UpdateBatchCoordinator.instance.taskForKey(updateSelectionKey(info));
    expect(flow?.phase, UpdateFlowPhase.failed);
    expect(flow?.errorMessage, contains('安装模块未启用'));
    expect(updateManagerService.updateList, hasLength(1));
    expect(find.textContaining('安装模块未启用'), findsOneWidget);
  });

  test('安装成功后立即进入 reconciling，markUpdated 完成前 future 未完成', () async {
    final info = _info('com.example.reconciling', appName: '对账应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {info.appId: DownloadStatusEnum.completed},
      moduleTaskIdByAppId: {info.appId: 'mod-reconcile'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);

    final gate = Completer<void>();
    updateBackend.markUpdatedGate = gate;

    final key = updateSelectionKey(info);
    final seenPhases = <UpdateFlowPhase>[];
    final sub = UpdateBatchCoordinator.instance.stateStream.listen((tasks) {
      final task = tasks[key];
      if (task != null) {
        if (seenPhases.isEmpty || seenPhases.last != task.phase) {
          seenPhases.add(task.phase);
        }
      }
    });
    addTearDown(sub.cancel);

    var completed = false;
    final future = UpdateBatchCoordinator.instance
        .updateApp(info: info, download: info.latestDownload)
        .whenComplete(() => completed = true);

    await _waitFor(
      () =>
          UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.reconciling,
    );
    final reconciling = UpdateBatchCoordinator.instance.taskForKey(key)!;
    expect(reconciling.isActive, isTrue);
    expect(reconciling.installOutcome, InstallOutcome.installed);
    expect(reconciling.errorMessage, isNull);
    expect(seenPhases, contains(UpdateFlowPhase.reconciling));
    expect(completed, isFalse, reason: '对账完成前 updateApp Future 不得完成');
    expect(updateBackend.markUpdatedCalls, [info.appId]);
    expect(updateManagerService.updateList, hasLength(1),
        reason: 'markUpdated 尚未成功前核心更新项仍保留');

    // reconciling 期间重复的下载完成/队列终态事件不得重置 flow 或重复对账。
    final task = downloadService.taskForApp(info.appId);
    downloadService.emit(task.copyWith(
      status: DownloadStatusEnum.completed,
      received: 100,
    ));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      UpdateBatchCoordinator.instance.taskForKey(key)?.phase,
      UpdateFlowPhase.reconciling,
    );
    expect(updateBackend.markUpdatedCalls, [info.appId]);

    gate.complete();
    await future.timeout(const Duration(seconds: 3));
    await _waitFor(
      () => UpdateBatchCoordinator.instance.taskForKey(key) == null,
    );
    expect(completed, isTrue);
    expect(updateManagerService.updateList, isEmpty);
    expect(updateBackend.markUpdatedCalls, [info.appId]);
  });

  test('markUpdated=false：flow 进入 installed 且保留更新项', () async {
    final info = _info('com.example.unmarked', appName: '未确认应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {info.appId: DownloadStatusEnum.completed},
      moduleTaskIdByAppId: {info.appId: 'mod-unmarked'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);
    updateBackend.markUpdatedResult = false;

    final key = updateSelectionKey(info);
    await UpdateBatchCoordinator.instance
        .updateApp(info: info, download: info.latestDownload)
        .timeout(const Duration(seconds: 3));

    final flow = UpdateBatchCoordinator.instance.taskForKey(key);
    expect(flow?.phase, UpdateFlowPhase.installed);
    expect(flow?.isActive, isFalse);
    expect(flow?.isFailed, isFalse);
    expect(flow?.errorMessage, isNull);
    expect(flow?.installOutcome, InstallOutcome.installed);
    expect(updateManagerService.updateList, hasLength(1),
        reason: '未确认已更新时保留更新项，供 UI 重新显示');
    expect(updateBackend.markUpdatedCalls, [info.appId]);
  });

  test('markUpdated 抛异常：flow 进入 failed，errorMessage 含更新状态确认失败且保留更新项',
      () async {
    final info = _info('com.example.reconcile-error', appName: '对账失败应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService = _FakeDownloadService(
      initialStatusByAppId: {info.appId: DownloadStatusEnum.completed},
      moduleTaskIdByAppId: {info.appId: 'mod-reconcile-error'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService);
    updateBackend.markUpdatedError = StateError('mark failed');

    final key = updateSelectionKey(info);
    await UpdateBatchCoordinator.instance
        .updateApp(info: info, download: info.latestDownload)
        .timeout(const Duration(seconds: 3));

    final flow = UpdateBatchCoordinator.instance.taskForKey(key);
    expect(flow?.phase, UpdateFlowPhase.failed);
    expect(flow?.isActive, isFalse);
    expect(flow?.isFailed, isTrue);
    expect(flow?.errorMessage, contains('更新状态确认失败'));
    expect(updateManagerService.updateList, hasLength(1),
        reason: '对账失败后保留更新项并恢复可见');
    expect(updateBackend.markUpdatedCalls, [info.appId]);
  });
}
