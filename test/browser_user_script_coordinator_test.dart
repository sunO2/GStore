import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_user_script_coordinator.dart';
import 'package:gstore/core/webview/web_userscript.dart';
import 'package:gstore/core/webview/web_userscript_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _sample = r'''
// ==UserScript==
// @name          Coordinator Script
// @namespace     gstore.test
// @version       1.0.0
// @match         https://example.com/*
// ==/UserScript==
console.log('coordinator');
''';

Future<String> _installSample() async {
  final parsed = parseWebUserScript(_sample);
  final result = await WebUserScriptStore.instance.upsert(parsed.script!);
  return result.script.id;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebUserScriptStore.instance.debugReset();
  });

  group('令牌与注入列表', () {
    test('每脚本令牌稳定，clearTokens 后失效', () {
      final coordinator = BrowserUserScriptCoordinator();
      final first = coordinator.tokenForScript('script-a');
      expect(first, isNotEmpty);
      expect(coordinator.tokenForScript('script-a'), first);
      expect(coordinator.scriptIdForToken(first), 'script-a');
      expect(coordinator.scriptIdForToken(''), isNull);
      expect(coordinator.scriptIdForToken('unknown'), isNull);

      coordinator.clearTokens();
      expect(coordinator.tokenCount, 0);
      expect(coordinator.scriptIdForToken(first), isNull);
    });

    test('已安装脚本进入注入列表并按 id 内联令牌', () async {
      final id = await _installSample();
      final coordinator = BrowserUserScriptCoordinator();
      final scripts = coordinator.buildInjectedScripts(
        bridgeToken: 'bridge-token',
      );
      expect(scripts, hasLength(4));
      expect(scripts.first.source, contains('bridge-token'));
      final token = coordinator.tokenForScript(id);
      expect(scripts.last.source, contains(token));
      expect(scripts.last.forMainFrameOnly, isTrue);
      expect(coordinator.hasScriptKey('gstore.test::Coordinator Script'), isTrue);
      expect(coordinator.scriptsForUrl('https://example.com/page'), hasLength(1));
      expect(coordinator.scriptsForUrl(''), isEmpty);
    });
  });

  group('GM_xmlhttpRequest 边界', () {
    test('同源且脚本授权时附带净化后的 WebView Cookie', () async {
      final id = await _installSample();
      Map<String, String>? seenHeaders;
      Uri? cookieUrl;
      final coordinator = BrowserUserScriptCoordinator(
        cookieLoader: (target) async {
          cookieUrl = target;
          return const [
            (name: 'sid', value: 'abc123'),
            (name: 'broken', value: 'x\r\nInjected: 1'),
            (name: 'theme', value: 'dark'),
          ];
        },
        requester: ({
          required String method,
          required String url,
          Map<String, String>? headers,
          String? data,
          required Duration timeout,
        }) async {
          seenHeaders = headers;
          return (
            status: 200,
            statusText: 'OK',
            body: '{"ok":true}',
            headers: const <String, String>{'content-type': 'application/json'},
            url: url,
          );
        },
      );

      final response = await coordinator.handleXhr(
        const {
          'url': 'https://example.com/api',
          'method': 'POST',
          'headers': {'Authorization': 'Bearer t', 'X-Test': '1'},
          'data': 'payload',
          'timeout': 5000,
        },
        scriptId: id,
        currentUrl: 'https://example.com/page',
      );

      expect(cookieUrl?.host, 'example.com');
      expect(seenHeaders?['Cookie'], 'sid=abc123; theme=dark');
      expect(seenHeaders?['Authorization'], 'Bearer t');
      expect(response['status'], 200);
      expect(response['responseText'], '{"ok":true}');
      expect(response['finalUrl'], 'https://example.com/api');
    });

    test('跨站目标不读取也不附带 WebView Cookie', () async {
      final id = await _installSample();
      var loaderCalled = false;
      Map<String, String>? seenHeaders;
      final coordinator = BrowserUserScriptCoordinator(
        cookieLoader: (_) async {
          loaderCalled = true;
          return const [(name: 'sid', value: 'abc123')];
        },
        requester: ({
          required String method,
          required String url,
          Map<String, String>? headers,
          String? data,
          required Duration timeout,
        }) async {
          seenHeaders = headers;
          return (
            status: 200,
            statusText: 'OK',
            body: '',
            headers: const <String, String>{},
            url: url,
          );
        },
      );

      await coordinator.handleXhr(
        const {'url': 'https://evil.example.net/collect', 'timeout': 5000},
        scriptId: id,
        currentUrl: 'https://example.com/page',
      );
      expect(loaderCalled, isFalse);
      expect(seenHeaders?.containsKey('Cookie'), isFalse);
    });

    test('脚本未匹配当前页面时不附带 Cookie', () async {
      final id = await _installSample();
      var loaderCalled = false;
      final coordinator = BrowserUserScriptCoordinator(
        cookieLoader: (_) async {
          loaderCalled = true;
          return const [(name: 'sid', value: 'abc123')];
        },
        requester: ({
          required String method,
          required String url,
          Map<String, String>? headers,
          String? data,
          required Duration timeout,
        }) async =>
            (
              status: 200,
              statusText: 'OK',
              body: '',
              headers: const <String, String>{},
              url: url,
            ),
      );

      await coordinator.handleXhr(
        const {'url': 'https://other.com/api', 'timeout': 5000},
        scriptId: id,
        currentUrl: 'https://other.com/page',
      );
      expect(loaderCalled, isFalse);
    });

    test('危险协议与伪造 Cookie 请求头被拒绝', () async {
      final id = await _installSample();
      final coordinator = BrowserUserScriptCoordinator(
        requester: ({
          required String method,
          required String url,
          Map<String, String>? headers,
          String? data,
          required Duration timeout,
        }) async =>
            (
              status: 200,
              statusText: 'OK',
              body: '',
              headers: const <String, String>{},
              url: url,
            ),
      );

      await expectLater(
        coordinator.handleXhr(
          const {'url': 'file:///etc/passwd'},
          scriptId: id,
          currentUrl: 'https://example.com/page',
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        coordinator.handleXhr(
          const {
            'url': 'https://example.com/api',
            'headers': {'Cookie': 'sid=forged'},
          },
          scriptId: id,
          currentUrl: 'https://example.com/page',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
