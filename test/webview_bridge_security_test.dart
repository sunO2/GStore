import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/webview_bridge_security.dart';
import 'package:gstore/core/webview/webview_scripts.dart';

void main() {
  group('JS Bridge 能力令牌与来源白名单', () {
    test('随机令牌有足够长度且每次不同', () {
      final a = newWebViewBridgeToken();
      final b = newWebViewBridgeToken();
      expect(a.length, greaterThanOrEqualTo(24));
      expect(b, isNot(a));
      expect(isValidBridgeToken(a, a), isTrue);
      expect(isValidBridgeToken(b, a), isFalse);
      expect(isValidBridgeToken(null, a), isFalse);
      expect(isValidBridgeToken('', ''), isFalse);
      expect(isValidBridgeToken('short', a), isFalse);
    });

    test('内建钩子脚本把令牌放在闭包中而非 window 上', () {
      final fetch = buildWebViewFetchHookScript(token: 'tok-test');
      expect(fetch, contains('tok-test'));
      expect(fetch, contains('var __gsToken = "tok-test"'));
      expect(fetch.contains('window.__gsToken'), isFalse);

      final scroll = buildWebViewScrollHookScript(token: 'tok-test');
      expect(scroll, contains('"tok-test"'));
      expect(scroll.contains('window.__gsToken'), isFalse);
    });

    test('普通文档来源只允许 http(s) 且带主机名', () {
      expect(isAllowedWebDocumentUrl('https://example.com/a'), isTrue);
      expect(isAllowedWebDocumentUrl('http://example.com'), isTrue);
      for (final bad in [
        null,
        '',
        'file:///etc/passwd',
        'content://x/y',
        'javascript:alert(1)',
        'about:blank',
        'data:text/html,x',
        'https://',
        'http:///path',
      ]) {
        expect(isAllowedWebDocumentUrl(bad), isFalse, reason: '$bad');
      }
    });

    test('主页地址白名单覆盖内置/在线/本地三种模式', () {
      const origin = 'https://gstore.home';
      expect(
        isAllowedHomeUrl(origin,
            homeOrigin: origin, builtin: true, entryUrl: null),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('$origin#/x',
            homeOrigin: origin, builtin: true, entryUrl: null),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('https://gstore.home.evil.com',
            homeOrigin: origin, builtin: true, entryUrl: null),
        isFalse,
      );
      expect(
        isAllowedHomeUrl('https://example.com',
            homeOrigin: origin, builtin: true, entryUrl: 'https://example.com'),
        isFalse,
      );

      const onlineEntry = 'https://example.com/home.html';
      expect(
        isAllowedHomeUrl(onlineEntry,
            homeOrigin: origin, builtin: false, entryUrl: onlineEntry),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('$onlineEntry?x=1',
            homeOrigin: origin, builtin: false, entryUrl: onlineEntry),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('https://example.com/other.html',
            homeOrigin: origin, builtin: false, entryUrl: onlineEntry),
        isFalse,
      );

      const localEntry = 'file:///data/app/it_tools/home.html';
      expect(
        isAllowedHomeUrl(localEntry,
            homeOrigin: origin, builtin: false, entryUrl: localEntry),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('$localEntry#top',
            homeOrigin: origin, builtin: false, entryUrl: localEntry),
        isTrue,
      );
      expect(
        isAllowedHomeUrl('file:///etc/passwd',
            homeOrigin: origin, builtin: false, entryUrl: localEntry),
        isFalse,
      );
      // 本地主页只有在传入配置时才算允许文档，裸 file URL 不通过。
      expect(isAllowedDocumentUrl(localEntry), isFalse);
      expect(
        isAllowedDocumentUrl(
          localEntry,
          homeOrigin: origin,
          builtinHome: false,
          homeEntryUrl: localEntry,
        ),
        isTrue,
      );
      expect(
        isAllowedDocumentUrl(
          'file:///etc/passwd',
          homeOrigin: origin,
          builtinHome: false,
          homeEntryUrl: localEntry,
        ),
        isFalse,
      );
    });

    test('gstoreOpenLink 只接受 http(s) 且拒绝 userinfo/危险协议', () {
      expect(parseBridgeOpenUrl('https://example.com/a?b=1')?.host, 'example.com');
      expect(parseBridgeOpenUrl('http://example.com')?.scheme, 'http');
      for (final bad in [
        null,
        '',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,x',
        'intent://scan/#Intent;end',
        'mailto:a@b.com',
        'ftp://example.com/x',
        'https://user:pass@example.com/',
        'https://example.com/\nX-Test: 1',
        'https://',
      ]) {
        expect(parseBridgeOpenUrl(bad), isNull, reason: '$bad');
      }
    });

    test('同源判断区分 scheme/host/port 与子域', () {
      final base = Uri.parse('https://a.example.com/x');
      expect(isSameOrigin(base, Uri.parse('https://a.example.com:443/y')), isTrue);
      expect(isSameOrigin(base, Uri.parse('http://a.example.com/y')), isFalse);
      expect(isSameOrigin(base, Uri.parse('https://b.example.com/y')), isFalse);
      expect(isSameOrigin(base, Uri.parse('https://a.example.com:8443/y')),
          isFalse);
    });
  });

  group('Blob 分片下载边界', () {
    test('正常分片组装并返回元数据后清空缓冲', () {
      final guard = BlobTransferGuard();
      final data = utf8.encode('hello blob download');
      final b64 = base64Encode(data);
      final first = b64.substring(0, 8);
      final second = b64.substring(8);

      final r1 = guard.addChunk(
        id: 'b1',
        data: first,
        index: 0,
        last: false,
        name: 'report.txt',
        mime: 'text/plain',
      );
      expect(r1.status, BlobChunkStatus.accepted);
      expect(guard.activeCount, 1);

      final r2 = guard.addChunk(
        id: 'b1',
        data: second,
        index: 1,
        last: true,
        name: 'ignored-name.txt',
        mime: 'application/octet-stream',
      );
      expect(r2.status, BlobChunkStatus.completed);
      expect(utf8.decode(r2.bytes!), 'hello blob download');
      expect(r2.name, 'report.txt');
      expect(r2.mime, 'text/plain');
      expect(guard.activeCount, 0);
    });

    test('未知 id 的非 0 分片被丢弃且不会创建缓冲', () {
      final guard = BlobTransferGuard();
      final r = guard.addChunk(
        id: 'unknown',
        data: base64Encode(utf8.encode('x')),
        index: 2,
        last: false,
      );
      expect(r.status, BlobChunkStatus.rejected);
      expect(guard.activeCount, 0);
      expect(guard.hasActive('unknown'), isFalse);
    });

    test('乱序/重复分片会清理整个传输', () {
      final guard = BlobTransferGuard();
      final bytes = base64Encode(utf8.encode('abcd'));
      expect(
        guard.addChunk(id: 'b2', data: bytes, index: 0, last: false).status,
        BlobChunkStatus.accepted,
      );
      final bad = guard.addChunk(id: 'b2', data: bytes, index: 2, last: false);
      expect(bad.status, BlobChunkStatus.rejected);
      expect(guard.activeCount, 0);
    });

    test('总大小超限丢弃并清理；默认上限为 20MB', () {
      expect(kBlobTransferMaxBytes, 20 * 1024 * 1024);
      final guard = BlobTransferGuard(maxBytes: 8);
      final chunk = base64Encode(utf8.encode('12345')); // 5 bytes
      expect(
        guard.addChunk(id: 'b3', data: chunk, index: 0, last: false).status,
        BlobChunkStatus.accepted,
      );
      final over = guard.addChunk(id: 'b3', data: chunk, index: 1, last: false);
      expect(over.status, BlobChunkStatus.tooLarge);
      expect(guard.activeCount, 0);
    });

    test('单个超大块直接拒绝为 tooLarge', () {
      final guard = BlobTransferGuard(maxChunkBytes: 4);
      final r = guard.addChunk(
        id: 'b4',
        data: base64Encode(utf8.encode('12345')),
        index: 0,
        last: true,
      );
      expect(r.status, BlobChunkStatus.tooLarge);
      expect(guard.activeCount, 0);
    });

    test('分片数超限丢弃并清理', () {
      final guard = BlobTransferGuard(maxChunks: 2);
      final chunk = base64Encode(utf8.encode('x'));
      expect(
        guard.addChunk(id: 'b5', data: chunk, index: 0, last: false).status,
        BlobChunkStatus.accepted,
      );
      expect(
        guard.addChunk(id: 'b5', data: chunk, index: 1, last: false).status,
        BlobChunkStatus.accepted,
      );
      final third = guard.addChunk(id: 'b6', data: chunk, index: 0, last: false);
      expect(third.status, BlobChunkStatus.accepted);
      final fourth = guard.addChunk(id: 'b6', data: chunk, index: 1, last: false);
      expect(fourth.status, BlobChunkStatus.accepted);
      final tooMany =
          guard.addChunk(id: 'b5', data: chunk, index: 2, last: false);
      expect(tooMany.status, BlobChunkStatus.rejected);
      expect(guard.hasActive('b5'), isFalse);
    });

    test('非法 base64/非法 id 丢弃并清理', () {
      final guard = BlobTransferGuard();
      expect(
        guard
            .addChunk(id: 'b7', data: 'not-base64!!!', index: 0, last: false)
            .status,
        BlobChunkStatus.rejected,
      );
      expect(guard.activeCount, 0);
      expect(
        guard
            .addChunk(id: '../evil', data: '', index: 0, last: false)
            .status,
        BlobChunkStatus.rejected,
      );
      expect(
        guard
            .addChunk(id: 'b8', data: '', index: 0, last: false)
            .status,
        BlobChunkStatus.accepted,
      );
      expect(guard.activeCount, 1);
    });

    test('id 超时后自动清理并拒绝后续分片', () {
      var now = DateTime(2026, 1, 1, 12);
      final guard = BlobTransferGuard(
        ttl: const Duration(seconds: 30),
        now: () => now,
      );
      final chunk = base64Encode(utf8.encode('x'));
      expect(
        guard.addChunk(id: 'b9', data: chunk, index: 0, last: false).status,
        BlobChunkStatus.accepted,
      );
      expect(guard.activeCount, 1);
      now = now.add(const Duration(seconds: 31));
      final late = guard.addChunk(id: 'b9', data: chunk, index: 1, last: true);
      expect(late.status, BlobChunkStatus.rejected);
      expect(guard.activeCount, 0);
    });

    test('并发传输数超限拒绝新 id，clear 清空所有缓冲', () {
      final guard = BlobTransferGuard(maxActiveTransfers: 1);
      final chunk = base64Encode(utf8.encode('x'));
      expect(
        guard.addChunk(id: 'b10', data: chunk, index: 0, last: false).status,
        BlobChunkStatus.accepted,
      );
      expect(
        guard.addChunk(id: 'b11', data: chunk, index: 0, last: false).status,
        BlobChunkStatus.rejected,
      );
      expect(guard.activeCount, 1);
      guard.clear();
      expect(guard.activeCount, 0);
    });
  });

  group('用户脚本 XHR Cookie/请求头边界', () {
    test('只允许 http(s) 且拒绝 userinfo 与危险协议', () {
      expect(parseUserscriptRequestUrl('https://api.example.com/v1').host,
          'api.example.com');
      for (final bad in [
        '',
        'file:///etc/passwd',
        'javascript:alert(1)',
        'data:text/plain,x',
        'ftp://example.com/x',
        'https://user:pass@example.com/',
        'https://example.com/\r\nX: y',
      ]) {
        expect(
          () => parseUserscriptRequestUrl(bad),
          throwsA(isA<StateError>()),
          reason: bad,
        );
      }
    });

    test('拒绝覆盖 Cookie/Host/长度/逐跳等危险请求头', () {
      final ok = sanitizeUserscriptRequestHeaders({
        'Accept': 'application/json',
        'Authorization': 'Bearer token-123',
        'X-Custom': 'value',
      });
      expect(ok['Authorization'], 'Bearer token-123');

      for (final name in [
        'Cookie',
        'cookie',
        'Set-Cookie',
        'Host',
        'Content-Length',
        'Connection',
        'Transfer-Encoding',
        'Proxy-Authorization',
      ]) {
        expect(
          () => sanitizeUserscriptRequestHeaders({name: 'x'}),
          throwsA(isA<StateError>()),
          reason: name,
        );
      }
      expect(
        () => sanitizeUserscriptRequestHeaders({'X-Test': 'a\r\nCookie: b'}),
        throwsA(isA<StateError>()),
      );
      expect(
        () => sanitizeUserscriptRequestHeaders({'Bad Header': 'x'}),
        throwsA(isA<StateError>()),
      );
      expect(
        () => sanitizeUserscriptRequestHeaders('not-map'),
        throwsA(isA<StateError>()),
      );
    });

    test('HTTP 方法规范化并拒绝 CONNECT/TRACE/非法字符', () {
      expect(sanitizeUserscriptMethod(null), 'GET');
      expect(sanitizeUserscriptMethod(' post '), 'POST');
      expect(sanitizeUserscriptMethod('PATCH'), 'PATCH');
      for (final bad in ['CONNECT', 'TRACE', 'TRACK', 'GET POST', 'G3T']) {
        expect(
          () => sanitizeUserscriptMethod(bad),
          throwsA(isA<StateError>()),
          reason: bad,
        );
      }
    });

    test('只有脚本授权且目标与当前页面严格同源才可带 Cookie', () {
      final target = Uri.parse('https://a.example.com/api');
      expect(
        userscriptCanUseWebViewCookies(
          target: target,
          pageUrl: 'https://a.example.com/page',
          scriptAuthorized: true,
        ),
        isTrue,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: Uri.parse('https://a.example.com:443/api'),
          pageUrl: 'https://a.example.com/page',
          scriptAuthorized: true,
        ),
        isTrue,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: target,
          pageUrl: 'https://a.example.com/page',
          scriptAuthorized: false,
        ),
        isFalse,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: Uri.parse('https://evil.com/steal'),
          pageUrl: 'https://a.example.com/page',
          scriptAuthorized: true,
        ),
        isFalse,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: Uri.parse('https://api.a.example.com/x'),
          pageUrl: 'https://a.example.com/page',
          scriptAuthorized: true,
        ),
        isFalse,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: target,
          pageUrl: 'http://a.example.com/page',
          scriptAuthorized: true,
        ),
        isFalse,
      );
      expect(
        userscriptCanUseWebViewCookies(
          target: target,
          pageUrl: 'file:///data/home.html',
          scriptAuthorized: true,
        ),
        isFalse,
      );
    });

    test('Cookie 值中的 CR/LF 等非法字符被过滤', () {
      expect(sanitizeCookiePair('sid', 'abc'), 'sid=abc');
      expect(sanitizeCookiePair('sid', 'a\r\nX: y'), isNull);
      expect(sanitizeCookiePair('bad=name', 'x'), isNull);
      expect(sanitizeCookiePair('', 'x'), isNull);
    });
  });
}
