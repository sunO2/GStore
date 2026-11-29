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

/// 一次站点权限记录：决定 + 是否「总是」+ 最后申请时间 + 次数。
class SitePermissionRecord {
  const SitePermissionRecord({
    required this.kind,
    required this.decision,
    required this.persistent,
    required this.lastRequestedAt,
    required this.requestCount,
  });

  final SitePermissionKind kind;

  /// 只记录 allow / deny（ask 表示没有记录）。
  final SitePermissionDecision decision;

  /// true = 总是允许/拒绝；false = 仅本次（只存在内存里，重启后回到询问）。
  final bool persistent;

  /// 最后一次申请时间（毫秒）。
  final int lastRequestedAt;

  final int requestCount;

  String get scopeLabel => persistent ? '总是' : '仅本次';

  Map<String, Object?> toJson() => {
        'decision': decision.name,
        'persistent': persistent,
        'at': lastRequestedAt,
        'count': requestCount,
      };

  factory SitePermissionRecord.fromJson(
    SitePermissionKind kind,
    Map<String, Object?> json,
  ) {
    final name = json['decision']?.toString() ?? '';
    final decision = name == SitePermissionDecision.deny.name
        ? SitePermissionDecision.deny
        : SitePermissionDecision.allow;
    return SitePermissionRecord(
      kind: kind,
      decision: decision,
      persistent: json['persistent'] as bool? ?? true,
      lastRequestedAt: (json['at'] as num?)?.toInt() ?? 0,
      requestCount: (json['count'] as num?)?.toInt() ?? 1,
    );
  }
}

/// 按 **origin**（scheme://host[:port]）隔离的站点权限。
///
/// App 拥有 Android 权限不代表网站就能用：每个域名必须由用户单独允许，
/// 默认是「询问」。拒绝后不再弹系统授权框，只按站点决定放行或拦截。
/// 「仅本次」的决定只保存在内存里，重启或下次启动会重新询问。
class SitePermissionStore {
  SitePermissionStore._();

  static final SitePermissionStore instance = SitePermissionStore._();

  static const String _key = 'web_site_permissions_v1';

  final Map<String, Map<SitePermissionKind, SitePermissionRecord>> _persisted =
      {};
  final Map<String, Map<SitePermissionKind, SitePermissionRecord>> _session =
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

  SitePermissionRecord? recordFor(String origin, SitePermissionKind kind) {
    final key = originOf(origin);
    return _session[key]?[kind] ?? _persisted[key]?[kind];
  }

  SitePermissionDecision decisionFor(String origin, SitePermissionKind kind) =>
      recordFor(origin, kind)?.decision ?? SitePermissionDecision.ask;

  /// 某个站点已记录的全部权限（session 覆盖持久化），按固定顺序返回。
  List<SitePermissionRecord> recordsFor(String origin) {
    final key = originOf(origin);
    final merged = <SitePermissionKind, SitePermissionRecord>{};
    merged.addAll(_persisted[key] ?? const {});
    merged.addAll(_session[key] ?? const {});
    return [
      for (final kind in SitePermissionKind.values)
        if (merged[kind] != null) merged[kind]!,
    ];
  }

  /// 用于「网站权限」页：所有有记录的 origin（持久化 + 本次会话）。
  Map<String, List<SitePermissionRecord>> get entries {
    final origins = {..._persisted.keys, ..._session.keys}.toList()..sort();
    return {
      for (final origin in origins)
        if (recordsFor(origin).isNotEmpty) origin: recordsFor(origin),
    };
  }

  /// 记录一次申请（allow/deny + 是否总是）。
  Future<void> record({
    required String origin,
    required Iterable<SitePermissionKind> kinds,
    required bool allow,
    required bool persistent,
  }) async {
    final key = originOf(origin);
    if (key.isEmpty) return;
    final decision =
        allow ? SitePermissionDecision.allow : SitePermissionDecision.deny;
    final now = DateTime.now().millisecondsSinceEpoch;

    if (!persistent) {
      final target = _session.putIfAbsent(
        key,
        () => <SitePermissionKind, SitePermissionRecord>{},
      );
      for (final kind in kinds) {
        final old = target[kind] ?? _persisted[key]?[kind];
        target[kind] = SitePermissionRecord(
          kind: kind,
          decision: decision,
          persistent: false,
          lastRequestedAt: now,
          requestCount: (old?.requestCount ?? 0) + 1,
        );
      }
      return;
    }

    final target = _persisted.putIfAbsent(
      key,
      () => <SitePermissionKind, SitePermissionRecord>{},
    );
    for (final kind in kinds) {
      final old = target[kind] ?? _session[key]?[kind];
      target[kind] = SitePermissionRecord(
        kind: kind,
        decision: decision,
        persistent: true,
        lastRequestedAt: now,
        requestCount: (old?.requestCount ?? 0) + 1,
      );
      _session[key]?.remove(kind);
    }
    await _persist();
  }

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    _persisted.clear();
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final value = entry.value;
            if (value is! Map) continue;
            final records = <SitePermissionKind, SitePermissionRecord>{};
            for (final item in value.entries) {
              SitePermissionKind? kind;
              for (final candidate in SitePermissionKind.values) {
                if (candidate.name == item.key.toString()) {
                  kind = candidate;
                  break;
                }
              }
              if (kind == null || item.value is! Map) continue;
              records[kind] = SitePermissionRecord.fromJson(
                kind,
                (item.value as Map)
                    .map((k, v) => MapEntry(k.toString(), v)),
              );
            }
            if (records.isNotEmpty) _persisted[entry.key.toString()] = records;
          }
        }
      } catch (error) {
        debugPrint('SitePermissionStore: 解析失败 - $error');
      }
    }
    _loaded = true;
  }

  Future<void> clearOrigin(String origin) async {
    final key = originOf(origin);
    _persisted.remove(key);
    _session.remove(key);
    await _persist();
  }

  Future<void> clearAll() async {
    _persisted.clear();
    _session.clear();
    await _persist();
  }

  @visibleForTesting
  Future<void> debugReset() async {
    _persisted.clear();
    _session.clear();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        for (final entry in _persisted.entries)
          entry.key: {
            for (final item in entry.value.entries)
              item.key.name: item.value.toJson(),
          },
      }),
    );
  }
}
