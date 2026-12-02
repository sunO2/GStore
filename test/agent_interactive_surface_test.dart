import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/core.dart';

/// 页面问答/内嵌 Surface 的敏感工具确认回归。
///
/// 背景：`fileApprove` 是 alwaysSensitive，`_runAction` 原来只用
/// `HomeTabVisibility.agentActive` 判断前台；页面问答是浏览器 sheet，
/// AI 助手页不在前台 → 工具在进入确认前被拦截，用户看不到确认框。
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

  test('interactiveSurface 让 fileApprove 进入确认 UI，取消后不写入', () async {
    final service = buildService(interactiveSurface: true)
      ..fileAccessEnabled.value = true;
    addTearDown(service.dispose);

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

  test('非交互 Surface 仍在进入确认前被后台安全门禁拦截', () async {
    final service = buildService(interactiveSurface: false);
    addTearDown(service.dispose);

    final result = await service.debugRunAction('fileApprove', approveParams);
    expect(result, contains('安全拦截'));
    expect(
      service.messages.value.any((m) => m.toolType == AgentToolType.confirm),
      isFalse,
    );
  });
}
