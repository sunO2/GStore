import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_preview_service.dart';

void main() {
  // flutter_test 会注入返回 400 的 HttpOverrides；本地 loopback 预览测试需要真实客户端。
  HttpOverrides.global = null;

  late HttpServer server;
  late String baseUrl;
  final seenHeaders = <String, Map<String, String>>{};

  Future<void> startServer() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      final path = request.uri.path;
      final captured = <String, String>{};
      request.headers.forEach((name, values) {
        captured[name] = values.join(',');
      });
      seenHeaders[path] = captured;
      try {
        final response = request.response;
        if (path == '/head') {
          response.headers.contentType = ContentType('application', 'zip');
          response.headers.set('Accept-Ranges', 'bytes');
          response.headers.set(
            'Content-Disposition',
            "attachment; filename=\"fallback.zip\"; "
            "filename*=UTF-8''%E4%B8%AD%E6%96%87.zip",
          );
          response.headers.contentLength = 12345;
          if (request.method != 'HEAD') response.add(<int>[1, 2, 3]);
          await response.close();
          return;
        }
        if (path == '/redirect') {
          response.statusCode = HttpStatus.found;
          response.headers.set('Location', '/head-final');
          await response.close();
          return;
        }
        if (path == '/head-final') {
          response.headers.contentType = ContentType('application', 'octet-stream');
          response.headers.contentLength = 999;
          await response.close();
          return;
        }
        if (path == '/no-length-head') {
          if (request.method == 'HEAD') {
            response.headers.contentType = ContentType('application', 'octet-stream');
            await response.close();
            return;
          }
          if (request.headers.value('range') == 'bytes=0-0') {
            response.statusCode = HttpStatus.partialContent;
            response.headers.set('Content-Range', 'bytes 0-0/54321');
            response.headers.set(
              'Content-Disposition',
              "attachment; filename=\"ranged.bin\"",
            );
            response.headers.contentType = ContentType('application', 'octet-stream');
            response.headers.contentLength = 1;
            response.add(<int>[7]);
            await response.close();
            return;
          }
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        if (path == '/head-405') {
          if (request.method == 'HEAD') {
            response.statusCode = HttpStatus.methodNotAllowed;
            await response.close();
            return;
          }
          if (request.headers.value('range') == 'bytes=0-0') {
            response.statusCode = HttpStatus.partialContent;
            response.headers.set('Content-Range', 'bytes 0-0/777');
            response.headers.set(
              'Content-Disposition',
              "attachment; filename*=UTF-8''%E6%96%87%E4%BB%B6.bin",
            );
            response.headers.contentType = ContentType('application', 'octet-stream');
            response.headers.contentLength = 1;
            response.add(<int>[9]);
            await response.close();
            return;
          }
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        if (path == '/range-ignored') {
          if (request.method == 'HEAD') {
            response.headers.contentType = ContentType('text', 'plain');
            await response.close();
            return;
          }
          final body = utf8.encode('0123456789');
          response.headers.contentType = ContentType('text', 'plain');
          response.headers.contentLength = body.length;
          response.add(body);
          await response.close();
          return;
        }
        if (path == '/notfound') {
          response.statusCode = HttpStatus.notFound;
          await response.close();
          return;
        }
        if (path == '/slow') {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          response.headers.contentLength = 1;
          response.add(<int>[1]);
          await response.close();
          return;
        }
        if (path == '/headers') {
          response.headers.contentType = ContentType('application', 'json');
          response.headers.contentLength = 42;
          await response.close();
          return;
        }
        response.statusCode = HttpStatus.notFound;
        await response.close();
      } catch (_) {
        // The client may cancel response mid-flight by design (Range probe).
      }
    });
  }

  setUp(() async {
    seenHeaders.clear();
    await startServer();
  });

  tearDown(() async {
    await server.close(force: true);
  });

  DownloadPreviewService newService() {
    final service = DownloadPreviewService(clientFactory: HttpClient.new);
    addTearDown(service.close);
    return service;
  }

  test('HEAD parses length/type/disposition/range and redirect final url',
      () async {
    final service = newService();
    final info = await service.preview(url: '$baseUrl/head');
    expect(info, isNotNull);
    expect(info!.contentLength, 12345);
    expect(info.contentType, 'application/zip');
    expect(info.suggestedFileName, '中文.zip');
    expect(info.supportsRange, isTrue);
    expect(info.finalUrl, '$baseUrl/head');

    final redirected = await service.preview(url: '$baseUrl/redirect');
    expect(redirected?.finalUrl, '$baseUrl/head-final');
    expect(redirected?.contentLength, 999);
  });

  test('falls back to Range GET when HEAD lacks content-length', () async {
    final service = newService();
    final info = await service.preview(url: '$baseUrl/no-length-head');
    expect(info, isNotNull);
    expect(info!.contentLength, 54321);
    expect(info.supportsRange, isTrue);
    expect(info.suggestedFileName, 'ranged.bin');
    expect(info.contentType, 'application/octet-stream');
  });

  test('falls back to Range GET when HEAD is not allowed', () async {
    final service = newService();
    final info = await service.preview(url: '$baseUrl/head-405');
    expect(info, isNotNull);
    expect(info!.contentLength, 777);
    expect(info.supportsRange, isTrue);
    expect(info.suggestedFileName, '文件.bin');
  });

  test('Range ignored (200) reports full length and no range support',
      () async {
    final service = newService();
    final info = await service.preview(url: '$baseUrl/range-ignored');
    expect(info, isNotNull);
    expect(info!.contentLength, 10);
    expect(info.supportsRange, isFalse);
    expect(info.finalUrl, '$baseUrl/range-ignored');
  });

  test('returns null for non-http, 404 and timeout; never throws', () async {
    final service = newService();
    expect(await service.preview(url: 'ftp://example.com/a.zip'), isNull);
    expect(await service.preview(url: 'not a url'), isNull);
    expect(await service.preview(url: '$baseUrl/notfound'), isNull);
    expect(
      await service.preview(
        url: '$baseUrl/slow',
        timeout: const Duration(milliseconds: 80),
      ),
      isNull,
    );
  });

  test('sends default UA and Accept-Encoding identity; sanitizes headers',
      () async {
    final service = newService();
    final info = await service.preview(
      url: '$baseUrl/headers',
      headers: const <String, String>{
        'Accept': 'application/json',
        'Range': 'bytes=0-100',
      },
    );
    expect(info, isNotNull);
    final headers = seenHeaders['/headers']!;
    final lower = <String, String>{
      for (final entry in headers.entries) entry.key.toLowerCase(): entry.value,
    };
    expect(lower['accept'], 'application/json');
    expect(lower['accept-encoding'], 'identity');
    expect(lower['user-agent'], isNotEmpty);
    expect(lower.containsKey('range'), isFalse);
  });

  test('parseContentDispositionFileName handles filename* and plain', () {
    expect(
      DownloadPreviewService.parseContentDispositionFileName(
        "attachment; filename=\"a.zip\"; filename*=UTF-8''b%20c.zip",
      ),
      'b c.zip',
    );
    expect(
      DownloadPreviewService.parseContentDispositionFileName(
        'attachment; filename="fallback.zip"',
      ),
      'fallback.zip',
    );
    expect(
      DownloadPreviewService.parseContentDispositionFileName(
        'attachment; filename=plain.txt',
      ),
      'plain.txt',
    );
    expect(
      DownloadPreviewService.parseContentDispositionFileName(
        'attachment; filename="../evil/name.txt"',
      ),
      '_evil_name.txt',
    );
    expect(
      DownloadPreviewService.parseContentDispositionFileName(null),
      isNull,
    );
    expect(
      DownloadPreviewService.parseContentDispositionFileName('inline'),
      isNull,
    );
  });
}
