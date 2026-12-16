/// 请求编辑器的纯逻辑构造/转换辅助（草稿组合、Cookie 头合并、请求体提示）。
library;

import 'package:gstore/core/request_debug/request_debug.dart';

/// 组合认证草稿。
DebugAuth? buildRequestEditorAuth({
  required DebugAuthType authType,
  required String username,
  required String password,
  required String token,
  required String apiKeyName,
  required String apiKeyValue,
  required String apiKeyIn,
}) {
  switch (authType) {
    case DebugAuthType.none:
      return null;
    case DebugAuthType.basic:
      return DebugAuth(
        type: DebugAuthType.basic,
        username: username,
        password: password,
      );
    case DebugAuthType.bearer:
      return DebugAuth(type: DebugAuthType.bearer, token: token);
    case DebugAuthType.apiKey:
      return DebugAuth(
        type: DebugAuthType.apiKey,
        apiKeyName: apiKeyName,
        apiKeyValue: apiKeyValue,
        apiKeyIn: apiKeyIn,
      );
  }
}

/// 组合完整请求草稿（URL 查询移入 `query[]`，`url` 只留 path + `#fragment`）。
DebugRequest buildRequestEditorDraft({
  required String id,
  required String name,
  required String method,
  required String urlText,
  required List<DebugHeader> headers,
  required List<DebugQueryParam> query,
  required String body,
  required DebugBodyKind bodyKind,
  required DebugBinarySource binarySource,
  required List<DebugMultipartField> multipartFields,
  required DebugResponseOverride? overrides,
  required DebugAuth? auth,
  required List<DebugCookie> cookies,
  required String? collectionId,
  required int timeoutMs,
  required bool followRedirects,
  required bool useCookieJar,
  required bool skipTlsVerify,
  DebugHttpDnsConfig? httpDns,
}) {
  final parsed = parseUrlQuery(urlText.trim());
  final url = rebuildUrl(
    parsed.base,
    parsed.fragment,
    const <DebugQueryParam>[],
  );
  return DebugRequest(
    id: id,
    name: name.trim(),
    method: method,
    url: url,
    headers: headers,
    query: query,
    body: body,
    bodyKind: bodyKind,
    binarySource: binarySource,
    binaryFilePath: binarySource == DebugBinarySource.file ? body.trim() : null,
    multipartFields: multipartFields,
    overrides: overrides,
    auth: auth,
    cookies: cookies,
    collectionId: collectionId,
    timeoutMs: timeoutMs,
    followRedirects: followRedirects,
    useCookieJar: useCookieJar,
    skipTlsVerify: skipTlsVerify,
    httpDns: httpDns,
  );
}

/// 把编辑器显式 cookie 组合为 `Cookie` 头值（跳过空名；同名保留首个）。
///
/// **不**解析 cookie 内 `{{var}}`（与认证约定一致）。
String requestEditorCookieHeader(List<DebugCookie> cookies) {
  final parts = <String>[];
  final seen = <String>{};
  for (final cookie in cookies) {
    final name = cookie.name.trim();
    if (name.isEmpty || !seen.add(name)) continue;
    parts.add('$name=${cookie.value}');
  }
  return parts.join('; ');
}

/// 把显式 cookie 头并入 [headers]：命中同名 `Cookie` 头则与之合并（编辑器
/// 条目优先），否则追加。
List<DebugHeader> withRequestEditorCookieHeader(
  List<DebugHeader> headers,
  String cookieHeader,
) {
  final next = <DebugHeader>[];
  var replaced = false;
  for (final header in headers) {
    if (!replaced && header.name.toLowerCase() == 'cookie') {
      final merged = DebugCookieJar.mergeCookieHeader(
        cookieHeader,
        header.value,
      );
      next.add(
        DebugHeader(name: header.name, value: merged, enabled: header.enabled),
      );
      replaced = true;
    } else {
      next.add(header);
    }
  }
  if (!replaced) {
    next.add(DebugHeader(name: 'Cookie', value: cookieHeader));
  }
  return next;
}

/// 返回首个启用的 `Content-Type` 值（大小写不敏感；无则 `null`）。
String? requestEditorExplicitContentType(List<DebugHeader> headers) {
  for (final header in headers) {
    if (header.enabled &&
        header.name.trim().toLowerCase() == 'content-type' &&
        header.value.isNotEmpty) {
      return header.value;
    }
  }
  return null;
}

/// 请求体输入框的提示文案（随 `bodyKind` / 二进制来源变化）。
String requestEditorBodyHintText(
  DebugBodyKind bodyKind,
  DebugBinarySource binarySource,
) {
  switch (bodyKind) {
    case DebugBodyKind.multipart:
      return '每行一个字段：name=value';
    case DebugBodyKind.binary:
      switch (binarySource) {
        case DebugBinarySource.raw:
          return '原始文本（按 UTF-8 字节发送）';
        case DebugBinarySource.hex:
          return '十六进制，如 0a ff 10';
        case DebugBinarySource.base64:
          return 'Base64 文本';
        case DebugBinarySource.file:
          return '本地文件绝对路径';
      }
    case DebugBodyKind.formUrlEncoded:
      return '如 a=1&b=hello world';
    case DebugBodyKind.json:
    case DebugBodyKind.text:
    case DebugBodyKind.none:
      return '请求体';
  }
}
