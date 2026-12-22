import 'dart:io';

import 'package:flutter/services.dart';

/// XAPK 安装发起后的原生回执。
///
/// `pending` 只表示系统安装界面已发起，最终结果由
/// `gstore/install_events` 或安装状态轮询回传。
class AppInstallResult {
  const AppInstallResult({
    required this.status,
    this.method,
    this.packageName,
    this.versionName,
    this.error,
  });

  factory AppInstallResult.fromMap(Map<Object?, Object?> map) {
    String? text(String key) {
      final value = map[key];
      return value is String && value.isNotEmpty ? value : null;
    }

    return AppInstallResult(
      status: text('status') ?? 'failed',
      method: text('method'),
      packageName: text('packageName'),
      versionName: text('versionName'),
      error: text('error'),
    );
  }

  final String status;
  final String? method;
  final String? packageName;
  final String? versionName;
  final String? error;

  bool get isInstalled => status == 'installed';
  bool get isPending => status == 'pending';
  bool get isDenied => status == 'denied';
}

/// 系统 APK / XAPK 安装器入口（替代 app_installer 插件）。
///
/// APK 只负责拉起系统安装界面；XAPK 由 Android 侧拆出 base/split APK 后，
/// 复用 InstallerBridge 的 Shizuku / PackageInstaller 流程。安装结果仍由系统的
/// PACKAGE_ADDED / PACKAGE_REPLACED 广播或 InstallerBridge 事件通道回传。
class AppInstallerChannel {
  AppInstallerChannel._();

  static const MethodChannel _channel = MethodChannel('gstore/app_installer');

  static Future<void> installApk(String path) async {
    // 与旧 app_installer 插件保持一致：测试/桌面宿主无该通道时直接 no-op。
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('installApk', <String, Object?>{
      'path': path,
    });
  }

  /// 经原生 [InstallerBridge] 统一安装 APK / XAPK（Shizuku → PackageInstaller
  /// → 系统 Intent），返回稳定回执；`pending` 的终态由 `install_events` 回传。
  static Future<AppInstallResult> installPackage(
    String path, {
    String? sessionId,
  }) async {
    if (!Platform.isAndroid) {
      return const AppInstallResult(
        status: 'failed',
        error: 'CORE_E_INSTALL_PLATFORM: package install needs Android',
      );
    }
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'installPackage',
        <String, Object?>{
          'path': path,
          if (sessionId != null) 'sessionId': sessionId,
        },
      );
      return AppInstallResult.fromMap(result ?? const <Object?, Object?>{});
    } on PlatformException catch (e) {
      return AppInstallResult(
        status: 'failed',
        method: 'package_installer',
        error: '${e.code}: ${e.message ?? ''}'.trim(),
      );
    } on MissingPluginException catch (e) {
      return AppInstallResult(
        status: 'failed',
        method: 'package_installer',
        error: 'CORE_E_INSTALL_UNIMPLEMENTED: ${e.message ?? ''}'.trim(),
      );
    }
  }

  static Future<AppInstallResult> installXapk(
    String path, {
    String? sessionId,
  }) async {
    if (!Platform.isAndroid) {
      return const AppInstallResult(
        status: 'failed',
        error: 'CORE_E_INSTALL_PLATFORM: XAPK install needs Android',
      );
    }
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'installXapk',
        <String, Object?>{
          'path': path,
          if (sessionId != null) 'sessionId': sessionId,
        },
      );
      return AppInstallResult.fromMap(result ?? const <Object?, Object?>{});
    } on PlatformException catch (e) {
      return AppInstallResult(
        status: 'failed',
        method: 'package_installer',
        error: '${e.code}: ${e.message ?? ''}'.trim(),
      );
    } on MissingPluginException catch (e) {
      return AppInstallResult(
        status: 'failed',
        method: 'package_installer',
        error: 'CORE_E_INSTALL_UNIMPLEMENTED: ${e.message ?? ''}'.trim(),
      );
    }
  }
}
