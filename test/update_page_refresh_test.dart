import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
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
import 'package:gstore/core/update/update_center.dart';
import 'package:gstore/core/update/update_facade.dart';
import 'package:gstore/core/update/update_manager.dart';
import 'package:gstore/page/update/logic.dart';
import 'package:gstore/page/update/state.dart';
import 'package:gstore/page/update/view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 更新页单快照接入与局部刷新回归测试。
///
/// 覆盖：
/// - 安装成功进入 reconciling（markUpdated 卡住）时，快照/页面立即乐观移除
///   条目并减少顶部数量；
/// - markUpdated=false / 抛异常后条目恢复可见并显示等待/错误状态；
/// - 页面容器销毁重建后首帧直接展示当前 UpdateCenter 快照（列表 + 进行中流程）；
/// - 列表项使用复合键稳定 key，单条移除不重建整表。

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

class _RefreshUpdateBackend implements UpdateBackend {
  bool markUpdatedResult = true;
  Completer<bool>? markUpdatedGate;
  Object? markUpdatedError;
  final List<String> markUpdatedCalls = <String>[];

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
    if (gate != null) return gate.future;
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

class _RefreshInstallManager implements InstallManager {
  final List<String> installTaskCalls = <String>[];

  @override
  Future<(InstallOutcome, InstallMethod)> installTask(
    String moduleTaskId,
    String filePath, {
    bool force = false,
  }) async {
    installTaskCalls.add(moduleTaskId);
    return (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  Future<int> consumeInstallRequests() async => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RefreshDownloadService implements IDownloadService {
  final Map<String, DownloadStatusEnum> initialStatusByAppId =
      <String, DownloadStatusEnum>{};
  final Map<String, String> moduleTaskIdByAppId = <String, String>{};
  final StreamController<DownloadTask> _controller =
      StreamController<DownloadTask>.broadcast();
  final Map<int, DownloadTask> _latestById = <int, DownloadTask>{};
  final Map<String, int> _idByAppId = <String, int>{};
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
  Stream<DownloadTask> watch(int id) =>
      _controller.stream.where((task) => task.id == id);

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
}

Future<ProviderContainer> _pumpUpdatePage(
  WidgetTester tester, {
  ProviderContainer? container,
}) async {
  final resolved = container ?? ProviderContainer();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: resolved,
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const UpdateManager(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return resolved;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 300,
}) async {
  for (var i = 0; i < maxPumps && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  if (!condition()) {
    throw StateError('pumpUntil timeout');
  }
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

  late _RefreshUpdateBackend updateBackend;
  late _RefreshInstallManager installManager;
  late _RefreshDownloadService downloadService;
  late UpdateManagerService updateManagerService;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    UpdateCenter.instance.resetForTest();
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    InstallQueue.pollInterval = const Duration(milliseconds: 5);
    InstallQueue.terminalWaitTimeout = const Duration(seconds: 2);

    updateBackend = _RefreshUpdateBackend();
    UpdateFacade.backendOverride = updateBackend;
    InstallFacade.backendOverride = null;
    InstallFacade.resetForTest();
    InstallManager.resetForTest();

    installManager = _RefreshInstallManager();
    ModuleManager.instance.bind<InstallManager>(installManager);
    updateManagerService = UpdateManagerService();
    ModuleManager.instance.bind<UpdateManagerService>(updateManagerService);
    ModuleManager.instance.bind<BadgeService>(BadgeService());
    downloadService = _RefreshDownloadService();
    ModuleManager.instance.bindByType(IDownloadService, downloadService);
  });

  tearDown(() async {
    UpdateCenter.instance.resetForTest();
    UpdateBatchCoordinator.instance.resetForTest();
    await InstallQueue.instance.resetForTest();
    await downloadService.dispose();
    DownloadTaskWatcher.instance.dispose();
    InstallFacade.backendOverride = null;
    InstallFacade.resetForTest();
    UpdateFacade.backendOverride = null;
    InstallManager.resetForTest();
    await ModuleManager.instance.clear();
  });

  testWidgets('安装成功进入 reconciling：立即乐观移除条目并减少数量，不等待 markUpdated',
      (tester) async {
    final one = _info('com.example.one', appName: '应用一');
    final two = _info('com.example.two', appName: '应用二');
    updateManagerService.debugSetState(
      updateList: [one, two],
      lastCheckedAt: DateTime.now(),
    );
    downloadService.initialStatusByAppId[one.appId] =
        DownloadStatusEnum.completed;
    downloadService.moduleTaskIdByAppId[one.appId] = 'mod-one';
    final gate = Completer<bool>();
    updateBackend.markUpdatedGate = gate;

    final container = await _pumpUpdatePage(tester);
    addTearDown(container.dispose);

    final oneKey = updateSelectionKey(one);
    final twoSelectionKey = updateSelectionKey(two);
    expect(find.text('发现 2 个可更新应用'), findsOneWidget);
    expect(find.byKey(ValueKey('update_item_$oneKey')), findsOneWidget);
    final otherElementBefore =
        tester.element(find.byKey(ValueKey('update_item_$twoSelectionKey')));

    var done = false;
    unawaited(
      container
          .read(updateProvider.notifier)
          .updateApp(one)
          .whenComplete(() => done = true),
    );
    await _pumpUntil(
      tester,
      () =>
          UpdateBatchCoordinator.instance.taskForKey(oneKey)?.phase ==
          UpdateFlowPhase.reconciling,
    );
    await tester.pump();

    // 对账尚未完成，但快照与页面列表已立即乐观移除该条目。
    expect(done, isFalse, reason: 'markUpdated 被闸门卡住，future 未完成');
    expect(updateBackend.markUpdatedCalls, [one.appId]);
    expect(
      UpdateCenter.instance.snapshot.updateList
          .map(updateSelectionKey)
          .toList(),
      [twoSelectionKey],
    );
    final state = container.read(updateProvider);
    expect(
      state.updateList.map(updateSelectionKey).toList(),
      [twoSelectionKey],
    );
    expect(state.flowFor(one)?.phase, UpdateFlowPhase.reconciling);
    expect(state.updatingAppKeys, contains(oneKey));
    expect(
      find.text('发现 1 个可更新应用'),
      findsOneWidget,
      reason: '顶部数量随可见列表立即减少',
    );
    expect(find.byKey(ValueKey('update_item_$oneKey')), findsNothing);
    expect(
      find.byKey(ValueKey('update_item_$twoSelectionKey')),
      findsOneWidget,
    );
    expect(
      identical(
        otherElementBefore,
        tester.element(find.byKey(ValueKey('update_item_$twoSelectionKey'))),
      ),
      isTrue,
      reason: '未完成条目元素保持不变，不重建整表',
    );

    gate.complete(true);
    await _pumpUntil(tester, () => done);
    await tester.pumpAndSettle();

    expect(UpdateBatchCoordinator.instance.taskForKey(oneKey), isNull);
    expect(
      UpdateCenter.instance.snapshot.updateList
          .map(updateSelectionKey)
          .toList(),
      [twoSelectionKey],
    );
  });

  testWidgets('列表项使用复合键稳定 key：移除一项只移除对应项并保留其余条目',
      (tester) async {
    final one = _info('com.example.one', appName: '应用一');
    final two = _info('com.example.two', appName: '应用二');
    updateManagerService.debugSetState(
      updateList: [one, two],
      lastCheckedAt: DateTime.now(),
    );
    downloadService.initialStatusByAppId[one.appId] =
        DownloadStatusEnum.completed;
    downloadService.moduleTaskIdByAppId[one.appId] = 'mod-key-one';
    final gate = Completer<bool>();
    updateBackend.markUpdatedGate = gate;

    final container = await _pumpUpdatePage(tester);
    addTearDown(container.dispose);

    final oneKey = updateSelectionKey(one);
    final twoKey = updateSelectionKey(two);
    expect(
      find.byKey(const ValueKey('update_item_github:com.example.one')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('update_item_github:com.example.two')),
      findsOneWidget,
    );
    final otherBefore =
        tester.element(find.byKey(ValueKey('update_item_$twoKey')));

    var done = false;
    unawaited(
      container
          .read(updateProvider.notifier)
          .updateApp(one)
          .whenComplete(() => done = true),
    );
    await _pumpUntil(
      tester,
      () =>
          UpdateBatchCoordinator.instance.taskForKey(oneKey)?.phase ==
          UpdateFlowPhase.reconciling,
    );
    await tester.pump();

    expect(find.byKey(ValueKey('update_item_$oneKey')), findsNothing);
    final otherFinder = find.byKey(ValueKey('update_item_$twoKey'));
    expect(otherFinder, findsOneWidget);
    expect(
      identical(otherBefore, tester.element(otherFinder)),
      isTrue,
      reason: '稳定复合键使其余条目 element 复用，不随 length 变化整表重建',
    );

    gate.complete(true);
    await _pumpUntil(tester, () => done);
    await tester.pumpAndSettle();
  });

  testWidgets('markUpdated=false：条目恢复可见并显示等待安装状态', (tester) async {
    final info = _info('com.example.unmarked', appName: '未确认应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService.initialStatusByAppId[info.appId] =
        DownloadStatusEnum.completed;
    downloadService.moduleTaskIdByAppId[info.appId] = 'mod-unmarked';
    updateBackend.markUpdatedResult = false;

    final container = await _pumpUpdatePage(tester);
    addTearDown(container.dispose);

    var done = false;
    unawaited(
      container
          .read(updateProvider.notifier)
          .updateApp(info)
          .whenComplete(() => done = true),
    );
    await _pumpUntil(tester, () => done);
    await tester.pumpAndSettle();

    final key = updateSelectionKey(info);
    expect(
      UpdateBatchCoordinator.instance.taskForKey(key)?.phase,
      UpdateFlowPhase.installed,
    );
    expect(
      UpdateCenter.instance.snapshot.updateList
          .map(updateSelectionKey)
          .toList(),
      [key],
    );
    final state = container.read(updateProvider);
    expect(state.updateList.map(updateSelectionKey).toList(), [key]);
    expect(state.flowFor(info)?.phase, UpdateFlowPhase.installed);
    expect(find.byKey(ValueKey('update_item_$key')), findsOneWidget);
    expect(find.text('发现 1 个可更新应用'), findsOneWidget);
    expect(find.text('已下载，等待安装完成'), findsOneWidget);
  });

  testWidgets('markUpdated 抛异常：条目恢复可见并显示对账失败状态', (tester) async {
    final info = _info('com.example.reconcile-error', appName: '对账失败应用');
    updateManagerService.debugSetState(
      updateList: [info],
      lastCheckedAt: DateTime.now(),
    );
    downloadService.initialStatusByAppId[info.appId] =
        DownloadStatusEnum.completed;
    downloadService.moduleTaskIdByAppId[info.appId] = 'mod-error';
    updateBackend.markUpdatedError = StateError('mock reconcile failure');

    final container = await _pumpUpdatePage(tester);
    addTearDown(container.dispose);

    var done = false;
    unawaited(
      container
          .read(updateProvider.notifier)
          .updateApp(info)
          .whenComplete(() => done = true),
    );
    await _pumpUntil(tester, () => done);
    await tester.pumpAndSettle();

    final key = updateSelectionKey(info);
    expect(
      UpdateBatchCoordinator.instance.taskForKey(key)?.phase,
      UpdateFlowPhase.failed,
    );
    expect(
      UpdateCenter.instance.snapshot.updateList
          .map(updateSelectionKey)
          .toList(),
      [key],
    );
    final state = container.read(updateProvider);
    expect(state.updateList.map(updateSelectionKey).toList(), [key]);
    expect(state.flowFor(info)?.phase, UpdateFlowPhase.failed);
    expect(state.flowFor(info)?.isFailed, isTrue);
    expect(find.byKey(ValueKey('update_item_$key')), findsOneWidget);
    expect(find.text('发现 1 个可更新应用'), findsOneWidget);
    expect(find.text('更新状态确认失败，请重试'), findsOneWidget);
  });

  test('页面容器销毁重建：首帧直接读取 UpdateCenter 快照中的列表与进行中流程', () async {
    final one = _info('com.example.one', appName: '应用一');
    final two = _info('com.example.two', appName: '应用二');
    updateManagerService.debugSetState(
      updateList: [one, two],
      lastCheckedAt: DateTime.now(),
    );
    downloadService.initialStatusByAppId[one.appId] =
        DownloadStatusEnum.downloading;
    downloadService.moduleTaskIdByAppId[one.appId] = 'mod-downloading';

    UpdateCenter.instance.ensureStarted();
    final key = updateSelectionKey(one);
    unawaited(
      UpdateBatchCoordinator.instance.updateApp(
        info: one,
        download: one.latestDownload,
      ),
    );
    await _waitFor(
      () =>
          UpdateBatchCoordinator.instance.taskForKey(key)?.phase ==
          UpdateFlowPhase.downloading,
    );
    await _waitFor(
      () =>
          UpdateCenter.instance.snapshot.flowForKey(key)?.phase ==
          UpdateFlowPhase.downloading,
    );
    final revision = UpdateCenter.instance.snapshot.revision;

    void expectFirstFrame(UpdateState state) {
      expect(
        state.updateList.map(updateSelectionKey).toList(),
        [updateSelectionKey(one), updateSelectionKey(two)],
      );
      expect(state.flowFor(one)?.phase, UpdateFlowPhase.downloading);
      expect(state.updatingAppKeys, contains(key));
      expect(state.isUpdating(one), isTrue);
      expect(state.snapshotRevision, revision);
    }

    // 第一个页面容器：首帧直接展示当前快照
    final first = ProviderContainer();
    final firstSub = first.listen(updateProvider, (_, __) {});
    expectFirstFrame(first.read(updateProvider));
    firstSub.close();
    first.dispose();

    // 销毁后重建：不依赖广播重放，首帧直接来自 UpdateCenter.snapshot
    final second = ProviderContainer();
    final secondSub = second.listen(updateProvider, (_, __) {});
    expectFirstFrame(second.read(updateProvider));
    secondSub.close();
    second.dispose();
  });
}
