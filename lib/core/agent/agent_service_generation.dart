// AgentService 单步模型生成、流式解析、断流重试/非流式兜底与思考内容解析。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 单步模型生成、流式解析、断流重试/非流式兜底与思考内容解析。
extension _AgentServiceGenerationPart on AgentService {
  /// 取结构化思考内容（Genkit [ReasoningPart]，如 Gemini 的 thought）
  ///
  /// 注：OpenAI 兼容插件的流式只发 TextPart，`reasoning_content` 不会到达这里；
  /// 那种情况由 [_applyStreamText] 的内联 think 解析兜底。
  String _extractReasoning(dynamic chunk) {
    try {
      final content = chunk.content;
      if (content is List) {
        final buf = StringBuffer();
        for (final p in content) {
          if (p is Part && p.isReasoning) {
            buf.write(p.reasoning ?? '');
          }
        }
        return buf.toString();
      }
    } catch (e) {
      // 不再静默：chunk 结构异常会直接导致思考内容丢失，必须可见
      _logAi('⚠ 读取 chunk.content 失败（思考可能丢失）', data: {'error': e.toString()});
    }
    return '';
  }

  /// 应用可见文本增量：把内联 ` thinking…<｜end▁of▁thinking｜>` 拆到 reasoning，正文留在 text
  void _applyStreamText(AgentMessage msg, String delta) {
    _streamRaw += delta;
    final split = splitThink(_streamRaw);
    if (split.$1.isNotEmpty) {
      msg.reasoning = split.$1;
    }
    msg.text = split.$2;
  }

  /// 取最终响应里的思考内容（两条来源，任一命中即可）
  ///
  /// 1. `raw.choices[0].message.reasoning_content|reasoning`
  ///    —— OpenAI 兼容端点（genkit 流式会丢弃该字段，只在最终响应里保留）；
  /// 2. 最终 message 的 `ReasoningPart`（Gemini thought 等）。
  String _reasoningFromResponse(dynamic response) {
    try {
      final fromRaw = reasoningFromOpenAiRaw(response?.raw);
      if (fromRaw.trim().isNotEmpty) return fromRaw;
    } catch (e) {
      _logAi('⚠ 解析 raw 思考字段失败', data: {'error': e.toString()});
    }
    try {
      final content = response?.message?.content;
      if (content is List) {
        final buf = StringBuffer();
        for (final p in content) {
          if (p is Part && p.isReasoning) buf.write(p.reasoning ?? '');
        }
        return buf.toString();
      }
    } catch (e) {
      _logAi('⚠ 读取最终 message.content 失败', data: {'error': e.toString()});
    }
    return '';
  }

  /// 生成结束时补取思考内容
  ///
  /// OpenAI 兼容端点的 `reasoning_content` 不在任何流式 chunk 中，
  /// 只能在最终响应里拿到 —— 补到本回合最后一条 agent 文本消息上，
  /// 否则用户会"看不到思考过程"。
  void _backfillReasoning(dynamic response) {
    final text = _reasoningFromResponse(response);
    if (text.trim().isEmpty) return;
    final msg = _activeStreamMsg ?? _lastTurnTextMessage();
    if (msg == null || msg.reasoning.isNotEmpty) return;
    msg.reasoning = text;
    msg.reasoningDone = true;
    _notifyMessages();
    appLog.info('AgentService: 补取思考内容 ${text.length} 字');
  }

  /// 本回合最后一条 agent 文本消息（无活跃流式消息时用于挂载思考内容）
  AgentMessage? _lastTurnTextMessage() {
    final turnId = _currentTurnId;
    final list = messages.value;
    for (var i = list.length - 1; i >= 0; i--) {
      final m = list[i];
      if (m.isUser || m.isToolResult) continue;
      if (turnId == null || m.turnId == turnId) return m;
    }
    return null;
  }
  /// 执行一次模型调用并把流式文本/思考写进 UI；返回该步最终响应。
  ///
  /// 取消时返回 null（不再等待 onResult，避免取消后卡住）。
  /// 一次模型步：流式请求 + 断流重试 + 非流式兜底。
  ///
  /// 不少 OpenAI 兼容网关（反向代理 / new-api 等）对 SSE 的长连接处理不稳，
  /// 会中途 `Connection closed while receiving data`。这里：
  /// 1. 流式失败先重试一次（清掉半截输出，避免重复）；
  /// 2. 仍失败则改用非流式请求（不带 chunk 回调）拿完整结果。
  Future<GenerateResult<dynamic>?> _generateStep({
    required ModelRef<dynamic> model,
    required List<Message> messages,
    required List<String> toolNames,
    required AgentTurnTrace trace,
  }) async {
    trace.modelSteps++;
    final override = debugGenerateStepOverride;
    if (override != null) {
      return override(messages, toolNames, trace);
    }
    _logAi('▶ 模型步', data: {
      'step': trace.modelSteps,
      'messages': messages.length,
      'tools': toolNames.length,
    });

    final ai = debugAiOverride ?? _ai!;
    // 无工具模式（包括达到最大步数后的强制总结）不加载 Skills Middleware，
    // 避免它自动追加 use_skill 工具。
    // Profile 级目录：页面问答只拿到 browser-userscript，不会看到应用商店 Skill。
    final skillDir = toolNames.isEmpty
        ? null
        : await _skillStore.ensureProfileSkills(
            _profile.id,
            _profile.skillIds,
          );
    final use = skillDir == null
        ? null
        : [
            skills(skillPaths: [skillDir.path])
          ];

    const maxStreamAttempts = 2;
    String? lastFailure;

    for (var attempt = 1; attempt <= maxStreamAttempts; attempt++) {
      if (_cancelRequested) return null;
      if (attempt > 1) {
        _resetStreamForRetry();
        await Future<void>.delayed(const Duration(milliseconds: 600));
        _logAi('↻ 流式中断，重试模型请求', data: {
          'attempt': attempt,
          'reason': lastFailure,
        });
      }

      try {
        final stream = ai.generateStream<dynamic, void>(
          model: model,
          messages: messages,
          toolNames: toolNames.isEmpty ? null : toolNames,
          use: use,
          // 本循环自己执行工具；maxTurns=1 防止 Genkit 再次进入内部工具循环
          maxTurns: 1,
          returnToolRequests: true,
        );

        final a2uiStream = _a2uiTurnProcessor?.openContinuingStream(
          state: _a2uiTurnState,
        );

        await for (final chunk in stream) {
          if (_cancelRequested) break;
          final reasoning = _extractReasoning(chunk);
          final text = chunk.text;
          trace.addChunk(
            textChars: text.length,
            reasoningChars: reasoning.length,
          );
          if (reasoning.isEmpty && text.isEmpty) continue;

          // 工具调用后 _activeStreamMsg 被置空：懒创建新消息，
          // 使其 seq 排在工具消息之后，保证"回复→工具→回复"顺序
          if (reasoning.isNotEmpty) {
            final active = _ensureActiveStreamMessage();
            if (active.reasoning.isEmpty) {
              _logAi('◆ 思考分片开始(结构化)',
                  data: {'head': _briefLog(reasoning, max: 120)});
            }
            active.reasoning += reasoning;
          }
          if (text.isNotEmpty) {
            if (a2uiStream != null) {
              _a2uiRawBuffer += text;
              _consumeA2uiParts(a2uiStream.feed(text));
            } else {
              final active = _ensureActiveStreamMessage();
              final hadReasoning = active.reasoning.isNotEmpty;
              _applyStreamText(active, text);
              if (!hadReasoning && active.reasoning.isNotEmpty) {
                _logAi('◆ 思考分片开始(内联 think)', data: {
                  'head': _briefLog(active.reasoning, max: 120),
                });
              }
            }
          }
          _notifyMessages();
        }

        if (a2uiStream != null) {
          try {
            _consumeA2uiParts(a2uiStream.close());
          } catch (error) {
            appLog.warning('AgentService: 关闭 A2UI 流失败 - $error');
          }
        }

        if (_cancelRequested) return null;
        final response = await stream.onResult;
        if (response.finishReason == FinishReason.failed &&
            _isTransientStreamFailure(response.finishMessage) &&
            attempt < maxStreamAttempts) {
          lastFailure = response.finishMessage;
          appLog.warning(
            'AgentService: 模型流中断（attempt=$attempt）'
            ' ${response.finishMessage ?? ''}',
          );
          continue;
        }
        return response;
      } catch (error) {
        if (_cancelRequested) return null;
        if (attempt < maxStreamAttempts &&
            _isTransientStreamFailure(error.toString())) {
          lastFailure = error.toString();
          appLog.warning('AgentService: 模型流异常（attempt=$attempt） $error');
          continue;
        }
        rethrow;
      }
    }

    // 两次流式都失败：改用非流式请求，避开 SSE 长连接问题。
    _resetStreamForRetry();
    _logAi('⇢ 流式连续失败，改用非流式请求', data: {'reason': lastFailure});
    final response = await ai.generate<dynamic, void>(
      model: model,
      messages: messages,
      toolNames: toolNames.isEmpty ? null : toolNames,
      use: use,
      maxTurns: 1,
      returnToolRequests: true,
    );
    final text = response.text;
    if (text.isNotEmpty && !_cancelRequested) {
      final active = _ensureActiveStreamMessage();
      _applyStreamText(active, text);
      _notifyMessages();
    }
    return response;
  }

  /// 连接被对端关闭 / 超时 / 网关 5xx 这类可重试的流式失败。
  bool _isTransientStreamFailure(String? message) {
    if (message == null || message.isEmpty) return false;
    final text = message.toLowerCase();
    return text.contains('connection closed') ||
        text.contains('clientexception') ||
        text.contains('socketexception') ||
        text.contains('connection reset') ||
        text.contains('connection terminated') ||
        text.contains('broken pipe') ||
        text.contains('error in streaming') ||
        text.contains('stream') ||
        text.contains('timed out') ||
        text.contains('timeout') ||
        text.contains('502') ||
        text.contains('503') ||
        text.contains('504');
  }

  /// 重试前清掉半截输出（否则重试内容会重复追加）。
  void _resetStreamForRetry() {
    final active = _activeStreamMsg;
    if (active != null) {
      active.text = '';
      active.reasoning = '';
    }
    _streamRaw = '';
    _a2uiRawBuffer = '';
    if (_a2uiTurnProcessor != null) {
      _a2uiTurnState = _a2uiTurnProcessor!.createState();
    }
    _notifyMessages();
  }

  /// 懒创建当前流式文本消息（工具调用后重新创建，保证时间轴顺序）。
  AgentMessage _ensureActiveStreamMessage() {
    final existing = _activeStreamMsg;
    if (existing != null) return existing;
    final msg = AgentMessage(
      isUser: false,
      text: '',
      turnId: _currentTurnId,
    );
    _activeStreamMsg = msg;
    _streamRaw = '';
    _addMessage(msg);
    return msg;
  }
}
