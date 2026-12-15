// AgentService 上下文预算、历史裁剪、滚动摘要、会话 token 统计与 1M 自动压缩。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 上下文预算、历史裁剪、滚动摘要、会话 token 统计与 1M 自动压缩。
extension _AgentServiceContextPart on AgentService {
  // ---------------------------------------------------------------------------
  // 会话 token 统计 / 1M 上下文自动压缩
  // ---------------------------------------------------------------------------

  String _sessionTokensMetaKey(String sessionId) =>
      '${AgentService._sessionTokensMetaPrefix}$sessionId';

  /// 当前会话上下文估算（全部消息 + 滚动摘要 + 系统提示）。
  int _estimateSessionContextTokens() {
    var tokens = AgentContextBudget.estimateTokens(_sessionSummary);
    if (_messages.isNotEmpty && _messages.first.role == Role.system) {
      tokens += _messageTokensOf(_messages.first);
    }
    for (final m in _allSessionMessages) {
      tokens += AgentContextBudget.estimateTokens(m.text);
      final reasoning = m.reasoning;
      if (reasoning != null && reasoning.isNotEmpty) {
        tokens += AgentContextBudget.estimateTokens(reasoning);
      }
      final detail = m.toolDetail;
      if (detail != null && detail.isNotEmpty) {
        tokens += AgentContextBudget.estimateTokens(detail);
      }
      final result = m.toolResult;
      if (result != null && result.isNotEmpty) {
        tokens += AgentContextBudget.estimateTokens(result);
      }
      final args = m.toolArgs;
      if (args != null && args.isNotEmpty) {
        tokens += AgentContextBudget.estimateTokens(args);
      }
    }
    return tokens;
  }

  /// 切会话/启动时从 meta 读取累计值，并按当前消息重算上下文估算。
  Future<void> _loadSessionTokens() async {
    if (_disposed) return;
    final session = _sessionStore?.current;
    _tokensSessionId = session?.id;
    if (session == null) {
      _setSessionTokens(AgentSessionTokenStats.empty);
      return;
    }

    var stats = AgentSessionTokenStats.empty;
    try {
      final raw =
          await _sessionStore?.readMeta(_sessionTokensMetaKey(session.id));
      if (raw != null && raw.isNotEmpty) {
        stats = AgentSessionTokenStats.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
      }
    } catch (error) {
      appLog.warning('AgentService: 读取会话 token 统计失败 - $error');
    }
    if (_disposed || _tokensSessionId != session.id) return;
    _setSessionTokens(stats.copyWith(
      contextTokens: _estimateSessionContextTokens(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// 消息/摘要变化后重算上下文（仅当前会话）。
  void _refreshSessionContextTokens() {
    if (_disposed) return;
    final currentId = _sessionStore?.current?.id;
    if (currentId == null || currentId != _tokensSessionId) return;
    _setSessionTokens(sessionTokens.value.copyWith(
      contextTokens: _estimateSessionContextTokens(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  /// 累加 provider 返回的 usage（每次模型调用）。
  void _recordSessionUsage(GenerationUsage usage) {
    if (_disposed) return;
    // 生成本回合的会话（测试直接跑 loop 时未标记回合会话，退化为当前会话）
    final turnSessionId = _turnSessionId ?? _sessionStore?.current?.id;
    final currentId = _sessionStore?.current?.id;
    if (turnSessionId == null ||
        currentId != turnSessionId ||
        _tokensSessionId != turnSessionId) {
      return;
    }
    final stats = sessionTokens.value;
    _setSessionTokens(stats.copyWith(
      inputTokens: stats.inputTokens + (usage.inputTokens ?? 0),
      outputTokens: stats.outputTokens + (usage.outputTokens ?? 0),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  Future<void> _persistSessionTokens(
    String sessionId,
    AgentSessionTokenStats stats,
  ) async {
    try {
      await _sessionStore?.writeMeta(
        _sessionTokensMetaKey(sessionId),
        jsonEncode(stats.toJson()),
      );
    } catch (error) {
      appLog.warning('AgentService: 保存会话 token 统计失败 - $error');
    }
  }

  /// 回合收尾：刷新上下文估算 → 落库 → 超过 1M 自动压缩。
  Future<void> _finalizeSessionTokens() async {
    if (_disposed) return;
    final session = _sessionStore?.current;
    if (session == null || session.id != _tokensSessionId) {
      _turnSessionId = null;
      return;
    }
    // 生成中切到别的会话：本回合统计不写入新会话。
    if (_turnSessionId != null && _turnSessionId != session.id) {
      _turnSessionId = null;
      return;
    }
    _turnSessionId = null;
    _refreshSessionContextTokens();
    await _persistSessionTokens(session.id, sessionTokens.value);
    if (_disposed) return;
    await _maybeCompactSession(session.id);
  }

  Future<void> _maybeCompactSession(String sessionId) async {
    if (_disposed || _busy) return;
    final session = _sessionStore?.current;
    if (session == null || session.id != sessionId) return;
    final limit = debugSessionContextLimitTokens;
    if (limit <= 0 || sessionTokens.value.contextTokens < limit) return;
    // 不足保留回合数时无法压缩，避免每回合重复尝试。
    if (_compactKeepFromIndex(
          List<SessionMessage>.of(_allSessionMessages),
          AgentService._compactKeepUserTurns,
        ) <=
        0) {
      return;
    }
    await _compactSession(session);
  }

  /// 自动压缩：保留最近 [AgentService._compactKeepUserTurns] 个用户回合，更早的合并进
  /// 滚动摘要，并从会话历史中移除（UI 会显示一条压缩提示）。
  ///
  /// 手动压缩会传入更小的 [keepUserTurns]，保证在短会话里也能看到效果。
  /// 返回是否真正执行了压缩。
  Future<bool> _compactSession(
    AgentSession session, {
    int keepUserTurns = AgentService._compactKeepUserTurns,
  }) async {
    if (_disposed) return false;
    final msgs = List<SessionMessage>.of(_allSessionMessages);
    final keepFrom = _compactKeepFromIndex(msgs, keepUserTurns);
    if (keepFrom <= 0) {
      appLog.info(
        'AgentService: 暂无可压缩内容（保留最近 $keepUserTurns 个用户回合）',
      );
      return false;
    }

    final dropped = msgs.sublist(0, keepFrom);
    final keepSeq = msgs[keepFrom].seq;

    // 先把被丢弃的历史合并进滚动摘要（_mergeSummary 内部负责限长/落库）。
    final summaryInput = <Message>[];
    for (final m in dropped) {
      if (m.isToolResult) {
        final toolText = [m.toolDetail ?? '', m.toolResult ?? '']
            .where((e) => e.trim().isNotEmpty)
            .join(' ');
        if (toolText.isNotEmpty) {
          summaryInput.add(Message(
            role: Role.model,
            content: [TextPart(text: '[工具] $toolText')],
          ));
        }
        continue;
      }
      if (m.text.trim().isEmpty) continue;
      summaryInput.add(Message(
        role: m.isUser ? Role.user : Role.model,
        content: [TextPart(text: m.text)],
      ));
    }
    _lastSummaryShape = '';
    _mergeSummary(summaryInput);

    // 从会话中移除旧消息（摘要已保留在 session meta）。
    session.messages.removeWhere((m) => m.seq < keepSeq);
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _persistedToolIds.clear();
    await _sessionStore?.save();
    if (_disposed) return false;

    // 可见的压缩提示（持久化，模型后续也能看到已压缩过）。
    final notice = AgentMessage(
      isUser: false,
      text: '（上下文已压缩：${dropped.length} 条早期消息已合并为摘要）',
      turnId: 'compact-${DateTime.now().millisecondsSinceEpoch}',
    );
    _persistMessage(notice);

    // 重建模型上下文与 UI 分页。
    _messages = [
      Message(
        role: Role.system,
        content: [TextPart(text: _systemPrompt)],
      ),
    ];
    _loadSessionMessages();
    _restoreMessagesFromSession();

    final now = DateTime.now().millisecondsSinceEpoch;
    final stats = sessionTokens.value.copyWith(
      contextTokens: _estimateSessionContextTokens(),
      compactCount: sessionTokens.value.compactCount + 1,
      updatedAt: now,
    );
    _setSessionTokens(stats);
    await _persistSessionTokens(session.id, stats);
    _logAi('◆ 会话上下文压缩', data: {
      'sessionId': session.id,
      'droppedMessages': dropped.length,
      'keepFromSeq': keepSeq,
      'keepUserTurns': keepUserTurns,
      'contextTokens': stats.contextTokens,
      'compactCount': stats.compactCount,
    });
    return true;
  }

  /// 保留最近 [keepUserTurns] 个用户回合的起始下标。
  ///
  /// 返回 0 表示消息不足，无需/无法压缩。
  int _compactKeepFromIndex(List<SessionMessage> msgs, int keepUserTurns) {
    var seenUsers = 0;
    for (var i = msgs.length - 1; i >= 0; i--) {
      if (!msgs[i].isUser) continue;
      seenUsers++;
      if (seenUsers == keepUserTurns) return i;
    }
    return 0;
  }

  /// 本地模型的提示字符上限（约 1~2k token，防止 CPU prefill 拖到分钟级）
  /// 提示字符上限：关闭工具时压到 4000（prefill 快）；开启工具时放宽以容纳工具清单。
  /// 配置了 [AgentModel.contextWindow] 时取两者较小值（小窗口不硬塞）。
  int get _localMaxChars {
    final base = toolsEnabled ? 12000 : 4000;
    final window = AgentContextBudget.charsForWindow(
      _model?.contextWindow ?? 0,
    );
    if (window <= 0) return base;
    return window < base ? window : base;
  }
  int _messageChars(List<Message> msgs) {
    var n = 0;
    for (final m in msgs) {
      for (final p in m.content) {
        final text = p.text;
        if (text != null && text.isNotEmpty) {
          n += text.length;
        } else if (p.isToolRequest) {
          n += (p.toolRequest?.input?.toString().length ?? 0);
        } else if (p.isToolResponse) {
          n += (p.toolResponse?.output?.toString().length ?? 0);
        }
      }
    }
    return n;
  }

  /// 单条消息的 token 估算（与 [_messageChars] 同口径，但按 token 计）。
  int _messageTokensOf(Message message) {
    var n = 0;
    for (final p in message.content) {
      final text = p.text;
      if (text != null && text.isNotEmpty) {
        n += AgentContextBudget.estimateTokens(text);
      } else if (p.isToolRequest) {
        n += AgentContextBudget.estimateTokens(
          p.toolRequest?.input?.toString() ?? '',
        );
      } else if (p.isToolResponse) {
        n += AgentContextBudget.estimateTokens(
          p.toolResponse?.output?.toString() ?? '',
        );
      }
    }
    return n;
  }

  int _messagesTokens(List<Message> msgs) {
    var n = 0;
    for (final m in msgs) {
      n += _messageTokensOf(m);
    }
    return n;
  }

  /// 本回合提示 token 预算（P3-2：按模型窗口自适应）。
  int get _promptTokenBudget => AgentContextBudget.promptTokensFor(
        contextWindow: _model?.contextWindow ?? 0,
        local: _isLocalModel,
        toolsEnabled: toolsEnabled,
      );

  /// 发给模型的 messages：本地模型走"精简提示 + 裁历史 + 字符上限"，
  /// 云端模型只在超过 [_cloudMaxChars] 时按回合裁剪。
  List<Message> get _requestMessages {
    if (!_isLocalModel) {
      return _trimCloudMessages(_messages);
    }

    final convo = <Message>[
      for (final m in _messages)
        if (m.role != Role.system) m,
    ];
    var start = convo.length - AgentService._localKeepTurns * 2;
    if (start < 0) start = 0;
    final trimmed = convo.sublist(start);

    // 关键：只有当"工具调用关闭"时才用精简提示；开启工具时必须保留完整系统提示
    //（精简提示里写着"不具备工具调用能力"，会把工具能力显式关死）。
    final system = Message(
      role: Role.system,
      content: [
        TextPart(
          text: systemPromptOverride ??
              (toolsEnabled || _profile.promptMode == AgentPromptMode.pageQa
                  ? _systemPromptForTurn
                  : AgentService._localSystemPrompt),
        ),
      ],
    );

    // 预算内从新到旧保留连续历史；最后一条消息始终保留（通常是本轮用户问题）。
    // 旧实现从最旧开始丢，系统提示一旦超限（例如注入 A2UI 契约后），
    // 会把用户问题也丢掉，模型只能看到 system。
    final budget = _localMaxChars - _messageChars([system]);
    final keep = <Message>[];
    var used = 0;
    for (var i = trimmed.length - 1; i >= 0; i--) {
      final cost = _messageChars([trimmed[i]]);
      if (keep.isNotEmpty && used + cost > budget) break;
      keep.insert(0, trimmed[i]);
      used += cost;
    }
    final out = <Message>[system, ...keep];
    appLog.info('AgentService: 本地模型提示裁剪 ${_messages.length}→${out.length} 条, '
        '${_messageChars(out)} 字符（上限 $_localMaxChars）');
    return out;
  }

  /// 云端模型按"最近完整回合 + 检索回填"裁剪（P3-2）。
  ///
  /// 1. 按模型窗口算 token 预算（未配置窗口 → 24k）；
  /// 2. 最近回合必留，早期回合按与当前问题的词法相关度回填；
  /// 3. 被丢掉的回合压成滚动摘要（跨重启复用，见 [_sessionSummary]）。
  List<Message> _trimCloudMessages(List<Message> all) {
    final budget = _promptTokenBudget;
    final system = <Message>[
      for (final m in all)
        if (m.role == Role.system) m,
    ];
    final convo = <Message>[
      for (final m in all)
        if (m.role != Role.system) m,
    ];
    final systemTokens = _messagesTokens(system);
    final convoTokens = _messagesTokens(convo);
    // 摘要本身也占预算，先扣掉已持久化摘要的估算
    final summaryReserve = _sessionSummary.isEmpty
        ? 0
        : AgentContextBudget.estimateTokens(_sessionSummary);
    final available = budget - systemTokens - summaryReserve;
    if (convoTokens <= available) {
      // 已压缩过的会话：即使当前未超预算，也要把滚动摘要带给模型，
      // 否则压缩后旧历史被移除、摘要却丢了。
      if (_sessionSummary.isEmpty) return all;
      return <Message>[
        ...system,
        Message(
          role: Role.system,
          content: [TextPart(text: '[早期对话摘要] $_sessionSummary')],
        ),
        ...convo,
      ];
    }

    final plan = AgentHistorySelector.plan(
      messages: convo,
      budgetTokens: available < 1 ? 1 : available,
      query: _lastTurnQuery,
      tokensOf: _messageTokensOf,
    );
    final kept = [for (final i in plan.keptIndexes) convo[i]];
    final dropped = [for (final i in plan.droppedIndexes) convo[i]];

    final summary = _mergeSummary(dropped);
    final out = <Message>[
      ...system,
      if (summary != null && summary.isNotEmpty)
        Message(role: Role.system, content: [TextPart(text: summary)]),
      ...kept,
    ];
    appLog.info('AgentService: 云端提示裁剪 ${all.length}→${out.length} 条, '
        '${_messageChars(out)} 字符 / ${_messagesTokens(out)} tokens '
        '（预算 $budget tokens，回填 ${plan.retrievedIndexes.length} 条相关历史）'
        '${summary == null ? '' : '，含滚动摘要'}');
    return out;
  }

  /// 把被裁掉的回合并进滚动摘要（累积、限长、去空）。
  ///
  /// 返回给模型看的 `[早期对话摘要]` 文本；同时把新摘要异步落库，
  /// 下次冷启动/切会话时直接复用，不必重新推导。
  String? _mergeSummary(List<Message> dropped) {
    // 同一回合内多次计算请求（工具步）会拿到相同的 dropped 集合：
    // 形状不变就不再重复追加，避免摘要里出现重复片段。
    final shape = '${dropped.length}:${_messageChars(dropped)}';
    if (shape == _lastSummaryShape) {
      return _sessionSummary.isEmpty ? null : '[早期对话摘要] $_sessionSummary';
    }
    _lastSummaryShape = shape;

    final snippets = <String>[];
    for (final m in dropped) {
      if (m.role == Role.system) continue;
      final text = m.content
          .map((p) => p.text ?? '')
          .where((t) => t.isNotEmpty)
          .join(' ')
          .trim();
      if (text.isEmpty) continue;
      final prefix = m.role == Role.user ? '用户：' : '助手：';
      snippets.add(
        '$prefix${text.length > 80 ? '${text.substring(0, 80)}…' : text}',
      );
    }
    if (snippets.isEmpty && _sessionSummary.isEmpty) return null;

    final parts = <String>[
      if (_sessionSummary.isNotEmpty) _sessionSummary,
      ...snippets,
    ];
    var merged = parts.join('；');
    // 限长：保留最新部分，避免摘要本身把预算吃光
    const maxChars = 1200;
    if (merged.length > maxChars) {
      merged = '…${merged.substring(merged.length - maxChars)}';
    }
    final next = '[早期对话摘要] $merged';
    final nextBody = merged;
    if (nextBody != _summaryPersisted) {
      _summaryPersisted = nextBody;
      _sessionSummary = nextBody;
      _persistSessionSummary(nextBody);
    } else {
      _sessionSummary = nextBody;
    }
    return next;
  }
  /// 从存储加载当前会话摘要（切会话/初始化时调用）。
  Future<void> _loadSessionSummary() async {
    final id = _sessionStore?.current?.id;
    _sessionSummary = '';
    _summaryPersisted = '';
    _lastSummaryShape = '';
    if (id == null) return;
    final stored = await _sessionStore?.readSummary(id);
    if (stored == null || stored.isEmpty) {
      _refreshSessionContextTokens();
      return;
    }
    _sessionSummary = stored;
    _summaryPersisted = stored;
    _refreshSessionContextTokens();
  }

  void _persistSessionSummary(String body) {
    final id = _sessionStore?.current?.id;
    if (id == null) return;
    unawaited(
      (_sessionStore?.writeSummary(id, body) ?? Future<void>.value())
          .catchError((Object error) {
        appLog.error('AgentService: 保存会话摘要失败 - $error');
      }),
    );
  }

  /// 为本轮请求注入"可展示控件"提示（不持久化、不强制出卡）。
  List<Message> _withControlHint(List<Message> base, String userText) {
    if (!toolsEnabled) return base;
    final controls = AgentInlineCards.controlsInText(userText);
    if (controls.isEmpty) return base;
    final details = controls.map((s) => '${s.configKey}（${s.title}）').join('、');
    final keys = controls.map((s) => s.configKey).join('、');
    final hint = '[UI hint] 用户提到了可交互配置：$details。'
        '请直接调用 showConfigControl(key=...) 展示控件卡片，'
        '不要只在文字里描述，也不要让用户去设置里打开或点击展开；'
        '可用 key：$keys。只有纯概念性解释时才可以不调用。';
    final out = List<Message>.of(base);
    final at = out.isNotEmpty && out.first.role == Role.system ? 1 : 0;
    out.insert(at, Message(role: Role.system, content: [TextPart(text: hint)]));
    return out;
  }
  /// 清理本轮临时系统提示（[UI hint] / 早期摘要），避免跨回合累积。
  ///
  /// 早期摘要按需重建：下一轮仍超预算时 `_trimCloudMessages` 会重新生成。
  void _stripTransientHints(List<Message> messages) {
    messages.removeWhere((m) {
      if (m.role != Role.system) return false;
      return m.content.any((p) {
        final text = p.text ?? '';
        return text.startsWith('[UI hint]') || text.startsWith('[早期对话摘要]');
      });
    });
  }
}
