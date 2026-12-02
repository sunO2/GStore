import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/service/app_installer_channel.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:gstore/page/detail/logic.dart';

class _EmptyDownloadBackend implements DownloadBackend {
  @override
  Future<List<rust.DownloadTaskDto>> list() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late InstallManager manager;

  setUp(() {
    InstallManager.resetForTest();
    InstallFacade.resetForTest();
    DownloadFacade.backendOverride = _EmptyDownloadBackend();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    manager = InstallManager.instance
      ..setIsAndroidForTest(true)
      ..setShizukuStateForTest(binder: false, permission: false);
    ModuleManager.instance.bind<InstallManager>(manager);
    temp = Directory.systemTemp.createTempSync('gstore_detail_xapk_');
  });

  tearDown(() {
    ModuleManager.instance.unbind<InstallManager>();
    debugDefaultTargetPlatformOverride = null;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
    InstallManager.resetForTest();
    InstallFacade.resetForTest();
    DownloadFacade.backendOverride = null;
  });

  test('详情页已下载 XAPK 点击安装后进入原生安装链路', () async {
    final xapk = File('${temp.path}/app.XAPK')
      ..writeAsBytesSync(<int>[0x50, 0x4B]);
    String? installedPath;
    InstallManager.xapkInstallerForTest = (path, {sessionId}) async {
      installedPath = path;
      return const AppInstallResult(
        status: 'pending',
        method: 'package_installer',
        packageName: 'com.example.app',
      );
    };
    final task = DownloadTask(
      id: 1,
      appId: 'com.example.app',
      appName: '示例应用',
      version: '1.0.0',
      fileName: 'app.XAPK',
      url: 'https://example.test/app.XAPK',
      filePath: xapk.path,
      total: 100,
      received: 100,
      status: DownloadStatusEnum.completed,
      speedBps: 0,
      etaSec: null,
      error: null,
      segments: null,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    await DetailLogic().installCurrentTask(task);

    expect(installedPath, xapk.path);
  });
}
