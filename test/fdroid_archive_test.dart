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
  int downloads = 0;
  int count = 0;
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
        return _bytes({'resolved_url': _b.source.repoUrl});
      default:
        throw UnimplementedError(method);
    }
  }

  @override
  Future<void> dispose() async {}

  @override
  String get moduleName => 'repo';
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

  group('FdroidSource.archiveUrl', () {
    test('JSON 往返兼容旧配置（缺省为 null）', () {
      final old = FdroidSource.fromJson({
        'id': 's1',
        'name': 'old',
        'repoUrl': 'https://example.com/repo',
      });
      expect(old.archiveUrl, isNull);

      final withArchive = FdroidSource(
        id: 's2',
        name: 'with archive',
        repoUrl: 'https://example.com/repo',
        archiveUrl: 'https://archive.example.com/repo',
      );
      final json = withArchive.toJson();
      expect(json['archiveUrl'], 'https://archive.example.com/repo');
      final restored = FdroidSource.fromJson(json);
      expect(restored.archiveUrl, 'https://archive.example.com/repo');
      expect(restored.copyWith(name: 'renamed').archiveUrl,
          'https://archive.example.com/repo');
      expect(restored.copyWith(archiveUrl: 'https://new.archive/repo').archiveUrl,
          'https://new.archive/repo');
    });

    test('archive payload 使用 archiveUrl、mode=archive 且不带主源镜像', () {
      final source = FdroidSource(
        id: 's1',
        name: 's1',
        repoUrl: 'https://example.com/repo',
        archiveUrl: 'https://archive.example.com/repo',
        fingerprint: 'ab:cd',
        mirrors: const [FdroidMirror(url: 'https://m1.example.com/repo')],
      );
      final mainSpec = rust.FdroidRustRepoManager.buildDownloadSpec(source);
      expect(mainSpec['url'], 'https://example.com/repo');
      expect(mainSpec['mode'], 'main');
      final archiveSpec = rust.FdroidRustRepoManager.buildDownloadSpec(
        source,
        mode: 'archive',
      );
      expect(archiveSpec['url'], 'https://archive.example.com/repo');
      expect(archiveSpec['mode'], 'archive');
      expect(archiveSpec['expected_fingerprint'], 'ABCD');
      expect(archiveSpec.containsKey('mirrors'), isFalse);
    });

    test('主源成功后追加 archive；archive 失败不阻断主源并记录错误状态', () async {
      final manager = FdroidRepoManager()..debugSkipCorePush = true;
      final source = FdroidSource(
        id: 's1',
        name: 's1',
        repoUrl: 'https://s1.example/repo',
        archiveUrl: 'https://archive.example.com/repo',
      );
      await manager.addSource(source);
      final b = _Behavior(source);
      rust.FdroidRustRepoManager.debugInstanceFactory =
          (ModuleHandle h) async => _FakeInstance(b);
      await rust.FdroidRustRepoManager.instanceForSource(source);
      rust.FdroidRustRepoManager.debugTaskStarter = (FdroidSource s) async {
        final controller = StreamController<TaskEvent>();
        final n = ++b.downloads;
        final id = 'task-${s.id}-$n';
        scheduleMicrotask(() {
          if (n == 1) {
            b.count = 1;
            controller.add(TaskEvent(
              taskId: id,
              kind: 'done',
              seq: 1,
              data: _bytes({
                'signer_fingerprint': 'AB:CD',
                'signature_verified': true,
                'fingerprint_matched': true,
                'total_apps': 1,
                'resolved_url': 'https://s1.example/repo',
              }),
              error: '',
              errorCode: '',
            ));
          } else {
            controller.add(TaskEvent(
              taskId: id,
              kind: 'error',
              seq: 1,
              data: Uint8List(0),
              error: 'archive failed',
              errorCode: 'TEST',
            ));
          }
          controller.close();
        });
        return RustTask.fromEvents(id, controller.stream);
      };

      final apps = await manager.searchApps('A');
      expect(apps, isNotEmpty, reason: 'archive 失败不得阻断主源');
      expect(b.downloads, 2, reason: '主下载一次 + 归档下载一次');
      expect(manager.archiveErrorFor(source), contains('archive failed'));
      expect(manager.cachedBaseFor(source), 'https://s1.example/repo',
          reason: '主源 resolved_url 不得被 archive 覆盖');
    });
  });
}
