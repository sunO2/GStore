/// Cookie 发送边界审计（P1 凭证边界可观测性）。
///
/// 只记录**域名与判定**：时间、域名、原因、是否携带、是否需要确认、是否已确认。
/// **绝不记录任何 Cookie 值 / 请求头 / 响应体**，因此该日志可以安全地长期保留。
///
/// 存储使用 SharedPreferences 中的 JSON 数组，最新记录在前，超过
/// [AgentCookieAudit.maxEntries] 自动截断。本文件不依赖 Flutter UI，
/// 只做纯数据读写，便于单测与在后台调用。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 一次 Cookie 发送判定的审计记录。
class AgentCookieAuditEntry {
  const AgentCookieAuditEntry({
    required this.time,
    required this.domain,
    required this.reason,
    required this.attach,
    required this.requiresConfirmation,
    required this.confirmed,
  });

  /// 判定发生时间（毫秒时间戳）。
  final int time;

  /// 目标站点域名（已规范化，如 `api.example.com`）。
  final String domain;

  /// 判定原因：`same_site` / `cross_site` / `allowlisted` / `off` /
  /// `no_page_context` / `invalid_url` / `confirmed` / `not_allowlisted` 等。
  final String reason;

  /// 本次请求最终是否携带了 Cookie。
  final bool attach;

  /// 该判定是否要求用户确认（首次跨站 / 未授权域名）。
  final bool requiresConfirmation;

  /// 用户是否实际确认了本次携带（未要求确认时为 `false`）。
  final bool confirmed;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'time': time,
        'domain': domain,
        'reason': reason,
        'attach': attach,
        'requiresConfirmation': requiresConfirmation,
        'confirmed': confirmed,
      };

  factory AgentCookieAuditEntry.fromJson(Map<String, dynamic> json) {
    int asInt(Object? value) => value is num ? value.toInt() : 0;
    return AgentCookieAuditEntry(
      time: asInt(json['time']),
      domain: json['domain'] as String? ?? '',
      reason: json['reason'] as String? ?? '',
      attach: json['attach'] as bool? ?? false,
      requiresConfirmation: json['requiresConfirmation'] as bool? ?? false,
      confirmed: json['confirmed'] as bool? ?? false,
    );
  }

  /// 判定原因的中文标签（未知原因原样返回）。
  String get reasonLabel => cookieAuditReasonLabel(reason);

  @override
  String toString() => 'AgentCookieAuditEntry(time: $time, domain: $domain, '
      'reason: $reason, attach: $attach, '
      'requiresConfirmation: $requiresConfirmation, confirmed: $confirmed)';
}

/// 判定原因 → 中文标签（纯函数，供页面展示）。
String cookieAuditReasonLabel(String reason) {
  return switch (reason) {
    'same_site' => '同站点',
    'cross_site' => '跨站',
    'allowlisted' => '已授权域名',
    'confirmed' => '用户已确认',
    'not_allowlisted' => '未授权域名',
    'no_page_context' => '无页面上下文',
    'off' => '已关闭',
    'invalid_url' => '非法 URL',
    'user_denied' => '用户拒绝',
    _ => reason,
  };
}

/// 把审计记录导出为 JSON 文本（纯函数，供页面复制 / 另存文件）。
///
/// 只输出判定元数据：`time` / `domain` / `reason` / `attach` /
/// `requiresConfirmation` / `confirmed`，
/// **绝不包含任何 Cookie 值、请求头或响应体**。
String exportCookieAuditJson(List<AgentCookieAuditEntry> entries) {
  final items = <Map<String, Object>>[
    for (final entry in entries)
      <String, Object>{
        'time': entry.time,
        'domain': entry.domain,
        'reason': entry.reason,
        'attach': entry.attach,
        'requiresConfirmation': entry.requiresConfirmation,
        'confirmed': entry.confirmed,
      },
  ];
  return const JsonEncoder.withIndent('  ').convert(items);
}

/// Cookie 边界审计存储（SharedPreferences JSON 数组）。
class AgentCookieAudit {
  AgentCookieAudit._();

  /// SharedPreferences 键。
  static const String key = 'agent_cookie_audit_v1';

  /// 最多保留的记录条数（最新在前，超出截断）。
  static const int maxEntries = 200;

  /// 串行写入，避免并发 record 读-改-写互相覆盖。
  static Future<void> _chain = Future<void>.value();

  /// 记录一次判定。
  ///
  /// 审计失败绝不影响请求本身：内部吞掉读写异常。
  /// [time] 仅用于测试注入固定时间，生产调用无需传。
  static Future<void> record({
    required String domain,
    required String reason,
    required bool attach,
    required bool requiresConfirmation,
    required bool confirmed,
    int? time,
  }) {
    final entry = AgentCookieAuditEntry(
      time: time ?? DateTime.now().millisecondsSinceEpoch,
      domain: domain,
      reason: reason,
      attach: attach,
      requiresConfirmation: requiresConfirmation,
      confirmed: confirmed,
    );
    final next = _chain.then((_) => _performRecord(entry));
    _chain = next.catchError((Object _) {});
    return next;
  }

  /// 读取全部记录（最新在前）。
  static Future<List<AgentCookieAuditEntry>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _decode(prefs.getString(key) ?? '');
    } catch (_) {
      return const <AgentCookieAuditEntry>[];
    }
  }

  /// 清空全部记录。
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {
      // 忽略：审计清理失败不应影响调用方。
    }
  }

  // ========== 内部 ==========

  static Future<void> _performRecord(AgentCookieAuditEntry entry) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final entries = _decode(prefs.getString(key) ?? '')..insert(0, entry);
      if (entries.length > maxEntries) {
        entries.removeRange(maxEntries, entries.length);
      }
      await prefs.setString(
        key,
        jsonEncode([for (final item in entries) item.toJson()]),
      );
    } catch (_) {
      // 忽略：审计写入失败不应影响请求本身。
    }
  }

  static List<AgentCookieAuditEntry> _decode(String raw) {
    if (raw.isEmpty) return <AgentCookieAuditEntry>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <AgentCookieAuditEntry>[];
      final entries = <AgentCookieAuditEntry>[];
      for (final item in decoded) {
        if (item is Map) {
          entries.add(
            AgentCookieAuditEntry.fromJson(
              Map<String, dynamic>.from(item),
            ),
          );
        }
      }
      if (entries.length > maxEntries) {
        entries.removeRange(maxEntries, entries.length);
      }
      return entries;
    } catch (_) {
      return <AgentCookieAuditEntry>[];
    }
  }
}
