import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:shizuku_api/shizuku_api.dart';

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

class _FakeInstallBackend implements InstallBackend {
  final List<String> calls = <String>[];

  @override
  Future<InstallStart> install(String moduleTaskId) async =>
      throw UnimplementedError();

  @override
  Future<List<InstallStart>> pendingRequests() async => const <InstallStart>[];

  @override
  Future<InstallResultAck> reportResult(InstallReport report) async =>
      throw UnimplementedError();

  @override
  Future<List<String>> takeEvents() async => const <String>[];

  @override
  Future<InstallRecord?> get(String moduleTaskId) async => null;

  @override
  Future<void> uninstall(String packageName) async =>
      calls.add('uninstall:$packageName');

  @override
  Future<void> launch(String packageName) async =>
      calls.add('launch:$packageName');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isValidAndroidPackageName', () {
    test('接受合法 Android 包名', () {
      for (final name in const [
        'com.example.app',
        'com.example_app2',
        'a.b',
        'A1.b2_C3',
        'com.google.android.youtube',
      ]) {
        expect(isValidAndroidPackageName(name), isTrue, reason: name);
      }
    });

    test('拒绝空串/缺段/非法首字符', () {
      for (final name in const [
        '',
        'onlyone',
        '.com.example',
        'com.example.',
        'com..example',
        '1com.example',
        '_com.example',
      ]) {
        expect(isValidAndroidPackageName(name), isFalse, reason: name);
      }
    });
  });

  group('InstallManager 包名命令注入防护', () {
    late _FakeShizukuApi fakeApi;
    late _FakeInstallBackend backend;

    setUp(() {
      InstallManager.resetForTest();
      InstallFacade.resetForTest();
      fakeApi = _FakeShizukuApi();
      backend = _FakeInstallBackend();
      InstallManager.installFacadeForTest = InstallFacade(backend: backend);
      InstallManager.commandRunnerForTest = fakeApi.runCommand;
      final manager = InstallManager.instance;
      manager.shizukuApiForTest = fakeApi;
      manager.setShizukuStateForTest(binder: true, permission: true);
      manager.setIsAndroidForTest(true);
    });

    tearDown(() {
      InstallManager.resetForTest();
      InstallFacade.resetForTest();
    });

    const injectionCases = <(String, String)>[
      ('分号', 'com.example.app; rm -rf /'),
      ('命令替换', r'com.example.$(touch /tmp/pwned)'),
      ('反引号', 'com.example.`id`'),
      ('换行', 'com.example.app\nrm -rf /'),
      ('双引号', 'com.example.app" --user 0 "'),
      ('空格', 'com example.app'),
      ('路径穿越', '../com.example.app'),
      ('斜杠', 'com.example.app/../x'),
    ];

    for (final (label, badName) in injectionCases) {
      test('$label 注入包名被所有命令入口拒绝且不执行命令', () async {
        final manager = InstallManager.instance;

        expect(await manager.managePackage(badName, 'disable'), isFalse);
        expect(await manager.managePackage(badName, 'enable'), isFalse);
        expect(await manager.managePackage(badName, 'uninstall'), isFalse);
        expect(await manager.clearAppData(badName), isFalse);
        expect(await manager.clearAppCache(badName), isFalse);
        expect(await manager.forceStopApp(badName), isFalse);

        expect(fakeApi.commands, isEmpty);
        expect(backend.calls, isEmpty);
      });
    }

    test('合法包名生成预期命令', () async {
      final manager = InstallManager.instance;
      fakeApi.runResult = 'Success';

      expect(await manager.clearAppData('com.example.app'), isTrue);
      expect(fakeApi.commands.last, "pm clear 'com.example.app'");

      expect(await manager.clearAppCache('com.example_app2'), isTrue);
      expect(
        fakeApi.commands.last,
        "pm clear --cache-only 'com.example_app2'",
      );

      expect(await manager.managePackage('com.example.app', 'disable'), isTrue);
      expect(
        fakeApi.commands.last,
        "pm disable-user --user 0 'com.example.app'",
      );

      expect(await manager.managePackage('com.example.app', 'enable'), isTrue);
      expect(fakeApi.commands.last, "pm enable 'com.example.app'");

      fakeApi.runResult = '';
      expect(await manager.forceStopApp('com.example.app'), isTrue);
      expect(fakeApi.commands.last, "am force-stop 'com.example.app'");
    });

    test('合法包名卸载仍走核心 facade', () async {
      final ok = await InstallManager.instance.managePackage(
        'com.example.app',
        'uninstall',
      );

      expect(ok, isTrue);
      expect(backend.calls, <String>['uninstall:com.example.app']);
      expect(fakeApi.commands, isEmpty);
    });
  });
}
