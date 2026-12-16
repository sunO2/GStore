import 'package:flutter/foundation.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/strategy/IDownloadStrategy.dart';
import 'package:gstore/core/model/IDetailInfo.dart';

/// 下载策略抽象基类
/// 提供默认实现和辅助方法，子类只需实现特定逻辑
abstract class BaseDownloadStrategy implements IDownloadStrategy {
  @override
  String get strategyName => supportedChannel.code;

  @override
  Future<bool> validateRequest(DownloadRequest request) {
    if (request.url.isEmpty) {
      return Future.value(false);
    }
    final uri = Uri.tryParse(request.url);
    return Future.value(uri != null && (uri.scheme == 'http' || uri.scheme == 'https'));
  }

  @override
  Future<void>? postProcess(String savedPath, DownloadRequest request) {
    return null;
  }

  /// 辅助方法：从详情数据中提取代理配置
  String? extractProxy(IDetailInfo detailData) {
    final proxy = detailData.extra['proxy'];
    if (proxy is String) {
      return proxy.isNotEmpty ? proxy : null;
    }
    return null;
  }

  /// 辅助方法：从详情数据中提取API数据
  Map<String, dynamic>? extractApiData(IDetailInfo detailData) {
    final apiData = detailData.extra['apiData'];
    if (apiData is Map) {
      return Map<String, dynamic>.from(apiData);
    }
    return null;
  }

  /// 辅助方法：构建基础下载请求（不包含保存路径，由DownloadManager填充）
  DownloadRequest buildBaseRequest({
    required String url,
    Map<String, String>? headers,
    int? fileSize,
    String? expectedSha256,
    String? expectedSignerSha256,
  }) {
    final rawSha = expectedSha256?.trim() ?? '';
    final normalizedSha = normalizeApkSha256Hex(expectedSha256);
    if (rawSha.isNotEmpty && normalizedSha == null) {
      log('忽略非法 expectedSha256: $expectedSha256');
    }
    final rawSigner = expectedSignerSha256?.trim() ?? '';
    final normalizedSigner =
        normalizeApkSignerSha256Hex(expectedSignerSha256);
    if (rawSigner.isNotEmpty && normalizedSigner == null) {
      log('忽略非法 expectedSignerSha256: $expectedSignerSha256');
    }
    return DownloadRequest(
      url: url,
      savePath: null,
      headers: headers,
      fileSize: fileSize,
      expectedSha256: normalizedSha,
      expectedSignerSha256: normalizedSigner,
    );
  }

  /// 辅助方法：判断URL是否是完整的GitHub URL
  bool isFullGitHubUrl(String url) {
    return url.startsWith('https://github.com/') ||
        url.startsWith('https://api.github.com/') ||
        url.startsWith('https://raw.githubusercontent.com/');
  }

  /// 辅助方法：判断URL是否是GitHub releases下载URL
  bool isGitHubReleasesUrl(String url) {
    return url.contains('github.com') &&
        (url.contains('/releases/download/') ||
            url.contains('/archive/refs/tags/') ||
            url.contains('/archive/'));
  }

  /// 辅助方法：使用代理转换URL
  String? applyProxy(String originalUrl, String proxy) {
    if (proxy.isEmpty) return null;
    if (originalUrl.startsWith(proxy)) return null; // 已带代理，防二次拼（同 applyProxyIfNeeded）
    final normalizedProxy = proxy.endsWith('/') ? proxy : '$proxy/';
    if (isGitHubReleasesUrl(originalUrl)) {
      final uri = Uri.tryParse(originalUrl);
      if (uri != null && uri.path.isNotEmpty) {
        return '$normalizedProxy${uri.path.substring(1)}';
      }
    }
    if (isFullGitHubUrl(originalUrl)) return null;
    return null;
  }

  /// 辅助方法：日志输出
  void log(String message) {
    debugPrint('[$strategyName] $message');
  }
}
