import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/impl/FdroidChannel.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';

class _FakeFdroidRepoService implements IFdroidRepoService {
  _FakeFdroidRepoService({
    required this.sources,
    required this.currentSource,
    this.detail,
  });

  @override
  final List<FdroidSource> sources;

  @override
  final FdroidSource? currentSource;

  final Map<String, dynamic>? detail;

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

class _RecordingHttpAdapter implements HttpClientAdapter {
  _RecordingHttpAdapter({this.statusCode = 200, this.body = const {}});

  final int statusCode;
  final Map<String, dynamic> body;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      jsonEncode(body),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final thirdParty = FdroidSource(
    id: 'bitwarden',
    name: 'Bitwarden',
    repoUrl: 'https://mobileapp.bitwarden.com/fdroid/repo',
    useMirrors: false,
  );
  final official = FdroidSource(
    id: 'official',
    name: 'F-Droid Official',
    repoUrl: 'https://f-droid.org/repo',
    mirrors: const [],
    useMirrors: false,
  );

  setUp(() async {
    await ModuleManager.instance.clear();
  });

  tearDown(() async {
    await ModuleManager.instance.clear();
  });

  test(
    '第三方源本地索引未命中：getAppDetail 返回失败且不请求 f-droid.org API / index-v1.json',
    () async {
      final service = _FakeFdroidRepoService(
        sources: [thirdParty],
        currentSource: thirdParty,
        detail: null,
      );
      ModuleManager.instance.bind<IFdroidRepoService>(service);
      final adapter = _RecordingHttpAdapter(body: {'packageName': 'com.x'});
      final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

      final result = await channel.getAppDetail('com.x8bit.bitwarden');
      expect(result.success, isFalse);
      expect(result.error, contains('本地索引'));
      expect(result.error, contains('同步'));
      expect(result.error, contains('Bitwarden'));
      expect(adapter.requests, isEmpty);
    },
  );

  test('source.id 为 official 但 repoUrl 非 f-droid.org：不算官方源，不触网', () async {
    final spoof = FdroidSource(
      id: 'official',
      name: 'Spoof Official',
      repoUrl: 'https://evil.example.com/fdroid/repo',
      useMirrors: false,
    );
    final service = _FakeFdroidRepoService(
      sources: [spoof],
      currentSource: spoof,
      detail: null,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(body: {'packageName': 'com.x'});
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final detailResult = await channel.getAppDetail('com.x');
    expect(detailResult.success, isFalse);
    expect(adapter.requests, isEmpty);

    final summaryResult = await channel.getAppInfo('com.x');
    expect(summaryResult.success, isFalse);
    expect(adapter.requests, isEmpty);
  });

  test('官方源本地未命中：仅调用官方 packages API 兜底，不拉 index-v1.json', () async {
    final service = _FakeFdroidRepoService(
      sources: [official],
      currentSource: official,
      detail: null,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(
      body: {
        'packageName': 'com.example.app',
        'name': 'Example App',
        'summary': '示例摘要',
        'suggestedVersionCode': 123,
        'license': 'MIT',
      },
    );
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final result = await channel.getAppDetail('com.example.app');
    expect(result.success, isTrue);
    expect(result.data!.name, 'Example App');
    expect(result.data!.version, '123');
    expect(result.data!.downloads, isEmpty);
    expect(adapter.requests, hasLength(1));
    expect(
      adapter.requests.single.uri.toString(),
      'https://f-droid.org/api/v1/packages/com.example.app',
    );
    expect(
      adapter.requests.any((r) => r.uri.toString().contains('index-v1.json')),
      isFalse,
    );
  });

  test('repoUrl host 为 f-droid.org 即官方源（不依赖 id 名称）', () async {
    final customOfficial = FdroidSource(
      id: 'custom_official',
      name: 'Custom Mirror Of Official',
      repoUrl: 'https://f-droid.org/repo',
      useMirrors: false,
    );
    final service = _FakeFdroidRepoService(
      sources: [customOfficial],
      currentSource: customOfficial,
      detail: null,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(
      body: {'packageName': 'com.example.app', 'name': 'Example App'},
    );
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final result = await channel.getAppDetail('com.example.app');
    expect(result.success, isTrue);
    expect(adapter.requests, hasLength(1));
    expect(
      adapter.requests.single.uri.toString(),
      'https://f-droid.org/api/v1/packages/com.example.app',
    );
  });

  test('官方源 API 兜底 HTTP 错误返回明确失败', () async {
    final service = _FakeFdroidRepoService(
      sources: [official],
      currentSource: official,
      detail: null,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(statusCode: 500, body: const {});
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final result = await channel.getAppDetail('com.example.app');
    expect(result.success, isFalse);
    expect(result.error, contains('HTTP 500'));
    expect(adapter.requests, hasLength(1));
  });

  test('getAppInfo 对第三方源返回明确失败，不调用官方 API', () async {
    final service = _FakeFdroidRepoService(
      sources: [thirdParty],
      currentSource: thirdParty,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(
      body: {'packageName': 'com.x8bit.bitwarden', 'name': 'Bitwarden'},
    );
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final result = await channel.getAppInfo('com.x8bit.bitwarden');
    expect(result.success, isFalse);
    expect(result.error, contains('Bitwarden'));
    expect(result.error, contains('同步'));
    expect(adapter.requests, isEmpty);
  });

  test('getAppInfo 对官方源可调用官方 API', () async {
    final service = _FakeFdroidRepoService(
      sources: [official],
      currentSource: official,
    );
    ModuleManager.instance.bind<IFdroidRepoService>(service);
    final adapter = _RecordingHttpAdapter(
      body: {
        'packageName': 'com.example.app',
        'name': 'Example App',
        'summary': '示例',
        'icon': 'icons/com.example.app.png',
      },
    );
    final channel = FdroidChannel(dio: Dio()..httpClientAdapter = adapter);

    final result = await channel.getAppInfo('com.example.app');
    expect(result.success, isTrue);
    expect(result.data?.appId, 'com.example.app');
    expect(result.data?.name, 'Example App');
    expect(adapter.requests, hasLength(1));
    expect(
      adapter.requests.single.uri.toString(),
      'https://f-droid.org/api/v1/packages/com.example.app',
    );
  });
}
