import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_font_manager.dart';

Future<void> _pump([int milliseconds = 15]) =>
    Future<void>.delayed(Duration(milliseconds: milliseconds));

class _FakeClient extends http.BaseClient {
  _FakeClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;
  int requestCount = 0;
  final List<Uri> urls = <Uri>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requestCount++;
    urls.add(request.url);
    return _handler(request);
  }
}

class _RecordedFont {
  _RecordedFont(this.family, ByteData data)
    : bytes = List<int>.unmodifiable(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );

  final String family;
  final List<int> bytes;
}

AppFontOption _option({
  required List<int> bytes,
  String id = 'test_font',
  String fileName = 'TestFont.ttf',
  String? sha256Override,
  int? sizeOverride,
  String? urlOverride,
  String? family = 'TestFont',
}) {
  return AppFontOption(
    id: id,
    displayName: '测试在线字体',
    family: family,
    description: '用于单元测试的在线字体',
    licenseName: 'SIL OFL 1.1',
    licenseUrl: 'https://example.com/OFL.txt',
    downloadable: true,
    url: urlOverride ?? 'https://raw.githubusercontent.com/google/fonts/main/ofl/test/TestFont.ttf',
    fileName: fileName,
    sizeBytes: sizeOverride ?? bytes.length,
    sha256: sha256Override ?? crypto.sha256.convert(bytes).toString(),
    previewText: 'The quick brown fox 0123456789',
  );
}

http.StreamedResponse _response(
  List<int> bytes, {
  int statusCode = 200,
  int? contentLength,
  List<List<int>>? chunks,
}) {
  return http.StreamedResponse(
    Stream<List<int>>.fromIterable(chunks ?? <List<int>>[bytes]),
    statusCode,
    contentLength: contentLength ?? bytes.length,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late List<_RecordedFont> registrations;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('gstore_font_manager_');
    registrations = <_RecordedFont>[];
  });

  tearDown(() async {
    AppFontManager.debugOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  AppFontManager newManager({
    required AppFontOption option,
    required http.Client client,
    AppFontRegistrar? registrar,
    Duration? timeout,
    List<AppFontOption>? extraOptions,
    String Function()? proxyProvider,
  }) {
    return AppFontManager(
      client: client,
      supportDirProvider: () async => tempDir,
      fontOptions: <AppFontOption>[
        AppFontCatalog.byId(AppFontCatalog.systemFontId),
        option,
        ...?extraOptions,
      ],
      fontRegistrar:
          registrar ??
          (family, data) async {
            registrations.add(_RecordedFont(family, data));
          },
      timeout: timeout,
      proxyProvider: proxyProvider ?? () => '',
    );
  }

  File fontFile(AppFontOption option) =>
      File(p.join(tempDir.path, 'fonts', option.id, option.fileName!));

  group('AppFontManager 下载', () {
    test('下载成功：流式进度、大小/SHA 校验、原子落盘并注册字体', () async {
      final bytes = List<int>.generate(1000, (i) => (i * 31) % 256);
      final option = _option(bytes: bytes);
      final controller = StreamController<List<int>>();
      final client = _FakeClient(
        (_) async => http.StreamedResponse(
          controller.stream,
          200,
          contentLength: bytes.length,
        ),
      );
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final progressValues = <double>[];
      manager.addListener(() {
        if (manager.isDownloading(option.id)) {
          final progress = manager.downloadProgress(option.id);
          if (progress != null) progressValues.add(progress);
        }
      });

      final future = manager.downloadFont(option.id);
      expect(manager.isDownloading(option.id), isTrue);
      expect(manager.downloadProgress(option.id), 0.0);

      controller.add(bytes.sublist(0, 250));
      await _pump();
      expect(manager.downloadProgress(option.id), closeTo(0.25, 0.001));

      controller.add(bytes.sublist(250, 600));
      await _pump();
      expect(manager.downloadProgress(option.id), closeTo(0.6, 0.001));

      controller.add(bytes.sublist(600));
      await controller.close();
      final ok = await future;

      expect(ok, isTrue);
      expect(manager.isInstalled(option.id), isTrue);
      expect(manager.isDownloading(option.id), isFalse);
      expect(manager.downloadProgress(option.id), isNull);
      expect(manager.downloadError(option.id), isNull);
      expect(progressValues.any((value) => value > 0 && value < 1), isTrue);

      expect(client.requestCount, 1);
      expect(client.urls.single.toString(), option.url);

      final saved = fontFile(option);
      expect(await saved.exists(), isTrue);
      expect(await saved.readAsBytes(), bytes);
      expect(await File('${saved.path}.part').exists(), isFalse);

      expect(registrations.length, 1);
      expect(registrations.single.family, option.family);
      expect(registrations.single.bytes, bytes);
    });

    test('并发重复下载复用同一任务，只发起一次请求', () async {
      final bytes = List<int>.generate(256, (i) => i);
      final option = _option(bytes: bytes);
      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final first = manager.downloadFont(option.id);
      final second = manager.downloadFont(option.id);
      expect(identical(first, second), isTrue);
      expect(manager.downloadFont(option.id), same(second));

      final results = await Future.wait<bool>(<Future<bool>>[first, second]);
      expect(results, <bool>[true, true]);
      expect(client.requestCount, 1);
      expect(registrations.length, 1);
      expect(manager.isInstalled(option.id), isTrue);
    });

    test('本地缓存有效时直接复用，不发起网络请求', () async {
      final bytes = List<int>.generate(128, (i) => i);
      final option = _option(bytes: bytes);
      final saved = fontFile(option);
      await saved.parent.create(recursive: true);
      await saved.writeAsBytes(bytes, flush: true);

      final client = _FakeClient(
        (_) async => throw StateError('cached font should not hit network'),
      );
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      await manager.initialize();
      expect(manager.isInstalled(option.id), isTrue);
      expect(client.requestCount, 0);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isTrue);
      expect(client.requestCount, 0);
      expect(registrations.length, 1);
      expect(await saved.readAsBytes(), bytes);
    });

    test('本地损坏缓存不视为已安装，重新下载覆盖', () async {
      final bytes = List<int>.generate(128, (i) => i);
      final corrupted = List<int>.generate(128, (i) => (i + 1) % 256);
      final option = _option(bytes: bytes);
      final saved = fontFile(option);
      await saved.parent.create(recursive: true);
      await saved.writeAsBytes(corrupted, flush: true);

      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      await manager.initialize();
      expect(manager.isInstalled(option.id), isFalse);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isTrue);
      expect(client.requestCount, 1);
      expect(await saved.readAsBytes(), bytes);
    });

    test('SHA-256 校验失败：返回 false、清理临时文件并记录错误', () async {
      final expected = List<int>.filled(128, 1);
      final tampered = List<int>.filled(128, 2);
      final option = _option(bytes: expected);
      final client = _FakeClient((_) async => _response(tampered));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isFalse);
      expect(manager.downloadError(option.id), contains('SHA-256'));
      expect(manager.isInstalled(option.id), isFalse);
      expect(manager.isDownloading(option.id), isFalse);
      expect(manager.downloadProgress(option.id), isNull);
      expect(registrations, isEmpty);

      final saved = fontFile(option);
      expect(await saved.exists(), isFalse);
      expect(await File('${saved.path}.part').exists(), isFalse);
    });

    test('文件大小校验失败：返回 false 并清理临时文件', () async {
      final bytes = List<int>.filled(100, 7);
      final option = _option(bytes: bytes);
      final shorter = List<int>.filled(90, 7);
      final client = _FakeClient((_) async => _response(shorter));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isFalse);
      expect(manager.downloadError(option.id), contains('文件大小'));
      expect(manager.isInstalled(option.id), isFalse);
      expect(registrations, isEmpty);
      final saved = fontFile(option);
      expect(await saved.exists(), isFalse);
      expect(await File('${saved.path}.part').exists(), isFalse);
    });

    test('HTTP 非 2xx：记录 HTTP 状态错误', () async {
      final bytes = List<int>.filled(32, 1);
      final option = _option(bytes: bytes);
      final client = _FakeClient(
        (_) async =>
            _response('not found'.codeUnits, statusCode: 404, contentLength: 9),
      );
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isFalse);
      expect(manager.downloadError(option.id), contains('HTTP 404'));
      expect(manager.isInstalled(option.id), isFalse);
      expect(manager.isDownloading(option.id), isFalse);
      expect(await fontFile(option).exists(), isFalse);
      expect(registrations, isEmpty);
    });

    test('网络异常与超时均转为可读错误', () async {
      final bytes = List<int>.filled(32, 1);
      final option = _option(bytes: bytes);

      final networkManager = newManager(
        option: option,
        client: _FakeClient(
          (_) async => throw const SocketException('offline'),
        ),
      );
      addTearDown(networkManager.dispose);
      expect(await networkManager.downloadFont(option.id), isFalse);
      expect(networkManager.downloadError(option.id), contains('网络'));
      expect(networkManager.isDownloading(option.id), isFalse);

      final never = Completer<http.StreamedResponse>();
      final timeoutManager = newManager(
        option: option,
        client: _FakeClient((_) => never.future),
        timeout: const Duration(milliseconds: 30),
      );
      addTearDown(timeoutManager.dispose);
      expect(await timeoutManager.downloadFont(option.id), isFalse);
      expect(timeoutManager.downloadError(option.id), contains('超时'));
      expect(timeoutManager.isInstalled(option.id), isFalse);
    });

    test('失败后重试成功并清除错误', () async {
      final bytes = List<int>.generate(64, (i) => i * 3 % 256);
      final option = _option(bytes: bytes);
      var requestIndex = 0;
      final countingClient = _FakeClient((request) async {
        if (requestIndex++ == 0) {
          return _response(const <int>[], statusCode: 500, contentLength: 0);
        }
        return _response(bytes);
      });
      final manager = newManager(option: option, client: countingClient);
      addTearDown(manager.dispose);

      final first = await manager.downloadFont(option.id);
      expect(first, isFalse);
      expect(manager.downloadError(option.id), contains('HTTP 500'));

      final second = await manager.downloadFont(option.id);
      expect(second, isTrue);
      expect(manager.downloadError(option.id), isNull);
      expect(manager.isInstalled(option.id), isTrue);
      expect(countingClient.requestCount, 2);
      expect(registrations.length, 1);
    });

    test('配置 GitHub 代理前缀时下载 URL 自动拼接且不重复拼接', () async {
      final bytes = List<int>.generate(48, (i) => i * 5 % 256);
      final option = _option(bytes: bytes);
      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(
        option: option,
        client: client,
        proxyProvider: () => 'https://gh-proxy.org',
      );
      addTearDown(manager.dispose);

      expect(await manager.downloadFont(option.id), isTrue);
      expect(
        client.urls.single.toString(),
        'https://gh-proxy.org/${option.url}',
      );

      // 已带代理前缀的地址不会被二次拼接。
      final alreadyProxied = _option(
        bytes: bytes,
        id: 'proxied_font',
        fileName: 'Proxied.ttf',
        urlOverride: 'https://gh-proxy.org/https://raw.githubusercontent.com/google/fonts/main/ofl/test/Proxied.ttf',
      );
      final proxiedClient = _FakeClient((_) async => _response(bytes));
      final proxiedManager = newManager(
        option: alreadyProxied,
        client: proxiedClient,
        proxyProvider: () => 'https://gh-proxy.org/',
      );
      addTearDown(proxiedManager.dispose);
      expect(await proxiedManager.downloadFont(alreadyProxied.id), isTrue);
      expect(proxiedClient.urls.single.toString(), alreadyProxied.url);
    });

    test('拒绝非 HTTPS 字体 URL，不发起请求', () async {
      final bytes = List<int>.filled(16, 1);
      final option = _option(
        bytes: bytes,
        urlOverride: 'http://example.com/TestFont.ttf',
      );
      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isFalse);
      expect(manager.downloadError(option.id), contains('配置无效'));
      expect(client.requestCount, 0);
    });

    test('FontLoader 注册失败记录可读错误并返回 false', () async {
      final bytes = List<int>.generate(64, (i) => i);
      final option = _option(bytes: bytes);
      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(
        option: option,
        client: client,
        registrar: (family, data) async => throw StateError('boom'),
      );
      addTearDown(manager.dispose);

      final ok = await manager.downloadFont(option.id);
      expect(ok, isFalse);
      expect(manager.downloadError(option.id), contains('字体加载失败'));
      expect(manager.isDownloading(option.id), isFalse);
      expect(await fontFile(option).exists(), isTrue);
    });
  });

  group('AppFontManager 加载与管理', () {
    test('ensureFontLoaded 幂等，系统/未知/缺失字体安全返回', () async {
      final bytes = List<int>.generate(96, (i) => i);
      final option = _option(bytes: bytes);
      final missing = _option(
        bytes: bytes,
        id: 'missing_font',
        fileName: 'Missing.ttf',
        family: 'MissingFont',
      );
      final saved = fontFile(option);
      await saved.parent.create(recursive: true);
      await saved.writeAsBytes(bytes, flush: true);

      final client = _FakeClient((_) async => throw StateError('no network'));
      final manager = newManager(
        option: option,
        client: client,
        extraOptions: <AppFontOption>[missing],
      );
      addTearDown(manager.dispose);

      await manager.ensureFontLoaded(option.id);
      expect(registrations.length, 1);
      expect(registrations.single.family, 'TestFont');
      expect(manager.isInstalled(option.id), isTrue);

      await manager.ensureFontLoaded(option.id);
      expect(registrations.length, 1);

      await manager.ensureFontLoaded('system');
      await manager.ensureFontLoaded('unknown_font');
      await manager.ensureFontLoaded(missing.id);
      expect(registrations.length, 1);
      expect(client.requestCount, 0);
    });

    test('deleteFont 删除本地文件并更新状态，system 删除无副作用', () async {
      final bytes = List<int>.generate(80, (i) => i * 2 % 256);
      final option = _option(bytes: bytes);
      final client = _FakeClient((_) async => _response(bytes));
      final manager = newManager(option: option, client: client);
      addTearDown(manager.dispose);

      expect(await manager.downloadFont(option.id), isTrue);
      final saved = fontFile(option);
      expect(await saved.exists(), isTrue);
      expect(manager.isInstalled(option.id), isTrue);

      await manager.deleteFont('system');
      expect(await saved.exists(), isTrue);

      await manager.deleteFont(option.id);
      expect(manager.isInstalled(option.id), isFalse);
      expect(manager.downloadError(option.id), isNull);
      expect(await saved.exists(), isFalse);
      expect(
        await Directory(p.join(tempDir.path, 'fonts', option.id)).exists(),
        isFalse,
      );

      // 新实例重启扫描后也不应判定为已安装。
      final restarted = newManager(option: option, client: client);
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.isInstalled(option.id), isFalse);
    });

    test('debugOverride 优先于惰性单例，resetForTest 清理覆盖', () async {
      final option = _option(bytes: <int>[1, 2, 3]);
      final manager = newManager(
        option: option,
        client: _FakeClient((_) async => throw StateError('no network')),
      );
      addTearDown(manager.dispose);
      AppFontManager.debugOverride = manager;

      expect(identical(AppFontManager.instance, manager), isTrue);
      expect(identical(AppFontManager.debugOverride, manager), isTrue);

      await manager.resetForTest();
      expect(AppFontManager.debugOverride, isNull);
    });
  });
}
