import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/tools/agent_web_tools.dart';
import 'package:gstore/core/http/cookie_sync.dart';
import 'package:gstore/core/http/unified_cookie_jar.dart';
import 'package:gstore/core/request_debug/debug_cookie_jar.dart';
import 'package:gstore/core/websearch/web_fetch_client.dart';
import 'package:gstore/core/websearch/web_search_config.dart';
import 'package:gstore/core/websearch/web_search_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    WebSearchService.debugSetInstance(null);
    // 默认用无桥接/无持久化的内存 jar，避免单测触发 WebView / 安全存储插件。
    UnifiedCookieJar.debugSetInstance(DebugCookieJar());
  });

  tearDown(() {
    WebSearchService.debugSetInstance(null);
    UnifiedCookieJar.reset();
  });

  /// 构造被测工具集，并把 [WebSearchService] 换成基于 `MockClient` 的假实现。
  AgentWebTools installTools({
    required Future<http.Response> Function(http.Request request) handler,
    String? Function()? pageUrl,
    bool confirmationSurfaceVisible = false,
    Future<String> Function(
      String question, {
      List<String>? options,
      bool multiSelect,
    })? requestConfirmation,
  }) {
    final service = WebSearchService(
      config: WebSearchConfig(enabled: true, dailyFetchQuota: 20),
      fetchClientFactory: (config) => WebFetchClient(
        client: MockClient(handler),
      ),
    );
    WebSearchService.debugSetInstance(service);
    return AgentWebTools(
      webViewToolHandler: null,
      pageUrl: pageUrl ?? () => null,
      confirmationSurfaceVisible: () => confirmationSurfaceVisible,
      requestConfirmation: requestConfirmation ??
          (question, {options, multiSelect = false}) async => '取消',
      sessionConfirmedCookies: <String>{},
    );
  }

  test('handles 覆盖 5 个 Web 工具名', () {
    final tools = installTools(handler: (_) async => http.Response('ok', 200));
    expect(
      AgentWebTools.toolNames,
      {
        'webSearch',
        'webFetch',
        'httpRequest',
        'webView',
        'requestDebug',
      },
    );
    for (final name in AgentWebTools.toolNames) {
      expect(tools.handles(name), isTrue, reason: '$name 应被处理');
    }
    expect(tools.handles('fileRead'), isFalse);
  });

  test('未知工具返回提示文本，不抛异常', () async {
    final tools = installTools(handler: (_) async => http.Response('ok', 200));
    final text = await tools.execute('unknown', <String, dynamic>{});
    expect(text, '未知 Web 工具：unknown');
  });

  test('httpRequest 拒绝模型手动传入 Authorization', () async {
    var calls = 0;
    final tools = installTools(handler: (_) async {
      calls++;
      return http.Response('should-not-run', 200);
    });

    final text = await tools.execute('httpRequest', {
      'url': 'https://example.com/api',
      'headers': {'Authorization': 'Bearer secret', 'Cookie': 'sid=abc'},
    });

    expect(text, contains('不接受手动传递'));
    expect(text, contains('Authorization'));
    expect(text, isNot(contains('Bearer secret')));
    expect(text, isNot(contains('sid=abc')));
    // 拒绝发生在发请求之前。
    expect(calls, 0);
  });

  test('httpRequest 对响应头 Set-Cookie / Authorization 脱敏', () async {
    final tools = installTools(
      handler: (_) async => http.Response(
        '{"ok":true}',
        200,
        headers: {
          'set-cookie': 'server=xyz; Path=/; HttpOnly',
          'authorization': 'Bearer top-secret',
        },
      ),
    );

    final text = await tools.execute('httpRequest', {
      'url': 'https://example.com/api',
    });

    expect(text, contains('[HTTP 200]'));
    expect(text, isNot(contains('server=xyz')));
    expect(text, isNot(contains('top-secret')));
    expect(text, contains('<redacted'));
  });

  test('页面同站点请求自动携带 Cookie', () async {
    late http.Request captured;
    final tools = installTools(
      pageUrl: () => 'https://example.com/page',
      handler: (request) async {
        captured = request;
        return http.Response('{"ok":true}', 200);
      },
    );
    final bridge = _FakeCookieBridge();
    bridge.cookies['https://example.com/api'] = [
      const SyncCookie(
        name: 'sid',
        value: 'web-login',
        domain: 'example.com',
        hostOnly: true,
        secure: true,
        httpOnly: true,
      ),
    ];
    UnifiedCookieJar.debugSetInstance(DebugCookieJar(bridge: bridge));
    addTearDown(UnifiedCookieJar.reset);

    final text = await tools.execute('httpRequest', {
      'url': 'https://example.com/api',
    });

    expect(captured.headers['cookie'], contains('sid=web-login'));
    expect(text, contains('[HTTP 200]'));
    expect(text, isNot(contains('web-login')));
  });

  test('无页面上下文时不携带 Cookie', () async {
    late http.Request captured;
    final tools = installTools(handler: (request) async {
      captured = request;
      return http.Response('{"ok":true}', 200);
    });
    final bridge = _FakeCookieBridge();
    bridge.cookies['https://example.com/api'] = [
      const SyncCookie(
        name: 'sid',
        value: 'web-login',
        domain: 'example.com',
        hostOnly: true,
      ),
    ];
    UnifiedCookieJar.debugSetInstance(DebugCookieJar(bridge: bridge));
    addTearDown(UnifiedCookieJar.reset);

    final text = await tools.execute('httpRequest', {
      'url': 'https://example.com/api',
    });

    expect(captured.headers.containsKey('cookie'), isFalse);
    expect(text, contains('[HTTP 200]'));
    expect(text, contains('未携带登录 Cookie'));
  });
}

class _FakeCookieBridge implements CookieBridgePort {
  final Map<String, List<SyncCookie>> cookies = {};
  final List<SyncCookie> written = <SyncCookie>[];

  @override
  Future<List<SyncCookie>> readCookies(Uri uri) async =>
      cookies[uri.toString()] ?? const <SyncCookie>[];

  @override
  Future<void> writeCookie(Uri uri, SyncCookie cookie) async {
    written.add(cookie);
    final list = cookies.putIfAbsent(uri.toString(), () => <SyncCookie>[]);
    list.removeWhere((item) => item.name == cookie.name);
    list.add(cookie);
  }

  @override
  Future<void> deleteCookie(Uri uri, SyncCookie cookie) async {
    cookies[uri.toString()]?.removeWhere((item) => item.name == cookie.name);
  }

  @override
  Future<void> deleteAllCookies() async {}
}
