/// 用户脚本协调器：每脚本能力令牌、注入列表构建/刷新、安装/存储委托，
/// 以及 `GM_xmlhttpRequest` 的同源 Cookie 与请求头边界。
///
/// 从 `BrowserTabPageState` 抽出，保持安全语义不变：
/// * 令牌只出现在主框架脚本闭包里，桥调用按令牌反查脚本；
/// * 脚本必须仍启用且匹配当前页面，才能走桥接操作或附带 WebView Cookie；
/// * 只有目标与当前页面严格同源时才自动附带 WebView Cookie。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'browser_injected_scripts.dart';
import 'web_userscript.dart';
import 'web_userscript_store.dart';
import 'webview_bridge_security.dart';

typedef BrowserCookiePair = ({String name, String? value});
typedef BrowserCookieLoader = Future<List<BrowserCookiePair>> Function(
  Uri target,
);

typedef BrowserUserscriptResponse = ({
  int status,
  String statusText,
  String body,
  Map<String, String> headers,
  String url,
});

typedef BrowserUserscriptRequester = Future<BrowserUserscriptResponse>
    Function({
  required String method,
  required String url,
  Map<String, String>? headers,
  String? data,
  required Duration timeout,
});

class BrowserUserScriptCoordinator {
  BrowserUserScriptCoordinator({
    WebUserScriptStore? store,
    this.cookieLoader,
    BrowserUserscriptRequester? requester,
  })  : _store = store ?? WebUserScriptStore.instance,
        _requester = requester ?? _requestUserscript;

  final WebUserScriptStore _store;
  final BrowserCookieLoader? cookieLoader;
  final BrowserUserscriptRequester _requester;

  /// 每个脚本一枚 token，只出现在注入脚本的闭包里；桥调用据此反查脚本。
  final Map<String, String> _tokens = <String, String>{};

  int get tokenCount => _tokens.length;

  Future<void> load({bool force = false}) => _store.load(force: force);

  Future<WebUserScriptParseResult> fetchScript(String url) =>
      WebUserScriptFetcher.fetch(url);

  Future<({WebUserScript script, bool updated})> upsert(
    WebUserScript script,
  ) =>
      _store.upsert(script);

  Future<void> setValue(String scriptId, String key, Object? value) =>
      _store.setValue(scriptId, key, value);

  Future<void> deleteValue(String scriptId, String key) =>
      _store.deleteValue(scriptId, key);

  bool hasScriptKey(String key) =>
      _store.scripts.any((item) => item.key == key);

  List<WebUserScript> scriptsForUrl(String? url) =>
      _store.scriptsForUrl(url == null || url.isEmpty ? null : url);

  String tokenForScript(String scriptId) =>
      _tokens.putIfAbsent(scriptId, newUserScriptToken);

  String? scriptIdForToken(String token) {
    if (token.isEmpty) return null;
    for (final entry in _tokens.entries) {
      if (entry.value == token) return entry.key;
    }
    return null;
  }

  WebUserScript? scriptById(String id) {
    for (final script in _store.scripts) {
      if (script.id == id) return script;
    }
    return null;
  }

  bool isAuthorizedForUrl(WebUserScript? script, String url) =>
      script != null && script.enabled && script.matchesUrl(url);

  void clearTokens() => _tokens.clear();

  List<UserScript> buildInjectedScripts({required String bridgeToken}) =>
      buildBrowserInjectedScripts(
        bridgeToken: bridgeToken,
        enabledScripts: _store.enabledScripts,
        tokenForScript: tokenForScript,
      );

  /// 重建注入列表：GM_setValue 的值是内联进脚本的，页面加载后刷新一次，
  /// 下一次导航就能读到最新值。
  Future<void> refresh(
    InAppWebViewController? controller, {
    required String bridgeToken,
  }) async {
    if (controller == null) return;
    try {
      await controller.removeAllUserScripts();
      for (final script in buildInjectedScripts(bridgeToken: bridgeToken)) {
        await controller.addUserScript(userScript: script);
      }
    } catch (error) {
      debugPrint('WebPage: 刷新用户脚本失败 - $error');
    }
  }

  /// `GM_xmlhttpRequest`：校验目标/请求头，且只在同源授权时附带 WebView Cookie。
  Future<Map<String, Object?>> handleXhr(
    Map<String, Object?> payload, {
    required String scriptId,
    required String currentUrl,
  }) async {
    final uri = parseUserscriptRequestUrl(payload['url']);
    final method = sanitizeUserscriptMethod(payload['method']);
    final headers = sanitizeUserscriptRequestHeaders(payload['headers']);
    final script = scriptById(scriptId);
    final authorized = isAuthorizedForUrl(script, currentUrl);
    // 仅当目标与当前页面严格同源且脚本仍获授权时，才附带 WebView Cookie；
    // 跨站/跨子域请求退化为匿名请求，避免脚本借 GM_xmlhttpRequest 读取他站 Cookie。
    if (userscriptCanUseWebViewCookies(
      target: uri,
      pageUrl: currentUrl,
      scriptAuthorized: authorized,
    )) {
      try {
        final loader = cookieLoader ?? _loadWebViewCookies;
        final cookies = await loader(uri);
        final pairs = <String>[];
        for (final cookie in cookies) {
          final pair = sanitizeCookiePair(cookie.name, cookie.value ?? '');
          if (pair != null) pairs.add(pair);
        }
        if (pairs.isNotEmpty) {
          headers['Cookie'] = pairs.join('; ');
        }
      } catch (_) {
        // 读不到 Cookie 就退化成匿名请求。
      }
    }
    final timeoutMs = (payload['timeout'] as num?)?.toInt() ?? 30000;
    final response = await _requester(
      method: method,
      url: uri.toString(),
      headers: headers,
      data: payload['data']?.toString(),
      timeout: Duration(milliseconds: timeoutMs.clamp(1000, 120000)),
    );
    return {
      'status': response.status,
      'statusText': response.statusText,
      'responseText': response.body,
      'responseHeaders': response.headers,
      'finalUrl': response.url,
    };
  }

  static Future<List<BrowserCookiePair>> _loadWebViewCookies(Uri target) async {
    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(target.toString()),
    );
    return [
      for (final cookie in cookies)
        (name: cookie.name, value: cookie.value?.toString() ?? ''),
    ];
  }

  static Future<BrowserUserscriptResponse> _requestUserscript({
    required String method,
    required String url,
    Map<String, String>? headers,
    String? data,
    required Duration timeout,
  }) async {
    final response = await WebUserScriptFetcher.request(
      method: method,
      url: url,
      headers: headers,
      data: data,
      timeout: timeout,
    );
    return (
      status: response.status,
      statusText: response.statusText,
      body: response.body,
      headers: response.headers,
      url: response.url,
    );
  }
}
