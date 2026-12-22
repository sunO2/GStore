import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_facade.dart';
import 'package:gstore/core/update/update_manager.dart';

/// `markUpdated` / `removeFacadeUpdated` 复合键（appId + channelId）回归测试。
///
/// 同一 appId 可能来自多个渠道；带 channelId 的 markUpdated 只能移除对应
/// 渠道的更新项，不带 channelId 时保持旧行为（移除该 appId 的全部项）。

class _RecordingUpdateBackend implements UpdateBackend {
  final List<String> markUpdatedCalls = <String>[];
  bool result = true;

  @override
  Future<bool> markUpdated(String appId) async {
    markUpdatedCalls.add(appId);
    return result;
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

AppUpdateInfo _info({required String channelId, required String appId}) {
  final download = DownloadInfo(
    url: 'https://example.test/$channelId/$appId.apk',
    name: '$appId-$channelId.apk',
    size: 1024,
    version: '2.0.0',
  );
  return AppUpdateInfo(
    channelId: channelId,
    appId: appId,
    appName: appId,
    packageName: appId,
    installedVersion: '1.0.0',
    latestVersion: '2.0.0',
    latestDownload: download,
    downloadCandidates: <DownloadInfo>[download],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RecordingUpdateBackend backend;
  late UpdateManagerService state;
  late UpdateFacade facade;

  setUp(() {
    backend = _RecordingUpdateBackend();
    state = UpdateManagerService();
    ModuleManager.instance.bind<UpdateManagerService>(state);
    UpdateFacade.backendOverride = backend;
    facade = UpdateFacade(frb: backend);
  });

  tearDown(() {
    UpdateFacade.backendOverride = null;
    ModuleManager.instance.unbind<UpdateManagerService>();
  });

  test('带 channelId 的 markUpdated 只移除对应渠道的更新项', () async {
    const appId = 'com.example.app';
    state.debugSetState(
      updateList: <AppUpdateInfo>[
        _info(channelId: 'github', appId: appId),
        _info(channelId: 'fdroid', appId: appId),
        _info(channelId: 'github', appId: 'com.example.other'),
      ],
    );

    expect(await facade.markUpdated(appId, channelId: 'fdroid'), isTrue);

    // core backend 契约未变：仍以 appId 调用。
    expect(backend.markUpdatedCalls, <String>[appId]);
    expect(
      state.updateList.map((e) => '${e.channelId}:${e.appId}').toList(),
      <String>['github:$appId', 'github:com.example.other'],
    );
  });

  test('带 channelId 的 markUpdated 不匹配时不误删其他渠道', () async {
    const appId = 'com.example.app';
    state.debugSetState(
      updateList: <AppUpdateInfo>[
        _info(channelId: 'github', appId: appId),
        _info(channelId: 'fdroid', appId: appId),
      ],
    );

    expect(await facade.markUpdated(appId, channelId: 'vivo'), isTrue);

    expect(state.updateList, hasLength(2));
  });

  test('不带 channelId 的 markUpdated 保持旧行为：移除该 appId 全部渠道', () async {
    const appId = 'com.example.app';
    state.debugSetState(
      updateList: <AppUpdateInfo>[
        _info(channelId: 'github', appId: appId),
        _info(channelId: 'fdroid', appId: appId),
        _info(channelId: 'github', appId: 'com.example.other'),
      ],
    );

    expect(await facade.markUpdated(appId), isTrue);

    expect(backend.markUpdatedCalls, <String>[appId]);
    expect(
      state.updateList.map((e) => '${e.channelId}:${e.appId}').toList(),
      <String>['github:com.example.other'],
    );
  });

  test('markUpdated 返回 false 时不移除任何更新项', () async {
    backend.result = false;
    const appId = 'com.example.app';
    state.debugSetState(
      updateList: <AppUpdateInfo>[
        _info(channelId: 'github', appId: appId),
        _info(channelId: 'fdroid', appId: appId),
      ],
    );

    expect(await facade.markUpdated(appId, channelId: 'github'), isFalse);
    expect(state.updateList, hasLength(2));
  });

  test('removeFacadeUpdated 空 channelId 走旧行为', () {
    const appId = 'com.example.app';
    state.debugSetState(
      updateList: <AppUpdateInfo>[
        _info(channelId: 'github', appId: appId),
        _info(channelId: 'fdroid', appId: appId),
      ],
    );

    state.removeFacadeUpdated(appId, channelId: '');

    expect(state.updateList, isEmpty);
  });
}
