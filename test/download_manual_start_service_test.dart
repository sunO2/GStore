import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/download/download_storage_platform.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:gstore/core/rust/ModuleManager.dart' show RustModuleInstance;
import 'package:mockito/mockito.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _FakeModuleHandle extends Mock implements ModuleHandle {}

class _FakeRustModuleInstance extends Mock implements RustModuleInstance {}

class _FakeStoragePlatform implements DownloadStoragePlatform {
  _FakeStoragePlatform({this.layout});

  StorageLayout? layout;
  final List<String> prepareCalls = <String>[];
  final List<List<String>> setRootsCalls = <List<String>>[];

  @override
  Future<StorageLayout> getLayout() async {
    return layout ??
        const StorageLayout(
          sdkInt: 34,
          primaryRoot: '/storage/emulated/0',
          publicDownloadsDir: '/storage/emulated/0/Download',
          appExternalDownloadsDir: null,
          volumes: <StorageVolume>[],
          appRoots: <String>[],
          hasSharedStorageAccess: true,
          requiresAllFilesAccess: true,
        );
  }

  @override
  Future<String> prepareDirectory(String path) async {
    prepareCalls.add(path);
    final dir = Directory(path);
    await dir.create(recursive: true);
    return dir.resolveSymbolicLinksSync();
  }

  @override
  Future<void> setAllowedExternalRoots(List<String> paths) async {
    setRootsCalls.add(List<String>.from(paths));
  }

  @override
  Future<bool> requestSharedStorageAccess() async => true;

  @override
  Future<StoragePathInspection> inspectPath(String path) {
    throw UnimplementedError();
  }

  @override
  Future<List<StorageDirectoryEntry>> listDirectories(String path) {
    throw UnimplementedError();
  }

  @override
  Future<String> createDirectory(String parent, String name) {
    throw UnimplementedError();
  }
}

rust.DownloadTaskDto _dtoFor(rust.DownloadStartRequest? start) =>
    rust.DownloadTaskDto(
      id: 42,
      moduleTaskId: '42',
      dedupKey: start?.dedupKey ?? 'dedup',
      appId: start?.appId ?? '',
      appName: start?.appName ?? '',
      version: start?.version ?? '',
      fileName: start?.fileName ?? 'file.bin',
      kind: start?.kind ?? 'file',
      resourceId: start?.resourceId ?? '',
      resourceVersion: start?.resourceVersion ?? '',
      url: start?.url ?? 'https://example.com/file.bin',
      destPath: start?.destPath ?? '/tmp/file.bin',
      status: 'downloading',
      bytesDone: 0,
      total: 100,
      speedBps: 0,
      etaSec: null,
      segmentsJson: null,
      retries: 0,
      serverMeta: null,
      priority: 0,
      headersJson: null,
      expectedSha256: start?.expectedSha256,
      installAfterDownload: start?.installAfterDownload ?? false,
      error: null,
      lastStartedAt: 1,
      createdAt: 100,
      updatedAt: 200,
    );

class _FakeDownloadBackend implements DownloadBackend {
  rust.DownloadStartRequest? lastStart;
  int startCalls = 0;

  @override
  Future<int> start(rust.DownloadStartRequest request) async {
    startCalls++;
    lastStart = request;
    return 42;
  }

  @override
  Future<List<rust.DownloadTaskDto>> list() async =>
      <rust.DownloadTaskDto>[_dtoFor(lastStart)];

  @override
  Future<rust.DownloadTaskDto?> get(String moduleTaskId) async =>
      _dtoFor(lastStart);

  @override
  Future<void> pause(String moduleTaskId) async {}

  @override
  Future<void> resume(String moduleTaskId) async {}

  @override
  Future<void> cancel(String moduleTaskId) async {}

  @override
  Future<void> remove(String moduleTaskId) async {}

  @override
  Future<void> retry(String moduleTaskId) async {}

  @override
  Future<void> restart(String moduleTaskId) async {}

  @override
  Stream<rust.DownloadTaskDto> watchAll() => const Stream<rust.DownloadTaskDto>.empty();
}

class _OldFakeService implements IDownloadService {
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
  }) =>
      throw UnimplementedError();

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
  }) =>
      throw UnimplementedError();

  @override
  Future<void> pause(int id) async {}
  @override
  Future<void> resume(int id) async {}
  @override
  Future<void> cancel(int id) async {}
  @override
  Future<void> remove(int id) async {}
  @override
  Future<void> retry(int id) async {}
  @override
  Future<void> restart(int id) async {}
  @override
  Future<DownloadTask?> getTask(int id) async => null;
  @override
  Future<List<DownloadTask>> listTasks() async => const <DownloadTask>[];
  @override
  Stream<DownloadTask> watch(int id) => const Stream<DownloadTask>.empty();
  @override
  Stream<DownloadTask> watchAll() => const Stream<DownloadTask>.empty();
}

class _NewFakeService extends _OldFakeService {
  ManualDownloadRequest? received;

  Future<DownloadTask> startManualDownload(ManualDownloadRequest request) async {
    received = request;
    return DownloadTask(
      id: 1,
      moduleTaskId: '1',
      appId: '',
      appName: request.fileName,
      version: '',
      fileName: request.fileName,
      url: request.url,
      filePath: '/tmp/${request.fileName}',
      total: 0,
      received: 0,
      status: DownloadStatusEnum.queued,
      speedBps: 0,
      etaSec: null,
      error: null,
      segments: null,
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;
  late DownloadStoragePlatform originalStoragePlatform;
  late _FakeDownloadBackend backend;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(
      storages: [MemoryConfigStorage(), MemoryConfigStorage()],
    );
    ConfigRegistry.registerAll(ConfigService.instance);
    tempDir = await Directory.systemTemp.createTemp('manual_start_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    originalStoragePlatform = DownloadStoragePlatform.instance;
    backend = _FakeDownloadBackend();
    DownloadFacade.backendOverride = backend;
    RustDownloadService.instance.resetCoreReadyForTest();
    RustDownloadService.debugResetPushSeams();
    ModuleBootstrap.instance.debugReset();
    ModuleBootstrap.instance.debugConfigure(
      ensureOverride: (
        String module, {
        required bool allowDownload,
        ModuleProgressCallback? onProgress,
      }) async =>
          true,
      loadOverride: (String module) async => _FakeModuleHandle(),
      factoryOverride: (ModuleHandle handle) async => _FakeRustModuleInstance(),
      delayOverride: (Duration duration) async {},
    );
    await ManualDownloadCopyService.instance.resetForTest();
  });

  tearDown(() async {
    DownloadFacade.backendOverride = null;
    RustDownloadService.instance.resetCoreReadyForTest();
    ModuleBootstrap.instance.debugReset();
    PathProviderPlatform.instance = originalPathProvider;
    DownloadStoragePlatform.instance = originalStoragePlatform;
    ConfigStore.instance.resetForTest();
    await ManualDownloadCopyService.instance.resetForTest();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('startManualDownload maps request fields, sanitizes and forwards',
      () async {
    final task = await RustDownloadService.instance.startManualDownload(
      ManualDownloadRequest(
        url: 'https://example.com/files/app.apk?x=1',
        fileName: '../weird/app.apk',
        displayName: '  我的应用  ',
        headers: const <String, String>{
          'Accept': ' application/octet-stream ',
          'Range': 'bytes=0-1',
          'Authorization': 'Bearer secret',
          'Bad Header': 'x',
        },
        expectedSha256: 'A' * 64,
        installAfterDownload: true,
        destination: const ManualDownloadDestination.appDirectory(),
        priority: 5,
        connections: 4,
        conflict: 'replace',
        strictDedup: true,
        applyAutoProxy: false,
      ),
    );

    expect(task.id, 42);
    final req = backend.lastStart!;
    expect(req.appId, '');
    expect(req.kind, 'file');
    expect(req.version, '');
    expect(req.resourceId, '');
    expect(req.resourceVersion, '');
    expect(req.appName, '我的应用');
    expect(req.fileName, '_weird_app.apk');
    expect(req.destPath, '${tempDir.path}/_weird_app.apk');
    expect(req.url, 'https://example.com/files/app.apk?x=1');
    expect(req.dedupKey, startsWith('manual:'));
    expect(
      req.dedupKey,
      'manual:${_sha256Hex('https://example.com/files/app.apk?x=1\n${tempDir.path}/_weird_app.apk')}',
    );
    expect(req.expectedSha256, 'a' * 64);
    expect(req.installAfterDownload, isTrue);
    expect(req.headers, <String, String>{
      'Accept': 'application/octet-stream',
      'Authorization': 'Bearer secret',
    });
    expect(req.priority, 5);
    expect(req.connections, 4);
    expect(req.conflict, 'replace');
    expect(req.strictDedup, isTrue);
    expect(ManualDownloadCopyService.instance.recordFor(42), isNull);
  });

  test('installAfterDownload forced off for non-APK and invalid sha ignored',
      () async {
    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: 'https://example.com/data.zip',
        fileName: 'data.zip',
        displayName: '   ',
        expectedSha256: 'not-a-sha',
        installAfterDownload: true,
        applyAutoProxy: false,
      ),
    );
    final req = backend.lastStart!;
    expect(req.fileName, 'data.zip');
    expect(req.appName, 'data.zip');
    expect(req.expectedSha256, isNull);
    expect(req.installAfterDownload, isFalse);
    expect(req.priority, 0);
    expect(req.connections, isNull);
    expect(req.conflict, 'keep');
    expect(req.strictDedup, isFalse);
  });

  test('GitHub URL applies default auto proxy unless request opts out',
      () async {
    const url =
        'https://github.com/o/r/releases/download/v1/app.apk';
    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: url,
        fileName: 'app.apk',
        applyAutoProxy: true,
      ),
    );
    final proxied = backend.lastStart!;
    expect(proxied.url, 'https://gh-proxy.org/$url');
    expect(
      proxied.dedupKey,
      startsWith('manual:${_sha256Hex('$url\n${tempDir.path}/app.apk').substring(0, 8)}'),
      reason: 'dedup key stays based on the raw normalized URL',
    );

    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: url,
        fileName: 'app.apk',
        applyAutoProxy: false,
      ),
    );
    expect(backend.lastStart!.url, url);
  });

  test('invalid URL throws ArgumentError before calling core', () async {
    await expectLater(
      RustDownloadService.instance.startManualDownload(
        const ManualDownloadRequest(
          url: 'ftp://example.com/a.zip',
          fileName: 'a.zip',
        ),
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(backend.startCalls, 0);
  });

  test('SAF destination tracks a pending copy after start', () async {
    const saf = ManualDownloadDestination.saf(
      treeUri: 'content://tree/primary%3ADownload',
      label: '下载',
    );
    final task = await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: 'https://example.com/a.zip',
        fileName: 'a.zip',
        destination: saf,
        applyAutoProxy: false,
      ),
    );
    expect(task.id, 42);
    final record = ManualDownloadCopyService.instance.recordFor(42);
    expect(record, isNotNull);
    expect(record!.status, ManualCopyStatus.pending);
    expect(record.fileName, 'a.zip');
    expect(record.sourcePath, '${tempDir.path}/a.zip');
    expect(record.destination, saf);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('manual_download_pending_copies_v1');
    expect(raw, isNotNull);
    expect(raw, contains('"taskId":42'));
  });

  test('startManualDownload writes into configured app_subdir', () async {
    final modeResult = await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryMode,
      'app_subdir',
      source: ConfigChangeSource.user,
    );
    expect(modeResult.success, isTrue);
    final subdirResult = await ConfigService.instance.set(
      ConfigKeys.downloadDirectorySubdir,
      'downloads/custom',
      source: ConfigChangeSource.user,
    );
    expect(subdirResult.success, isTrue);

    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: 'https://example.com/files/a.zip',
        fileName: 'a.zip',
        applyAutoProxy: false,
      ),
    );

    final expectedDir = '${tempDir.path}/downloads/custom';
    expect(Directory(expectedDir).existsSync(), isTrue);
    expect(backend.lastStart!.destPath, '$expectedDir/a.zip');
  });

  test('startManualDownload writes into configured external_path', () async {
    final externalDir = Directory('${tempDir.path}/external_target');
    final platform = _FakeStoragePlatform();
    DownloadStoragePlatform.instance = platform;

    expect(
      (await ConfigService.instance.set(
        ConfigKeys.downloadDirectoryMode,
        'external_path',
        source: ConfigChangeSource.user,
      ))
          .success,
      isTrue,
    );
    expect(
      (await ConfigService.instance.set(
        ConfigKeys.downloadDirectoryExternalPath,
        externalDir.path,
        source: ConfigChangeSource.user,
      ))
          .success,
      isTrue,
    );

    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: 'https://example.com/files/a.zip',
        fileName: 'a.zip',
        applyAutoProxy: false,
      ),
    );

    final canonicalDir = externalDir.resolveSymbolicLinksSync();
    expect(Directory(canonicalDir).existsSync(), isTrue);
    expect(platform.prepareCalls, <String>[externalDir.path]);
    expect(platform.setRootsCalls, <List<String>>[
      <String>[canonicalDir],
    ]);
    expect(backend.lastStart!.destPath, '$canonicalDir/a.zip');
  });

  test('startManualDownload writes into configured external_app', () async {
    final appExternalDir = Directory('${tempDir.path}/app_external_downloads');
    final platform = _FakeStoragePlatform(
      layout: StorageLayout(
        sdkInt: 34,
        primaryRoot: '/storage/emulated/0',
        publicDownloadsDir: '/storage/emulated/0/Download',
        appExternalDownloadsDir: appExternalDir.path,
        volumes: const <StorageVolume>[],
        appRoots: <String>[appExternalDir.path],
        hasSharedStorageAccess: true,
        requiresAllFilesAccess: true,
      ),
    );
    DownloadStoragePlatform.instance = platform;

    expect(
      (await ConfigService.instance.set(
        ConfigKeys.downloadDirectoryMode,
        'external_app',
        source: ConfigChangeSource.user,
      ))
          .success,
      isTrue,
    );

    await RustDownloadService.instance.startManualDownload(
      const ManualDownloadRequest(
        url: 'https://example.com/files/b.zip',
        fileName: 'b.zip',
        applyAutoProxy: false,
      ),
    );

    final canonicalDir = appExternalDir.resolveSymbolicLinksSync();
    expect(Directory(canonicalDir).existsSync(), isTrue);
    expect(platform.prepareCalls, <String>[appExternalDir.path]);
    expect(platform.setRootsCalls, isEmpty);
    expect(backend.lastStart!.destPath, '$canonicalDir/b.zip');
  });

  test('_downloadViaCore non-absolute saveFileName uses configured app_subdir',
      () async {
    final modeResult = await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryMode,
      'app_subdir',
      source: ConfigChangeSource.user,
    );
    expect(modeResult.success, isTrue);
    final subdirResult = await ConfigService.instance.set(
      ConfigKeys.downloadDirectorySubdir,
      'apps',
      source: ConfigChangeSource.user,
    );
    expect(subdirResult.success, isTrue);

    await RustDownloadService.instance.download(
      'com.example.app',
      '示例',
      '1.0.0',
      'https://example.com/app.apk',
      'app.apk',
      installAfterDownload: false,
    );

    expect(backend.lastStart!.destPath, '${tempDir.path}/apps/app.apk');
  });

  test('IDownloadServiceManualAdd dispatches instance method and rejects old fakes',
      () async {
    const request = ManualDownloadRequest(
      url: 'https://example.com/a.apk',
      fileName: 'a.apk',
    );
    final oldFake = _OldFakeService();
    await expectLater(
      oldFake.startManualDownload(request),
      throwsA(isA<UnsupportedError>()),
    );

    final newFake = _NewFakeService();
    final task = await newFake.startManualDownload(request);
    expect(task.id, 1);
    expect(newFake.received, request);

    // Now via the interface extension (static type IDownloadService).
    final IDownloadService asInterface = _NewFakeService();
    final viaInterface = await asInterface.startManualDownload(request);
    expect(viaInterface.fileName, 'a.apk');
  });
}

String _sha256Hex(String input) => sha256.convert(utf8.encode(input)).toString();
