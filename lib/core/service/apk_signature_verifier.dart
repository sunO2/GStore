import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/platform/platform_channel.dart';
import 'package:gstore/core/service/apk_native_service.dart';

/// 读取 APK 签名证书 SHA-256 指纹列表的接缝；解析失败/平台不可用返回 null。
typedef ApkSignerReader = Future<List<String>?> Function(String apkPath);

/// 读取 APK 包名与签名指纹列表的接缝；解析失败/平台不可用返回 null。
typedef ApkIdentityReader = Future<ApkIdentity?> Function(String apkPath);

/// 读取已安装应用签名指纹列表的接缝。
///
/// 返回 null 表示目标包尚未安装（新安装，无需覆盖签名比对）；空列表表示已安装
/// 但无法读取签名（保守跳过预检）。
typedef InstalledSignerReader = Future<List<String>?> Function(
  String packageName,
);

/// APK 归档元数据（包名 + 签名指纹）。
@immutable
class ApkIdentity {
  const ApkIdentity({
    required this.packageName,
    required this.signerSha256,
  });

  final String packageName;
  final List<String> signerSha256;
}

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

  /// 测试接缝：替换 APK 包名/签名元数据读取实现。
  @visibleForTesting
  static ApkIdentityReader? apkIdentityReaderOverride;

  /// 测试接缝：替换已安装应用签名读取实现。
  @visibleForTesting
  static InstalledSignerReader? installedSignerReaderOverride;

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

  /// 覆盖安装前校验：下载 APK 的签名必须与当前已安装应用兼容。
  ///
  /// 规则：
  /// - 目标包未安装（[installedSigners] 为 null）→ 放行跳过；
  /// - 读取不到 APK 元数据/已安装签名（平台通道异常、解析失败）→ 放行跳过，
  ///   不因预检本身阻断安装（真正的拒绝仍由 PackageManager 兜底）；
  /// - 能读取但没有任何交集 → 拒绝，返回明确原因（签名不一致无法覆盖安装）。
  Future<ApkSignatureVerificationResult> verifyInstalledCompatibility({
    required String apkPath,
  }) async {
    final hasOverride =
        apkIdentityReaderOverride != null || installedSignerReaderOverride != null;
    if (!Platform.isAndroid && !hasOverride) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'non-android',
      );
    }
    ApkIdentity? identity;
    try {
      final reader = apkIdentityReaderOverride ?? _defaultReadApkIdentity;
      identity = await reader(apkPath);
    } catch (e) {
      debugPrint('ApkSignatureVerifier: 读取 APK 身份失败，跳过兼容校验 - $e');
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'read-apk-identity-failed',
      );
    }
    if (identity == null ||
        identity.packageName.trim().isEmpty ||
        identity.signerSha256.isEmpty) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'apk-identity-unavailable',
      );
    }

    List<String>? installedSigners;
    try {
      final reader =
          installedSignerReaderOverride ?? _defaultReadInstalledSigners;
      installedSigners = await reader(identity.packageName.trim());
    } catch (e) {
      debugPrint('ApkSignatureVerifier: 读取已安装应用签名失败，跳过兼容校验 - $e');
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'read-installed-signers-failed',
      );
    }
    if (installedSigners == null) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'not-installed',
      );
    }
    final installedNormalized = <String>{
      for (final raw in installedSigners)
        if (normalizeApkSignerSha256Hex(raw) case final normalized?)
          normalized,
    };
    if (installedNormalized.isEmpty) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: false,
        reason: 'installed-signers-unavailable',
      );
    }
    final apkNormalized = <String>{
      for (final raw in identity.signerSha256)
        if (normalizeApkSignerSha256Hex(raw) case final normalized?)
          normalized,
    };
    if (apkNormalized.isEmpty) {
      return const ApkSignatureVerificationResult(
        allowed: false,
        verified: false,
        reason: '无法解析 APK 签名信息',
      );
    }
    if (apkNormalized.any(installedNormalized.contains)) {
      return const ApkSignatureVerificationResult(
        allowed: true,
        verified: true,
      );
    }
    return ApkSignatureVerificationResult(
      allowed: false,
      verified: false,
      reason: 'APK 签名与已安装应用不一致'
          '（包名 ${identity.packageName}，'
          'APK ${apkNormalized.join(',')}，'
          '已安装 ${installedNormalized.join(',')}）',
    );
  }

  static Future<ApkIdentity?> _defaultReadApkIdentity(String apkPath) async {
    final info = await ApkNativeService.instance.parseApk(apkPath);
    if (info == null || info.packageName.isEmpty) return null;
    return ApkIdentity(
      packageName: info.packageName,
      signerSha256: info.signerSha256,
    );
  }

  static Future<List<String>?> _defaultReadInstalledSigners(
    String packageName,
  ) async {
    final client = PlatformChannelClient();
    final installed = await client.getInstalled(packageName);
    if (installed == null) return null;
    final out = <String>[];
    try {
      final signatures = await client.getSignatures(packageName);
      for (final entry in signatures) {
        final sha = entry['sha256']?.toString().trim() ?? '';
        if (sha.isNotEmpty) out.add(sha);
      }
    } catch (e) {
      debugPrint('ApkSignatureVerifier: 读取已安装应用签名列表失败 - $e');
    }
    if (out.isEmpty) {
      final sha = installed['signature_sha256']?.toString().trim() ?? '';
      if (sha.isNotEmpty) out.add(sha);
    }
    return out;
  }

  /// 测试或重置用：恢复默认真实读取实现。
  static void resetForTest() {
    signerReaderOverride = null;
    apkIdentityReaderOverride = null;
    installedSignerReaderOverride = null;
  }
}
