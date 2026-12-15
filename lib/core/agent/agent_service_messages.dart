// AgentService UI 消息/状态通知器写入、工具消息状态更新、可见性门控与流式消息持久化辅助。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService UI 消息/状态通知器写入、工具消息状态更新、可见性门控与流式消息持久化辅助。
extension _AgentServiceMessagesPart on AgentService {
  /// 发布消息列表变更（结构性增删/整体替换后调用）。
  void _notifyMessages() {
    if (_disposed) return;
    messages.value = List.of(messages.value);
  }

  /// 追加一条消息（尾部）。
  void _addMessage(AgentMessage m) {
    if (_disposed) return;
    messages.value = [...messages.value, m];
  }

  /// 移除一条消息（按对象引用）。
  void _removeMessage(AgentMessage m) {
    if (_disposed) return;
    messages.value = messages.value.where((e) => e != m).toList();
  }

  /// 头部插入更早历史消息。
  void _prependMessages(List<AgentMessage> older) {
    if (_disposed) return;
    messages.value = [...older, ...messages.value];
  }

  /// 清空全部消息。
  void _clearMessages() {
    if (_disposed) return;
    messages.value = const [];
  }

  /// 更新忙碌状态（dispose 后禁止写已销毁 ValueNotifier）。
  void _setBusy(bool value) {
    _busy = value;
    if (_disposed) return;
    if (busy.value != value) busy.value = value;
  }

  /// 更新会话 token 统计（dispose 后禁止写已销毁 ValueNotifier）。
  void _setSessionTokens(AgentSessionTokenStats stats) {
    if (_disposed) return;
    sessionTokens.value = stats;
  }

  /// 更新文件访问开关（dispose 后禁止写已销毁 ValueNotifier）。
  void _setFileAccessEnabled(bool value) {
    if (_disposed) return;
    if (fileAccessEnabled.value != value) fileAccessEnabled.value = value;
  }

  /// 更新当前工作区（dispose 后禁止写已销毁 ValueNotifier）。
  void _setCurrentWorkspace(AgentWorkspaceInfo? info) {
    if (_disposed) return;
    currentWorkspace.value = info;
  }
  /// 添加一条工具消息（running 状态，加入消息流持久显示）
  AgentMessage _addToolMessage(
    AgentToolType type,
    String detail, {
    String? toolName,
    Map<String, dynamic>? toolArgs,
  }) {
    final msg = AgentMessage(
      isUser: false,
      text: '',
      toolType: type,
      toolStatus: AgentToolStatus.running,
      toolDetail: detail,
      toolName: toolName,
      toolArgs: toolArgs,
      isToolResult: true,
      turnId: _currentTurnId,
    );
    _addMessage(msg);
    return msg;
  }

  /// 把当前已输出的流式文本"定稿"为独立 agent 消息。
  /// 定稿后置空 _activeStreamMsg，后续文本由流式循环懒创建——
  /// 这样新建消息的 seq 会排在工具消息之后，实现"回复→工具→回复"顺序。
  void _commitActiveStreamText() {
    final current = _activeStreamMsg;
    if (current == null) return;

    final text = current.text.trim();
    if (text.isNotEmpty || current.reasoning.isNotEmpty) {
      // 定稿：创建独立 agent 消息（排在工具消息前），思考内容一并带走
      final committed = AgentMessage(
        isUser: false,
        text: text,
        turnId: current.turnId,
        reasoning: current.reasoning,
      );
      committed.reasoningDone = true;
      _addMessage(committed);
      _persistMessage(committed);
    }
    // 移除原流式消息（有内容则已定稿，无内容则丢弃空占位）
    _removeMessage(current);
    // 置空：后续文本由流式循环懒创建（在工具消息之后）；缓冲同步重置
    _activeStreamMsg = null;
    _streamRaw = '';
  }

  /// 更新工具消息状态（并持久化）
  void _updateToolMessage(
    AgentMessage msg, {
    bool? done,
    AgentToolStatus? status,
    String? detail,
    DownloadTask? downloadStatus,
    int? durationMs,
  }) {
    if (_disposed) return;
    final idx = messages.value.indexWhere((e) => e.id == msg.id);
    if (idx < 0) return;
    final current = messages.value[idx];
    current.toolStatus = status ??
        (done == true ? AgentToolStatus.done : AgentToolStatus.running);
    if (detail != null) {
      current.toolDetail = detail;
      current.text = detail;
    }
    if (durationMs != null) {
      current.durationMs = durationMs;
    }
    if (downloadStatus != null) {
      current.downloadStatus = downloadStatus;
    }
    // 终态：定稿工具结果（与运行中的阶段详情区分，便于详情面板分开展示）
    if (current.toolStatus == AgentToolStatus.done ||
        current.toolStatus == AgentToolStatus.error) {
      if (current.text.isNotEmpty) current.toolResult = current.text;
      _persistMessage(current);
    }
    // 触发 Rx 更新
    _notifyMessages();
  }

  /// 更新当前执行中工具消息的阶段详情（step 进度：如"检查 1/N → 备份中 → 上传中"）。
  ///
  /// 供长任务工具（下载/更新检查/备份/WebDAV）内部多阶段调用：
  /// 保持工具状态 running，仅更新 toolDetail（UI 显示当前阶段），
  /// 不产生新的消息记录。工具结束时由 [_updateToolMessage] 定稿。
  void _updateToolStep(String step) {
    if (_disposed) return;
    final msg = _currentToolMsg;
    if (msg == null) return;
    final idx = messages.value.indexWhere((e) => e.id == msg.id);
    if (idx < 0) return;
    final current = messages.value[idx];
    current.toolDetail = step;
    current.text = step;
    _notifyMessages();
  }

  /// 推送工具终态通知（B2：退出页面后仍可见结果；页面内对话时消息卡已展示，跳过）
  void _publishToolDoneNotification({
    required bool success,
    required String toolLabel,
    required String message,
  }) {
    if (!_notifyOnlyWhenBackground) return;
    try {
      AgentNotificationService.instance.init();
      AgentNotificationService.instance.onToolDone(
        success: success,
        message:
            '$toolLabel · ${message.length > 80 ? '${message.substring(0, 80)}…' : message}',
      );
    } catch (e) {
      appLog.error('AgentService: 工具终态通知失败 - $e');
    }
  }

  /// B5：AI 助手页是否在前台（后台执行时敏感操作需确认）
  /// AI 页是首页 tab 的内嵌子页（home PageView index 2）+ 独立路由页。
  /// 可见性由 UI 侧写入 [HomeTabVisibility]（服务层不反向依赖页面）。
  bool _isAgentPageVisible() => HomeTabVisibility.instance.agentActive;

  /// 当前是否有可见的确认 UI（主助手页、页面问答/内嵌 Surface，或子 Agent 代理）。
  bool get _isConfirmationSurfaceVisible =>
      interactiveSurface ||
      confirmationHandler != null ||
      _isAgentPageVisible();

  /// 通知门控：仅当用户**不在** AI 助手页时才发通知。
  /// 页面内对话时消息卡已实时展示进度/结果，通知会重复打扰；
  /// 用户离开页面（后台执行）才需通知兜底汇报。
  bool get _notifyOnlyWhenBackground => !_isConfirmationSurfaceVisible;
  void _addUserMessage(String text) {
    final msg = AgentMessage(
      isUser: true,
      text: text,
      turnId: _currentTurnId,
    );
    _addMessage(msg);
    _persistMessage(msg);
  }

  void _addAssistantMessage(String text,
      {AgentToolType? toolType, bool isToolResult = false, String? turnId}) {
    final msg = AgentMessage(
      isUser: false,
      text: text,
      toolType: toolType,
      isToolResult: isToolResult,
      turnId: turnId ?? _currentTurnId,
    );
    _addMessage(msg);
    _persistMessage(msg);
  }
  /// 持久化流式助手消息（chat 完成后调用）
  void _persistStreamMessage(AgentMessage msg) {
    _persistMessage(msg);
  }
}
