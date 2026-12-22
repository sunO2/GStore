import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/apk_expected_signer_registry.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/service/apk_signature_verifier.dart';
import 'package:gstore/core/service/app_installer_channel.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:shizuku_api/shizuku_api.dart';

final String _shaA = 'a' * 64;
final String _shaB = 'b' * 64;

String _colonize(String hex) {
  final buffer = StringBuffer();
  for (var i = 0; i < hex.length; i += 2) {
    if (i > 0) buffer.write(':');
    buffer.write(hex.substring(i, i + 2).toUpperCase());
  }
  return buffer.toString();
}

class _FakeShizukuApi extends ShizukuApi {
  String? runResult;
  final List<String> commands = [];

  @override
  Future<String?> runCommand(String command) async {
    commands.add(command);
    return runResult;
  }

  @override
  Future<bool?> pingBinder() async => true;
  @override
  Future<bool?> checkPermission() async => true;
  @override
  Future<bool?> requestPermission() async => true;
}

class _EmptyDownloadBackend implements DownloadBackend {
  @override
  Future<int> start(rust.DownloadStartRequest request) async => 0;
  @override
  Future<List<rust.DownloadTaskDto>> list() async =>
      const <rust.DownloadTaskDto>[];
  @override
  Future<rust.DownloadTaskDto?> get(String moduleTaskId) async => null;
  @override
  Future<void> pause(String moduleTaskId) async {}
  @override
  Future<void> resume(String moduleTaskId) async {}
  @override
  Future<void> cancel(String moduleTaskId) async {}
  @override
  Future<void> retry(String moduleTaskId) async {}
  @override
  Future<void> restart(String moduleTaskId) async {}
  @override
  Future<void> remove(String moduleTaskId) async {}
  @override
  Stream<rust.DownloadTaskDto> watchAll() => const Stream.empty();
}

class _RequestInstallBackend implements InstallBackend {
  _RequestInstallBackend(this.request);

  final InstallRequest request;
  final List<String> calls = [];

  @override
  Future<InstallStart> install(String moduleTaskId) async {
    calls.add('install:$moduleTaskId');
    return InstallStart(
      record: const InstallRecord(
        moduleTaskId: 'task-1',
        appId: 'com.example.app',
        status: 'pending',
      ),
      request: request,
    );
  }

  @override
  Future<List<InstallStart>> pendingRequests() async => const [];
  @override
  Future<InstallResultAck> reportResult(InstallReport report) async {
    calls.add('reportResult:${report.status}:${report.error}');
    return InstallResultAck(
      sessionId: report.sessionId,
      status: report.status,
      changed: true,
    );
  }

  @override
  Future<List<String>> takeEvents() async => const [];
  @override
  Future<InstallRecord?> get(String moduleTaskId) async => null;
  @override
  Future<void> uninstall(String packageName) async {}
  @override
  Future<void> launch(String packageName) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ApkExpectedSignerRegistry', () {
    setUp(() => ApkExpectedSignerRegistry.instance.clearForTest());
    tearDown(() => ApkExpectedSignerRegistry.instance.clearForTest());

    test('按路径与 appId/version/fileName 登记和查询', () {
      final registry = ApkExpectedSignerRegistry.instance;
      registry.register(
        filePath: '/tmp/../tmp/app.apk',
        appId: 'com.example.app',
        version: '1.0.0',
        fileName: 'app.apk',
        expectedSignerSha256: _colonize(_shaA),
      );
      final byPath = registry.lookup(filePath: '/tmp/app.apk');
      expect(byPath, isNotNull);
      expect(byPath!.expectedSignerSha256, _shaA);
      final byComposite = registry.lookup(
        filePath: '/other/path.apk',
        appId: 'com.example.app',
        version: '1.0.0',
        fileName: 'app.apk',
      );
      expect(byComposite, isNotNull);
      expect(byComposite!.expectedSignerSha256, _shaA);
    });

    test('再次登记无期望/非法 signer 时清除旧登记', () {
      final registry = ApkExpectedSignerRegistry.instance;
      registry.register(
        filePath: '/tmp/app.apk',
        appId: 'com.example.app',
        version: '1.0.0',
        fileName: 'app.apk',
        expectedSignerSha256: _shaA,
      );
      registry.register(
        filePath: '/tmp/app.apk',
        appId: 'com.example.app',
        version: '1.0.0',
        fileName: 'app.apk',
        expectedSignerSha256: null,
      );
      expect(registry.lookup(filePath: '/tmp/app.apk'), isNull);
      expect(
        registry.lookup(
          filePath: '/x.apk',
          appId: 'com.example.app',
          version: '1.0.0',
          fileName: 'app.apk',
        ),
        isNull,
      );
    });
  });

  group('ApkSignatureVerifier', () {
    tearDown(ApkSignatureVerifier.resetForTest);

    test('无期望签名者 → 跳过校验并放行，不触碰平台通道', () async {
      var called = false;
      ApkSignatureVerifier.signerReaderOverride = (_) async {
        called = true;
        return <String>[_shaA];
      };
      final result = await ApkSignatureVerifier.instance.verify(
        apkPath: '/tmp/app.apk',
        expectedSignerSha256: null,
      );
      expect(result.allowed, isTrue);
      expect(result.verified, isFalse);
      expect(called, isFalse);
    });

    test('期望指纹格式非法 → 跳过校验并放行', () async {
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[_shaA];
      final result = await ApkSignatureVerifier.instance.verify(
        apkPath: '/tmp/app.apk',
        expectedSignerSha256: 'invalid',
      );
      expect(result.allowed, isTrue);
      expect(result.verified, isFalse);
    });

    test('签名匹配（冒号/大小写不敏感）→ 允许', () async {
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[
        _colonize(_shaA),
      ];
      final result = await ApkSignatureVerifier.instance.verify(
        apkPath: '/tmp/app.apk',
        expectedSignerSha256: _shaA.toUpperCase(),
      );
      expect(result.allowed, isTrue);
      expect(result.verified, isTrue);
    });

    test('签名不匹配 → 拒绝安装', () async {
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[_shaB];
      final result = await ApkSignatureVerifier.instance.verify(
        apkPath: '/tmp/app.apk',
        expectedSignerSha256: _shaA,
      );
      expect(result.allowed, isFalse);
      expect(result.verified, isFalse);
      expect(result.reason, contains('不匹配'));
    });

    test('无法解析 APK 签名 / 读取异常 / 无签名 → 拒绝安装', () async {
      ApkSignatureVerifier.signerReaderOverride = (_) async => null;
      expect(
        (await ApkSignatureVerifier.instance.verify(
          apkPath: '/tmp/app.apk',
          expectedSignerSha256: _shaA,
        )).allowed,
        isFalse,
      );

      ApkSignatureVerifier.signerReaderOverride = (_) async =>
          throw StateError('channel error');
      expect(
        (await ApkSignatureVerifier.instance.verify(
          apkPath: '/tmp/app.apk',
          expectedSignerSha256: _shaA,
        )).allowed,
        isFalse,
      );

      ApkSignatureVerifier.signerReaderOverride = (_) async => const <String>[];
      expect(
        (await ApkSignatureVerifier.instance.verify(
          apkPath: '/tmp/app.apk',
          expectedSignerSha256: _shaA,
        )).allowed,
        isFalse,
      );
    });
  });

  group('ApkSignatureVerifier 覆盖安装签名兼容性', () {
    tearDown(ApkSignatureVerifier.resetForTest);

    test('APK 与已安装应用签名一致 → 允许并标记 verified', () async {
      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => ApkIdentity(
            packageName: 'com.example.app',
            signerSha256: <String>[_shaA],
          );
      ApkSignatureVerifier.installedSignerReaderOverride = (_) async =>
          <String>[_colonize(_shaA)];

      final result = await ApkSignatureVerifier.instance
          .verifyInstalledCompatibility(apkPath: '/tmp/app.apk');
      expect(result.allowed, isTrue);
      expect(result.verified, isTrue);
    });

    test('APK 与已安装应用签名不一致 → 拒绝并说明原因', () async {
      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => ApkIdentity(
            packageName: 'com.example.app',
            signerSha256: <String>[_shaB],
          );
      ApkSignatureVerifier.installedSignerReaderOverride = (_) async =>
          <String>[_shaA];

      final result = await ApkSignatureVerifier.instance
          .verifyInstalledCompatibility(apkPath: '/tmp/app.apk');
      expect(result.allowed, isFalse);
      expect(result.reason, contains('不一致'));
    });

    test('目标应用未安装（installed=null）→ 跳过兼容校验', () async {
      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => ApkIdentity(
            packageName: 'com.example.new',
            signerSha256: <String>[_shaB],
          );
      ApkSignatureVerifier.installedSignerReaderOverride = (_) async => null;

      final result = await ApkSignatureVerifier.instance
          .verifyInstalledCompatibility(apkPath: '/tmp/app.apk');
      expect(result.allowed, isTrue);
      expect(result.verified, isFalse);
      expect(result.reason, 'not-installed');
    });

    test('平台读取失败/元数据缺失 → fail-open 跳过，不因预检阻断安装', () async {
      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => null;
      expect(
        (await ApkSignatureVerifier.instance
                .verifyInstalledCompatibility(apkPath: '/tmp/app.apk'))
            .allowed,
        isTrue,
      );

      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => ApkIdentity(
            packageName: 'com.example.app',
            signerSha256: <String>[_shaA],
          );
      ApkSignatureVerifier.installedSignerReaderOverride = (_) async =>
          throw StateError('channel unavailable');
      expect(
        (await ApkSignatureVerifier.instance
                .verifyInstalledCompatibility(apkPath: '/tmp/app.apk'))
            .allowed,
        isTrue,
      );
    });
  });

  group('InstallManager 安装前签名守卫', () {
    late _FakeShizukuApi fakeApi;
    late File tempApk;

    setUp(() {
      InstallManager.resetForTest();
      InstallFacade.resetForTest();
      DownloadFacade.backendOverride = _EmptyDownloadBackend();
      ApkExpectedSignerRegistry.instance.clearForTest();
      ApkSignatureVerifier.resetForTest();
      fakeApi = _FakeShizukuApi()..runResult = 'Success';
      final manager = InstallManager.instance;
      manager.shizukuApiForTest = fakeApi;
      InstallManager.commandRunnerForTest = fakeApi.runCommand;
      manager.setShizukuStateForTest(binder: true, permission: true);
      manager.setIsAndroidForTest(true);
      tempApk = File(
        '${Directory.systemTemp.path}/gstore_sig_test_'
        '${DateTime.now().microsecondsSinceEpoch}.apk',
      )..writeAsBytesSync(<int>[0x50, 0x4B, 0x03, 0x04]);
    });

    tearDown(() {
      if (tempApk.existsSync()) tempApk.deleteSync();
      InstallManager.resetForTest();
      InstallFacade.resetForTest();
      DownloadFacade.backendOverride = null;
      ApkExpectedSignerRegistry.instance.clearForTest();
      ApkSignatureVerifier.resetForTest();
    });

    test('直接安装：签名匹配 → 放行安装', () async {
      ApkExpectedSignerRegistry.instance.register(
        filePath: tempApk.path,
        expectedSignerSha256: _shaA,
      );
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[
        _colonize(_shaA),
      ];

      final result = await InstallManager.instance.installApk(tempApk.path);
      expect(result, (InstallOutcome.installed, InstallMethod.shizuku));
      expect(fakeApi.commands, hasLength(1));
    });

    test('直接安装：签名不匹配 → 拒绝且不交给 Shizuku/系统安装器', () async {
      ApkExpectedSignerRegistry.instance.register(
        filePath: tempApk.path,
        expectedSignerSha256: _shaA,
      );
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[_shaB];

      final result = await InstallManager.instance.installApk(tempApk.path);
      expect(result.$1, InstallOutcome.failed);
      expect(fakeApi.commands, isEmpty);
    });

    test('直接安装：签名无法解析 → 拒绝安装', () async {
      ApkExpectedSignerRegistry.instance.register(
        filePath: tempApk.path,
        expectedSignerSha256: _shaA,
      );
      ApkSignatureVerifier.signerReaderOverride = (_) async => null;

      final result = await InstallManager.instance.installApk(tempApk.path);
      expect(result.$1, InstallOutcome.failed);
      expect(fakeApi.commands, isEmpty);
    });

    test('直接安装：无期望签名（GitHub/vivo/手动选包）→ 放行', () async {
      ApkSignatureVerifier.signerReaderOverride = (_) async {
        throw StateError('must not be called without expected signer');
      };

      final result = await InstallManager.instance.installApk(tempApk.path);
      expect(result, (InstallOutcome.installed, InstallMethod.shizuku));
      expect(fakeApi.commands, hasLength(1));
    });

    test('静默安装入口：不匹配时阻断', () async {
      ApkExpectedSignerRegistry.instance.register(
        filePath: tempApk.path,
        expectedSignerSha256: _shaA,
      );
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[_shaB];

      final ok = await InstallManager.instance.silentInstall(tempApk.path);
      expect(ok, isFalse);
      expect(fakeApi.commands, isEmpty);
    });

    test('核心安装路径：签名不匹配 → 上报 failed 且不执行 pm install', () async {
      final request = InstallRequest(
        moduleTaskId: 'task-1',
        sessionId: 'session-1',
        packageName: 'com.example.app',
        versionName: '1.0.0',
        apkPath: tempApk.path,
        method: 'shizuku',
        variant: const InstallVariant(abi: 'arm64-v8a', url: ''),
      );
      final installBackend = _RequestInstallBackend(request);
      InstallManager.installFacadeForTest = InstallFacade(
        backend: installBackend,
      );
      ApkExpectedSignerRegistry.instance.register(
        filePath: tempApk.path,
        appId: 'com.example.app',
        version: '1.0.0',
        fileName: tempApk.uri.pathSegments.last,
        expectedSignerSha256: _shaA,
      );
      ApkSignatureVerifier.signerReaderOverride = (_) async => <String>[_shaB];

      final result = await InstallManager.instance.installTask(
        'task-1',
        tempApk.path,
      );
      expect(result.$1, InstallOutcome.failed);
      expect(fakeApi.commands, isEmpty);
      expect(
        installBackend.calls.any(
          (c) => c.startsWith('reportResult:failed') && c.contains('SIGNATURE'),
        ),
        isTrue,
      );
    });

    test('核心安装路径：与已安装应用签名不一致 → 拒绝且不走安装桥', () async {
      final request = InstallRequest(
        moduleTaskId: 'task-1',
        sessionId: 'session-1',
        packageName: 'com.example.app',
        versionName: '2.0.0',
        apkPath: tempApk.path,
        method: 'platform',
        variant: const InstallVariant(abi: 'arm64-v8a', url: ''),
      );
      final installBackend = _RequestInstallBackend(request);
      InstallManager.installFacadeForTest = InstallFacade(
        backend: installBackend,
      );
      ApkSignatureVerifier.apkIdentityReaderOverride = (_) async => ApkIdentity(
            packageName: 'com.example.app',
            signerSha256: <String>[_shaB],
          );
      ApkSignatureVerifier.installedSignerReaderOverride = (_) async =>
          <String>[_shaA];
      var bridgeCalls = 0;
      InstallManager.packageInstallerForTest = (path, {sessionId}) async {
        bridgeCalls++;
        return const AppInstallResult(status: 'pending');
      };

      final result = await InstallManager.instance.installTask(
        'task-1',
        tempApk.path,
      );

      expect(result.$1, InstallOutcome.failed);
      expect(bridgeCalls, 0);
      expect(
        installBackend.calls.any(
          (c) =>
              c.startsWith('reportResult:failed') &&
              c.contains('CORE_E_INSTALL_SIGNATURE_MISMATCH'),
        ),
        isTrue,
      );
    });
  });
}
