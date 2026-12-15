import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/core.dart';

/// 页面问答/内嵌 Surface 的敏感工具确认回归。
///
/// 背景：S1 之后，敏感工具（如 alwaysSensitive 的 `fileApprove`）在进入
/// 工具自身确认流程前，必须先持有用户确认签发的**一次性审批凭据**；
/// 仅凭 interactiveSurface / 页面在前台不再放行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('gstore_agent_surface_gate_');
    HomeTabVisibility.instance.setHomeAgentTab(false);
    HomeTabVisibility.instance.setAgentRoute(false);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  AgentService buildService({required bool interactiveSurface}) {
    return AgentService(
      ephemeral: true,
      profile: AgentProfiles.browserPageQa,
      workspaceService: AgentWorkspaceService(
        workspaceRoot: root,
        supportRoot: root,
      ),
      workspaceId: 'ws-tab-1',
      enableFileAccess: true,
      writeSubdir: 'scripts',
      interactiveSurface: interactiveSurface,
    );
  }

  const approveParams = <String, dynamic>{
    'action': 'write',
    'path': 'scripts/demo.user.js',
    'content': '// ==UserScript==\n// @name demo\n// ==/UserScript==\n',
  };

  test('interactiveSurface 无精确凭据时：系统展示真实操作确认，取消则安全拦截', () async {
    final service = buildService(interactiveSurface: true)
      ..fileAccessEnabled.value = true;
    addTearDown(service.dispose);

    final future = service.debugRunAction('fileApprove', approveParams);
    AgentMessage? confirmation;
    for (var i = 0; i < 200 && confirmation == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      for (final m in service.messages.value.reversed) {
        if (m.toolType == AgentToolType.confirm &&
            m.toolStatus == AgentToolStatus.running) {
          confirmation = m;
          break;
        }
      }
    }
    expect(confirmation, isNotNull, reason: '应弹出绑定实际敏感操作的确认卡片');
    final question = confirmation!.toolDetail ?? '';
    expect(question, contains('fileApprove'));
    expect(question, contains('scripts/demo.user.js'));

    service.resolveConfirmation(confirmation.id, '取消');
    final result = await future;
    expect(result, contains('安全拦截'));
  });

  test('非交互 Surface 同样在进入确认前被后台安全门禁拦截', () async {
    final service = buildService(interactiveSurface: false);
    addTearDown(service.dispose);

    final result = await service.debugRunAction('fileApprove', approveParams);
    expect(result, contains('安全拦截'));
    expect(
      service.messages.value.any((m) => m.toolType == AgentToolType.confirm),
      isFalse,
    );
  });

  test('持有参数一致的一次性审批后，interactiveSurface 可进入工具确认 UI', () async {
    final service = buildService(interactiveSurface: true)
      ..fileAccessEnabled.value = true;
    addTearDown(service.dispose);

    service.debugApprovalLedger.issue(
      toolName: 'fileApprove',
      args: approveParams,
      sessionId: service.debugApprovalSessionId,
      turnId: service.debugApprovalTurnId,
    );

    final future = service.debugRunAction('fileApprove', approveParams);

    AgentMessage? confirmation;
    for (var i = 0; i < 100 && confirmation == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      for (final message in service.messages.value) {
        if (message.toolType == AgentToolType.confirm &&
            message.toolStatus == AgentToolStatus.running) {
          confirmation = message;
          break;
        }
      }
    }

    expect(confirmation, isNotNull, reason: '应弹出文件写入确认卡片');
    expect(confirmation!.confirmOptions, containsAll(['允许', '取消']));

    service.resolveConfirmation(confirmation.id, '取消');
    final result = await future;
    expect(result, contains('用户已取消'));
  });
}
