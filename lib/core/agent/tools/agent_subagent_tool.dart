/// `delegateTasks` 工具执行器（从 AgentService 抽出的子 Agent 编排入口）。
///
/// 只负责参数解析、任务上限、超时/取消透传和结果文本；实际并行、子 Agent
/// 运行与会话落库由 [SubAgentOrchestrator] 完成。
library;

import 'dart:convert';

import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/sub_agent_orchestrator.dart';

class AgentSubAgentTool {
  AgentSubAgentTool({
    required SubAgentOrchestrator? Function() orchestrator,
    required AgentSessionStore? Function() sessionStore,
    required AgentSession? Function() currentSession,
    required bool Function() cancelled,
    required AgentConfirmationHandler? Function() requestConfirmation,
    this.onSessionPrepared,
  })  : _orchestrator = orchestrator,
        _sessionStore = sessionStore,
        _currentSession = currentSession,
        _cancelled = cancelled,
        _requestConfirmation = requestConfirmation;

  final SubAgentOrchestrator? Function() _orchestrator;
  final AgentSessionStore? Function() _sessionStore;
  final AgentSession? Function() _currentSession;
  final bool Function() _cancelled;
  final AgentConfirmationHandler? Function() _requestConfirmation;

  /// 子任务会话创建后立即回报（运行中即可跳转查看）。
  final void Function(int index, String sessionId)? onSessionPrepared;

  Future<String> execute(Map<String, dynamic> params) async {
    final raw = params['tasks'];
    final decoded = _decodeTasks(raw);
    if (raw != null && decoded == null) {
      return 'delegateTasks 的 tasks 不是合法 JSON 数组或对象';
    }
    final list = _taskListOf(decoded);
    if (list == null || list.isEmpty) {
      return 'delegateTasks 需要非空 tasks 数组';
    }
    if (list.length > 3) {
      return '一次最多 3 个子任务；请合并或分批调用';
    }

    final tasks = <SubAgentTask>[];
    for (final item in list) {
      final value = item is String ? _decodeTasks(item) : item;
      if (value is! Map) continue;
      final map = value.map((key, value) => MapEntry(key.toString(), value));
      final agent = map['agent']?.toString().trim() ?? '';
      final task = map['task']?.toString().trim() ?? '';
      if (agent.isEmpty || task.isEmpty) continue;
      tasks.add(SubAgentTask(
        agent: agent,
        task: task,
        name: map['name']?.toString().trim(),
      ));
    }
    if (tasks.isEmpty) {
      return 'delegateTasks 的每个任务都需要 agent 和 task';
    }

    final timeoutSeconds =
        (int.tryParse(params['timeoutSeconds']?.toString() ?? '') ?? 120)
            .clamp(10, 300);
    final session = _currentSession();
    final orchestrator = _orchestrator() ??
        SubAgentOrchestrator(
          sessionStore: _sessionStore(),
          requestConfirmation: _requestConfirmation(),
        );
    try {
      final result = await orchestrator.run(
        tasks,
        parentSessionId: session?.id,
        rootId: session?.rootId ?? session?.id,
        timeout: Duration(seconds: timeoutSeconds),
        cancelled: _cancelled,
        onSessionPrepared: onSessionPrepared,
      );
      return result.toText(includeSessions: true);
    } catch (error) {
      return '子 Agent 编排失败：$error';
    }
  }

  /// 把模型传来的 tasks 解成 JSON 值；非字符串原样返回。
  static Object? _decodeTasks(Object? raw) {
    if (raw is! String) return raw;
    final text = raw.trim();
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// 兼容模型常见的四种结构：
  /// - `[{...}]`
  /// - `{"tasks":[{...}]}`
  /// - `{"agent":"...","task":"..."}`（单个任务）
  /// - `{"0":{...},"1":{...}}`（被 schema 逼成对象）
  static List? _taskListOf(Object? value) {
    final decoded = _decodeTasks(value);
    if (decoded is List) return decoded;
    if (decoded is Map) {
      final map = decoded.map((key, value) => MapEntry(key.toString(), value));
      final nested = map['tasks'];
      if (nested != null) return _taskListOf(nested);
      if (map.containsKey('agent') || map.containsKey('task')) return [map];
      final values = map.values.whereType<Map>().toList();
      if (values.isNotEmpty && values.length == map.length) return values;
    }
    return null;
  }
}
