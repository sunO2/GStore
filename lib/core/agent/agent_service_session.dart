// AgentService 会话历史加载/分页/持久化与全量消息缓存同步。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 会话历史加载/分页/持久化与全量消息缓存同步。
extension _AgentServiceSessionPart on AgentService {
  /// 加载当前会话消息到 UI（分页：仅加载最近的 [AgentService.initialTurnsCount] 个完整回合）
  /// 以用户消息为锚点：从尾部往前找最近的 N 条用户消息，
  /// 加载从最早那条用户消息到末尾的全部消息（完整回合，避免切分对话）
  void _loadSessionMessages() {
    if (_disposed) return;
    // 会话切换/重载：世代自增使在途异步分页失效，并复位分页 loading。
    _historyGeneration++;
    isPaginatingHistory = false;
    _persistedToolIds.clear();
    final session = _sessionStore?.current;
    if (session == null) {
      _allSessionMessages = [];
      _loadedMessageCount = 0;
      _publishHistoryPagination(isLoading: false);
      _clearMessages();
      return;
    }
    // 按 time 排序（真实创建时间，seq 作 tiebreaker，原始顺序兜底保证稳定）
    // 注：Dart List.sort 不稳定，同一毫秒 + 同 seq 时需用持久化顺序兜底，
    // 否则 agent 回复可能排到用户消息前面（乱序）。
    final indexed = session.messages.asMap().entries.toList();
    indexed.sort((a, b) {
      final t = a.value.time.compareTo(b.value.time);
      if (t != 0) return t;
      final s = a.value.seq.compareTo(b.value.seq);
      if (s != 0) return s;
      return a.key.compareTo(b.key);
    });
    _allSessionMessages = indexed.map((e) => e.value).toList();

    // 推进全局 seq 计数器到最大历史 seq + 1，
    // 防止应用重启后（_seqCounter 重置为 0）新消息 seq 与历史消息冲突导致顺序错乱
    if (_allSessionMessages.isNotEmpty) {
      final maxSeq =
          _allSessionMessages.map((m) => m.seq).reduce((a, b) => a > b ? a : b);
      if (maxSeq >= AgentMessage._seqCounter) {
        AgentMessage._seqCounter = maxSeq + 1;
      }
    }

    // 从尾部往前找最近的 AgentService.initialTurnsCount 个用户回合的锚点
    var anchorStart = 0;
    var userCount = 0;
    for (var i = _allSessionMessages.length - 1; i >= 0; i--) {
      if (_allSessionMessages[i].isUser) {
        userCount++;
        if (userCount >= AgentService.initialTurnsCount) {
          anchorStart = i;
          break;
        }
      }
    }
    // 不足 AgentService.initialTurnsCount 个回合时从 0 开始（加载全部）
    if (userCount < AgentService.initialTurnsCount) {
      anchorStart = 0;
    }

    _loadedMessageCount = _allSessionMessages.length - anchorStart;
    if (_disposed) return;
    _publishHistoryPagination(isLoading: false);
    messages.value = _buildAgentMessages(
      _allSessionMessages.sublist(anchorStart),
    );

    // B3：重启后恢复"待确认"交互——为 running 的确认消息重新注册 completer，
    // 用户重新进入页面点确认/取消仍能完成工具等待（原 completer 在内存中已丢失）
    _restorePendingConfirmations();
  }

  /// 同步发布历史分页状态（dispose 后禁止写已销毁 ValueNotifier）。
  ///
  /// [isLoading] 为 null 时保留当前 loading 标志（供消息缓存同步等路径使用）。
  void _publishHistoryPagination({bool? isLoading}) {
    if (_disposed) return;
    final current = historyPagination.value;
    final next = AgentHistoryPagination(
      hasMore: hasMoreHistory,
      isLoading: isLoading ?? current.isLoading,
      loadedCount: _loadedMessageCount,
    );
    if (current == next) return;
    historyPagination.value = next;
  }

  /// 计算下一批要加载的未加载区间（以用户消息为锚点）。无更多时返回 null。
  ({int from, int count})? _nextHistoryPageRange() {
    if (!hasMoreHistory) return null;
    // 未加载区域：[0, unloadedEnd)，其中 unloadedEnd = L - loaded
    final unloadedEnd = _allSessionMessages.length - _loadedMessageCount;
    if (unloadedEnd <= 0) return null;

    // 从未加载区域末尾往前找最近的用户消息作为锚点
    var anchor = unloadedEnd - 1;
    while (anchor >= 0 && !_allSessionMessages[anchor].isUser) {
      anchor--;
    }
    // 锚点 = 用户消息位置（含），加载它及后续全部未加载消息
    final from = anchor < 0 ? 0 : anchor;
    final count = unloadedEnd - from;
    if (count <= 0) return null;
    return (from: from, count: count);
  }

  /// 将 SessionMessage 列表构建为 AgentMessage 列表。
  List<AgentMessage> _buildAgentMessages(List<SessionMessage> list) =>
      list.map(AgentMessage.fromSessionMessage).toList();

  /// 分批异步构建 AgentMessage（每批 12 条让出事件循环）。
  ///
  /// 世代变化或 dispose 时返回 null，由调用方丢弃结果。
  Future<List<AgentMessage>?> _buildAgentMessagesAsync(
    List<SessionMessage> list,
    int generation,
  ) async {
    const batchSize = 12;
    final built = <AgentMessage>[];
    for (var i = 0; i < list.length; i++) {
      if (_disposed || generation != _historyGeneration) return null;
      built.add(AgentMessage.fromSessionMessage(list[i]));
      if ((i + 1) % batchSize == 0 && i + 1 < list.length) {
        await Future<void>.delayed(Duration.zero);
      }
    }
    if (_disposed || generation != _historyGeneration) return null;
    return built;
  }
  /// 从会话恢复 Genkit 上下文消息
  /// 跳过工具消息（避免向 LLM 注入冗长工具记录，仅保留用户/助手文本）
  void _restoreMessagesFromSession() {
    if (_allSessionMessages.isEmpty) return;
    for (final m in _allSessionMessages) {
      if (m.isToolResult) continue;
      _messages.add(Message(
        role: m.isUser ? Role.user : Role.model,
        content: [TextPart(text: m.text)],
      ));
    }
  }
  /// 切换到指定会话（重置 UI 消息和 Genkit 上下文）
  void _switchToSession(AgentSession session) {
    _messages = [
      Message(
        role: Role.system,
        content: [TextPart(text: _systemPrompt)],
      ),
    ];
    _loadSessionMessages();
    _restoreMessagesFromSession();
    unawaited(_loadSessionSummary());
    unawaited(_loadSessionTokens());
    unawaited(_loadSessionWorkspace());
  }
  /// 持久化前的工具参数脱敏（Cookie/Authorization 等不落库）。
  String? _redactedToolArgs(Map<String, dynamic>? args) {
    if (args == null) return null;
    final safe = SecretRedactor.redactJson(args, redactStrings: true);
    return jsonEncode(safe);
  }

  /// 保存消息到当前会话（并持久化）
  /// 用户与助手文本消息 + 工具调用记录都会保存，以便重新进入会话时完整还原
  void _persistMessage(AgentMessage msg) {
    if (_disposed) return;
    final session = _sessionStore?.current;
    if (session == null) return;

    // 工具消息：若已持久化过则更新对应记录（运行→完成），否则新增
    if (msg.isToolResult) {
      final idx = session.messages.indexWhere((m) =>
          m.isToolResult &&
          m.toolType == msg.toolType?.name &&
          m.toolDetail == msg.toolDetail);
      if (idx >= 0 && _persistedToolIds.contains(msg.id)) {
        session.messages[idx] = SessionMessage(
          isUser: false,
          text: SecretRedactor.redactText(msg.text),
          isToolResult: true,
          toolType: msg.toolType?.name,
          toolStatus: msg.toolStatus?.name,
          toolDetail: msg.toolDetail == null
              ? null
              : SecretRedactor.redactText(msg.toolDetail!),
          toolName: msg.toolName,
          toolArgs: _redactedToolArgs(msg.toolArgs),
          toolResult: msg.toolResult == null
              ? null
              : SecretRedactor.redactText(msg.toolResult!),
          time: session.messages[idx].time,
          seq: session.messages[idx].seq,
          turnId: msg.turnId ?? session.messages[idx].turnId,
        );
      } else {
        session.messages.add(SessionMessage(
          isUser: false,
          text: SecretRedactor.redactText(msg.text),
          isToolResult: true,
          toolType: msg.toolType?.name,
          toolStatus: msg.toolStatus?.name,
          toolDetail: msg.toolDetail == null
              ? null
              : SecretRedactor.redactText(msg.toolDetail!),
          toolName: msg.toolName,
          toolArgs: _redactedToolArgs(msg.toolArgs),
          toolResult: msg.toolResult == null
              ? null
              : SecretRedactor.redactText(msg.toolResult!),
          time: msg.time.millisecondsSinceEpoch,
          seq: msg.seq,
          turnId: msg.turnId,
        ));
        _persistedToolIds.add(msg.id);
      }
      session.updatedAt = DateTime.now().millisecondsSinceEpoch;
      _sessionStore?.save();
      _syncSessionCache(session);
      return;
    }

    // 设置会话标题为首条用户消息
    if (msg.isUser && session.title == '新对话') {
      session.title =
          msg.text.length > 20 ? msg.text.substring(0, 20) : msg.text;
    }
    session.messages.add(SessionMessage(
      isUser: msg.isUser,
      text: msg.text,
      isToolResult: false,
      time: msg.time.millisecondsSinceEpoch,
      seq: msg.seq,
      turnId: msg.turnId,
      reasoning: msg.reasoning.isEmpty ? null : msg.reasoning,
      // 阶段 B：复用 tool_result 列保存内联 A2UI 原始消息（避免 Rust 迁移）
      toolResult: msg.a2uiMessages == null || msg.a2uiMessages!.isEmpty
          ? null
          : A2uiInlineCodec.encode(msg.a2uiMessages!),
    ));
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    // 异步持久化
    _sessionStore?.save();
    _syncSessionCache(session);
  }

  /// 同步全量消息缓存（分页边界保持最新）
  void _syncSessionCache(AgentSession session) {
    // 稳定排序：time 优先、seq 兜底、持久化顺序兜底（避免同毫秒乱序）
    final indexed = session.messages.asMap().entries.toList();
    indexed.sort((a, b) {
      final t = a.value.time.compareTo(b.value.time);
      if (t != 0) return t;
      final s = a.value.seq.compareTo(b.value.seq);
      if (s != 0) return s;
      return a.key.compareTo(b.key);
    });
    final newAll = indexed.map((e) => e.value).toList();
    final oldLen = _allSessionMessages.length;
    _allSessionMessages = newAll;
    if (_allSessionMessages.length >= oldLen) {
      // 新消息追加：已加载条数同步增加（新消息已显示在 UI）
      _loadedMessageCount += (_allSessionMessages.length - oldLen);
    } else {
      // 消息被删除（清空等）：重置
      _loadedMessageCount = _allSessionMessages.length;
    }
    _publishHistoryPagination();
  }
}
