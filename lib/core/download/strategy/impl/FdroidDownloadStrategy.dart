import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/strategy/BaseDownloadStrategy.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';

/// F-Droid 渠道下载策略
/// 处理 F-Droid 应用市场的下载逻辑
/// - 直接使用原始 URL（F-Droid 提供直链）
/// - 无需特殊 headers
/// - 透传索引中的文件 SHA-256 与期望签名者指纹（若存在）
class FdroidDownloadStrategy extends BaseDownloadStrategy {
  @override
  ChannelType get supportedChannel => ChannelType.fdroid;

  @override
  String get strategyName => 'fdroid_download';

  @override
  Future<DownloadRequest?> createRequest(
    DownloadInfo downloadInfo,
    IDetailInfo detailData,
  ) async {
    log('创建下载请求: url=${downloadInfo.url}, name=${downloadInfo.name}');

    // F-Droid 提供直链下载，无需转换 URL
    log('使用 F-Droid 直链: ${downloadInfo.url}');

    // 更新页/缓存恢复的 DownloadInfo 可能缺失完整字段：按文件名回查详情中的
    // 同一条下载项，补齐 sha256 / signer 作为兜底。
    DownloadInfo? matched;
    for (final candidate in detailData.downloads) {
      if (candidate.name == downloadInfo.name ||
          (downloadInfo.url.isNotEmpty && candidate.url == downloadInfo.url)) {
        matched = candidate;
        break;
      }
    }

    final expectedSha256 =
        downloadInfo.resolvedExpectedSha256 ?? matched?.resolvedExpectedSha256;
    final expectedSignerSha256 =
        downloadInfo.resolvedExpectedSignerSha256 ??
        matched?.resolvedExpectedSignerSha256;

    if (downloadInfo.expectedSha256?.trim().isNotEmpty == true &&
        downloadInfo.resolvedExpectedSha256 == null &&
        matched?.resolvedExpectedSha256 == null) {
      log('忽略非法 expectedSha256: ${downloadInfo.expectedSha256}');
    }
    if (downloadInfo.hash?.trim().isNotEmpty == true &&
        downloadInfo.resolvedExpectedSha256 == null &&
        matched?.resolvedExpectedSha256 == null) {
      log(
        '忽略非法/非 sha256 哈希: hashType=${downloadInfo.hashType} hash=${downloadInfo.hash}',
      );
    }

    return buildBaseRequest(
      url: downloadInfo.url,
      fileSize: downloadInfo.size,
      expectedSha256: expectedSha256,
      expectedSignerSha256: expectedSignerSha256,
    );
  }
}
