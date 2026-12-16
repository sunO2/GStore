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

Uint8List _bytes(Object? v) => Uint8List.fromList(utf8.encode(jsonEncode(v)));

class _Behavior {
  _Behavior(this.source);
  final FdroidSource source;
  int count = 0;
  Map<String, dynamic> payload = const {};
  int downloads = 0;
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
        return _bytes({'count': _b.count});
      case 'search_apps':
        return _bytes([
          {'package_name': 'com.example.a', 'name': 'A', 'summary': ''}
        ]);
      case 'get_repo_meta':
        return _bytes({
          'resolved_url': _b.payload['resolved_url'] ?? _b.source.repoUrl,
        });
      default:
        throw UnimplementedError(method);
    }
  }

  @override
  Future<void> dispose() async {}

  @override
  String get moduleName => 'repo';
}

Future<void> _runWithPayload(
  FdroidSource source,
  Map<String, dynamic> payload,
  Future<void> Function(FdroidRepoManager manager, _Behavior behavior) body,
) async {
  final manager = FdroidRepoManager()..debugSkipCorePush = true;
  await manager.addSource(source);
  final b = _Behavior(source)..payload = payload;
  rust.FdroidRustRepoManager.debugInstanceFactory =
      (ModuleHandle h) async => _FakeInstance(b);
  await rust.FdroidRustRepoManager.instanceForSource(source);
  rust.FdroidRustRepoManager.debugTaskStarter = (FdroidSource s) async {
    final controller = StreamController<TaskEvent>();
    final id = 'task-${s.id}-${++b.downloads}';
    scheduleMicrotask(() {
      b.count = 1;
      controller.add(TaskEvent(
        taskId: id,
        kind: 'done',
        seq: 1,
        data: _bytes({
          ...payload,
          'total_apps': b.count,
          'resolved_url': payload['resolved_url'] ?? s.repoUrl,
        }),
        error: '',
        errorCode: '',
      ));
      controller.close();
    });
    return RustTask.fromEvents(id, controller.stream);
  };
  await body(manager, b);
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

  test('增量完成载荷：更新 syncInfo(incremental/verified) 与指纹/基址', () async {
    final source = FdroidSource(
      id: 's1',
      name: 's1',
      repoUrl: 'https://s1.example/repo',
    );
    await _runWithPayload(
      source,
      {
        'incremental': true,
        'verified': true,
        'signature_verified': true,
        'fingerprint_matched': true,
        'fingerprint': 'AB:CD',
        'signer_fingerprint': 'AB:CD',
        'resolved_url': 'https://mirror.example/repo',
      },
      (manager, _) async {
        final apps = await manager.searchApps('A');
        expect(apps, isNotEmpty);
        final info = manager.syncInfoFor(source);
        expect(info, isNotNull);
        expect(info!.incremental, isTrue);
        expect(info.verified, isTrue);
        expect(manager.cachedBaseFor(source), 'https://mirror.example/repo');
        expect(manager.sources.first.fingerprint, 'AB:CD');
      },
    );
  });

  test('旧载荷无 signature_verified 字段仍兼容并回填指纹', () async {
    final source = FdroidSource(
      id: 's2',
      name: 's2',
      repoUrl: 'https://s2.example/repo',
    );
    await _runWithPayload(
      source,
      {
        'signer_fingerprint': 'AB:CD',
      },
      (manager, _) async {
        final apps = await manager.searchApps('A');
        expect(apps, isNotEmpty);
        expect(manager.sources.first.fingerprint, 'AB:CD',
            reason: '旧后端无新字段必须保持兼容');
      },
    );
  });
}
