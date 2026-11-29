import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'site_permissions_store.dart';

/// 网站权限的 Android 运行时授权（只负责系统权限，站点级决定在
/// [SitePermissionStore]）。
class SitePermissionRuntime {
  SitePermissionRuntime._();

  static const MethodChannel _channel =
      MethodChannel('gstore/site_permissions');

  static String androidPermissionFor(SitePermissionKind kind) => switch (kind) {
        SitePermissionKind.camera => 'android.permission.CAMERA',
        SitePermissionKind.microphone => 'android.permission.RECORD_AUDIO',
        SitePermissionKind.geolocation =>
          'android.permission.ACCESS_FINE_LOCATION',
      };

  /// 确保这些权限已在系统层授予；用户拒绝时返回 false。
  static Future<bool> ensure(Iterable<SitePermissionKind> kinds) async {
    final permissions =
        kinds.map(androidPermissionFor).toSet().toList(growable: false);
    if (permissions.isEmpty) return true;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'request',
        {'permissions': permissions},
      );
      return permissions.every((permission) => result?[permission] == true);
    } catch (error) {
      debugPrint('SitePermissionRuntime: 申请系统权限失败 - $error');
      return false;
    }
  }
}
