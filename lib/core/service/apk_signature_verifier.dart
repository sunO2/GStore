import 'package:flutter/foundation.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/service/apk_native_service.dart';

/// 读取 APK 签名证书 SHA-256 指纹列表的接缝；解析失败/平台不可用返回 null。
typedef ApkSignerReader = Future<List<String>?> Function(String apkPath);

/// 安装前 APK 签名校验结果。
@immutable
class ApkSignatureVerificationResult {
  const ApkSignatureVerificationResult({
    required this.allowed,
    required this.verified,
    this.reason,
  });

  /// 是否允许继续安装（无期望 / 非法期望 / 校验通过均为 true）。
  final bool allowed;

  /// 是否真正执行了比对并匹配成功。
  final bool verified;

  /// 拒绝或跳过时的原因说明。
  final String? reason;

  bool get skipped => allowed && !verified;

  @override
  String toString() =>
      'ApkSignatureVerificationResult(allowed: $allowed, verified: $verified, '
      'reason: $reason)';
}

/// 安装前 APK 签名证书校验器。
///
/// 默认经 [ApkNativeService.parseApk]（原生 PackageManager）读取签名指纹；
/// 测试可注入 [signerReaderOverride] 脱离平台通道。
class ApkSignatureVerifier {
  ApkSignatureVerifier._();

  static final ApkSignatureVerifier instance = ApkSignatureVerifier._();

  /// 测试接缝：替换签名指纹读取实现（返回 null 表示无法解析）。
  @visibleForTesting
  static ApkSignerReader? signerReaderOverride;

  /// 校验 [apkPath] 是否由期望签名证书签发。
  ///
  /// - [expectedSignerSha256] 为空或仅空白：跳过校验，允许安装（不影响无期望
  ///   签名来源的渠道）。
  /// - 期望指纹格式非法（无法归一化为 64 hex）：记录并跳过，不阻断安装。
  /// - 期望有效但无法解析 APK 签名 / 无签名 / 不匹配：拒绝安装。
  Future<ApkSignatureVerificationResult> verify({
    required String apkPath,
    String? expectedSignerSha256,
  }) async {
    final rawExpected = expectedSignerSha256?.trim() ?? '';
    if (rawExpected.isEmpty) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'no-expected-signer',
      );
    }
    final expected = normalizeApkSignerSha256Hex(rawExpected);
    if (expected == null) {
      debugPrint('ApkSignatureVerifier: 期望签名指纹格式非法，跳过校验 - $rawExpected');
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'invalid-expected-signer',
      );
    }

    List<String>? actualSigners;
    try {
      final reader = signerReaderOverride ?? _defaultReadSigners;
      actualSigners = await reader(apkPath);
    } catch (e) {
      debugPrint('ApkSignatureVerifier: 读取 APK 签名失败 - $e');
      actualSigners = null;
    }
    if (actualSigners == null) {
      return const ApkSignatureVerificationResult(
        allowed: false,
        verified: false,
        reason: '无法解析 APK 签名信息',
      );
    }
    final normalizedActual = <String>{};
    for (final signer in actualSigners) {
      final normalized = normalizeApkSignerSha256Hex(signer);
      if (normalized != null) normalizedActual.add(normalized);
    }
    if (normalizedActual.isEmpty) {
      return const ApkSignatureVerificationResult(
        allowed: false,
        verified: false,
        reason: 'APK 未返回有效签名指纹',
      );
    }
    if (normalizedActual.contains(expected)) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: true,
      );
    }
    return ApkSignatureVerificationResult(
      allowed: false,
      verified: false,
      reason:
          'APK 签名指纹不匹配（期望 $expected，'
          '实际 ${normalizedActual.join(',')}）',
    );
  }

  static Future<List<String>?> _defaultReadSigners(String apkPath) async {
    final info = await ApkNativeService.instance.parseApk(apkPath);
    if (info == null) return null;
    return info.signerSha256;
  }

  /// 测试或重置用：恢复默认真实读取实现。
  static void resetForTest() {
    signerReaderOverride = null;
  }
}
