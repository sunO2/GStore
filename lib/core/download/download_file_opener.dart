/// 下载文件打开/分享封装（`gstore/system_intent` 的 `openFile` / `shareFile`）。
///
/// 通过宿主 `MainActivity` 的 `gstore/system_intent` 通道，以
/// `Intent.ACTION_VIEW` 打开已下载文件，或以 `Intent.ACTION_SEND` +
/// `FileProvider` Uri 调起系统分享面板。
/// 空路径 / 平台通道缺失 / 异常一律降级为 `false`，绝不向 UI 抛异常。
library;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;

/// 已下载文件的系统打开入口（可注入 [MethodChannel] 便于测试）。
class DownloadFileOpener {
  DownloadFileOpener._();

  /// 通道名（与 `MainActivity.kt` 的 `CHANNEL` 常量一致）。
  static const String channelName = 'gstore/system_intent';

  /// 宿主通道；测试可替换为 mock 通道。
  @visibleForTesting
  static MethodChannel channel = const MethodChannel(channelName);

  /// 打开本地文件。返回宿主是否成功调起 `ACTION_VIEW`。
  ///
  /// [mimeType] 为空时按 [path] 扩展名推断，未知扩展名回落
  /// `application/octet-stream`。
  static Future<bool> openFile(String path, {String? mimeType}) async {
    final trimmedPath = path.trim();
    if (trimmedPath.isEmpty) {
      debugPrint('[DownloadFileOpener] openFile 跳过：路径为空');
      return false;
    }
    final resolvedMime = (mimeType != null && mimeType.trim().isNotEmpty)
        ? mimeType.trim()
        : mimeTypeForPath(trimmedPath);
    try {
      final ok = await channel.invokeMethod<bool>('openFile', <String, dynamic>{
        'path': trimmedPath,
        'mimeType': resolvedMime,
      });
      return ok ?? false;
    } catch (error) {
      debugPrint('[DownloadFileOpener] openFile 失败（降级 false）: $error');
      return false;
    }
  }

  /// 分享本地文件（经 `FileProvider` Uri 调起系统分享面板）。
  ///
  /// [mimeType] 为空时按 [path] 扩展名推断，未知扩展名回落
  /// `application/octet-stream`。返回宿主是否成功调起分享面板。
  static Future<bool> shareFile(
    String path, {
    String? mimeType,
    String? title,
    String? subject,
  }) async {
    final trimmedPath = path.trim();
    if (trimmedPath.isEmpty) {
      debugPrint('[DownloadFileOpener] shareFile 跳过：路径为空');
      return false;
    }
    final resolvedMime = (mimeType != null && mimeType.trim().isNotEmpty)
        ? mimeType.trim()
        : mimeTypeForPath(trimmedPath);
    try {
      final ok = await channel.invokeMethod<bool>('shareFile', <String, dynamic>{
        'path': trimmedPath,
        'mimeType': resolvedMime,
        'title': title,
        'subject': subject,
      });
      return ok ?? false;
    } catch (error) {
      debugPrint('[DownloadFileOpener] shareFile 失败（降级 false）: $error');
      return false;
    }
  }

  /// 按文件扩展名推断 MIME 类型（大小写无关）。
  static String mimeTypeForPath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return _defaultMimeType;
    final ext = path.substring(dot + 1).toLowerCase();
    return _mimeTypes[ext] ?? _defaultMimeType;
  }

  static const String _defaultMimeType = 'application/octet-stream';

  static const Map<String, String> _mimeTypes = <String, String>{
    'apk': 'application/vnd.android.package-archive',
    'pdf': 'application/pdf',
    'zip': 'application/zip',
    'rar': 'application/vnd.rar',
    '7z': 'application/x-7z-compressed',
    'tar': 'application/x-tar',
    'gz': 'application/gzip',
    'txt': 'text/plain',
    'log': 'text/plain',
    'md': 'text/markdown',
    'csv': 'text/csv',
    'json': 'application/json',
    'xml': 'application/xml',
    'html': 'text/html',
    'htm': 'text/html',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'svg': 'image/svg+xml',
    'mp4': 'video/mp4',
    'mkv': 'video/x-matroska',
    'webm': 'video/webm',
    'mp3': 'audio/mpeg',
    'wav': 'audio/wav',
    'ogg': 'audio/ogg',
    'flac': 'audio/flac',
    'm4a': 'audio/mp4',
    'doc': 'application/msword',
    'docx':
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx':
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx':
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'epub': 'application/epub+zip',
  };
}
