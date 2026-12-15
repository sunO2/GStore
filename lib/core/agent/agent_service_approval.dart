// AgentService 敏感工具精确一次性审批、用户确认节点、待确认持久化与模型回合确认暂停协调。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 敏感工具精确一次性审批、用户确认节点、待确认持久化与模型回合确认暂停协调。
extension _AgentServiceApprovalPart on AgentService {
  /// 确认工具执行（用户确认/选项选择/多选勾选）
  ///
  /// 注意（安全复核）：这里**不再签发**任何回合级/宽泛授权。模型单独用
  /// 良性问题取得确认后，不得据此放行任意敏感工具；敏感工具执行前必须由
  /// `_runAction` 绑定实际工具与参数向用户确认（或来自同批精确审批凭据）。
  Future<String> _confirmAction(Map<String, dynamic> params) async {
    final question = params['question']?.toString() ?? '';
    final options = _parseOptions(params['options']);
    // 多选模式：模型传 multiSelect=true（或 multiSelect='true'）
    final multiSelect = params['multiSelect'] == true ||
        params['multiSelect']?.toString() == 'true';
    return _requestUserConfirmation(question,
        options: options, multiSelect: multiSelect);
  }
  /// 审批凭据绑定的会话 ID（回合开始时捕获，切会话不串用）。
  String get _approvalSessionId =>
      _turnSessionId ?? _sessionStore?.current?.id ?? '';

  /// 审批凭据绑定的回合 ID。
  String get _approvalTurnId => _currentTurnId ?? '';

  /// 取消并清理所有等待中的工具级确认（dispose/stopGenerating）。
  void _cancelPendingConfirmations() {
    final pending = _pendingConfirmations.values.toList();
    _pendingConfirmations.clear();
    if (pending.isEmpty) return;
    for (final completer in pending) {
      if (!completer.isCompleted) completer.complete('取消');
    }
    AgentNotificationService.instance.onConfirmResolved();
  }
  /// 为持久化的 running 确认消息重新注册等待 completer（重启/重进恢复交互）
  void _restorePendingConfirmations() {
    if (_disposed) return;
    for (final msg in messages.value) {
      if (msg.isToolResult &&
          msg.toolType == AgentToolType.confirm &&
          msg.toolStatus == AgentToolStatus.running) {
        if (!_pendingConfirmations.containsKey(msg.id)) {
          final completer = Completer<String>();
          _pendingConfirmations[msg.id] = completer;
          // 挂起等待：resolveConfirmation 完成时收尾消息状态
          unawaited(completer.future.then((choice) {
            // 先清持久化中的 running 记录，避免重启后残留"待确认"UI
            _clearPendingConfirmation(msg.id);
            if (choice.isEmpty || choice == '取消') {
              _updateToolMessage(msg,
                  status: AgentToolStatus.error, detail: '已取消');
            } else {
              _updateToolMessage(
                msg,
                status: AgentToolStatus.done,
                detail:
                    msg.confirmOptions != null && msg.confirmOptions!.isNotEmpty
                        ? '已选择：$choice'
                        : '已确认',
              );
            }
            _pendingConfirmations.remove(msg.id);
            AgentNotificationService.instance.onConfirmResolved();
          }).catchError((_) {}));
        }
      }
    }
  }
  /// 判定是否为敏感工具调用（破坏性/不可逆），必须先经 confirmAction 确认。
  /// 单一来源：协议注册表的 sensitiveActions / alwaysSensitive。
  bool _isSensitiveTool(String name, Map<String, dynamic> params) =>
      AgentToolCatalog.byName(name)?.isSensitiveCall(params) ?? false;

  /// 校验并消费敏感工具的精确一次性审批凭据（S1，fail-closed）。
  ///
  /// 仅接受严格匹配 `(toolName, canonicalArgsHash, sessionId, turnId)` 的
  /// 凭据并立即消费；不存在任何宽泛/回合级授权兜底。
  bool _consumeExactSensitiveApproval(
    String name,
    Map<String, dynamic> params, {
    required String sessionId,
    required String turnId,
  }) {
    if (_disposed) return false;
    return _approvalLedger.consume(
          toolName: name,
          args: params,
          sessionId: sessionId,
          turnId: turnId,
        ) ==
        AgentApprovalResult.approved;
  }

  /// 敏感工具执行前授权门禁：先消费精确绑定凭据；没有凭据时，仅在确认
  /// 界面可见的情况下向用户展示**实际工具与参数**并获得绑定该调用的确认。
  ///
  /// 返回 null 表示已授权（凭据已消费）；返回非 null 为给模型的拒绝文本。
  Future<String?> _authorizeSensitiveToolAction(
    String name,
    Map<String, dynamic> params,
  ) async {
    if (_disposed) {
      return '安全拦截：$name 未执行（服务已释放）。';
    }
    final sessionId = _approvalSessionId;
    final turnId = _approvalTurnId;
    if (_consumeExactSensitiveApproval(
      name,
      params,
      sessionId: sessionId,
      turnId: turnId,
    )) {
      return null;
    }

    // 后台/无确认界面：保持安全拦截，不发起无人确认的用户确认。
    if (!_isConfirmationSurfaceVisible) {
      _logAi('◆ 安全门禁拒绝敏感工具', data: {
        'tool': name,
        'reason': 'missing_exact_approval_background',
      });
      return '安全拦截：$name 属于敏感操作，缺少有效的一次性确认凭据，'
          '且当前 AI 助手页不在前台，已拒绝执行。';
    }

    // 系统直接展示实际工具名/标签、操作详情、参数预览与参数哈希摘要，
    // 不使用模型自由生成的确认问题，避免“良性问题骗确认”。
    final choice = await _showSensitiveActionConfirmation(name, params);
    if (!AgentService._isPositiveConfirmationChoice(choice)) {
      _logAi('◆ 安全门禁拒绝敏感工具', data: {
        'tool': name,
        'reason': 'user_rejected_exact_confirmation',
      });
      return '安全拦截：用户已取消/拒绝 $name 的敏感操作确认，未执行。';
    }
    if (_disposed || _cancelRequested) {
      return '安全拦截：$name 未执行（已停止或服务已释放）。';
    }
    if (_approvalSessionId != sessionId || _approvalTurnId != turnId) {
      _logAi('◆ 安全门禁拒绝敏感工具', data: {
        'tool': name,
        'reason': 'context_changed_during_confirmation',
      });
      return '安全拦截：确认期间会话或回合已变化，$name 未执行。';
    }

    // 用户确认的是这次实际调用：签发精确绑定凭据并立即消费，只执行这一次。
    _approvalLedger.issue(
      toolName: name,
      args: params,
      sessionId: sessionId,
      turnId: turnId,
    );
    if (_consumeExactSensitiveApproval(
      name,
      params,
      sessionId: sessionId,
      turnId: turnId,
    )) {
      _logAi('◆ 用户确认敏感工具实际调用', data: {
        'tool': name,
        'argsHash': AgentApprovalLedger.argsHash(params).substring(0, 24),
        'mode': 'interactiveExact',
      });
      return null;
    }
    return '安全拦截：$name 的一次性确认凭据校验失败，未执行。';
  }

  /// 向用户展示实际敏感调用内容并发起确认（不信任模型生成的确认问题）。
  Future<String> _showSensitiveActionConfirmation(
    String name,
    Map<String, dynamic> params,
  ) {
    final spec = AgentToolCatalog.byName(name);
    final label = spec?.label ?? name;
    final detail = spec == null ? name : _toolDetailFor(spec, params);
    final digest = AgentApprovalLedger.argsHash(params);
    Object? redacted;
    try {
      redacted = SecretRedactor.redactJson(params, redactStrings: true);
    } catch (_) {
      redacted = params;
    }
    String argsPreview;
    try {
      argsPreview = jsonEncode(redacted);
    } catch (_) {
      argsPreview = redacted.toString();
    }
    const maxPreviewChars = 320;
    if (argsPreview.length > maxPreviewChars) {
      argsPreview =
          '${argsPreview.substring(0, maxPreviewChars)}…（参数过长已截断）';
    }
    final question = '敏感操作需要确认\n'
        '工具：$label（$name）\n'
        '操作：$detail\n'
        '参数：$argsPreview\n'
        '规范化参数摘要：${digest.substring(0, 24)}…\n\n'
        '是否允许仅执行这一次操作？';
    return _requestUserConfirmation(
      question,
      options: const ['允许', '取消'],
    );
  }

  /// 请求用户确认（创建确认节点，等待用户选择）
  /// [question] 确认问题；[options] 选项列表（null 时二选一确认/取消）
  /// [multiSelect] 是否多选（勾选多个选项后统一确认，默认单选/二选一）
  /// 返回用户的选择结果字符串供模型使用：
  /// - 多选：多个选项用 "、" 连接（如 "缓存、图标"）
  /// - 单选：所选选项
  /// - 二选一：'确认' / '取消'
  Future<String> _requestUserConfirmation(
    String question, {
    List<String>? options,
    bool multiSelect = false,
  }) async {
    if (_disposed) return '用户已取消';
    if (question.isEmpty) {
      return '确认问题不能为空';
    }

    // 子 Agent：把确认请求冒泡给父会话，由父会话 UI 统一处理。
    final delegate = confirmationHandler;
    if (delegate != null) {
      return delegate(question, options: options, multiSelect: multiSelect);
    }

    final msg = _createConfirmationNode(
      question,
      options,
      multiSelect: multiSelect,
    );
    final completer = Completer<String>();
    _pendingConfirmations[msg.id] = completer;

    // 等待 UI 选择（resolveConfirmation 完成）
    final choice = await completer.future;
    _pendingConfirmations.remove(msg.id);
    if (_disposed) return '用户已取消';
    // 确认已解决：清理待确认持久化 + 关闭通知
    _clearPendingConfirmation(msg.id);
    AgentNotificationService.instance.onConfirmResolved();
    return _applyConfirmationChoice(msg, choice, options, multiSelect);
  }

  /// 创建确认节点：定稿文本、插入工具消息、持久化并发送后台通知。
  AgentMessage _createConfirmationNode(
    String question,
    List<String>? options, {
    required bool multiSelect,
  }) {
    _commitActiveStreamText();

    final msg = _addToolMessage(AgentToolType.confirm, question);
    msg.confirmOptions = options;
    msg.confirmMultiSelect = multiSelect;

    _persistPendingConfirmation(
      msg,
      question,
      options,
      multiSelect: multiSelect,
    );
    _notifyConfirmIfBackground(
      msg.id,
      question,
      options,
      multiSelect: multiSelect,
    );
    return msg;
  }

  /// 将用户选择写回确认消息，并生成给模型的工具结果文本。
  String _applyConfirmationChoice(
    AgentMessage msg,
    String choice,
    List<String>? options,
    bool multiSelect,
  ) {
    if (choice.isEmpty || choice == '取消') {
      _updateToolMessage(msg, status: AgentToolStatus.error, detail: '已取消');
      return '用户已取消';
    }
    if (multiSelect || (options != null && options.isNotEmpty)) {
      _updateToolMessage(
        msg,
        status: AgentToolStatus.done,
        detail: '已选择：$choice',
      );
      return '用户已选择：$choice';
    }
    _updateToolMessage(msg, status: AgentToolStatus.done, detail: '已确认');
    return '用户已确认';
  }

  /// 持久化待确认消息（B3：写入当前会话，重启后可恢复确认 UI）
  void _persistPendingConfirmation(
    AgentMessage msg,
    String question,
    List<String>? options, {
    bool multiSelect = false,
  }) {
    if (_disposed) return;
    final session = _sessionStore?.current;
    if (session == null) return;
    session.messages.removeWhere((m) =>
        m.isToolResult &&
        m.toolType == AgentToolType.confirm.name &&
        m.toolDetail == question);
    session.messages.add(SessionMessage(
      isUser: false,
      text: question,
      isToolResult: true,
      toolType: AgentToolType.confirm.name,
      toolStatus: AgentToolStatus.running.name,
      toolDetail: question,
      time: msg.time.millisecondsSinceEpoch,
      seq: msg.seq,
      turnId: msg.turnId,
      confirmOptions: options,
      confirmMultiSelect: multiSelect,
    ));
    // 登记为"已持久化的工具消息"：用户选择后 _updateToolMessage(done) →
    // _persistMessage 会走更新分支覆盖本条 running 记录，
    // 避免 session 中残留 running 确认导致重启后仍显示多选框。
    _persistedToolIds.add(msg.id);
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    _sessionStore?.save();
    _syncSessionCache(session);
  }

  /// 清理已解决的待确认（从持久化中移除 running 记录）
  ///
  /// 该确认已解决（用户已选择/取消）时调用：删除会话中 running 状态的
  /// confirm 记录。终态记录由 _updateToolMessage(done/error) → _persistMessage
  /// 随后新增——若残留 running 记录，重启后 _restorePendingConfirmations 会
  /// 把它恢复成"待确认"UI（多选框/按钮仍可点），与实际已选择不符。
  void _clearPendingConfirmation(String msgId) {
    if (_disposed) return;
    final session = _sessionStore?.current;
    if (session == null) return;
    final before = session.messages.length;
    session.messages.removeWhere((m) =>
        m.isToolResult &&
        m.toolType == AgentToolType.confirm.name &&
        m.toolStatus == AgentToolStatus.running.name);
    if (session.messages.length != before) {
      session.updatedAt = DateTime.now().millisecondsSinceEpoch;
      _sessionStore?.save();
      _syncSessionCache(session);
    }
  }

  /// 页面不可见时，将确认请求升级为通知栏按钮（B3）
  void _notifyConfirmIfBackground(
    String msgId,
    String question,
    List<String>? options, {
    bool multiSelect = false,
  }) {
    // 页面内对话：确认 UI 已在消息卡展示，无需通知打扰
    if (!_notifyOnlyWhenBackground) return;
    try {
      AgentNotificationService.instance.init();
      AgentNotificationService.instance.onConfirmRequest(
        msgId: msgId,
        question: question,
        options: options,
        multiSelect: multiSelect,
      );
    } catch (e) {
      appLog.error('AgentService: 确认通知失败 - $e');
    }
  }
  /// 用户确认模型回合后签发审批凭据（S1，严格按实际调用绑定）。
  ///
  /// 只有当同批请求中明确包含敏感工具请求时，才为这些精确请求签发
  /// `(toolName, 参数哈希, sessionId, turnId)` 一次性凭据；同批没有敏感
  /// 工具（例如单独的良性 confirmAction）时不签发任何授权，后续敏感工具
  /// 必须重新由系统展示实际参数并取得用户确认。
  void _grantApprovalsForModelPause(_ModelConfirmationPause paused) {
    final sessionId = paused.sessionId;
    final turnId = paused.turnId ?? '';
    // 新一轮确认先清理同上下文旧凭据，避免残留授权叠加。
    _approvalLedger.clearForContext(sessionId: sessionId, turnId: turnId);
    var issued = 0;
    for (final request in paused.requests) {
      final name = request.toolRequest.name;
      if (name == AgentService.confirmToolName) continue;
      final params = _toolInputMap(request.toolRequest.input);
      if (!_isSensitiveTool(name, params)) continue;
      _approvalLedger.issue(
        toolName: name,
        args: params,
        sessionId: sessionId,
        turnId: turnId,
      );
      issued++;
    }
    _logAi('◆ 用户确认签发敏感工具审批', data: {
      'turnId': turnId,
      'issued': issued,
      'mode': issued == 0 ? 'none' : 'bound',
    });
  }
  /// 暂停模型回合，等待用户处理 confirmAction。
  void _pauseForModelConfirmation({
    required GenerateResult<dynamic> result,
    required List<ToolRequestPart> requests,
    required ModelRef<dynamic> model,
    required List<String> toolNames,
    required AgentTurnTrace trace,
  }) {
    final confirm = requests.firstWhere(
      (request) => request.toolRequest.name == AgentService.confirmToolName,
    );
    final input = _toolInputMap(confirm.toolRequest.input);
    final question = input['question']?.toString() ?? '';
    final options = _parseOptions(input['options']);
    final multiSelect = input['multiSelect'] == true ||
        input['multiSelect']?.toString() == 'true';

    final msg = _createConfirmationNode(
      question,
      options,
      multiSelect: multiSelect,
    );
    // 新的确认暂停期间清理旧的未消费敏感凭据，避免取消后仍被消费。
    _approvalLedger.clearForContext(
      sessionId: _approvalSessionId,
      turnId: _currentTurnId ?? '',
    );
    _modelConfirmationPause = _ModelConfirmationPause(
      message: msg,
      requests: List<ToolRequestPart>.of(requests),
      conversation: List<Message>.of(result.messages),
      model: model,
      toolNames: List<String>.of(toolNames),
      trace: trace,
      turnId: _currentTurnId,
      sessionId: _approvalSessionId,
    );
    _lastTurnTrace = trace;
    _logAi('◆ 回合暂停等待确认', data: {
      'msgId': msg.id,
      'question': _briefLog(question, max: 200),
      'toolRequests': requests.length,
    });
  }
}
