/// A pure-data description of a single download to perform.
///
/// Produced by [DownloadStrategyManager] and consumed by the download service.
/// This is passive data only — it does not perform any orchestration,
/// queueing, or side effects on its own.
class DownloadRequest {
  final String url;
  final String? savePath;
  final Map<String, String>? headers;
  final int? fileSize;
  final bool resume;

  /// 期望下载文件 SHA-256（64 位小写 hex；由策略层归一化后透传内核）。
  final String? expectedSha256;

  /// 期望 APK 签名证书 SHA-256 指纹（归一化后由下载服务登记，安装前校验）。
  final String? expectedSignerSha256;

  /// 惰性 URL 解析：非空时每次发起请求（探测/每段/重试）前重新调用，
  /// 用于代理拼接、签名 URL 过期后重新解析等场景。返回 null 则回退 [url]。
  final String? Function()? urlProvider;

  DownloadRequest({
    required this.url,
    required this.savePath,
    this.headers,
    this.fileSize,
    this.resume = true,
    this.urlProvider,
    this.expectedSha256,
    this.expectedSignerSha256,
  });

  /// 复制当前请求并填充保存路径
  /// [savePath] 最终保存的文件路径
  DownloadRequest copyWithSavePath(String savePath) => DownloadRequest(
    url: url,
    savePath: savePath,
    headers: headers,
    fileSize: fileSize,
    resume: resume,
    urlProvider: urlProvider,
    expectedSha256: expectedSha256,
    expectedSignerSha256: expectedSignerSha256,
  );
}
