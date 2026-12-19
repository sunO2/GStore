/// 下载链接预览（best-effort）。
///
/// 使用 `dart:io` [HttpClient] 先发 HEAD，解析 Content-Length /
/// Content-Disposition / Content-Type / 最终重定向 URL；HEAD 不可用或缺少
/// 长度时再发 `Range: bytes=0-0` GET 并立即关闭响应。任何超时/异常/非
/// http(s) 输入都返回 null，绝不向 UI 抛异常。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'download_link_utils.dart';

/// 预览结果（均为 best-effort，可能缺省）。
class DownloadPreviewInfo {
  final String? finalUrl;
  final String? suggestedFileName;
  final int? contentLength;
  final String? contentType;
  final bool supportsRange;

  const DownloadPreviewInfo({
    this.finalUrl,
    this.suggestedFileName,
    this.contentLength,
    this.contentType,
    this.supportsRange = false,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DownloadPreviewInfo &&
          other.finalUrl == finalUrl &&
          other.suggestedFileName == suggestedFileName &&
          other.contentLength == contentLength &&
          other.contentType == contentType &&
          other.supportsRange == supportsRange;

  @override
  int get hashCode => Object.hash(
        finalUrl,
        suggestedFileName,
        contentLength,
        contentType,
        supportsRange,
      );

  @override
  String toString() => 'DownloadPreviewInfo(finalUrl: $finalUrl, '
      'suggestedFileName: $suggestedFileName, contentLength: $contentLength, '
      'contentType: $contentType, supportsRange: $supportsRange)';
}

/// 下载链接预览服务。
class DownloadPreviewService {
  DownloadPreviewService({
    HttpClient? client,
    HttpClient Function()? clientFactory,
  })  : _externalClient = client,
        _clientFactory = clientFactory ?? HttpClient.new;

  static final DownloadPreviewService instance = DownloadPreviewService();

  static const String _defaultUserAgent = 'GStore/1.0 (Download Preview)';

  final HttpClient? _externalClient;
  final HttpClient Function() _clientFactory;
  HttpClient? _client;

  HttpClient get _httpClient =>
      _externalClient ?? (_client ??= _clientFactory());

  /// 释放底层 HttpClient 资源。
  void close() {
    final created = _client;
    _client = null;
    created?.close(force: true);
    _externalClient?.close(force: true);
  }

  /// 预览链接；任何失败返回 null，不抛异常。
  Future<DownloadPreviewInfo?> preview({
    required String url,
    Map<String, String> headers = const <String, String>{},
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final normalized = DownloadLinkUtils.validateHttpUrl(url);
    if (normalized == null) return null;

    final effectiveHeaders = _buildHeaders(headers);
    final uri = Uri.tryParse(normalized);
    if (uri == null) return null;

    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }

    try {
      DownloadPreviewInfo? head;
      final headLeft = remaining();
      if (headLeft > Duration.zero) {
        try {
          head = await _probeHead(uri, effectiveHeaders)
              .timeout(headLeft);
        } catch (error) {
          debugPrint('[DownloadPreviewService] HEAD 失败（尝试 Range）: $error');
        }
      }

      if (head != null && head.contentLength != null) {
        return head;
      }

      final rangeLeft = remaining();
      if (rangeLeft > Duration.zero) {
        try {
          final ranged =
              await _probeRange(uri, effectiveHeaders).timeout(rangeLeft);
          if (ranged != null) return ranged;
        } catch (error) {
          debugPrint('[DownloadPreviewService] Range 探测失败: $error');
        }
      }
      return head;
    } catch (error) {
      debugPrint('[DownloadPreviewService] 预览失败（返回 null）: $error');
      if (_externalClient == null) {
        // Abort any in-flight socket so a timed-out preview cannot leak.
        close();
      }
      return null;
    }
  }

  Map<String, String> _buildHeaders(Map<String, String> headers) {
    final sanitized = DownloadLinkUtils.sanitizeHeaders(headers);
    final lower = sanitized.keys.map((key) => key.toLowerCase()).toSet();
    if (!lower.contains('user-agent')) {
      sanitized['User-Agent'] = _defaultUserAgent;
    }
    if (!lower.contains('accept-encoding')) {
      sanitized['Accept-Encoding'] = 'identity';
    }
    return sanitized;
  }

  Future<DownloadPreviewInfo?> _probeHead(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final client = _httpClient;
    final request = await client.openUrl('HEAD', uri);
    _applyHeaders(request, headers);
    final response = await request.close();
    try {
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final lengthHeader =
          response.headers.value(HttpHeaders.contentLengthHeader);
      final length = int.tryParse(lengthHeader?.trim() ?? '');
      final supportsRange = _acceptsBytesRange(
        response.headers.value(HttpHeaders.acceptRangesHeader),
      );
      return DownloadPreviewInfo(
        finalUrl: _resolveFinalUrl(uri, response.redirects).toString(),
        suggestedFileName: parseContentDispositionFileName(
          response.headers.value('content-disposition'),
        ),
        contentLength: length != null && length >= 0 ? length : null,
        contentType: _cleanHeader(response.headers.value(
          HttpHeaders.contentTypeHeader,
        )),
        supportsRange: supportsRange,
      );
    } finally {
      await _cancelResponse(response);
    }
  }

  Future<DownloadPreviewInfo?> _probeRange(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final client = _httpClient;
    final request = await client.openUrl('GET', uri);
    _applyHeaders(request, headers);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
    final response = await request.close();
    try {
      final status = response.statusCode;
      if (status != HttpStatus.partialContent &&
          status != HttpStatus.ok) {
        return null;
      }
      int? contentLength;
      var supportsRange = false;
      if (status == HttpStatus.partialContent) {
        supportsRange = true;
        contentLength = _parseTotalFromContentRange(
          response.headers.value(HttpHeaders.contentRangeHeader),
        );
      } else {
        supportsRange = false;
        final length = int.tryParse(
          response.headers.value(HttpHeaders.contentLengthHeader)?.trim() ??
              '',
        );
        if (length != null && length >= 0) contentLength = length;
      }
      return DownloadPreviewInfo(
        finalUrl: _resolveFinalUrl(uri, response.redirects).toString(),
        suggestedFileName: parseContentDispositionFileName(
          response.headers.value('content-disposition'),
        ),
        contentLength: contentLength,
        contentType: _cleanHeader(response.headers.value(
          HttpHeaders.contentTypeHeader,
        )),
        supportsRange: supportsRange,
      );
    } finally {
      await _cancelResponse(response);
    }
  }

  void _applyHeaders(HttpClientRequest request, Map<String, String> headers) {
    for (final entry in headers.entries) {
      try {
        request.headers.set(entry.key, entry.value, preserveHeaderCase: true);
      } catch (_) {
        // 忽略个别非法/受限头，预览仍继续。
      }
    }
  }

  Future<void> _cancelResponse(HttpClientResponse response) async {
    try {
      final subscription = response.listen((_) {});
      await subscription.cancel();
    } catch (_) {
      // Best-effort close.
    }
  }

  static String? _cleanHeader(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool _acceptsBytesRange(String? acceptRanges) {
    if (acceptRanges == null) return false;
    return acceptRanges.toLowerCase().contains('bytes');
  }

  static Uri _resolveFinalUrl(Uri initial, List<RedirectInfo> redirects) {
    var current = initial;
    for (final redirect in redirects) {
      current = current.resolveUri(redirect.location);
    }
    return current;
  }

  static int? _parseTotalFromContentRange(String? raw) {
    if (raw == null) return null;
    // 例：`bytes 0-0/12345`，也兼容 `bytes */12345`。
    final slash = raw.lastIndexOf('/');
    if (slash < 0 || slash == raw.length - 1) return null;
    final total = raw.substring(slash + 1).trim();
    if (total == '*') return null;
    final parsed = int.tryParse(total);
    return parsed != null && parsed >= 0 ? parsed : null;
  }

  /// 解析 `Content-Disposition` 的文件名（优先 `filename*`）。
  @visibleForTesting
  static String? parseContentDispositionFileName(String? header) {
    if (header == null) return null;
    final trimmed = header.trim();
    if (trimmed.isEmpty) return null;

    // Split on ';' while respecting quoted strings.
    final parts = <String>[];
    final buffer = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < trimmed.length; i++) {
      final ch = trimmed[i];
      if (ch == '"' && (i == 0 || trimmed[i - 1] != '\\')) {
        inQuotes = !inQuotes;
        buffer.write(ch);
      } else if (ch == ';' && !inQuotes) {
        parts.add(buffer.toString());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    if (buffer.isNotEmpty) parts.add(buffer.toString());

    String? plain;
    String? extended;
    for (var i = 1; i < parts.length; i++) {
      final part = parts[i].trim();
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final key = part.substring(0, eq).trim().toLowerCase();
      var value = part.substring(eq + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.substring(1, value.length - 1);
      }
      value = value.replaceAllMapped(RegExp(r'\\(.)'), (m) => m.group(1) ?? '');
      if (key == 'filename*') {
        extended = _decodeExtendedFilename(value);
      } else if (key == 'filename') {
        plain = value;
      }
    }
    final picked = (extended != null && extended.trim().isNotEmpty)
        ? extended
        : plain;
    if (picked == null || picked.trim().isEmpty) return null;
    return DownloadLinkUtils.sanitizeFileName(picked, fallback: 'download');
  }

  static String? _decodeExtendedFilename(String value) {
    var raw = value.trim();
    if (raw.startsWith('"') && raw.endsWith('"') && raw.length >= 2) {
      raw = raw.substring(1, raw.length - 1);
    }
    final first = raw.indexOf("'");
    if (first < 0) return null;
    final second = raw.indexOf("'", first + 1);
    if (second < 0) return null;
    final encoded = raw.substring(second + 1);
    try {
      return Uri.decodeComponent(encoded);
    } catch (_) {
      try {
        final bytes = <int>[];
        var i = 0;
        while (i < encoded.length) {
          if (encoded[i] == '%' && i + 2 < encoded.length) {
            final byte = int.tryParse(
              encoded.substring(i + 1, i + 3),
              radix: 16,
            );
            if (byte == null) return null;
            bytes.add(byte);
            i += 3;
          } else {
            bytes.add(utf8.encode(encoded[i]).first);
            i++;
          }
        }
        return utf8.decode(bytes);
      } catch (_) {
        return null;
      }
    }
  }
}
