import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/fdroid/FdroidRepoManager.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';
import 'package:gstore/core/rust/FdroidRustRepoManager.dart' as rust;
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/ModuleManager.dart';
import 'package:gstore/core/rust/RustTask.dart';
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:gstore/core/rust/generated/task_bridge.dart' show TaskEvent;

class _FakeHandle implements ModuleHandle {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _jsonBytes(Object? value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

class _Behavior {
  _Behavior(this.source);
  final FdroidSource source;
  int count = 0;
  List<Map<String, dynamic>> apps = const [];
  Map<String, dynamic> payload = const {};
  int downloadStarts = 0;
}

class _FakeInstance implements RustModuleInstance {
  _FakeInstance(this._b);
  final _Behavior _b;

  @override
  String? instanceIdCache;

  @override
  Future<String> get instanceId async => 'instance-${_b.source.id}';

  @override
  Future<Uint8List> callModule(String method, [Uint8List? payload]) async {
    switch (method) {
      case 'get_app_count':
        return _jsonBytes({'count': _b.count});
      case 'search_apps':
        return _jsonBytes(_b.apps);
      case 'get_repo_meta':
        return _jsonBytes({'resolved_url': _b.source.repoUrl});
      default:
        throw UnimplementedError('unexpected module method: $method');
    }
  }

  @override
  Future<void> dispose() async {}

  @override
  String get moduleName => 'repo';
}

class _Harness {
  _Harness(this.manager);
  final FdroidRepoManager manager;
  final Map<String, _Behavior> _byKey = {};

  _Behavior track(FdroidSource source) {
    final b = _Behavior(source);
    _byKey[rust.FdroidRustRepoManager.storageIdentity(source)] = b;
    return b;
  }

  RustTask _taskFor(_Behavior b) {
    final controller = StreamController<TaskEvent>();
    final id = 'task-${b.source.id}-${++b.downloadStarts}';
    scheduleMicrotask(() {
      b.count = b.apps.length;
      final payload = Map<String, dynamic>.from(b.payload);
      payload.putIfAbsent('total_apps', () => b.count);
      payload.putIfAbsent('resolved_url', () => b.source.repoUrl);
      controller.add(TaskEvent(
        taskId: id,
        kind: 'done',
        seq: 1,
        data: _jsonBytes(payload),
        error: '',
        errorCode: '',
      ));
      controller.close();
    });
    return RustTask.fromEvents(id, controller.stream);
  }

  Future<void> prepare() async {
    final queue = _byKey.values.map(_FakeInstance.new).toList();
    rust.FdroidRustRepoManager.debugInstanceFactory = (ModuleHandle h) async =>
        queue.removeAt(0);
    for (final b in _byKey.values) {
      await rust.FdroidRustRepoManager.instanceForSource(b.source);
    }
    rust.FdroidRustRepoManager.debugTaskStarter = (FdroidSource source) async {
      final b = _byKey[rust.FdroidRustRepoManager.storageIdentity(source)]!;
      return _taskFor(b);
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bootstrap = ModuleBootstrap.instance;
  final moduleManager = RustModuleManager.instance;

  setUp(() async {
    bootstrap.debugReset();
    moduleManager.debugReset();
    rust.FdroidRustRepoManager.debugInstanceFactory = null;
    rust.FdroidRustRepoManager.debugTaskStarter = null;
    rust.FdroidRustRepoManager.setActiveSource(null);
    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(storages: [
      MemoryConfigStorage(),
      MemoryConfigStorage(),
    ]);
    ConfigRegistry.registerAll(ConfigService.instance);
    await ConfigService.instance.ensureReady();
    bootstrap.debugConfigure(
      ensureOverride: (
        String module, {
        required bool allowDownload,
        ModuleProgressCallback? onProgress,
      }) async =>
          true,
      loadOverride: (String module) async => _FakeHandle(),
      delayOverride: (Duration duration) async {},
    );
  });

  tearDown(() {
    bootstrap.debugReset();
    moduleManager.debugReset();
    rust.FdroidRustRepoManager.debugInstanceFactory = null;
    rust.FdroidRustRepoManager.debugTaskStarter = null;
    rust.FdroidRustRepoManager.setActiveSource(null);
  });

  group('信任链 payload 与 Dart 侧拒绝', () {
    test('payload 传归一化 expected_fingerprint（大写去冒号）', () {
      final source = FdroidSource(
        id: 's1',
        name: 's1',
        repoUrl: 'https://example.com/repo',
        fingerprint: 'a7:6b:6b:fc',
        mirrors: const [
          FdroidMirror(url: 'https://m1.example.com/repo'),
          FdroidMirror(url: 'https://m2.example.com/repo', enabled: false),
        ],
      );
      final spec = rust.FdroidRustRepoManager.buildDownloadSpec(source);
      expect(spec['url'], 'https://example.com/repo');
      expect(spec['expected_fingerprint'], 'A76B6BFC');
      expect(spec['mode'], 'main');
      expect(spec['mirrors'], ['https://m1.example.com/repo']);

      final noFp = FdroidSource(
        id: 's2',
        name: 's2',
        repoUrl: 'https://example.com/repo',
      );
      final spec2 = rust.FdroidRustRepoManager.buildDownloadSpec(noFp);
      expect(spec2.containsKey('expected_fingerprint'), isFalse);
    });

    test('记录指纹与实际不一致时服务层加载失败（不静默成功）', () async {
      final manager = FdroidRepoManager()..debugSkipCorePush = true;
      final source = FdroidSource(
        id: 's1',
        name: 's1',
        repoUrl: 'https://s1.example/repo',
        fingerprint: 'AA:BB',
      );
      await manager.addSource(source);
      final harness = _Harness(manager);
      final b = harness.track(source);
      b.apps = [
        {'package_name': 'com.example.a', 'name': 'A', 'summary': ''}
      ];
      b.payload = {
        'signer_fingerprint': 'CC:DD',
        'signature_verified': true,
        'fingerprint_matched': true,
      };
      await harness.prepare();

      await expectLater(
        manager.searchApps('a'),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('指纹与记录不一致'),
        )),
      );
    });

    test('signature_verified=false 的未验签指纹不自动回填', () async {
      final manager = FdroidRepoManager()..debugSkipCorePush = true;
      final source = FdroidSource(
        id: 's1',
        name: 's1',
        repoUrl: 'https://s1.example/repo',
      );
      await manager.addSource(source);
      final harness = _Harness(manager);
      final b = harness.track(source);
      b.apps = [
        {'package_name': 'com.example.a', 'name': 'A', 'summary': ''}
      ];
      b.payload = {
        'signer_fingerprint': 'CC:DD',
        'signature_verified': false,
      };
      await harness.prepare();

      final result = await manager.searchApps('a');
      expect(result, isNotEmpty);
      expect(manager.sources.first.fingerprint, isNull,
          reason: '未验签指纹不得自动回填');
    });
  });
}
