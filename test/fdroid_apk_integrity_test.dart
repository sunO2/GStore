import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/download/apk_expected_signer_registry.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/core_download_builder.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/download/strategy/BaseDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/FdroidDownloadStrategy.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/ModuleManager.dart' show RustModuleInstance;
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:mockito/mockito.dart';

final String _shaA = 'a' * 64;
final String _shaB = 'b' * 64;
final String _shaC = 'c' * 64;

String _colonize(String hex) {
  final buffer = StringBuffer();
  for (var i = 0; i < hex.length; i += 2) {
    if (i > 0) buffer.write(':');
    buffer.write(hex.substring(i, i + 2).toUpperCase());
  }
  return buffer.toString();
}

class _TestStrategy extends BaseDownloadStrategy {
  @override
  ChannelType get supportedChannel => ChannelType.http;

  @override
  Future<DownloadRequest?> createRequest(
    DownloadInfo downloadInfo,
    IDetailInfo detailData,
  ) async => null;
}

class _FakeDetailInfo implements IDetailInfo {
  _FakeDetailInfo(this.downloads);

  @override
  final List<DownloadInfo> downloads;

  @override
  List<AppLabel> get labels => const [];
  @override
  String get packageName => 'com.example.app';
  @override
  String get appName => '示例应用';
  @override
  String get icon => '';
  @override
  String get description => '';
  @override
  String get appId => 'com.example.app';
  @override
  String get name => appName;
  @override
  bool get isValid => true;
  @override
  String get channelId => 'fdroid';
  @override
  ChannelType get channelType => ChannelType.fdroid;
  @override
  String? get version => '1.0.0';
  @override
  String? get developer => null;
  @override
  String? get projectUrl => null;
  @override
  List<DetailSection> get sections => const [DetailSection.downloads];
  @override
  Map<String, dynamic> get extra => const {};
  @override
  String? get readme => null;
  @override
  List<ScreenshotInfo>? get screenshots => null;
  @override
  String? get changelog => null;
  @override
  List<String>? get permissions => null;
  @override
  StatisticsInfo? get statistics => null;
  @override
  List<StatTag> buildStatTags() => const [];
}

class _FakeModuleHandle extends Mock implements ModuleHandle {}

class _FakeRustModuleInstance extends Mock implements RustModuleInstance {}

rust.DownloadTaskDto _dto({String destPath = '/tmp/app.apk'}) =>
    rust.DownloadTaskDto(
      id: 7,
      moduleTaskId: '7',
      dedupKey: 'dedup:7',
      appId: 'com.example.app',
      appName: '示例',
      version: '1.0.0',
      fileName: 'app.apk',
      kind: 'app',
      resourceId: 'com.example.app',
      resourceVersion: '1.0.0',
      url: 'https://x/app.apk',
      destPath: destPath,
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
      expectedSha256: null,
      installAfterDownload: true,
      error: null,
      lastStartedAt: 0,
      createdAt: 0,
      updatedAt: 0,
    );

class _FakeDownloadBackend implements DownloadBackend {
  rust.DownloadStartRequest? lastStart;

  @override
  Future<int> start(rust.DownloadStartRequest request) async {
    lastStart = request;
    return 7;
  }

  @override
  Future<List<rust.DownloadTaskDto>> list() async => <rust.DownloadTaskDto>[
    _dto(destPath: lastStart?.destPath ?? '/tmp/app.apk'),
  ];

  @override
  Future<rust.DownloadTaskDto?> get(String moduleTaskId) async =>
      _dto(destPath: lastStart?.destPath ?? '/tmp/app.apk');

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('APK 完整性归一化', () {
    test('sha256 归一化：trim/小写/去前缀/64hex 校验', () {
      expect(normalizeApkSha256Hex('  SHA256:${_shaA.toUpperCase()}  '), _shaA);
      expect(normalizeApkSha256Hex('sha-256:$_shaB'), _shaB);
      expect(normalizeApkSha256Hex('abc123'), isNull);
      expect(normalizeApkSha256Hex(''), isNull);
      expect(normalizeApkSha256Hex('z' * 64), isNull);
    });

    test('签名指纹归一化：冒号/空白/大小写不敏感', () {
      expect(normalizeApkSignerSha256Hex(_colonize(_shaA)), _shaA);
      expect(
        normalizeApkSignerSha256Hex('SHA256: ${_shaA.toUpperCase()}'),
        _shaA,
      );
      expect(normalizeApkSignerSha256Hex('not-a-fingerprint'), isNull);
    });

    test('DownloadInfo.resolvedExpectedSha256 优先新字段并兼容 hash/hashType', () {
      final explicit = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        hash: _shaA,
        hashType: 'sha256',
        expectedSha256: 'SHA256:${_shaB.toUpperCase()}',
      );
      expect(explicit.resolvedExpectedSha256, _shaB);

      final fallback = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        hash: _shaA,
        hashType: 'sha256',
      );
      expect(fallback.resolvedExpectedSha256, _shaA);

      final emptyType = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        hash: _shaA,
      );
      expect(emptyType.resolvedExpectedSha256, _shaA);

      final md5 = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        hash: _shaA,
        hashType: 'md5',
      );
      expect(md5.resolvedExpectedSha256, isNull);

      final invalid = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        expectedSha256: 'abc123',
      );
      expect(invalid.resolvedExpectedSha256, isNull);
    });

    test('DownloadInfo.resolvedExpectedSignerSha256 冒号格式可识别', () {
      final info = DownloadInfo(
        url: 'https://x/a.apk',
        name: 'a.apk',
        expectedSignerSha256: _colonize(_shaA),
      );
      expect(info.resolvedExpectedSignerSha256, _shaA);
    });
  });

  group('DownloadRequest 完整性字段透传', () {
    test('copyWithSavePath 保留 expectedSha256 / expectedSignerSha256', () {
      final request = DownloadRequest(
        url: 'https://x/a.apk',
        savePath: null,
        expectedSha256: _shaA,
        expectedSignerSha256: _shaB,
      );
      final copied = request.copyWithSavePath('/tmp/a.apk');
      expect(copied.savePath, '/tmp/a.apk');
      expect(copied.expectedSha256, _shaA);
      expect(copied.expectedSignerSha256, _shaB);
    });

    test('BaseDownloadStrategy.buildBaseRequest 归一化并忽略非法值', () {
      final strategy = _TestStrategy();
      final ok = strategy.buildBaseRequest(
        url: 'https://x/a.apk',
        expectedSha256: 'SHA256:${_shaA.toUpperCase()}',
        expectedSignerSha256: _colonize(_shaB),
      );
      expect(ok.expectedSha256, _shaA);
      expect(ok.expectedSignerSha256, _shaB);

      final bad = strategy.buildBaseRequest(
        url: 'https://x/a.apk',
        expectedSha256: 'abc123',
        expectedSignerSha256: 'nope',
      );
      expect(bad.expectedSha256, isNull);
      expect(bad.expectedSignerSha256, isNull);
    });

    test('FdroidDownloadStrategy 从 hash 兜底透传 sha256/signer', () async {
      final strategy = FdroidDownloadStrategy();
      final detail = _FakeDetailInfo(const []);
      final request = await strategy.createRequest(
        DownloadInfo(
          url: 'https://fdroid.example/a.apk',
          name: 'a.apk',
          hash: 'SHA256:${_shaA.toUpperCase()}',
          hashType: 'sha256',
          expectedSignerSha256: _colonize(_shaB),
        ),
        detail,
      );
      expect(request, isNotNull);
      expect(request!.expectedSha256, _shaA);
      expect(request.expectedSignerSha256, _shaB);
    });

    test('FdroidDownloadStrategy 更新项缺失完整性字段时按文件名回查详情', () async {
      final strategy = FdroidDownloadStrategy();
      final detailDownload = DownloadInfo(
        url: 'https://fdroid.example/a.apk',
        name: 'a.apk',
        hash: _shaA,
        hashType: 'sha256',
        expectedSignerSha256: _colonize(_shaB),
      );
      final detail = _FakeDetailInfo([detailDownload]);
      final request = await strategy.createRequest(
        DownloadInfo(url: 'https://fdroid.example/a.apk', name: 'a.apk'),
        detail,
      );
      expect(request!.expectedSha256, _shaA);
      expect(request.expectedSignerSha256, _shaB);
    });

    test('CoreDownloadBuilder 透传合法 expectedSha256', () async {
      final req = await CoreDownloadBuilder.build(
        appId: 'com.example.app',
        appName: 'Example',
        version: '1.0.0',
        fileName: 'a.apk',
        url: 'https://x/a.apk',
        saveFileName: '/tmp/a.apk',
        docsDir: '/tmp',
        expectedSha256: _shaA,
      );
      expect(req.expectedSha256, _shaA);
    });
  });

  group('RustDownloadService 完整性透传与签名登记', () {
    late _FakeDownloadBackend backend;

    setUp(() {
      backend = _FakeDownloadBackend();
      DownloadFacade.backendOverride = backend;
      RustDownloadService.instance.resetCoreReadyForTest();
      ModuleBootstrap.instance.debugReset();
      ApkExpectedSignerRegistry.instance.clearForTest();
      ModuleBootstrap.instance.debugConfigure(
        ensureOverride: (
          String module, {
          required bool allowDownload,
          ModuleProgressCallback? onProgress,
        }) async => true,
        loadOverride: (String module) async => _FakeModuleHandle(),
        factoryOverride: (ModuleHandle handle) async =>
            _FakeRustModuleInstance(),
        delayOverride: (Duration duration) async {},
      );
    });

    tearDown(() {
      DownloadFacade.backendOverride = null;
      RustDownloadService.instance.resetCoreReadyForTest();
      ModuleBootstrap.instance.debugReset();
      ApkExpectedSignerRegistry.instance.clearForTest();
    });

    test('downloadWithContext 将归一化 expectedSha256 传入内核并登记 signer', () async {
      final request = DownloadRequest(
        url: 'https://x/app.apk',
        savePath: '/tmp/app.apk',
        expectedSha256: 'SHA256:${_shaC.toUpperCase()}',
        expectedSignerSha256: _colonize(_shaB),
      );

      await RustDownloadService.instance.downloadWithContext(
        request,
        'com.example.app',
        '示例',
        '1.0.0',
        'app.apk',
      );

      expect(backend.lastStart, isNotNull);
      expect(backend.lastStart!.expectedSha256, _shaC);

      final registered = ApkExpectedSignerRegistry.instance.lookup(
        filePath: '/tmp/app.apk',
      );
      expect(registered, isNotNull);
      expect(registered!.expectedSignerSha256, _shaB);
    });

    test('downloadWithContext 非法 expectedSha256 不传入内核', () async {
      final request = DownloadRequest(
        url: 'https://x/app.apk',
        savePath: '/tmp/app.apk',
        expectedSha256: 'abc123',
      );

      await RustDownloadService.instance.downloadWithContext(
        request,
        'com.example.app',
        '示例',
        '1.0.0',
        'app.apk',
      );

      expect(backend.lastStart!.expectedSha256, isNull);
      expect(
        ApkExpectedSignerRegistry.instance.lookup(filePath: '/tmp/app.apk'),
        isNull,
      );
    });
  });
}
