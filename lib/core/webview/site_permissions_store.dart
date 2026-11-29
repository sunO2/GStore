import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 网页能申请的敏感权限。
enum SitePermissionKind { camera, microphone, geolocation }

const Map<SitePermissionKind, String> kSitePermissionLabels = {
  SitePermissionKind.camera: '摄像头',
  SitePermissionKind.microphone: '麦克风',
  SitePermissionKind.geolocation: '定位',
};

/// 单个站点的决定：询问 / 允许 / 拒绝。
enum SitePermissionDecision { ask, allow, deny }

const Map<SitePermissionDecision, String> kSitePermissionDecisionLabels = {
  SitePermissionDecision.ask: '每次询问',
  SitePermissionDecision.allow: '允许',
  SitePermissionDecision.deny: '拒绝',
};

/// 按 **origin**（scheme://host[:port]）隔离的站点权限。
///
/// App 拥有 Android 权限不代表网站就能用：每个域名必须由用户单独允许，
/// 默认是「询问」。拒绝后不再弹系统授权框，只按站点决定放行或拦截。
class SitePermissionStore {
  SitePermissionStore._();

  static final SitePermissionStore instance = SitePermissionStore._();

  static const String _key = 'web_site_permissions_v1';

  final Map<String, Map<SitePermissionKind, SitePermissionDecision>> _byOrigin =
      {};
  bool _loaded = false;

  bool get isLoaded => _loaded;

  /// 规范化 origin：去掉路径和结尾斜杠。
  static String originOf(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return rawUrl.trim();
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port';
  }

  SitePermissionDecision decisionFor(String origin, SitePermissionKind kind) {
    return _byOrigin[originOf(origin)]?[kind] ?? SitePermissionDecision.ask;
  }

  /// 站点已配置的全部决定（用于「网站权限」页）。
  Map<String, Map<SitePermissionKind, SitePermissionDecision>> get entries {
    final keys = _byOrigin.keys.toList()..sort();
    return {
      for (final origin in keys)
        if (_byOrigin[origin]!.isNotEmpty) origin: Map.of(_byOrigin[origin]!),
    };
  }

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    _byOrigin.clear();
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final value = entry.value;
            if (value is! Map) continue;
            final decisions = <SitePermissionKind, SitePermissionDecision>{};
            for (final item in value.entries) {
              SitePermissionKind? kind;
              for (final candidate in SitePermissionKind.values) {
                if (candidate.name == item.key.toString()) {
                  kind = candidate;
                  break;
                }
              }
              SitePermissionDecision? decision;
              for (final candidate in SitePermissionDecision.values) {
                if (candidate.name == item.value.toString()) {
                  decision = candidate;
                  break;
                }
              }
              if (kind != null && decision != null) {
                decisions[kind] = decision;
              }
            }
            if (decisions.isNotEmpty) {
              _byOrigin[entry.key.toString()] = decisions;
            }
          }
        }
      } catch (error) {
        debugPrint('SitePermissionStore: 解析失败 - $error');
      }
    }
    _loaded = true;
  }

  Future<void> set(
    String origin,
    Iterable<SitePermissionKind> kinds,
    SitePermissionDecision decision,
  ) async {
    final normalized = originOf(origin);
    if (normalized.isEmpty) return;
    final decisions = _byOrigin.putIfAbsent(
      normalized,
      () => <SitePermissionKind, SitePermissionDecision>{},
    );
    for (final kind in kinds) {
      decisions[kind] = decision;
    }
    await _persist();
  }

  Future<void> clearOrigin(String origin) async {
    _byOrigin.remove(originOf(origin));
    await _persist();
  }

  Future<void> clearAll() async {
    _byOrigin.clear();
    await _persist();
  }

  @visibleForTesting
  Future<void> debugReset() async {
    _byOrigin.clear();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        for (final entry in _byOrigin.entries)
          entry.key: {
            for (final item in entry.value.entries) item.key.name: item.value.name,
          },
      }),
    );
  }
}
