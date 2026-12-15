// AgentService 会话绑定异步任务登记、终态持久化与归属会话判定。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 会话绑定异步任务登记、终态持久化与归属会话判定。
extension _AgentServiceAsyncTasksPart on AgentService {
  /// 记录一次异步工具启动（下载等），绑定归属会话
  AgentAsyncTask _registerAsyncTask({
    required String toolName,
    required String detail,
  }) {
    final sessionId = _sessionStore?.current?.id ?? '';
    final task = AgentAsyncTask(
      id: 'task-${DateTime.now().microsecondsSinceEpoch}',
      sessionId: sessionId,
      toolName: toolName,
      turnId: _currentTurnId,
      detail: detail,
    );
    _sessionTasks.putIfAbsent(sessionId, () => []).add(task);
    _tasksById[task.id] = task;
    return task;
  }

  /// 异步任务终态处理（**会话绑定**，防切换串扰）。
  ///
  /// 规则：
  /// 1. 更新任务记录（finished/success/message）并持久化到**归属会话**的消息列表
  ///    （切走会话/重启后切回仍可见结果）；
  /// 2. 仅当任务归属会话 == 当前会话，且 AI 页在前台时：
  ///    更新当前 UI 消息卡（running → done/error）+ 触发 agent 续接生成；
  /// 3. 否则（已切走/页面不可见）：不触碰当前对话，只落库 + 后台通知。
  void _finalizeAsyncTask({
    required AgentAsyncTask? task,
    required bool success,
    required String message,
  }) {
    final t = task;
    if (t == null) return;
    t.finished = true;
    t.success = success;
    t.message = message;

    // 持久化到归属会话（不依赖"当前会话"）
    _persistAsyncTaskToSession(t);

    // 归属会话仍是当前会话 → 更新 UI 消息卡 + 触发续接
    final currentSessionId = _sessionStore?.current?.id;
    if (t.sessionId.isNotEmpty && t.sessionId == currentSessionId) {
      // 更新当前 UI 中的对应工具消息（running → done/error）
      final idx = messages.value.indexWhere((m) =>
          m.isToolResult &&
          m.toolType == AgentToolType.download &&
          m.toolStatus == AgentToolStatus.running &&
          (t.turnId == null || m.turnId == t.turnId));
      if (idx >= 0) {
        _updateToolMessage(
          messages.value[idx],
          status: success ? AgentToolStatus.done : AgentToolStatus.error,
          detail: message,
        );
      }
      // 页面在前台且不忙 → 触发 agent 续接（如"下载完成，是否安装？"）
      if (_isAgentPageVisible()) {
        _continueAfterAsyncTool(success, message);
      }
    }
    // 已切走：只通知（B2），不注入对话、不续接
    _publishToolDoneNotification(
      success: success,
      toolLabel: _toolLabelForName(t.toolName),
      message: message,
    );
  }

  /// 把异步任务终态写入归属会话的持久化消息（切回/重启后可见）
  void _persistAsyncTaskToSession(AgentAsyncTask task) {
    final store = _sessionStore;
    if (store == null) return;
    final session =
        store.sessions.where((s) => s.id == task.sessionId).firstOrNull;
    if (session == null) return;
    // 找到该会话中对应的 running 下载工具消息，更新为终态
    for (var i = 0; i < session.messages.length; i++) {
      final m = session.messages[i];
      if (m.isToolResult &&
          m.toolType == AgentToolType.download.name &&
          m.toolStatus == AgentToolStatus.running.name &&
          (task.turnId == null || m.turnId == task.turnId)) {
        session.messages[i] = SessionMessage(
          isUser: false,
          text: task.message,
          isToolResult: true,
          toolType: m.toolType,
          toolStatus: task.success
              ? AgentToolStatus.done.name
              : AgentToolStatus.error.name,
          toolDetail: task.message,
          toolName: m.toolName,
          toolArgs: m.toolArgs,
          toolResult: task.message,
          time: m.time,
          seq: m.seq,
          turnId: m.turnId,
          confirmOptions: m.confirmOptions,
        );
        session.updatedAt = DateTime.now().millisecondsSinceEpoch;
        store.save();
        _syncSessionCache(session);
        return;
      }
    }
  }
}
