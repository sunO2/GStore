/// WS-D 安全辅助：WebView JS Bridge 能力令牌、来源/主页白名单、
/// blob 分片下载边界，以及用户脚本 XHR 的 Cookie/请求头边界。
///
/// 这里的逻辑尽量保持为纯 Dart、无平台依赖，便于单测覆盖安全断言。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// 能力令牌 / 页内来源校验
// ---------------------------------------------------------------------------

/// 生成一枚随机的 JS Bridge 能力令牌。
///
/// 令牌只注入主框架（`forMainFrameOnly: true`）的内建脚本闭包里，不挂到
/// `window`，页面脚本与子框架无法读取或伪造。
String newWebViewBridgeToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(24, (_) => random.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// 常数时间比较，避免通过时间差猜测令牌。
bool isValidBridgeToken(Object? received, String expected) {
  if (received is! String || expected.isEmpty) return false;
  if (received.length != expected.length) return false;
  var diff = 0;
  for (var i = 0; i < received.length; i++) {
    diff |= received.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return diff == 0;
}

final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');

/// 是否是允许执行内建桥接的普通网页地址（仅 http/https 且带主机名）。
bool isAllowedWebDocumentUrl(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return false;
  final uri = Uri.tryParse(text);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  return uri.host.isNotEmpty;
}

/// 当前地址是否属于应用配置的主页（内置 / 在线主题 / 本地 HTML）。
///
/// 参数由调用方从 `WebHomeConfig` 提取，避免本安全模块依赖 Flutter/存储层：
/// * [builtin] 为内置主页时，只允许 [homeOrigin]（`https://gstore.home`）；
/// * 其余模式必须命中 `entryUrl` 本身（允许 query/hash）。
bool isAllowedHomeUrl(
  String? url, {
  required String homeOrigin,
  required bool builtin,
  required String? entryUrl,
}) {
  final text = url?.trim() ?? '';
  if (text.isEmpty) return false;
  if (builtin) {
    return text == homeOrigin ||
        text.startsWith('$homeOrigin/') ||
        text.startsWith('$homeOrigin?') ||
        text.startsWith('$homeOrigin#');
  }
  if (entryUrl == null || entryUrl.isEmpty) return false;
  return text == entryUrl ||
      text.startsWith('$entryUrl?') ||
      text.startsWith('$entryUrl#');
}

/// 当前文档是否在内建桥接允许的来源白名单内：普通 http(s) 页面或主页。
bool isAllowedDocumentUrl(
  String? raw, {
  bool builtinHome = false,
  String? homeOrigin,
  String? homeEntryUrl,
}) {
  if (isAllowedWebDocumentUrl(raw)) return true;
  if (homeOrigin == null || homeOrigin.isEmpty) return false;
  return isAllowedHomeUrl(
    raw,
    homeOrigin: homeOrigin,
    builtin: builtinHome,
    entryUrl: homeEntryUrl,
  );
}

/// 校验 `gstoreOpenLink` / 主页 `open` 等桥接入口传入的目标 URL。
///
/// 只接受 http(s)、带主机名且不带 userinfo 的地址，拒绝 javascript/file/
/// intent/data 等危险协议与内嵌凭据 URL。
Uri? parseBridgeOpenUrl(Object? raw) {
  final text = raw?.toString().trim() ?? '';
  if (text.isEmpty || _controlChars.hasMatch(text)) return null;
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty) return null;
  return uri;
}

int _effectivePort(Uri uri) {
  if (uri.hasPort) return uri.port;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return 443;
  if (scheme == 'http') return 80;
  return -1;
}

/// 两个 http(s) URL 是否同源（scheme + host + port）。
bool isSameOrigin(Uri a, Uri b) {
  final schemeA = a.scheme.toLowerCase();
  final schemeB = b.scheme.toLowerCase();
  if (schemeA != schemeB) return false;
  if (schemeA != 'http' && schemeA != 'https') return false;
  if (a.host.toLowerCase() != b.host.toLowerCase()) return false;
  return _effectivePort(a) == _effectivePort(b);
}

// ---------------------------------------------------------------------------
// blob: 下载分片边界（20MB / 分片数 / id 生命周期）
// ---------------------------------------------------------------------------

const int kBlobTransferMaxBytes = 20 * 1024 * 1024;
const int kBlobTransferMaxChunks = 256;
const int kBlobTransferMaxChunkBytes = 1024 * 1024;
const int kBlobTransferMaxActiveTransfers = 8;
const Duration kBlobTransferTtl = Duration(minutes: 2);

final RegExp _blobIdPattern = RegExp(r'^[A-Za-z0-9_.-]{1,128}$');

enum BlobChunkStatus {
  accepted,
  completed,
  rejected,
  tooLarge,
}

class BlobTransferResult {
  const BlobTransferResult({
    required this.status,
    this.bytes,
    this.name,
    this.mime,
  });

  final BlobChunkStatus status;
  final Uint8List? bytes;
  final String? name;
  final String? mime;

  bool get completed => status == BlobChunkStatus.completed;
}

class _BlobTransfer {
  _BlobTransfer({
    required this.createdAt,
    required this.name,
    required this.mime,
  });

  final DateTime createdAt;
  String name;
  String mime;
  final BytesBuilder builder = BytesBuilder(copy: false);
  int totalBytes = 0;
  int chunkCount = 0;
  int nextIndex = 0;
}

/// Dart 端的 blob 分片缓冲与边界守卫。
///
/// 页面侧 hook 只是第一道提示，真正的大小/顺序/生命周期约束都在这里执行：
/// * 单文件总大小上限 [kBlobTransferMaxBytes]（20MB）；
/// * 单块解码大小上限 [kBlobTransferMaxChunkBytes]；
/// * 分片总数上限 [kBlobTransferMaxChunks]；
/// * 同时进行中的下载上限 [kBlobTransferMaxActiveTransfers]；
/// * id 必须为安全短标识，分片必须从 index 0 连续递增；
/// * 超过 [kBlobTransferTtl] 未完成或任何非法/超限分片都会立即丢弃并清理。
class BlobTransferGuard {
  BlobTransferGuard({
    this.maxBytes = kBlobTransferMaxBytes,
    this.maxChunks = kBlobTransferMaxChunks,
    this.maxChunkBytes = kBlobTransferMaxChunkBytes,
    this.maxActiveTransfers = kBlobTransferMaxActiveTransfers,
    this.ttl = kBlobTransferTtl,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int maxBytes;
  final int maxChunks;
  final int maxChunkBytes;
  final int maxActiveTransfers;
  final Duration ttl;
  final DateTime Function() _now;

  final Map<String, _BlobTransfer> _transfers = <String, _BlobTransfer>{};

  int get activeCount => _transfers.length;

  bool hasActive(String id) => _transfers.containsKey(id);

  void clear() {
    for (final transfer in _transfers.values) {
      transfer.builder.clear();
    }
    _transfers.clear();
  }

  void sweepExpired() {
    final cutoff = _now().subtract(ttl);
    _transfers.removeWhere((_, transfer) {
      if (transfer.createdAt.isBefore(cutoff)) {
        transfer.builder.clear();
        return true;
      }
      return false;
    });
  }

  BlobTransferResult addChunk({
    required String id,
    required String data,
    required int index,
    required bool last,
    String name = '',
    String mime = '',
  }) {
    sweepExpired();
    final safeName = _clip(name.trim(), 255);
    final safeMime = _clip(mime.trim(), 128);

    if (!_blobIdPattern.hasMatch(id) || index < 0) {
      _discard(id);
      return const BlobTransferResult(status: BlobChunkStatus.rejected);
    }

    Uint8List decoded;
    try {
      decoded = data.isEmpty ? Uint8List(0) : base64Decode(data);
    } catch (_) {
      // 单块损坏就整次丢弃，避免落盘一个损坏/混淆的文件。
      _discard(id);
      return const BlobTransferResult(status: BlobChunkStatus.rejected);
    }
    if (decoded.length > maxChunkBytes) {
      _discard(id);
      return const BlobTransferResult(status: BlobChunkStatus.tooLarge);
    }

    var transfer = _transfers[id];
    if (transfer == null) {
      // 未知 id 只允许从 index 0 开始建立新传输；中途冒出的 id 直接丢弃。
      if (index != 0) {
        _discard(id);
        return const BlobTransferResult(status: BlobChunkStatus.rejected);
      }
      if (_transfers.length >= maxActiveTransfers) {
        return const BlobTransferResult(status: BlobChunkStatus.rejected);
      }
      if (decoded.length > maxBytes) {
        return const BlobTransferResult(status: BlobChunkStatus.tooLarge);
      }
      transfer = _BlobTransfer(
        createdAt: _now(),
        name: safeName.isEmpty ? '' : safeName,
        mime: safeMime,
      );
      _transfers[id] = transfer;
    } else {
      if (index != transfer.nextIndex) {
        _discard(id);
        return const BlobTransferResult(status: BlobChunkStatus.rejected);
      }
      if (transfer.chunkCount >= maxChunks) {
        _discard(id);
        return const BlobTransferResult(status: BlobChunkStatus.rejected);
      }
      if (transfer.totalBytes + decoded.length > maxBytes) {
        _discard(id);
        return const BlobTransferResult(status: BlobChunkStatus.tooLarge);
      }
      if (transfer.name.isEmpty && safeName.isNotEmpty) {
        transfer.name = safeName;
      }
      if (transfer.mime.isEmpty && safeMime.isNotEmpty) {
        transfer.mime = safeMime;
      }
    }

    if (decoded.isNotEmpty) transfer.builder.add(decoded);
    transfer.totalBytes += decoded.length;
    transfer.chunkCount += 1;
    transfer.nextIndex += 1;

    if (!last) {
      return const BlobTransferResult(status: BlobChunkStatus.accepted);
    }

    _transfers.remove(id);
    final bytes = transfer.builder.takeBytes();
    return BlobTransferResult(
      status: BlobChunkStatus.completed,
      bytes: bytes,
      name: transfer.name,
      mime: transfer.mime,
    );
  }

  void _discard(String id) {
    final transfer = _transfers.remove(id);
    transfer?.builder.clear();
  }

  static String _clip(String text, int max) =>
      text.length <= max ? text : text.substring(0, max);
}

// ---------------------------------------------------------------------------
// 用户脚本 XHR：Cookie 同源边界与请求头净化
// ---------------------------------------------------------------------------

/// 用户脚本不允许覆盖/注入的请求头。
///
/// `Cookie` 只能由 Dart 侧在目标与当前页面/脚本授权同源时附加；其余为
/// Host / 长度 / 逐跳代理头，交给底层 HTTP 客户端决定，避免请求走私与
/// 凭证伪造。`Authorization` 仍允许脚本显式传，以保留合法 API 调用能力。
const Set<String> kForbiddenUserscriptRequestHeaders = {
  'cookie',
  'set-cookie',
  'host',
  'content-length',
  'connection',
  'transfer-encoding',
  'proxy-authorization',
  'proxy-connection',
  'te',
  'trailer',
  'upgrade',
  'keep-alive',
};

final RegExp _headerNamePattern =
    RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// 校验并净化用户脚本传入的 XHR 目标 URL。
Uri parseUserscriptRequestUrl(Object? raw) {
  final text = raw?.toString().trim() ?? '';
  if (text.isEmpty || _controlChars.hasMatch(text)) {
    throw StateError('请求地址非法');
  }
  final uri = Uri.tryParse(text);
  if (uri == null) throw StateError('无法解析请求地址');
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') {
    throw StateError('只有 http(s) 地址可以请求');
  }
  if (uri.host.isEmpty) throw StateError('请求地址缺少主机名');
  if (uri.userInfo.isNotEmpty) throw StateError('请求地址不允许包含凭据');
  return uri;
}

/// 校验并净化用户脚本传入的请求头。
///
/// 危险头、非法头名、CR/LF 注入与超大请求头集合一律拒绝，而不是静默拼接。
Map<String, String> sanitizeUserscriptRequestHeaders(Object? raw) {
  if (raw == null) return <String, String>{};
  if (raw is! Map) throw StateError('headers 必须是对象');
  if (raw.length > 100) throw StateError('请求头数量过多');
  final out = <String, String>{};
  var totalLength = 0;
  for (final entry in raw.entries) {
    if (entry.key == null || entry.value == null) continue;
    final name = entry.key.toString().trim();
    final value = entry.value.toString();
    if (name.isEmpty || !_headerNamePattern.hasMatch(name)) {
      throw StateError('非法请求头名称');
    }
    if (kForbiddenUserscriptRequestHeaders.contains(name.toLowerCase())) {
      throw StateError('不允许覆盖请求头：$name');
    }
    if (_controlChars.hasMatch(value)) {
      throw StateError('请求头包含非法字符');
    }
    totalLength += name.length + value.length;
    if (totalLength > 64 * 1024) throw StateError('请求头过大');
    out[name] = value;
  }
  return out;
}

final RegExp _methodPattern = RegExp(r'^[A-Z]{1,16}$');
const Set<String> _forbiddenMethods = {'CONNECT', 'TRACE', 'TRACK'};

/// 校验并规范化 HTTP 方法。
String sanitizeUserscriptMethod(Object? raw) {
  final method = (raw?.toString().trim().toUpperCase() ?? '');
  if (method.isEmpty) return 'GET';
  if (!_methodPattern.hasMatch(method) ||
      _forbiddenMethods.contains(method)) {
    throw StateError('不支持的请求方法');
  }
  return method;
}

/// 是否允许为这次用户脚本 XHR 自动附带 WebView Cookie。
///
/// 只有同时满足以下条件才附带：
/// 1. 脚本仍然处于启用状态并匹配当前页面；
/// 2. 当前页面与目标 URL 均为 http(s) 且严格同源（scheme + host + port）；
/// 3. 目标 URL 已通过 [parseUserscriptRequestUrl] 校验（无 userinfo）。
///
/// 跨站/跨子域请求仍可发起，但不会自动拿到 WebView 中的登录 Cookie。
bool userscriptCanUseWebViewCookies({
  required Uri target,
  required String? pageUrl,
  required bool scriptAuthorized,
}) {
  if (!scriptAuthorized) return false;
  final page = Uri.tryParse(pageUrl?.trim() ?? '');
  if (page == null) return false;
  final pageScheme = page.scheme.toLowerCase();
  if ((pageScheme != 'http' && pageScheme != 'https') ||
      page.host.isEmpty ||
      page.userInfo.isNotEmpty) {
    return false;
  }
  return isSameOrigin(target, page);
}

/// 过滤 Cookie 对中的非法字符，避免 Cookie 值把 CR/LF 注入出新请求头。
String? sanitizeCookiePair(String name, String value) {
  if (name.isEmpty) return null;
  if (name.contains(RegExp(r'[\r\n;=]'))) return null;
  if (value.contains(RegExp(r'[\r\n;]'))) return null;
  return '$name=$value';
}
