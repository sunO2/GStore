// AgentService A2UI 渲染校验与流式解析状态桥接（surface 宿主消息、定稿压缩、回合清理）。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService A2UI 渲染校验与流式解析状态桥接（surface 宿主消息、定稿压缩、回合清理）。
extension _AgentServiceA2uiPart on AgentService {
  /// 校验 A2UI payload；通过后返回给模型的简短结果。
  ///
  /// 原始 payload 保留在 toolArgs 中，供 [A2uiToolCard] 渲染与持久化恢复。
  Future<String> _renderA2ui(Map<String, dynamic> params) async {
    final raw = params['payload'];
    final payload = raw is String ? raw : (raw == null ? '' : jsonEncode(raw));
    params['payload'] = payload;
    final result = A2uiRenderValidation.validate(payload);
    return 'UI 已渲染：surfaceId=${result.surfaceId}，'
        '${result.componentCount} 个组件。等待用户操作；'
        '不要重复输出 UI JSON。';
  }
  /// A2UI surface 的宿主消息：与流式文本消息分开，避免工具调用/文本定稿
  /// 把已完成 surface 的消息提前持久化或清空。
  AgentMessage _ensureA2uiTurnMessage() {
    final existing = _a2uiTurnMessage;
    if (existing != null) return existing;
    final msg = AgentMessage(
      isUser: false,
      text: '',
      turnId: _currentTurnId,
    );
    _a2uiTurnMessage = msg;
    _addMessage(msg);
    return msg;
  }

  void _consumeA2uiParts(Iterable<a2ui_agent.StreamPart> parts) {
    for (final part in parts) {
      switch (part) {
        case a2ui_agent.TextPart(:final text):
          if (text.isEmpty) break;
          _applyStreamText(_ensureActiveStreamMessage(), text);
        case a2ui_agent.A2uiPart(:final a2ui):
          final owner = _ensureA2uiTurnMessage();
          final messages = owner.a2uiMessages ??= <Map<String, Object?>>[];
          for (final message in a2ui) {
            messages.add(
              message.toJson().map(
                    (key, value) => MapEntry(key.toString(), value),
                  ),
            );
          }
          owner.a2uiRevision++;
          _notifyMessages();
        case a2ui_agent.ErrorPart(:final error):
          appLog.warning(
            'AgentService: A2UI 块被拒绝 - ${error.code}: ${error.message}',
          );
      }
    }
  }

  /// 持久化本轮 A2UI 宿主消息（每个回合最多一次）。
  void _persistA2uiTurnMessage() {
    final msg = _a2uiTurnMessage;
    _a2uiTurnMessage = null;
    if (msg == null || (msg.a2uiMessages?.isEmpty ?? true)) return;
    _compactA2uiMessages(msg);
    _persistMessage(msg);
  }

  /// 流式解析会产生大量增量消息（每个分片一条）。定稿时用累计原文重新解析，
  /// 只保留 `createSurface` + 少量 `updateComponents`，避免持久化膨胀。
  void _compactA2uiMessages(AgentMessage msg) {
    final processor = _a2uiTurnProcessor;
    final raw = _a2uiRawBuffer;
    if (processor == null || raw.trim().isEmpty) return;
    try {
      final compact = <Map<String, Object?>>[];
      for (final part in processor.parseResponse(raw)) {
        if (part is! a2ui_agent.A2uiPart) continue;
        for (final message in part.a2ui) {
          compact.add(
            message
                .toJson()
                .map((key, value) => MapEntry(key.toString(), value)),
          );
        }
      }
      if (compact.isEmpty || compact.length >= msg.a2uiMessages!.length) return;
      msg.a2uiMessages = compact;
      msg.a2uiRevision++;
      _notifyMessages();
    } catch (error) {
      appLog.warning('AgentService: A2UI 定稿解析失败 - $error');
    }
  }

  /// 回合结束清理 A2UI 解析状态。
  void _resetA2uiTurnState() {
    _a2uiTurnProcessor = null;
    _a2uiTurnState = null;
    _a2uiTurnMessage = null;
    _lastA2uiPrompt = null;
    _a2uiRawBuffer = '';
  }
}
