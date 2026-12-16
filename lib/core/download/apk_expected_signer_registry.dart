import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'apk_integrity.dart';

/// 一次下载绑定的期望签名证书指纹（已归一化）。
@immutable
class ExpectedApkSigner {
  const ExpectedApkSigner({
    required this.expectedSignerSha256,
    required this.filePath,
    this.appId,
    this.version,
    this.fileName,
  });

  /// 归一化后的 64 位小写 SHA-256 签名证书指纹。
  final String expectedSignerSha256;
  final String filePath;
  final String? appId;
  final String? version;
  final String? fileName;

  @override
  String toString() =>
      'ExpectedApkSigner(path: $filePath, signer: $expectedSignerSha256, '
      'appId: $appId, version: $version, fileName: $fileName)';
}

/// 发起下载时登记的「期望 APK 签名指纹」内存注册表。
///
/// 下载内核（Rust）未持久化期望签名者信息，因此这里在 [RustDownloadService]
/// 启动下载时登记，供 [InstallManager] 在真正执行安装前查询并校验 APK 的
/// 签名证书。进程重启后内存登记会丢失：缺失期望签名者时安装路径按既有
/// 行为放行（不影响 GitHub/vivo 等无期望签名来源），仅失去本次新增校验。
class ApkExpectedSignerRegistry {
  ApkExpectedSignerRegistry._();

  static final ApkExpectedSignerRegistry instance =
      ApkExpectedSignerRegistry._();

  final Map<String, ExpectedApkSigner> _byPath = <String, ExpectedApkSigner>{};
  final Map<String, ExpectedApkSigner> _byCompatibleKey =
      <String, ExpectedApkSigner>{};

  static String _normalizePath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return trimmed;
    return p.normalize(trimmed);
  }

  static String? _compositeKey(
    String? appId,
    String? version,
    String? fileName,
  ) {
    final a = appId?.trim() ?? '';
    final v = version?.trim() ?? '';
    final f = fileName?.trim() ?? '';
    if (a.isEmpty || v.isEmpty || f.isEmpty) return null;
    return '$a\u0000$v\u0000$f';
  }

  /// 登记一次下载的期望签名者；[expectedSignerSha256] 为空或非法时清除该路径/
  /// 组合键上的旧登记（避免旧下载的期望污染新的下载）。
  void register({
    required String filePath,
    String? appId,
    String? version,
    String? fileName,
    String? expectedSignerSha256,
  }) {
    final normalizedPath = _normalizePath(filePath);
    final raw = expectedSignerSha256?.trim() ?? '';
    final normalizedSigner = normalizeApkSignerSha256Hex(expectedSignerSha256);
    if (raw.isNotEmpty && normalizedSigner == null) {
      debugPrint(
        'ApkExpectedSignerRegistry: 期望签名指纹非法，忽略 - '
        'path=$filePath raw=$expectedSignerSha256',
      );
    }

    _removeByPath(normalizedPath);
    final composite = _compositeKey(appId, version, fileName);
    if (composite != null) {
      _byCompatibleKey.remove(composite);
    }
    if (normalizedSigner == null) return;

    final entry = ExpectedApkSigner(
      expectedSignerSha256: normalizedSigner,
      filePath: normalizedPath,
      appId: appId?.trim(),
      version: version?.trim(),
      fileName: fileName?.trim(),
    );
    if (normalizedPath.isNotEmpty) {
      _byPath[normalizedPath] = entry;
    }
    if (composite != null) {
      _byCompatibleKey[composite] = entry;
    }
  }

  void _removeByPath(String normalizedPath) {
    final removed = _byPath.remove(normalizedPath);
    if (removed != null) {
      final composite = _compositeKey(
        removed.appId,
        removed.version,
        removed.fileName,
      );
      if (composite != null) {
        final current = _byCompatibleKey[composite];
        if (current != null && current.filePath == normalizedPath) {
          _byCompatibleKey.remove(composite);
        }
      }
    }
  }

  /// 查询期望签名者：优先按规范化文件路径；未命中时按 appId+version+fileName。
  ExpectedApkSigner? lookup({
    required String filePath,
    String? appId,
    String? version,
    String? fileName,
  }) {
    final normalizedPath = _normalizePath(filePath);
    if (normalizedPath.isNotEmpty) {
      final byPath = _byPath[normalizedPath];
      if (byPath != null) return byPath;
    }
    final composite = _compositeKey(appId, version, fileName);
    if (composite == null) return null;
    return _byCompatibleKey[composite];
  }

  /// 是否没有任何已登记项。
  bool get isEmpty => _byPath.isEmpty && _byCompatibleKey.isEmpty;

  /// 移除某个路径的登记（下载取消/失败时可选用；当前由下一次登记覆盖）。
  void removeByPath(String filePath) {
    _removeByPath(_normalizePath(filePath));
  }

  /// 测试或重置用：清空全部登记。
  void clearForTest() {
    _byPath.clear();
    _byCompatibleKey.clear();
  }
}
