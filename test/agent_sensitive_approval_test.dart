import 'package:flutter_test/flutter_test.dart';
import 'package:genkit/genkit.dart';
import 'package:gstore/core/agent/agent_approval.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/agent_trace.dart';
import 'package:gstore/core/core.dart';
import 'package:shared_preferences/shared_preferences.dart';

GenerateResult<dynamic> _modelResponse(
  List<Part> content, {
  required List<Message> requestMessages,
}) {
  return GenerateResult<dynamic>(
    ModelResponse(
      message: Message(role: Role.model, content: content),
      finishReason: FinishReason.stop,
    ),
    request: ModelRequest(messages: requestMessages),
  );
}

ToolRequestPart _toolRequest(
  String name,
  Map<String, dynamic> input,
  String ref,
) {
  return ToolRequestPart(
    toolRequest: ToolRequest(name: name, input: input, ref: ref),
  );
}

AgentTurnTrace _trace(String turnId) => AgentTurnTrace(
      turnId: turnId,
      provider: 'test',
      model: 'm',
      toolsEnabled: true,
      promptChars: 0,
      messageCount: 1,
      toolsOffered: 2,
    );

Future<void> _waitUntil(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<AgentMessage> _waitForRunningConfirm(AgentService service) async {
  AgentMessage? found;
  for (var i = 0; i < 200 && found == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    for (final m in service.messages.value.reversed) {
      if (m.isToolResult &&
          m.toolType == AgentToolType.confirm &&
          m.toolStatus == AgentToolStatus.running) {
        found = m;
        break;
      }
    }
  }
  expect(found, isNotNull, reason: '应创建等待用户选择的确认卡片');
  return found!;
}

String _confirmQuestion(AgentMessage msg) => msg.toolDetail ?? '';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const uninstallParams = <String, dynamic>{
    'action': 'uninstall',
    'packageName': 'com.example.sensitive',
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);
    HomeTabVisibility.instance.setHomeAgentTab(true);
  });

  tearDown(() {
    HomeTabVisibility.instance.setHomeAgentTab(false);
    HomeTabVisibility.instance.setAgentRoute(false);
  });

  test('页面在前台但无精确凭据：系统展示真实工具/参数摘要确认，取消则拒绝', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);
    expect(HomeTabVisibility.instance.agentActive, isTrue,
        reason: '前置条件：AI 助手页在前台');

    final future =
        service.debugRunAction('installedApps', uninstallParams);
    final confirm = await _waitForRunningConfirm(service);
    final question = _confirmQuestion(confirm);
    final expectedDigest =
        AgentApprovalLedger.argsHash(uninstallParams).substring(0, 24);

    expect(confirm.confirmOptions, containsAll(['允许', '取消']));
    expect(question, contains('已安装应用'));
    expect(question, contains('installedApps'));
    expect(question, contains('com.example.sensitive'));
    expect(question, contains('规范化参数摘要'));
    expect(question, contains(expectedDigest));

    service.resolveConfirmation(confirm.id, '取消');
    final result = await future;
    expect(result, contains('安全拦截'));
    expect(
      service.messages.value.any(
        (m) => m.isToolResult && m.toolName == 'installedApps',
      ),
      isFalse,
      reason: '取消确认真实操作后不得执行敏感工具',
    );
  });

  test('确认界面不可见（后台）且无精确凭据：直接安全拦截，不弹确认', () async {
    HomeTabVisibility.instance.setHomeAgentTab(false);
    HomeTabVisibility.instance.setAgentRoute(false);
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);

    final result =
        await service.debugRunAction('installedApps', uninstallParams);
    expect(result, contains('安全拦截'));
    expect(service.debugPendingConfirmationCount, 0);
    expect(
      service.messages.value.any((m) => m.toolType == AgentToolType.confirm),
      isFalse,
    );
  });

  test('用户确认实际敏感调用：仅该次通过，再次调用或参数变更须重新确认', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);

    // 第一次：确认后放行一次。
    final future1 =
        service.debugRunAction('installedApps', uninstallParams);
    final confirm1 = await _waitForRunningConfirm(service);
    expect(_confirmQuestion(confirm1), contains('com.example.sensitive'));
    service.resolveConfirmation(confirm1.id, '允许');
    final result1 = await future1;
    expect(result1, isNot(contains('安全拦截')));
    expect(result1, contains('安装模块未启用'));

    // 第二次同参数：凭据已消费，必须重新确认；取消则拒绝。
    final future2 =
        service.debugRunAction('installedApps', uninstallParams);
    final confirm2 = await _waitForRunningConfirm(service);
    expect(confirm2.id, isNot(confirm1.id));
    service.resolveConfirmation(confirm2.id, '取消');
    final result2 = await future2;
    expect(result2, contains('安全拦截'));

    // 参数变更：必须按新参数重新确认，不能复用旧确认。
    final changedParams = <String, dynamic>{
      'action': 'uninstall',
      'packageName': 'com.example.other',
    };
    final future3 =
        service.debugRunAction('installedApps', changedParams);
    final confirm3 = await _waitForRunningConfirm(service);
    final question3 = _confirmQuestion(confirm3);
    expect(question3, contains('com.example.other'));
    expect(question3, isNot(contains('com.example.sensitive')));
    service.resolveConfirmation(confirm3.id, '允许');
    final result3 = await future3;
    expect(result3, isNot(contains('安全拦截')));
    expect(result3, contains('安装模块未启用'));
  });

  test('alwaysSensitive 工具（fileApprove/MCP）无精确凭据时展示真实操作，取消拒绝', () async {
    final service = AgentService(
      ephemeral: true,
      interactiveSurface: true,
      enableFileAccess: true,
    );
    addTearDown(service.dispose);

    final fileFuture = service.debugRunAction('fileApprove', {
      'action': 'write',
      'path': 'scripts/a.user.js',
      'content': '// ==UserScript==\n// ==/UserScript==\n',
    });
    final fileConfirm = await _waitForRunningConfirm(service);
    final fileQuestion = _confirmQuestion(fileConfirm);
    expect(fileQuestion, contains('申请文件写入审批'));
    expect(fileQuestion, contains('fileApprove'));
    expect(fileQuestion, contains('scripts/a.user.js'));
    expect(fileQuestion, contains('规范化参数摘要'));
    service.resolveConfirmation(fileConfirm.id, '取消');
    expect(await fileFuture, contains('安全拦截'));

    const mcpSpec = AgentToolSpec(
      name: 'mcp__test__dangerous',
      group: AgentToolGroup.mcp,
      label: '危险 MCP',
      brief: 'test mcp tool',
      protocol: 'test',
      alwaysSensitive: true,
      mcp: true,
    );
    AgentToolCatalog.register(mcpSpec);
    addTearDown(() => AgentToolCatalog.unregister(mcpSpec.name));

    final mcpFuture =
        service.debugRunAction(mcpSpec.name, {'arg': 'danger-value'});
    final mcpConfirm = await _waitForRunningConfirm(service);
    final mcpQuestion = _confirmQuestion(mcpConfirm);
    expect(mcpQuestion, contains('危险 MCP'));
    expect(mcpQuestion, contains(mcpSpec.name));
    expect(mcpQuestion, contains('danger-value'));
    service.resolveConfirmation(mcpConfirm.id, '取消');
    expect(await mcpFuture, contains('安全拦截'));

    // 精确凭据可通过门禁（进入 MCP 执行器；未绑定 server 返回业务错误）。
    service.debugApprovalLedger.issue(
      toolName: mcpSpec.name,
      args: {'arg': 'danger-value'},
      sessionId: service.debugApprovalSessionId,
      turnId: service.debugApprovalTurnId,
    );
    final mcpAllowed =
        await service.debugRunAction(mcpSpec.name, {'arg': 'danger-value'});
    expect(mcpAllowed, isNot(contains('安全拦截')));
    expect(mcpAllowed, contains('MCP 工具未绑定服务器'));
  });

  test('同批 confirmAction+敏感工具：用户确认后按精确请求放行，无额外确认且只消费一次', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);
    var step = 0;

    service.debugGenerateStepOverride = (messages, toolNames, trace) async {
      step++;
      if (step == 1) {
        return _modelResponse(
          [
            _toolRequest(
              AgentService.confirmToolName,
              {'question': '确认卸载 com.example.sensitive？'},
              'c1',
            ),
            _toolRequest('installedApps', uninstallParams, 't1'),
          ],
          requestMessages: messages,
        );
      }
      return _modelResponse(
        [TextPart(text: '已处理完成')],
        requestMessages: messages,
      );
    };

    final trace = _trace('turn-confirm-ok');
    final first = await service.debugRunAgentLoop(
      initialMessages: [
        Message(role: Role.user, content: [TextPart(text: '卸载应用')]),
      ],
      toolNames: const [AgentService.confirmToolName, 'installedApps'],
      trace: trace,
    );
    expect(first, isNull);
    final pendingId = service.debugPendingModelConfirmationId;
    expect(pendingId, isNotNull);

    service.resolveConfirmation(pendingId!, '确认');
    await _waitUntil(() =>
        service.debugPendingModelConfirmationId == null &&
        service.debugLastModelConfirmationResponse != null);

    expect(service.debugLastModelConfirmationResponse?.text, '已处理完成');
    final toolMsg = service.messages.value.lastWhere(
      (m) => m.isToolResult && m.toolName == 'installedApps',
    );
    expect(toolMsg.toolDetail ?? '', isNot(contains('安全拦截')));
    expect(toolMsg.toolDetail ?? '', contains('安装模块未启用'));
    // 只应有模型确认节点，没有额外的系统二次确认。
    expect(
      service.messages.value
          .where((m) => m.toolType == AgentToolType.confirm)
          .length,
      1,
    );
    expect(service.debugPendingConfirmationCount, 0);

    // 同参数再次调用：精确凭据已消费，不会自动放行（需重新确认）。
    final replayFuture =
        service.debugRunAction('installedApps', uninstallParams);
    final replayConfirm = await _waitForRunningConfirm(service);
    service.resolveConfirmation(replayConfirm.id, '取消');
    expect(await replayFuture, contains('安全拦截'));
  });

  test('用户取消同批 confirmAction 后敏感工具被拒绝且不再触发新确认', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);
    var step = 0;
    final toolOutputs = <String>[];

    service.debugGenerateStepOverride = (messages, toolNames, trace) async {
      step++;
      for (final message in messages) {
        for (final part in message.content) {
          if (part.isToolResponse) {
            final out = part.toolResponse?.output?.toString() ?? '';
            if (out.isNotEmpty) toolOutputs.add(out);
          }
        }
      }
      if (step == 1) {
        return _modelResponse(
          [
            _toolRequest(
              AgentService.confirmToolName,
              {'question': '确认卸载？'},
              'c1',
            ),
            _toolRequest('installedApps', uninstallParams, 't1'),
          ],
          requestMessages: messages,
        );
      }
      return _modelResponse(
        [TextPart(text: '已取消')],
        requestMessages: messages,
      );
    };

    final trace = _trace('turn-confirm-cancel');
    final first = await service.debugRunAgentLoop(
      initialMessages: [
        Message(role: Role.user, content: [TextPart(text: '卸载应用')]),
      ],
      toolNames: const [AgentService.confirmToolName, 'installedApps'],
      trace: trace,
    );
    expect(first, isNull);
    final pendingId = service.debugPendingModelConfirmationId!;
    service.resolveConfirmation(pendingId, '取消');
    await _waitUntil(() =>
        service.debugPendingModelConfirmationId == null &&
        service.debugLastModelConfirmationResponse != null);

    expect(service.debugLastModelConfirmationResponse?.text, '已取消');
    expect(
      toolOutputs.any((out) => out.contains('安全拦截')),
      isTrue,
      reason: '取消确认后敏感工具必须收到安全拦截结果',
    );
    expect(service.debugPendingConfirmationCount, 0);
    expect(
      service.messages.value
          .where((m) => m.toolType == AgentToolType.confirm)
          .length,
      1,
      reason: '用户取消后不得再弹出新的敏感操作确认',
    );
  });

  test('单独良性 confirmAction 确认后，同回合任意敏感工具不能自动放行', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);
    var step = 0;

    service.debugGenerateStepOverride = (messages, toolNames, trace) async {
      step++;
      if (step == 1) {
        return _modelResponse(
          [
            _toolRequest(
              AgentService.confirmToolName,
              {'question': '是否继续下一步？'},
              'c1',
            ),
          ],
          requestMessages: messages,
        );
      }
      if (step == 2) {
        return _modelResponse(
          [_toolRequest('installedApps', uninstallParams, 't1')],
          requestMessages: messages,
        );
      }
      return _modelResponse(
        [TextPart(text: '完成')],
        requestMessages: messages,
      );
    };

    final trace = _trace('turn-benign-confirm');
    final first = await service.debugRunAgentLoop(
      initialMessages: [
        Message(role: Role.user, content: [TextPart(text: '帮我看看')]),
      ],
      toolNames: const [AgentService.confirmToolName, 'installedApps'],
      trace: trace,
    );
    expect(first, isNull);
    final pendingId = service.debugPendingModelConfirmationId!;
    service.resolveConfirmation(pendingId, '确认');

    // 良性确认只返回确认结果，不得签发任何授权；随后敏感工具必须由系统
    // 弹出绑定真实工具/参数的确认，而不能自动放行。
    final exactConfirm = await _waitForRunningConfirm(service);
    final question = _confirmQuestion(exactConfirm);
    expect(question, isNot('是否继续下一步？'));
    expect(question, contains('installedApps'));
    expect(question, contains('com.example.sensitive'));
    expect(question, contains('规范化参数摘要'));
    expect(service.debugApprovalLedger.pendingCount, 0);
    expect(
      service.messages.value.any(
        (m) => m.isToolResult && m.toolName == 'installedApps',
      ),
      isFalse,
      reason: '用户在确认真实敏感操作前，不得执行该工具',
    );

    service.resolveConfirmation(exactConfirm.id, '允许');
    await _waitUntil(() => service.debugLastModelConfirmationResponse != null);
    expect(service.debugLastModelConfirmationResponse?.text, '完成');
    final toolMsg = service.messages.value.lastWhere(
      (m) => m.isToolResult && m.toolName == 'installedApps',
    );
    expect(toolMsg.toolDetail ?? '', isNot(contains('安全拦截')));
    expect(toolMsg.toolDetail ?? '', contains('安装模块未启用'));
  });

  test('参数被篡改：精确绑定哈希不匹配不消费原凭据，改动参数需重新确认', () async {
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);

    service.debugApprovalLedger.issue(
      toolName: 'installedApps',
      args: uninstallParams,
      sessionId: service.debugApprovalSessionId,
      turnId: service.debugApprovalTurnId,
    );

    final tamperedFuture = service.debugRunAction('installedApps', {
      'action': 'uninstall',
      'packageName': 'com.example.other',
    });
    final tamperedConfirm = await _waitForRunningConfirm(service);
    expect(_confirmQuestion(tamperedConfirm), contains('com.example.other'));
    service.resolveConfirmation(tamperedConfirm.id, '取消');
    expect(await tamperedFuture, contains('安全拦截'));

    // 原参数（键顺序不同但规范化后一致）仍可用原精确凭据放行且被消费。
    final reorderedFuture = service.debugRunAction('installedApps', {
      'packageName': 'com.example.sensitive',
      'action': 'uninstall',
    });
    final reordered = await reorderedFuture;
    expect(reordered, isNot(contains('安全拦截')));
    expect(reordered, contains('安装模块未启用'));

    // 已消费，再次使用必须重新确认；取消即拒绝。
    final againFuture =
        service.debugRunAction('installedApps', uninstallParams);
    final againConfirm = await _waitForRunningConfirm(service);
    service.resolveConfirmation(againConfirm.id, '取消');
    expect(await againFuture, contains('安全拦截'));
  });

  test('过期、跨回合、跨会话复用凭据不会自动放行', () async {
    HomeTabVisibility.instance.setHomeAgentTab(false);
    HomeTabVisibility.instance.setAgentRoute(false);
    final service = AgentService(ephemeral: true);
    addTearDown(service.dispose);

    service.debugApprovalLedger.issue(
      toolName: 'installedApps',
      args: uninstallParams,
      sessionId: service.debugApprovalSessionId,
      turnId: service.debugApprovalTurnId,
      ttl: Duration.zero,
    );
    expect(
      await service.debugRunAction('installedApps', uninstallParams),
      contains('安全拦截'),
    );

    service.debugApprovalLedger.clear();
    service.debugApprovalLedger.issue(
      toolName: 'installedApps',
      args: uninstallParams,
      sessionId: service.debugApprovalSessionId,
      turnId: 'turn-old',
    );
    expect(
      await service.debugRunAction('installedApps', uninstallParams),
      contains('安全拦截'),
    );

    service.debugApprovalLedger.clear();
    service.debugApprovalLedger.issue(
      toolName: 'installedApps',
      args: uninstallParams,
      sessionId: 'session-old',
      turnId: service.debugApprovalTurnId,
    );
    expect(
      await service.debugRunAction('installedApps', uninstallParams),
      contains('安全拦截'),
    );
  });
}
