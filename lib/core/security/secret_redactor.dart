/// 统一敏感信息脱敏。
///
/// 给模型、日志、trace、会话持久化、导出、UI 详情共用同一套规则，避免
/// 每个出口各写一份 `if (header == 'cookie')` 而漏掉某一条链路。
///
/// 原则：
/// - 只替换值，保留键/结构，方便模型理解“这里有一个 Cookie/Token”；
/// - Cookie 只告诉模型数量与域名，不返回值；
/// - 不试图做“完美”的 secret 扫描，优先覆盖 HTTP 头、JSON 字段、URL query
///   和常见的 `key=value` 文本形态。
library;

import 'dart:convert';

class SecretRedactor {
  SecretRedactor._();

  static const String placeholder = '<redacted>';

  /// 需要脱敏的 HTTP 头（小写）。
  static const Set<String> sensitiveHeaders = {
    'authorization',
    'cookie',
    'set-cookie',
    'proxy-authorization',
    'x-api-key',
    'x-auth-token',
    'api-key',
    'token',
    'x-csrf-token',
    'x-xsrf-token',
    'x-session-token',
    'x-amz-security-token',
  };

  /// 需要脱敏的 JSON/query 键（小写，允许包含 `-`/`_`）。
  static const Set<String> sensitiveKeys = {
    'authorization',
    'cookie',
    'set-cookie',
    'proxy-authorization',
    'x-api-key',
    'x-auth-token',
    'api-key',
    'api_key',
    'apikey',
    'token',
    'access_token',
    'refresh_token',
    'id_token',
    'auth_token',
    'session',
    'sessionid',
    'session_id',
    'password',
    'passwd',
    'secret',
    'csrf',
    'xsrf',
    'x-csrf-token',
    'x-xsrf-token',
    'x-session-token',
    'x-amz-security-token',
  };

  static bool isSensitiveHeader(String name) =>
      sensitiveHeaders.contains(name.trim().toLowerCase());

  static bool isSensitiveKey(String key) {
    final normalized = key.trim().toLowerCase();
    return sensitiveKeys.contains(normalized) ||
        sensitiveKeys.contains(normalized.replaceAll('-', '_'));
  }

  /// 单头脱敏；Cookie/Set-Cookie 用数量摘要，其余用占位符。
  static String redactHeaderValue(String name, String value) {
    if (!isSensitiveHeader(name)) return value;
    final lower = name.trim().toLowerCase();
    if (lower == 'cookie' || lower == 'set-cookie') {
      return summarizeCookies(value);
    }
    return placeholder;
  }

  static Map<String, String> redactHeaders(Map<String, String> headers) => {
        for (final entry in headers.entries)
          entry.key: redactHeaderValue(entry.key, entry.value),
      };

  /// `a=1; b=2` → `<redacted: 2 cookies>`；空值返回 `<redacted>`。
  static String summarizeCookies(String raw) {
    final count = raw
        .split(';')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .length;
    if (count == 0) return placeholder;
    return '<redacted: $count cookies>';
  }

  /// 递归脱敏 JSON/Map/List；非 Map/List 原样返回。
  ///
  /// [redactStrings] = true 时对字符串值再跑 [redactText]（日志/存档用）。
  static Object? redactJson(Object? value, {bool redactStrings = false}) {
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          entry.key.toString(): isSensitiveKey(entry.key.toString())
              ? placeholder
              : redactJson(entry.value, redactStrings: redactStrings),
      };
    }
    if (value is Iterable) {
      return [
        for (final item in value)
          redactJson(item, redactStrings: redactStrings),
      ];
    }
    if (redactStrings && value is String) return redactText(value);
    return value;
  }

  /// HTTP body：优先按 JSON 深脱敏，失败则按文本脱敏。
  static String redactBody(String body) {
    if (body.isEmpty) return body;
    try {
      final decoded = jsonDecode(body);
      return jsonEncode(redactJson(decoded, redactStrings: true));
    } catch (_) {
      return redactText(body);
    }
  }

  /// 文本脱敏：HTTP 头行、Bearer、敏感 key=value。
  ///
  /// 不做模糊关键词替换，避免把“token 数量 3”这类正常文本也打码。
  static String redactText(String text) {
    if (text.isEmpty) return text;

    var out = text.replaceAllMapped(
      RegExp(
        r'^(\s*(?:cookie|set-cookie|authorization|proxy-authorization|'
        r'x-api-key|x-auth-token|api-key|token|x-csrf-token|x-xsrf-token|'
        r'x-session-token|x-amz-security-token)\s*:\s*)(.*)$',
        caseSensitive: false,
        multiLine: true,
      ),
      (match) {
        final name = match.group(1)!.toLowerCase();
        final value = match.group(2) ?? '';
        if (name.contains('cookie')) {
          return '${match.group(1)}${summarizeCookies(value)}';
        }
        return '${match.group(1)}$placeholder';
      },
    );

    out = out.replaceAll(
      RegExp(
        r'\bBearer\s+[A-Za-z0-9._~+/=-]+',
        caseSensitive: false,
      ),
      'Bearer $placeholder',
    );

    out = out.replaceAllMapped(
      RegExp(
        r'''(\b(?:access_token|refresh_token|id_token|auth_token|'''
        r'''api[_-]?key|x-api-key|session[_-]?id|csrf|xsrf|password|passwd|'''
        r'''secret)\b\s*[=:]\s*)("[^"]*"|'[^']*'|[^&\s,;]+)''',
        caseSensitive: false,
      ),
      (match) => '${match.group(1)}$placeholder',
    );

    // JSON 形态：`"api_key": "k1"` / `'password': 'x'`。
    out = out.replaceAllMapped(
      RegExp(
        r'''(["'](?:access_token|refresh_token|id_token|auth_token|'''
        r'''api[_-]?key|x-api-key|session[_-]?id|csrf|xsrf|password|passwd|'''
        r'''secret)["']\s*:\s*)("[^"]*"|'[^']*'|[^,}\s]+)''',
        caseSensitive: false,
      ),
      (match) => '${match.group(1)}$placeholder',
    );
    return out;
  }

  /// URL 查询参数脱敏；host/path/普通参数保持原样。
  static String redactUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasQuery) return raw;
    final redacted = <String, dynamic>{};
    uri.queryParametersAll.forEach((key, values) {
      redacted[key] = isSensitiveKey(key)
          ? const [placeholder]
          : values;
    });
    try {
      return uri.replace(queryParameters: redacted).toString();
    } catch (_) {
      return raw;
    }
  }
}
