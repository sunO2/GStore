import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 下载落盘路径的**唯一**解析规则。
///
/// 必须被所有下载实现共用：换内核（Dart / Rust）绝不能让文件落到不同目录，
/// 否则安装流程和用户都找不到文件——这是"看不见文件"这类问题的根因。
class DownloadPaths {
  DownloadPaths._();

  /// 解析最终落盘路径。
  ///
  /// - [saveFileName] 是**绝对路径**时直接采用（调用方显式指定）
  /// - 否则落在传入的 `docsDir`（生产环境由 `DownloadDirectoryResolver`
  ///   统一解析：默认是**应用私有 `files/` 目录**，即
  ///   `getApplicationSupportDirectory()` = `/data/user/0/<pkg>/files`；
  ///   配置为 `app_subdir` 时为该目录下的安全子目录；配置为外部模式时为经
  ///   原生写探针校验后的 canonical 外部目录）下的 [fileName]
  ///
  /// 安装/分享链路通过 `GStoreFileProvider` 动态根覆盖下载目录（私有
  /// `files/`、`cache/`、`no_backup/`、应用专属外部目录、公共 `Download`
  /// 及已同步的配置外部根）。FileProvider 根目录必须包含 APK，否则
  /// `GStoreFileProvider.getUriForFile` 会抛异常；而本地 `gstore/app_installer`
  /// 通道若异常被吞掉 → 我们仍报告"已发起安装"，系统安装界面却永远不出现，
  /// 90 秒后只能超时。`getApplicationDocumentsDirectory()`（`app_flutter`）
  /// 不在动态根内，因此默认**刻意不使用**。
  ///
  /// [downloadsDirProvider] / [docsDirProvider] 是**仅测试使用**的注入接缝：
  /// 传入时仍按原优先级生效（下载目录优先，取不到时退回文档目录），
  /// `test/fixtures/download_path_cases.json` 依赖该行为；不传时生产环境直接
  /// 使用 `getApplicationSupportDirectory()`，其 `files/` 目录被
  /// `GStoreFileProvider` 动态根覆盖。
  static Future<String> resolveSavePath({
    String? saveFileName,
    required String fileName,
    Future<Directory?> Function()? downloadsDirProvider,
    Future<Directory> Function()? docsDirProvider,
  }) async {
    if (saveFileName != null && saveFileName.startsWith('/')) {
      return saveFileName;
    }
    final injectedDownloadDir =
        downloadsDirProvider == null ? null : await downloadsDirProvider();
    final dir = injectedDownloadDir ??
        await (docsDirProvider ?? getApplicationSupportDirectory)();
    return '${dir.path}/$fileName';
  }
}
