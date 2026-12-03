/// Agent 回合事件
///
/// 供端口服务（Agent Bridge）、外部订阅方在不轮询 `messages` 快照的情况下
/// 获取可靠的增量：文本/思考增量、工具开始/结束、确认请求、回合结束。
///
/// 所有事件都带 `turnId`，调用方可用它过滤「自己发起的那一轮」，避免与
/// App 内 UI 同时进行的对话串流。
library;

/// 回合事件基类。
sealed class AgentEvent {
  const AgentEvent({required this.turnId});

  /// 所属回合 ID。
  final String turnId;
}

/// 回合开始（模型请求前）。
class AgentTurnStart extends AgentEvent {
  const AgentTurnStart({required super.turnId, this.sessionId});

  /// 本回合归属的会话 ID（可能为空）。
  final String? sessionId;
}

/// 一条消息开始（用户消息 / 新的助手流式消息）。
class AgentMessageStart extends AgentEvent {
  const AgentMessageStart({
    required super.turnId,
    required this.messageId,
    required this.isUser,
  });

  final String messageId;
  final bool isUser;
}

/// 助手正文增量。
///
/// [replace] 为 true 时表示本轮已输出的文本被整体替换（例如流式重试清空），
/// 调用方应使用 [delta] 覆盖而不是追加。
class AgentTextDelta extends AgentEvent {
  const AgentTextDelta({
    required super.turnId,
    required this.messageId,
    required this.delta,
    this.replace = false,
  });

  final String messageId;
  final String delta;
  final bool replace;
}

/// 助手思考内容增量（reasoning / think）。
class AgentReasoningDelta extends AgentEvent {
  const AgentReasoningDelta({
    required super.turnId,
    required this.messageId,
    required this.delta,
    this.replace = false,
  });

  final String messageId;
  final String delta;
  final bool replace;
}

/// 工具调用开始。
class AgentToolStart extends AgentEvent {
  const AgentToolStart({
    required super.turnId,
    required this.name,
    required this.args,
  });

  final String name;
  final Map<String, dynamic> args;
}

/// 工具调用结束。
class AgentToolEnd extends AgentEvent {
  const AgentToolEnd({
    required super.turnId,
    required this.name,
    required this.output,
    required this.ok,
    this.durationMs,
  });

  final String name;
  final String output;
  final bool ok;
  final int? durationMs;
}

/// 模型/工具请求用户确认。
///
/// 外部接口默认不会弹 UI：调用方通过 `chat(..., turnConfirmationHandler:)`
/// 注入策略（拒绝/允许），本事件用于把「发生过确认」告知外部。
class AgentConfirmationRequested extends AgentEvent {
  const AgentConfirmationRequested({
    required super.turnId,
    required this.question,
    this.options = const <String>[],
    this.multiSelect = false,
  });

  final String question;
  final List<String> options;
  final bool multiSelect;
}

/// 回合结束。
class AgentTurnEnd extends AgentEvent {
  const AgentTurnEnd({
    required super.turnId,
    this.error,
    this.cancelled = false,
    this.paused = false,
    this.finishReason,
  });

  /// 非空表示本轮失败（已转成用户可见文案）。
  final String? error;

  /// 用户主动停止。
  final bool cancelled;

  /// 是否停在确认节点（等待 `resolveConfirmation` 后续跑）。
  final bool paused;

  /// 模型 finish reason（可能为空）。
  final String? finishReason;
}
