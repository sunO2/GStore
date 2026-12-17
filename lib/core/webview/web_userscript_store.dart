import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:gstore/http/rhttp_adapter.dart';

import 'package:gstore/core/webview/browser_script_repository.dart';
import 'package:gstore/core/webview/web_userscript.dart';

/// 用户脚本的持久化入口（兼容 facade）。
///
/// 2.0 起脚本体落文件库（[BrowserScriptRepository]），这里保留旧的同步
/// getter 与 `upsert/load` 语义，避免一次性改所有调用点。
/// 新代码建议直接用 [BrowserScriptRepository.instance]。
class WebUserScriptStore {
  WebUserScriptStore._({BrowserScriptRepository? repository})
      : _repository = repository ?? BrowserScriptRepository.instance;

  static final WebUserScriptStore instance = WebUserScriptStore._();

  final BrowserScriptRepository _repository;

  List<WebUserScript> get scripts => _repository.scripts;
  bool get isLoaded => _repository.isLoaded;

  List<WebUserScript> get enabledScripts => _repository.enabledScripts;

  /// 脚本库内容变化通知（安装/删除/恢复备份/切换启用/值变更等）。
  void addListener(VoidCallback listener) => _repository.addListener(listener);
  void removeListener(VoidCallback listener) =>
      _repository.removeListener(listener);

  /// 当前 URL 命中的脚本（含已停用的，用于「本页使用的脚本」面板）。
  List<WebUserScript> scriptsForUrl(String? url) =>
      _repository.scriptsForUrl(url);

  Future<void> load({bool force = false}) async {
    await _repository.load(force: force);
  }

  /// 安装 / 更新。同 `namespace + name` 视为更新：保留 id、启用状态和
  /// GM 存储值。
  Future<({WebUserScript script, bool updated})> upsert(
    WebUserScript incoming,
  ) =>
      _repository.installWithResult(incoming);

  Future<void> setEnabled(String id, bool enabled) =>
      _repository.setEnabled(id, enabled);

  Future<void> remove(String id) => _repository.remove(id);

  Future<void> setValue(String scriptId, String key, Object? value) =>
      _repository.setValue(scriptId, key, value);

  Future<void> deleteValue(String scriptId, String key) =>
      _repository.deleteValue(scriptId, key);

  @visibleForTesting
  Future<void> debugReset() => _repository.debugReset();
}

/// 下载 `.user.js` 与 `@require` 依赖。
class WebUserScriptFetcher {
  WebUserScriptFetcher._();

  static Dio? _client;

  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36 GStore/1.0';

  static Dio get _dio {
    final cached = _client;
    if (cached != null) return cached;
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
        responseType: ResponseType.plain,
        followRedirects: true,
        maxRedirects: 5,
        validateStatus: (_) => true,
        headers: const {'User-Agent': _userAgent, 'Accept': '*/*'},
      ),
    );
    // 脚本来自任意站点，不复用「允许坏证书」的下载栈。
    dio.httpClientAdapter = RhttpAdapter(allowBadCertificate: false);
    _client = dio;
    return dio;
  }

  /// 抓取脚本原文。失败抛异常（由 UI 层转成提示）。
  static Future<String> fetchText(String url) async {
    final response = await _dio.get<String>(url);
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      throw StateError('HTTP $status');
    }
    final text = response.data ?? '';
    if (text.isEmpty) throw StateError('响应为空');
    if (text.length > kWebUserScriptMaxBytes) {
      throw StateError('脚本太大（超过 8MB）');
    }
    return text;
  }

  /// `GM_xmlhttpRequest` 的底层请求（携带调用方给的 Cookie / 头）。
  static Future<
      ({
        int status,
        String statusText,
        String body,
        Map<String, String> headers,
        String url,
      })> request({
    required String method,
    required String url,
    Map<String, String>? headers,
    String? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final response = await _dio.request<String>(
      url,
      data: data,
      options: Options(
        method: method.toUpperCase(),
        headers: headers,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        responseType: ResponseType.plain,
      ),
    );
    return (
      status: response.statusCode ?? 0,
      statusText: response.statusMessage ?? '',
      body: response.data ?? '',
      headers: {
        for (final entry in response.headers.map.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value.join(', '),
      },
      url: response.realUri.toString(),
    );
  }

  /// 抓取并解析，顺带把 `@require` 抓下来拼进 prelude。
  static Future<WebUserScriptParseResult> fetch(String url) async {
    final text = await fetchText(url);
    final parsed = parseWebUserScript(text, sourceUrl: url);
    final script = parsed.script;
    if (script == null) return parsed;
    if (script.requires.isEmpty) return parsed;

    final buffer = StringBuffer();
    for (final require in script.requires) {
      final target = Uri.tryParse(require);
      if (target == null ||
          (target.scheme != 'http' && target.scheme != 'https')) {
        continue;
      }
      try {
        final code = await fetchText(require);
        buffer
          ..writeln('/* @require $require */')
          ..writeln(code)
          ..writeln(';');
      } catch (error) {
        debugPrint('WebUserScriptFetcher: @require 失败 $require - $error');
      }
    }
    return WebUserScriptParseResult(
      script: script.copyWith(prelude: buffer.toString()),
    );
  }
}
