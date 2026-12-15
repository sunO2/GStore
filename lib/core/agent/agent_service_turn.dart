// AgentService 回合运行器：提示词构建、Agent Loop、工具请求并行调度、确认后续跑与异步续接。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 回合运行器：提示词构建、Agent Loop、工具请求并行调度、确认后续跑与异步续接。
extension _AgentServiceTurnPart on AgentService {
  /// 系统提示词（由 [AgentPrompt] 依据协议注册表生成）
  ///
  /// 内容 = 工具目录 + 生成式敏感清单 + 错误处理指引。
  /// 技能目录由 Genkit Skills Middleware 在生成阶段注入；完整工具协议经
  /// `loadProtocol` 按需读取，完整技能经 `use_skill` 按需读取。
  String get _systemPrompt =>
      systemPromptOverride ??
      _profile.buildSystemPrompt(
        platformDescription: PlatformArch.platformDescription,
        pageContext: pageContext,
      );

  /// 本回合系统提示词（含工具子集与长期记忆）
  String get _systemPromptForTurn {
    final override = systemPromptOverride;
    if (override != null) return override;
    final base = _profile.buildSystemPrompt(
      platformDescription: PlatformArch.platformDescription,
      toolNames: _lastTurnToolNames.isEmpty ? null : _lastTurnToolNames,
      memories: _turnMemoryText ??
          _memoryStore?.renderForPrompt(query: _lastTurnQuery),
      extraToolLines: _lastExtraToolLines,
      pageContext: pageContext,
    );
    final a2ui = _lastA2uiPrompt;
    return a2ui == null ? base : '$base\n\n$a2ui';
  }

  /// 构造本回合系统提示词（只列本轮可用工具，避免模型调用未下发工具）
  void _applyTurnSystemPrompt(
    List<String> toolNames, {
    String? extraToolLines,
    String? a2uiPrompt,
  }) {
    _lastExtraToolLines = extraToolLines;
    _lastA2uiPrompt = a2uiPrompt;
    final override = systemPromptOverride;
    if (override != null) {
      final system = Message(
        role: Role.system,
        content: [TextPart(text: override)],
      );
      if (_messages.isNotEmpty && _messages.first.role == Role.system) {
        _messages[0] = system;
      } else {
        _messages.insert(0, system);
      }
      return;
    }
    final basePrompt = _profile.buildSystemPrompt(
      platformDescription: PlatformArch.platformDescription,
      toolNames: toolNames,
      memories: _turnMemoryText ??
          _memoryStore?.renderForPrompt(query: _lastTurnQuery),
      extraToolLines: extraToolLines,
      pageContext: pageContext,
    );
    final prompt =
        a2uiPrompt == null ? basePrompt : '$basePrompt\n\n$a2uiPrompt';
    final system = Message(
      role: Role.system,
      content: [TextPart(text: prompt)],
    );
    if (_messages.isNotEmpty && _messages.first.role == Role.system) {
      _messages[0] = system;
    } else {
      _messages.insert(0, system);
    }
  }

  /// 工具检索参考的最近对话文本（最多 3 条，低权重）
  List<String> _recentSelectionTexts() {
    final out = <String>[];
    for (var i = _messages.length - 1; i >= 0 && out.length < 3; i--) {
      final m = _messages[i];
      if (m.role == Role.system) continue;
      final text = m.content
          .map((p) => p.text ?? '')
          .where((t) => t.isNotEmpty)
          .join(' ')
          .trim();
      if (text.isNotEmpty) out.add(text);
    }
    return out;
  }
  /// 用户确认后继续同一模型回合。
  ///
  /// 同一批工具请求中，确认请求使用用户选择的结果；其余请求在确认后执行。
  /// [confirmed] 为 false（用户取消）时，同批敏感工具直接拒绝，不再触发
  /// 新的交互式确认，避免用户取消后仍被重复询问/误执行。
  Future<void> _resumeAfterModelConfirmation(
    _ModelConfirmationPause paused,
    String confirmationOutput, {
    bool confirmed = false,
  }) async {
    _setBusy(true);
    _currentTurnId = paused.turnId;
    _cancelRequested = false;

    final responses = <ToolResponsePart>[];
    for (var i = 0; i < paused.requests.length; i++) {
      final request = paused.requests[i];
      if (request.toolRequest.name == AgentService.confirmToolName) {
        responses.add(
          ToolResponsePart(
            toolResponse: ToolResponse(
              ref: request.toolRequest.ref ?? '${request.toolRequest.name}-$i',
              name: request.toolRequest.name,
              output: confirmationOutput,
            ),
          ),
        );
        continue;
      }
      if (_cancelRequested) {
        responses.add(_cancelledResponse(request, i));
        continue;
      }
      if (!confirmed) {
        final input = _toolInputMap(request.toolRequest.input);
        if (_isSensitiveTool(request.toolRequest.name, input)) {
          responses.add(ToolResponsePart(
            toolResponse: ToolResponse(
              ref: request.toolRequest.ref ??
                  '${request.toolRequest.name}-$i',
              name: request.toolRequest.name,
              output: '安全拦截：用户已取消敏感操作确认，'
                  '未执行 ${request.toolRequest.name}。',
            ),
          ));
          continue;
        }
      }
      responses.add(await _executeToolRequest(request, i));
    }

    paused.trace.toolResponses += responses.length;
    final conversation = <Message>[
      ...paused.conversation,
      Message(role: Role.tool, content: responses),
    ];

    _streamRaw = '';
    _activeStreamMsg = AgentMessage(
      isUser: false,
      text: '',
      turnId: paused.turnId,
    );
    _addMessage(_activeStreamMsg!);

    try {
      final response = await _runAgentLoop(
        model: paused.model,
        initialMessages: conversation,
        toolNames: paused.toolNames,
        trace: paused.trace,
      );
      if (_modelConfirmationPause != null) return;

      if (_cancelRequested || response == null) {
        final msg = _activeStreamMsg;
        if (msg != null) {
          msg.text = msg.text.trim().isEmpty ? '（已停止生成）' : msg.text.trim();
          msg.reasoningDone = true;
          _notifyMessages();
          _persistStreamMessage(msg);
        }
        return;
      }

      debugLastModelConfirmationResponse = response;
      paused.trace.finishReason = response.finishReason.value;
      if (response.finishReason == FinishReason.failed ||
          response.finishReason == FinishReason.blocked) {
        throw StateError(
          '模型生成失败（${response.finishReason.value}）'
          '${response.finishMessage == null ? '' : '：${response.finishMessage}'}',
        );
      }
      _messages = List.of(response.messages);
      _stripTransientHints(_messages);
      _backfillReasoning(response);

      final msg = _activeStreamMsg;
      if (msg != null) {
        if (msg.text.trim().isEmpty &&
            msg.reasoning.isEmpty &&
            (msg.a2uiMessages?.isEmpty ?? true)) {
          _removeMessage(msg);
        } else {
          msg.text = msg.text.trim();
          msg.reasoningDone = true;
          _notifyMessages();
          _persistStreamMessage(msg);
        }
      }
      _persistA2uiTurnMessage();
    } catch (error) {
      appLog.error('AgentService: 确认后继续失败 - $error');
      _addAssistantMessage('抱歉，确认后请求失败：${_friendlyError(error)}',
          turnId: 'err-${DateTime.now().millisecondsSinceEpoch}');
    } finally {
      if (_modelConfirmationPause == null) {
        paused.trace.finishedAt = DateTime.now();
        _lastTurnTrace = paused.trace;
        _logAi('⏱ 确认后续回合结束', data: paused.trace.toJson());
        _persistTurnTrace(paused.trace);
        _activeStreamMsg = null;
        _resetA2uiTurnState();
        _setBusy(false);
        _approvalLedger.clear();
        _currentTurnId = null;
        _cancelRequested = false;
        unawaited(_finalizeSessionTokens());
      }
    }
  }
  /// 异步工具完成后的 agent 继续生成。
  ///
  /// 下载等后台任务终态后调用：触发一轮新的 agent 生成（fire-and-forget，
  /// 不阻塞用户后续输入）——让 agent 能基于结果继续（如"下载完成，是否安装？"）。
  /// 若用户正在输入/其他生成中（busy），跳过继续（用户下条消息会自然带上上下文）。
  void _continueAfterAsyncTool(bool success, String message) {
    // busy 时（用户正在生成/输入中）不打断，留给下一条用户消息自然衔接
    if (_busy) return;
    appLog.info('AgentService: 异步工具完成，触发 agent 继续 - $message');
    unawaited(_runAgentContinuation(success, message));
  }
  /// 执行一轮"后台继续生成"：把异步工具结果作为续接指令注入 Genkit 上下文，
  /// 复用一个内部生成回合（不加用户消息，模型依据结果继续回复）。
  Future<void> _runAgentContinuation(bool success, String toolResult) async {
    if (_disposed || !_initialized || _busy) return;
    _setBusy(true);
    AgentTurnTrace? traceRef;
    try {
      // 注入"异步工具完成"续接指令到上下文（用 user 角色——所有 LLM API 均接受，
      // 不依赖 Genkit 工具消息内部协议；内容明确告知模型应继续回复）
      _messages.add(Message(
        role: Role.user,
        content: [
          TextPart(
            text: '（系统续接：上一个异步工具已结束。结果：$toolResult）'
                ' 请基于此结果继续：若成功给出下一步建议（如是否安装），若失败说明原因与建议。',
          ),
        ],
      ));
      // 用新的 turnId，独立展示这一轮"完成 → 建议"的回复
      _currentTurnId = 'turn-${DateTime.now().millisecondsSinceEpoch}';
      _turnSessionId = _sessionStore?.current?.id;
      _approvalLedger.clear();
      _streamRaw = '';
      _activeStreamMsg = AgentMessage(
        isUser: false,
        text: '',
        turnId: _currentTurnId,
      );
      _addMessage(_activeStreamMsg!);

      final requestMessages = _requestMessages;
      final toolNames = toolsEnabled
          ? (_lastTurnToolNames.isEmpty ? _modelToolNames : _lastTurnToolNames)
          : const <String>[];
      final trace = AgentTurnTrace(
        turnId: _currentTurnId!,
        provider: _model!.provider.name,
        model: _model!.effectiveModel,
        toolsEnabled: toolsEnabled,
        promptChars: _messageChars(requestMessages),
        messageCount: requestMessages.length,
        toolsOffered: toolNames.length,
      );
      traceRef = trace;
      _lastTurnTrace = trace;

      _logAi('▶ 请求(续接)', data: {
        'turnId': _currentTurnId,
        'provider': _model!.provider.name,
        'model': _model!.effectiveModel,
        'baseUrl': _model!.effectiveBaseUrl,
        'customModel': false,
        'showReasoning': _model!.showReasoning,
        'toolsEnabled': toolsEnabled,
        'tools': toolNames,
        'maxTurns': 6,
        'messages': _dumpMessagesLog(requestMessages),
      });

      final stream = _ai!.generateStream<dynamic, void>(
        model: _getModelRef(_model!),
        messages: requestMessages,
        toolNames: toolsEnabled && toolNames.isNotEmpty ? toolNames : null,
        maxTurns: 6,
      );
      await for (final chunk in stream) {
        if (_cancelRequested) {
          trace.cancelled = true;
          break;
        }
        final reasoning = _extractReasoning(chunk);
        final t = chunk.text;
        for (final part in chunk.content) {
          if (part.isToolRequest) trace.toolRequests++;
          if (part.isToolResponse) trace.toolResponses++;
        }
        trace.addChunk(
          textChars: t.length,
          reasoningChars: reasoning.length,
        );
        if (reasoning.isEmpty && t.isEmpty) continue;
        if (_activeStreamMsg == null) {
          _activeStreamMsg = AgentMessage(
            isUser: false,
            text: '',
            turnId: _currentTurnId,
          );
          _streamRaw = '';
          _addMessage(_activeStreamMsg!);
        }
        final active = _activeStreamMsg!;
        if (reasoning.isNotEmpty) {
          if (active.reasoning.isEmpty) {
            _logAi('◆ 思考分片开始(结构化/续接)',
                data: {'head': _briefLog(reasoning, max: 120)});
          }
          active.reasoning += reasoning;
        }
        if (t.isNotEmpty) {
          final hadReasoning = active.reasoning.isNotEmpty;
          _applyStreamText(active, t);
          if (!hadReasoning && active.reasoning.isNotEmpty) {
            _logAi('◆ 思考分片开始(内联 think/续接)', data: {
              'head': _briefLog(active.reasoning, max: 120),
            });
          }
        }
        _notifyMessages();
      }
      final response = await stream.onResult;
      trace.finishReason = response.finishReason.value;
      final usage = response.usage;
      if (usage != null) {
        trace.inputTokens = usage.inputTokens;
        trace.outputTokens = usage.outputTokens;
        trace.totalTokens = usage.totalTokens;
        _recordSessionUsage(usage);
      }
      _messages = List.of(response.messages);
      // 补取思考内容（与 chat 一致）
      _backfillReasoning(response);
      final msg = _activeStreamMsg;
      if (msg != null) {
        if (msg.text.trim().isNotEmpty || msg.reasoning.isNotEmpty) {
          msg.text = msg.text.trim();
          msg.reasoningDone = true;
          _notifyMessages();
          _persistStreamMessage(msg);
        } else {
          _removeMessage(msg);
        }
      }
      _logAi('■ 响应(续接)', data: {
        'turnId': _currentTurnId,
        'textLen': msg?.text.length ?? 0,
        'reasoningLen': msg?.reasoning.length ?? 0,
        'text': _briefLog(msg?.text, max: 1500),
        'reasoning': _briefLog(msg?.reasoning, max: 1500),
        'rawProbe': _probeRawReasoning(response),
      });
      _activeStreamMsg = null;
    } catch (e) {
      traceRef?.error = _friendlyError(e);
      appLog.error('AgentService: 后台继续生成失败 - $e');
      _logAi('✗ 后台继续生成失败', data: {'error': e.toString()});
    } finally {
      if (traceRef != null) {
        traceRef.finishedAt = DateTime.now();
        _lastTurnTrace = traceRef;
        _logAi('⏱ 回合结束', data: traceRef.toJson());
        _persistTurnTrace(traceRef);
      }
      _activeStreamMsg = null;
      _persistA2uiTurnMessage();
      _resetA2uiTurnState();
      _setBusy(false);
      _approvalLedger.clear();
      _currentTurnId = null;
      _cancelRequested = false;
      unawaited(_finalizeSessionTokens());
    }
  }
  /// 执行一轮自定义 Agent Loop（P2-1）。
  ///
  /// 与 Genkit 内置循环的区别：
  /// - 用 `returnToolRequests: true` 拿到工具请求后**自己执行**，从而可以对
  ///   只读工具并行执行；
  /// - 显式步数上限，超限后强制模型总结（不再调用工具）；
  /// - 工具请求/响应/模型步数写入 [AgentTurnTrace]。
  ///
  /// 返回最后一次模型响应；取消时返回 null（由 chat 统一收尾）。
  Future<GenerateResult<dynamic>?> _runAgentLoop({
    required ModelRef<dynamic> model,
    required List<Message> initialMessages,
    required List<String> toolNames,
    required AgentTurnTrace trace,
  }) async {
    var conversation = initialMessages;
    GenerateResult<dynamic>? last;
    for (var step = 0; step < AgentService._maxAgentSteps; step++) {
      if (_cancelRequested) return last;
      final result = await _generateStep(
        model: model,
        messages: conversation,
        toolNames: toolNames,
        trace: trace,
      );
      if (result == null) return last;
      last = result;
      _accumulateUsage(trace, result);

      final requests = _toolRequestsOf(result);
      if (requests.isEmpty) return result;

      // confirmAction 是回合级暂停点：先展示确认，不执行同批其他工具。
      // 用户选择后由 _resumeAfterModelConfirmation 统一执行并继续模型回合。
      if (requests.any((r) => r.toolRequest.name == AgentService.confirmToolName)) {
        trace.toolRequests += requests.length;
        _pauseForModelConfirmation(
          result: result,
          requests: requests,
          model: model,
          toolNames: toolNames,
          trace: trace,
        );
        return null;
      }

      // 最后一步仍有工具请求：先执行它们（不能留下没有 tool response 的
      // tool call，否则下一次模型请求会被 OpenAI/Gemini 拒绝），再强制总结。
      if (step == AgentService._maxAgentSteps - 1) {
        trace.toolRequests += requests.length;
        final responses = await _executeToolRequests(requests);
        trace.toolResponses += responses.length;
        if (_cancelRequested) return result;
        final forced = await _generateStep(
          model: model,
          messages: [
            ...result.messages,
            Message(role: Role.tool, content: responses),
            Message(
              role: Role.user,
              content: [
                TextPart(
                  text: '（系统提示：已达到最大工具步数。请直接总结当前进展并给出结论，'
                      '不要再调用任何工具。）',
                ),
              ],
            ),
          ],
          toolNames: const <String>[],
          trace: trace,
        );
        return forced ?? result;
      }

      trace.toolRequests += requests.length;
      final responses = await _executeToolRequests(requests);
      trace.toolResponses += responses.length;
      if (_cancelRequested) return result;

      conversation = [
        ...result.messages,
        Message(role: Role.tool, content: responses),
      ];
    }
    return last;
  }
  List<ToolRequestPart> _toolRequestsOf(GenerateResult<dynamic> result) {
    final message = result.message;
    if (message == null) return const <ToolRequestPart>[];
    return message.content
        .map((part) => part.toolRequestPart)
        .nonNulls
        .toList(growable: false);
  }

  /// 执行一步里的全部工具请求：只读且不重名 → 并行；其余串行。
  ///
  /// 返回值顺序与 [requests] 一致（模型要求 tool response 顺序稳定）。
  Future<List<ToolResponsePart>> _executeToolRequests(
    List<ToolRequestPart> requests,
  ) {
    final override = debugExecuteToolsOverride;
    if (override != null) return override(requests);
    final inputs = <Map<String, dynamic>>[
      for (final request in requests) _toolInputMap(request.toolRequest.input),
    ];
    return AgentToolScheduler.run<ToolResponsePart>(
      count: requests.length,
      parallelSafe: (i) {
        if (_cancelRequested) return false;
        final spec = AgentToolCatalog.byName(requests[i].toolRequest.name);
        return spec?.isReadOnlyCall(inputs[i]) ?? false;
      },
      groupKey: (i) => requests[i].toolRequest.name,
      execute: (i) {
        if (_cancelRequested) {
          return Future.value(_cancelledResponse(requests[i], i));
        }
        return _executeToolRequest(requests[i], i);
      },
    );
  }

  Future<ToolResponsePart> _executeToolRequest(
    ToolRequestPart part,
    int index,
  ) async {
    final request = part.toolRequest;
    final input = _toolInputMap(request.input);
    final spec = AgentToolCatalog.byName(request.name);
    String output;
    try {
      output = await _executeToolDirect(
        request.name,
        input,
        spec: spec,
      );
    } catch (e) {
      if (_lastTurnTrace?.turnId == _currentTurnId) {
        _lastTurnTrace!.toolErrors++;
      }
      output = '执行失败: $e';
    }
    return ToolResponsePart(
      toolResponse: ToolResponse(
        ref: request.ref ?? '${request.name}-$index',
        name: request.name,
        // 模型上下文是最高风险出口：工具结果统一脱敏后再回灌。
        output: SecretRedactor.redactText(output),
      ),
    );
  }

  /// 执行单个工具（元工具/确认工具不走 ActionController，与 _defineTools 保持一致）
  Future<String> _executeToolDirect(
    String name,
    Map<String, dynamic> input, {
    AgentToolSpec? spec,
  }) {
    switch (name) {
      case AgentService.loadProtocolToolName:
        return Future.value(_loadProtocol(input['target']?.toString() ?? ''));
      case AgentService.useSkillToolName:
        return _skillStore.readSkill(input['skillName']?.toString() ?? '');
      case AgentService.confirmToolName:
        return _confirmAction(input);
      case AgentService.rememberToolName:
        return _remember(input['text']?.toString() ?? '');
      case AgentService.forgetToolName:
        return _forget(
          input['id']?.toString() ?? '',
          input['text']?.toString() ?? '',
        );
      default:
        return _runAction(
          name,
          input,
          detail: spec == null ? name : _toolDetailFor(spec, input),
        );
    }
  }
  ToolResponsePart _cancelledResponse(ToolRequestPart part, int index) {
    final request = part.toolRequest;
    return ToolResponsePart(
      toolResponse: ToolResponse(
        ref: request.ref ?? '${request.name}-$index',
        name: request.name,
        output: '已取消（用户停止）',
      ),
    );
  }

  Map<String, dynamic> _toolInputMap(Object? raw) {
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {
        // 非 JSON 字符串：按空参数处理（工具会返回缺参提示）
      }
    }
    return <String, dynamic>{};
  }
  /// 生成失败时给用户看的简短文案（详细异常已入 appLog）。
  ///
  /// GenkitException 的 message 含"xxx 调用失败: 底层异常"，对用户太啰嗦，
  /// 只保留前缀（"OpenAI 兼容模型调用失败"级别的信息）；其他异常给通用提示。
  String _friendlyError(Object e) {
    final text = e.toString();
    final lower = text.toLowerCase();
    if (lower.contains('connection closed') ||
        lower.contains('error in streaming') ||
        lower.contains('clientexception') ||
        lower.contains('socketexception') ||
        lower.contains('connection reset') ||
        lower.contains('connection terminated') ||
        lower.contains('broken pipe')) {
      return '网络连接被网关中断（长连接被关闭），已自动重试，请稍后再试';
    }
    if (lower.contains('timed out') || lower.contains('timeout')) {
      return '请求超时，请稍后重试';
    }
    if (lower.contains('401') || lower.contains('unauthorized')) {
      return '鉴权失败，请检查 API Key';
    }
    if (lower.contains('429') || lower.contains('rate limit')) {
      return '请求太频繁，请稍后再试';
    }
    if (lower.contains('context length') || lower.contains('too long')) {
      return '对话太长，请新建会话';
    }
    // 去掉常见的 Dart/Genkit 前缀再截断，避免 UI 只显示一个 "Bad state"。
    var cleaned = text
        .replaceFirst('Bad state: ', '')
        .replaceFirst('GenkitException: ', '')
        .replaceFirst('Exception: ', '')
        .trim();
    final cut = cleaned.indexOf('：');
    if (cut > 0 && cut < 80) cleaned = cleaned.substring(0, cut).trim();
    if (cleaned.length > 120) cleaned = '${cleaned.substring(0, 120)}…';
    return cleaned.isEmpty ? '网络异常或服务不可用，请稍后重试' : cleaned;
  }
}
