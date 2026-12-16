import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/impl/FdroidChannel.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';
import 'package:gstore/core/fdroid/fdroid_version_selector.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';

class _FakeFdroidRepoService implements IFdroidRepoService {
  _FakeFdroidRepoService({
    required this.detail,
    this.sources = const [],
    this.currentSource,
  });

  final Map<String, dynamic>? detail;

  @override
  final List<FdroidSource> sources;

  @override
  final FdroidSource? currentSource;

  @override
  Future<Map<String, dynamic>?> getAppByPackageName(
    String packageName, {
    String? sourceId,
  }) async => detail;

  @override
  Future<List<Map<String, dynamic>>> searchApps(
    String keyword, {
    int limit = 50,
  }) async => const [];

  @override
  Future<void> loadRepository({bool forceRefresh = false}) async {}

  @override
  Future<List<Map<String, dynamic>>> getAllApps() async => const [];

  @override
  Future<int> getAppCount() async => 0;

  @override
  Future<List<FdroidSourceStat>> getStatistics() async => const [];

  @override
  Future<void> switchSource(String sourceId) async {}

  @override
  Future<void> addSource(FdroidSource source) async {}

  @override
  Future<void> updateSource(FdroidSource source) async {}

  @override
  Future<void> setSourceEnabled(String sourceId, bool enabled) async {}

  @override
  Future<int> loadAllEnabled() async => 0;

  @override
  Future<void> removeSource(String sourceId) async {}

  @override
  Future<void> clearData() async {}

  @override
  String identityKeyFor(FdroidSource source) => 'test:${source.id}';

  @override
  String? cachedBaseFor(FdroidSource source) => null;

  @override
  Future<void> ensureBaseFor(FdroidSource source) async {}
}

class _FailingHttpAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '{}',
      500,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

FdroidAppVersion _version(
  int code, {
  String? name,
  List<String> nativecode = const [],
  int minSdk = 0,
  int targetSdk = 0,
  List<String> releaseChannels = const [],
}) => FdroidAppVersion(
  versionCode: code,
  versionName: 'v$code',
  apkName: name ?? 'app_$code.apk',
  minSdk: minSdk,
  targetSdk: targetSdk,
  nativecode: nativecode,
  releaseChannels: releaseChannels,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FdroidVersionSelector', () {
    test('优先 suggestedVersionCode 而不是更高版本', () {
      final selection = FdroidVersionSelector.select(
        versions: [_version(200), _version(100)],
        metadata: '{"suggestedVersionCode": 100}',
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.suggestedVersionCode, 100);
      expect(selection.recommended?.versionCode, 100);
    });

    test('metadata currentVersionCode 与显式 suggestedVersionCode 均可解析', () {
      expect(
        FdroidVersionSelector.extractSuggestedVersionCode(
          '{"currentVersionCode": 42}',
        ),
        42,
      );
      final selection = FdroidVersionSelector.select(
        versions: [_version(200), _version(100)],
        metadata: const {'suggestedVersionCode': 100},
        suggestedVersionCode: 100,
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 100);
    });

    test('suggested 的 ABI 不兼容时回退到最新兼容稳定版', () {
      final selection = FdroidVersionSelector.select(
        versions: [
          _version(300, nativecode: ['x86_64']),
          _version(250, nativecode: ['arm64-v8a']),
          _version(200, nativecode: []),
        ],
        metadata: '{"suggestedVersionCode": 300}',
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 250);
    });

    test('suggested 的 minSdk 不兼容时回退到最新兼容稳定版', () {
      final selection = FdroidVersionSelector.select(
        versions: [_version(300, minSdk: 35), _version(200, minSdk: 21)],
        metadata: '{"suggestedVersionCode": 300}',
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );
      expect(selection.recommended?.versionCode, 200);
    });

    test('targetSdk 高于设备不拒绝（只看 minSdk）', () {
      final selection = FdroidVersionSelector.select(
        versions: [_version(300, minSdk: 21, targetSdk: 37)],
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );
      expect(selection.recommended?.versionCode, 300);
    });

    test('beta / preview 通道默认不自动选择；allowBeta 显式开启才允许', () {
      final versions = [
        _version(300, releaseChannels: ['beta']),
        _version(250, releaseChannels: ['preview']),
        _version(200),
      ];
      final stable = FdroidVersionSelector.select(
        versions: versions,
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(stable.recommended?.versionCode, 200);

      final withBeta = FdroidVersionSelector.select(
        versions: versions,
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
        allowBeta: true,
      );
      expect(withBeta.recommended?.versionCode, 300);
    });

    test('仅 beta 版本时默认返回 null（不自动更新）', () {
      final selection = FdroidVersionSelector.select(
        versions: [
          _version(300, releaseChannels: ['beta']),
        ],
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.recommended, isNull);
    });

    test('releaseChannels 含 stable 视为稳定', () {
      final selection = FdroidVersionSelector.select(
        versions: [
          _version(300, releaseChannels: ['stable', 'beta']),
        ],
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 300);
    });

    test('ABI 兼容性以 nativecode 为准，不按文件名猜', () {
      final universalByNativecode = _version(
        100,
        name: 'app_arm64-v8a.apk',
        nativecode: [],
      );
      final armOnly = _version(
        200,
        name: 'app_universal.apk',
        nativecode: ['arm64-v8a'],
      );
      final selection = FdroidVersionSelector.select(
        versions: [armOnly, universalByNativecode],
        deviceAbi: 'x86_64',
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 100);
      expect(selection.compatible.map((e) => e.versionCode), [100]);
    });

    test('nativecode 为空或 universal 视为任意 ABI 兼容', () {
      expect(FdroidVersionSelector.supportsAbi(_version(1), 'x86_64'), isTrue);
      expect(
        FdroidVersionSelector.supportsAbi(
          _version(1, nativecode: ['universal']),
          'armeabi-v7a',
        ),
        isTrue,
      );
      expect(
        FdroidVersionSelector.supportsAbi(
          _version(1, nativecode: ['arm64-v8a']),
          'x86_64',
        ),
        isFalse,
      );
    });

    test('versionCode 优先于 added', () {
      const raw = '''
      {
        "100": {
          "added": 9999999999999,
          "file": {"name": "a_100.apk"},
          "manifest": {"versionCode": 100, "versionName": "1.0",
            "usesSdk": {"minSdkVersion": 21}}
        },
        "200": {
          "added": 1,
          "file": {"name": "a_200.apk"},
          "manifest": {"versionCode": 200, "versionName": "2.0",
            "usesSdk": {"minSdkVersion": 21}}
        }
      }''';
      final selection = FdroidVersionSelector.select(
        versions: raw,
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 200);
    });

    test('相同 versionCode 按 ABI/SDK 兼容性筛选并优先精确 ABI', () {
      const raw = [
        {
          'file': {'name': 'same_x86_64.apk'},
          'manifest': {
            'versionCode': 100,
            'versionName': '1.0',
            'nativecode': ['x86_64'],
            'usesSdk': {'minSdkVersion': 21},
          },
        },
        {
          'file': {'name': 'same_arm64.apk'},
          'manifest': {
            'versionCode': 100,
            'versionName': '1.0',
            'nativecode': ['arm64-v8a'],
            'usesSdk': {'minSdkVersion': 21},
          },
        },
      ];
      final selection = FdroidVersionSelector.select(
        versions: raw,
        deviceAbi: 'arm64-v8a',
        deviceSdk: 34,
      );
      expect(selection.compatible, hasLength(1));
      expect(selection.recommended?.apkName, 'same_arm64.apk');
      expect(selection.recommended?.versionCode, 100);
    });

    test('设备 ABI 未知时不误判兼容性', () {
      final selection = FdroidVersionSelector.select(
        versions: [
          _version(100, nativecode: ['arm64-v8a']),
        ],
        deviceAbi: null,
        deviceSdk: 34,
      );
      expect(selection.recommended?.versionCode, 100);
    });
  });

  group('FdroidChannel 版本选择语义', () {
    final source = FdroidSource(
      id: 'official',
      name: 'F-Droid Official',
      repoUrl: 'https://f-droid.org/repo',
      mirrors: const [],
      useMirrors: false,
    );

    String versionsJson() => '''
    {
      "200": {
        "added": 100,
        "file": {"name": "app_200.apk", "size": 1024, "sha256": "sha200"},
        "manifest": {"versionCode": 200, "versionName": "2.0",
          "nativecode": [], "usesSdk": {"minSdkVersion": 21}}
      },
      "250": {
        "added": 250,
        "file": {"name": "app_250_arm64.apk", "size": 2048, "sha256": "sha250"},
        "manifest": {"versionCode": 250, "versionName": "2.5",
          "nativecode": ["arm64-v8a"], "signer": "signer250",
          "usesSdk": {"minSdkVersion": 21}}
      },
      "300": {
        "added": 300,
        "file": {"name": "app_300_beta.apk", "size": 4096, "sha256": "sha300"},
        "manifest": {"versionCode": 300, "versionName": "3.0-beta",
          "nativecode": ["arm64-v8a"], "usesSdk": {"minSdkVersion": 21}},
        "releaseChannels": ["beta"]
      }
    }''';

    test('详情保留全部版本，默认 version 反映 suggested 推荐版本', () async {
      await ModuleManager.instance.clear();
      final service = _FakeFdroidRepoService(
        currentSource: source,
        sources: [source],
        detail: {
          'packageName': 'com.example.app',
          'name': 'Example App',
          'summary': '示例',
          'metadata':
              '{"suggestedVersionCode": 200, "description": {"en-US": "描述"}}',
          'versions': versionsJson(),
        },
      );
      ModuleManager.instance.bind<IFdroidRepoService>(service);
      final channel = FdroidChannel(
        dio: Dio()..httpClientAdapter = _FailingHttpAdapter(),
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );

      final result = await channel.getAppDetail('com.example.app');
      expect(result.success, isTrue);
      final data = result.data!;
      expect(data.version, '2.0');
      expect(data.downloads, hasLength(3));
      // 推荐版本置顶
      expect(data.downloads.first.versionCode, 200);
      expect(data.downloads.first.platform, isNull);
      final v250 = data.downloads.firstWhere((d) => d.versionCode == 250);
      expect(v250.platform, 'arm64-v8a');
      expect(v250.hash, 'sha250');
      expect(v250.hashType, 'sha256');
      expect(v250.expectedSha256, 'sha250');
      expect(v250.expectedSignerSha256, 'signer250');
      expect(data.extra['recommendedVersionCode'], 200);
    });

    test('checkAppUpdate 选择设备兼容的推荐稳定版，不选 beta / 更高非建议版', () async {
      await ModuleManager.instance.clear();
      final service = _FakeFdroidRepoService(
        currentSource: source,
        sources: [source],
        detail: {
          'packageName': 'com.example.app',
          'name': 'Example App',
          'summary': '示例',
          'metadata':
              '{"suggestedVersionCode": 200, "description": {"en-US": "描述"}}',
          'versions': versionsJson(),
        },
      );
      ModuleManager.instance.bind<IFdroidRepoService>(service);
      final channel = FdroidChannel(
        dio: Dio()..httpClientAdapter = _FailingHttpAdapter(),
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );

      final result = await channel.checkAppUpdate('com.example.app');
      expect(result.success, isTrue);
      expect(result.data!.latestVersion, '2.0');
      expect(result.data!.latestDownload?.versionCode, 200);
      expect(result.data!.latestDownload?.url, contains('app_200.apk'));
    });

    test('checkAppUpdate 在 suggested 不兼容时选最新兼容稳定版', () async {
      await ModuleManager.instance.clear();
      final service = _FakeFdroidRepoService(
        currentSource: source,
        sources: [source],
        detail: {
          'packageName': 'com.example.app',
          'name': 'Example App',
          'summary': '示例',
          'metadata':
              '{"suggestedVersionCode": 300, "description": {"en-US": "描述"}}',
          'versions': versionsJson(),
        },
      );
      ModuleManager.instance.bind<IFdroidRepoService>(service);
      // suggested 300 是 beta，默认不允许；稳定版 250 为 arm64 兼容最高版
      final channel = FdroidChannel(
        dio: Dio()..httpClientAdapter = _FailingHttpAdapter(),
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );

      final result = await channel.checkAppUpdate('com.example.app');
      expect(result.success, isTrue);
      expect(result.data!.latestVersion, '2.5');
      expect(result.data!.latestDownload?.versionCode, 250);
    });

    test('checkAppUpdate 找不到兼容稳定版本时返回明确失败', () async {
      await ModuleManager.instance.clear();
      final service = _FakeFdroidRepoService(
        currentSource: source,
        sources: [source],
        detail: {
          'packageName': 'com.example.app',
          'name': 'Example App',
          'summary': '示例',
          'metadata': '{"description": {"en-US": "描述"}}',
          'versions': '''
          {
            "300": {
              "file": {"name": "app_300_x86.apk"},
              "manifest": {"versionCode": 300, "versionName": "3.0",
                "nativecode": ["x86_64"], "usesSdk": {"minSdkVersion": 35}}
            },
            "200": {
              "file": {"name": "app_200_arm64.apk"},
              "manifest": {"versionCode": 200, "versionName": "2.0",
                "nativecode": ["arm64-v8a"], "usesSdk": {"minSdkVersion": 35}}
            }
          }''',
        },
      );
      ModuleManager.instance.bind<IFdroidRepoService>(service);
      final channel = FdroidChannel(
        dio: Dio()..httpClientAdapter = _FailingHttpAdapter(),
        deviceAbi: 'arm64-v8a',
        deviceSdk: 33,
      );

      final result = await channel.checkAppUpdate('com.example.app');
      expect(result.success, isFalse);
      expect(result.error, contains('兼容稳定版本'));
    });
  });
}
