import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_batch_coordinator.dart';
import 'package:gstore/core/update/update_center.dart';
import 'package:gstore/core/update/update_facade.dart';
import 'package:gstore/core/update/update_manager.dart';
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

  @override
  Future<InstallRecord?> get(String moduleTaskId) async {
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
  final Map<String, (InstallOutcome, InstallMethod)> results =
      <String, (InstallOutcome, InstallMethod)>{};

  @override
  Future<(InstallOutcome, InstallMethod)> installTask(
    String moduleTaskId,
    String filePath, {
    bool force = false,
  }) async {
    return results[moduleTaskId] ??
        (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  Future<(InstallOutcome, InstallMethod)> installApk(
    String filePath, {
    bool moduleInstall = false,
    bool force = false,
  }) async {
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
  final Map<int, DownloadTask> _latestById = <int, DownloadTask>{};
  final Map<String, int> _idByAppId = <String, int>{};
  final List<DownloadTask> createdTasks = <DownloadTask>[];
  int _nextId = 100;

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
    dynamic request,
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
      request.url as String,
      fileName,
      installAfterDownload: installAfterDownload,
    );
  }

  @override
  Future<DownloadTask?> getTask(int id) async => _latestById[id];

  @override
  Future<List<DownloadTask>> listTasks() async => _latestById.values.toList();

  @override
  Stream<DownloadTask> watch(int id) => const Stream<DownloadTask>.empty();

  @override
  Stream<DownloadTask> watchAll() => _controller.stream;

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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeUpdateBackend updateBackend;
  late _FakeInstallBackend installBackend;
  late _FakeInstallManager installManager;
  _FakeDownloadService? downloadService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    UpdateCenter.instance.resetForTest();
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
  });

  tearDown(() async {
    UpdateCenter.instance.resetForTest();
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    await downloadService?.dispose();
    downloadService = null;
    UpdateFacade.backendOverride = null;
    InstallFacade.backendOverride = null;
    InstallFacade.resetForTest();
    InstallManager.resetForTest();
    await ModuleManager.instance.clear();
  });

  test('首帧 snapshot 同步当前 UpdateFacade/UpdateManagerService updateList',
      () {
    final infoA = _info('app.a', appName: 'A');
    final infoB = _info('app.b', channelId: 'fdroid', appName: 'B');
    final manager = UpdateManagerService()
      ..debugSetState(updateList: [infoA, infoB]);
    ModuleManager.instance.bind<UpdateManagerService>(manager);

    // 未调用 ensureStarted，getter 也应直接同步当前 updateList。
    final snap = UpdateCenter.instance.snapshot;
    expect(snap.updateList.map((e) => e.appId).toList(), ['app.a', 'app.b']);
    expect(snap.items.map((e) => e.key).toList(), [
      updateSelectionKey(infoA),
      updateSelectionKey(infoB),
    ]);
    expect(snap.itemFor(updateSelectionKey(infoA))?.info, same(infoA));
    expect(snap.flowForKey(updateSelectionKey(infoA)), isNull);
  });

  test('检测结果流变化 → snapshot updateList 更新、revision 递增', () async {
    final manager = UpdateManagerService();
    ModuleManager.instance.bind<UpdateManagerService>(manager);
    final center = UpdateCenter.instance;
    center.ensureStarted();
    expect(center.snapshot.updateList, isEmpty);
    final rev0 = center.snapshot.revision;

    final events = <UpdateSnapshot>[];
    final sub = center.snapshotStream.listen(events.add);
    addTearDown(sub.cancel);

    final infoA = _info('app.a');
    final infoB = _info('app.b');
    manager.debugSetState(updateList: [infoA, infoB]);
    await _waitFor(() => center.snapshot.updateList.length == 2);
    await _settle();

    expect(events, isNotEmpty);
    expect(center.snapshot.revision, greaterThan(rev0));
    expect(
      events.last.updateList.map((e) => e.appId).toList(),
      ['app.a', 'app.b'],
    );
    final rev1 = center.snapshot.revision;

    manager.debugSetState(updateList: [infoB]);
    await _waitFor(() => center.snapshot.updateList.length == 1);
    await _settle();
    expect(center.snapshot.updateList.single.appId, 'app.b');
    expect(center.snapshot.revision, greaterThan(rev1));
  });

  test('coordinator stateStream 变化 → snapshot flows 更新', () async {
    final info = _info('app.coordinator');
    final manager = UpdateManagerService()
      ..debugSetState(updateList: [info]);
    ModuleManager.instance.bind<UpdateManagerService>(manager);
    final center = UpdateCenter.instance;
    center.ensureStarted();

    final key = updateSelectionKey(info);
    expect(center.snapshot.flows, isEmpty);
    final revBefore = center.snapshot.revision;

    // 未绑定 IDownloadService：coordinator 立即将流程推进到 failed。
    await UpdateBatchCoordinator.instance.updateApp(
      info: info,
      download: info.latestDownload,
      batch: true,
    );
    await _waitFor(
      () => center.snapshot.flowForKey(key)?.phase == UpdateFlowPhase.failed,
    );
    await _settle();

    expect(center.snapshot.revision, greaterThan(revBefore));
    expect(center.snapshot.flows.keys, contains(key));
    expect(center.snapshot.itemFor(key)?.flow?.phase, UpdateFlowPhase.failed);
    expect(center.snapshot.updateList.single.appId, info.appId);
  });

  test('reconciling 时条目乐观隐藏，对账 failed 后重新出现', () async {
    final info = _info('app.reconciling', appName: '对账应用');
    final manager = UpdateManagerService()
      ..debugSetState(updateList: [info]);
    ModuleManager.instance.bind<UpdateManagerService>(manager);

    downloadService = _FakeDownloadService(
      initialStatusByAppId: {info.appId: DownloadStatusEnum.completed},
      moduleTaskIdByAppId: {info.appId: 'mod-reconcile'},
    );
    ModuleManager.instance.bindByType(IDownloadService, downloadService!);

    final gate = Completer<void>();
    updateBackend.markUpdatedGate = gate;

    final center = UpdateCenter.instance;
    center.ensureStarted();
    expect(center.snapshot.updateList, hasLength(1));

    final key = updateSelectionKey(info);
    final future = UpdateBatchCoordinator.instance.updateApp(
      info: info,
      download: info.latestDownload,
      batch: true,
    );

    await _waitFor(
      () => center.snapshot.flowForKey(key)?.phase ==
          UpdateFlowPhase.reconciling,
    );
    final reconcilingSnapshot = center.snapshot;
    expect(reconcilingSnapshot.updateList, isEmpty);
    expect(reconcilingSnapshot.items, isEmpty);
    expect(reconcilingSnapshot.itemFor(key), isNull);
    expect(
      reconcilingSnapshot.flowForKey(key)?.phase,
      UpdateFlowPhase.reconciling,
    );
    final reconcilingRev = reconcilingSnapshot.revision;

    updateBackend.markUpdatedError = StateError('reconcile failed');
    gate.complete();
    await future.timeout(const Duration(seconds: 3));
    await _waitFor(
      () =>
          center.snapshot.flowForKey(key)?.phase == UpdateFlowPhase.failed &&
          center.snapshot.updateList.isNotEmpty,
    );
    await _settle();

    final failedSnapshot = center.snapshot;
    expect(failedSnapshot.revision, greaterThan(reconcilingRev));
    expect(failedSnapshot.flowForKey(key)?.phase, UpdateFlowPhase.failed);
    expect(failedSnapshot.updateList.single.appId, info.appId);
    expect(failedSnapshot.itemFor(key)?.flow?.phase, UpdateFlowPhase.failed);
  });

  test('内容未变化不重复推送 snapshot', () async {
    final info = _info('app.stable');
    final manager = UpdateManagerService()
      ..debugSetState(updateList: [info]);
    ModuleManager.instance.bind<UpdateManagerService>(manager);
    final center = UpdateCenter.instance;
    center.resetForTest();

    final events = <UpdateSnapshot>[];
    final sub = center.snapshotStream.listen(events.add);
    addTearDown(sub.cancel);

    center.ensureStarted();
    await _waitFor(() => events.isNotEmpty);
    await _settle();
    expect(events, hasLength(1));
    final rev = center.snapshot.revision;
    events.clear();

    center.syncNow();
    center.syncNow();
    await _settle();
    expect(events, isEmpty);
    expect(center.snapshot.revision, rev);

    // 列表流推送同样内容（新 List、同 info 对象）也不应重复发快照。
    manager.debugSetState(updateList: [info]);
    await _settle();
    expect(events, isEmpty);
    expect(center.snapshot.revision, rev);
  });

  test('ModuleManager 换绑新的 UpdateManagerService 后 ensureStarted 重绑并同步',
      () async {
    final manager1 = UpdateManagerService()
      ..debugSetState(updateList: [_info('app.old')]);
    ModuleManager.instance.bind<UpdateManagerService>(manager1);
    final center = UpdateCenter.instance;
    center.ensureStarted();
    expect(center.snapshot.updateList.single.appId, 'app.old');

    final manager2 = UpdateManagerService()
      ..debugSetState(updateList: [_info('app.new1'), _info('app.new2')]);
    ModuleManager.instance.bind<UpdateManagerService>(manager2);
    center.ensureStarted();

    expect(
      center.snapshot.updateList.map((e) => e.appId).toList(),
      ['app.new1', 'app.new2'],
    );

    final info3 = _info('app.new3');
    manager2.debugSetState(updateList: [info3]);
    await _waitFor(
      () => center.snapshot.updateList.length == 1 &&
          center.snapshot.updateList.single.appId == 'app.new3',
    );

    // 旧实例事件不应影响新快照。
    manager1.debugSetState(updateList: [_info('app.old-stale')]);
    await _settle();
    expect(center.snapshot.updateList.single.appId, 'app.new3');
  });

  test('resetForTest 后可重新订阅并同步', () async {
    final manager = UpdateManagerService()
      ..debugSetState(updateList: [_info('app.before-reset')]);
    ModuleManager.instance.bind<UpdateManagerService>(manager);
    final center = UpdateCenter.instance;
    center.ensureStarted();
    expect(center.snapshot.revision, greaterThan(0));

    center.resetForTest();

    final freshManager = UpdateManagerService();
    ModuleManager.instance.bind<UpdateManagerService>(freshManager);
    final events = <UpdateSnapshot>[];
    final sub = center.snapshotStream.listen(events.add);
    addTearDown(sub.cancel);

    center.ensureStarted();
    expect(center.snapshot.revision, 0);
    expect(center.snapshot.updateList, isEmpty);

    final info = _info('app.after-reset');
    freshManager.debugSetState(updateList: [info]);
    await _waitFor(() => events.isNotEmpty);
    await _settle();

    expect(events.last.updateList.single.appId, info.appId);
    expect(events.last.revision, 1);
  });
}
