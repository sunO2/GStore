/// Agent 敏感工具一次性审批台账（S1 安全门禁）。
///
/// 设计目标：
/// * 敏感工具（[AgentToolSpec.isSensitiveCall]）只在用户确认后签发一次性凭据；
/// * 凭据严格绑定 `(toolName, canonicalArgsHash, sessionId, turnId)`；
/// * 执行时在 `AgentService._runAction` 校验并**立即消费**，未确认、参数变化、
///   过期、跨会话/跨回合复用一律拒绝（fail-closed）。
///
/// 审计要求：
/// * 不存在“回合级/宽泛授权”；用户确认必须是针对具体工具调用（工具名 +
///   实际参数摘要）进行的；
/// * 未持精确绑定凭据时，由 `AgentService._runAction` 在确认界面可见时向
///   用户展示真实工具与参数后直接确认并立即签发/消费一次性凭据；不可见时
///   保持后台安全拦截。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 任务类型：消费一次性审批的结果。
enum AgentApprovalResult {
  /// 命中有效凭据并已消费。
  approved,

  /// 没有匹配凭据（未确认、参数变化、跨会话/跨回合）。
  missing,

  /// 找到匹配凭据但已过期（已清理）。
  expired,
}

class _AgentApprovalEntry {
  _AgentApprovalEntry({
    required this.toolName,
    required this.argsHash,
    required this.sessionId,
    required this.turnId,
    required this.expiresAt,
  });

  final String toolName;
  final String argsHash;
  final String sessionId;
  final String turnId;
  final DateTime expiresAt;
}

class AgentApprovalLedger {
  AgentApprovalLedger({
    DateTime Function()? clock,
    this.defaultTtl = const Duration(minutes: 2),
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration defaultTtl;

  final List<_AgentApprovalEntry> _approvals = <_AgentApprovalEntry>[];

  /// 规范化工具参数：对象键递归排序、数组保持顺序，保证 JSON 编码结果稳定。
  static String canonicalArgs(Map<String, dynamic> args) {
    final canonical = _canonicalize(args);
    try {
      return jsonEncode(canonical);
    } catch (_) {
      // 极端值（如循环引用）兜底为确定性字符串；不安全输入应被上游拒绝。
      return canonical.toString();
    }
  }

  /// 规范化参数的 SHA-256 哈希（用于绑定参数，不在日志中暴露原文）。
  static String argsHash(Map<String, dynamic> args) =>
      sha256.convert(utf8.encode(canonicalArgs(args))).toString();

  static Object? _canonicalize(Object? value) {
    if (value == null || value is bool || value is String || value is int) {
      return value;
    }
    if (value is double) {
      if (value.isNaN || value.isInfinite) return value.toString();
      return value;
    }
    if (value is List) {
      return value.map(_canonicalize).toList(growable: false);
    }
    if (value is Map) {
      final entries = <MapEntry<String, Object?>>[];
      for (final entry in value.entries) {
        entries.add(MapEntry(entry.key.toString(), _canonicalize(entry.value)));
      }
      entries.sort((a, b) => a.key.compareTo(b.key));
      final out = <String, Object?>{};
      for (final entry in entries) {
        out[entry.key] = entry.value;
      }
      return out;
    }
    return value.toString();
  }

  void _pruneExpired(DateTime now) {
    _approvals.removeWhere((e) => !e.expiresAt.isAfter(now));
  }

  /// 用户确认后签发一次性敏感调用凭据。
  void issue({
    required String toolName,
    required Map<String, dynamic> args,
    required String sessionId,
    required String turnId,
    Duration? ttl,
  }) {
    final now = _clock();
    _pruneExpired(now);
    _approvals.add(_AgentApprovalEntry(
      toolName: toolName,
      argsHash: argsHash(args),
      sessionId: sessionId,
      turnId: turnId,
      expiresAt: now.add(ttl ?? defaultTtl),
    ));
  }

  /// 校验并消费匹配的一次性凭据（只能成功一次）。
  AgentApprovalResult consume({
    required String toolName,
    required Map<String, dynamic> args,
    required String sessionId,
    required String turnId,
  }) {
    final now = _clock();
    final hash = argsHash(args);
    bool matches(_AgentApprovalEntry e) =>
        e.toolName == toolName &&
        e.argsHash == hash &&
        e.sessionId == sessionId &&
        e.turnId == turnId;

    for (var i = 0; i < _approvals.length; i++) {
      final entry = _approvals[i];
      if (matches(entry) && entry.expiresAt.isAfter(now)) {
        _approvals.removeAt(i);
        _pruneExpired(now);
        return AgentApprovalResult.approved;
      }
    }
    final hadExpired = _approvals.any(
      (entry) => matches(entry) && !entry.expiresAt.isAfter(now),
    );
    _pruneExpired(now);
    return hadExpired ? AgentApprovalResult.expired : AgentApprovalResult.missing;
  }

  /// 清理指定 session/turn 下未消费的凭据。
  ///
  /// 用于取消确认、开始新一轮确认或回合结束，防止残留凭据被复用。
  void clearForContext({required String sessionId, required String turnId}) {
    _approvals.removeWhere(
      (e) => e.sessionId == sessionId && e.turnId == turnId,
    );
  }

  /// 清空全部凭据。
  void clear() {
    _approvals.clear();
  }

  /// 当前未消费且未过期的凭据数量（测试/诊断用）。
  int get pendingCount {
    _pruneExpired(_clock());
    return _approvals.length;
  }
}
