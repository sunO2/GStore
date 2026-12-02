import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tmp;
  late Directory support;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('gstore_ws_owner_test_');
    support = Directory('${tmp.path}/support');
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('ensureOwnedWorkspace 幂等：同一 tab 只创建一个工作区', () async {
    final ws = AgentWorkspaceService(workspaceRoot: tmp, supportRoot: tmp);

    final first = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-1',
      name: '示例站点',
    );
    final second = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-1',
    );

    expect(first.id, '${AgentWorkspaceService.browserTabWorkspacePrefix}tab-1');
    expect(second.id, first.id);
    expect(second.createdAt, first.createdAt);
    // 再次调用不覆盖已有名称。
    expect(second.name, '示例站点');
    expect(second.kind, AgentWorkspaceKind.browserTab);
    expect(second.ownerType, AgentWorkspaceOwnerType.browserTab);
    expect(second.ownerId, 'tab-1');
    expect(second.autoDelete, isTrue);

    final list = await ws.workspaces();
    expect(
      list.where((item) => item.id == first.id).length,
      1,
      reason: '重复 ensure 不应产生第二条注册表记录',
    );
    // 归属工作区的默认选中不变，仍可在列表中切换。
    expect(ws.workspaceId, AgentWorkspaceService.defaultWorkspaceId);
  });

  test('写文件 → 回收 → 恢复：文件随目录回到工作区', () async {
    // 回收/恢复依赖真实的分工作区目录，故只用 supportRoot（与线上一致）。
    final ws = AgentWorkspaceService(supportRoot: support);
    final info = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-1',
    );
    await ws.selectWorkspace(info.id);
    await ws.writeTextDirect(path: 'scripts/run.js', content: 'hello tab');
    expect((await ws.read('scripts/run.js')).text, 'hello tab');

    final workspaceDir = Directory('${support.path}/agent_workspaces/${info.id}');
    final trashDir =
        Directory('${support.path}/${AgentWorkspaceService.trashDirName}/${info.id}');
    expect(await workspaceDir.exists(), isTrue);

    await ws.trashOwnedWorkspace(
      AgentWorkspaceOwnerType.browserTab,
      'tab-1',
    );
    expect(await workspaceDir.exists(), isFalse);
    expect(await trashDir.exists(), isTrue);
    expect(
      (await ws.workspaces()).any((item) => item.id == info.id),
      isFalse,
    );
    // 回收当前工作区后回落到默认工作区。
    expect(ws.workspaceId, AgentWorkspaceService.defaultWorkspaceId);
    final trash = await ws.listTrash();
    expect(trash.map((entry) => entry.id), contains(info.id));

    await ws.restoreOwnedWorkspace(
      AgentWorkspaceOwnerType.browserTab,
      'tab-1',
    );
    expect(await workspaceDir.exists(), isTrue);
    expect(await trashDir.exists(), isFalse);
    expect(await ws.listTrash(), isEmpty);

    final restored = (await ws.workspaces())
        .firstWhere((item) => item.id == info.id);
    expect(restored.kind, AgentWorkspaceKind.browserTab);
    expect(restored.autoDelete, isTrue);
    await ws.selectWorkspace(restored.id);
    expect((await ws.read('scripts/run.js')).text, 'hello tab');
  });

  test('回收后审批 token 立即失效', () async {
    final ws = AgentWorkspaceService(supportRoot: support);
    final info = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-2',
    );
    await ws.selectWorkspace(info.id);
    await ws.writeTextDirect(path: 'a.txt', content: 'a');
    final approval = await ws.createApproval(
      action: 'write',
      path: 'b.txt',
      content: 'b',
    );
    expect(ws.debugApprovalCount, 1);

    await ws.trashOwnedWorkspace(
      AgentWorkspaceOwnerType.browserTab,
      'tab-2',
    );
    expect(ws.debugApprovalCount, 0);
    await expectLater(
      ws.write(approvalId: approval.id, path: 'b.txt', content: 'b'),
      throwsA(isA<AgentWorkspaceException>()),
    );
  });

  test('purgeTrash：默认保留 30s，Duration.zero 立即清空', () async {
    final ws = AgentWorkspaceService(supportRoot: support);
    final info = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-3',
    );
    await ws.trashOwnedWorkspace(
      AgentWorkspaceOwnerType.browserTab,
      'tab-3',
    );
    final trashDir =
        Directory('${support.path}/${AgentWorkspaceService.trashDirName}/${info.id}');
    expect(await trashDir.exists(), isTrue);

    // 刚回收：默认 30s TTL 内不清。
    await ws.purgeTrash();
    expect((await ws.listTrash()).map((entry) => entry.id), contains(info.id));
    expect(await trashDir.exists(), isTrue);

    await ws.purgeTrash(olderThan: Duration.zero);
    expect(await ws.listTrash(), isEmpty);
    expect(await trashDir.exists(), isFalse);
  });

  test('purgeOrphans 只清理无主的 browser_tab 工作区', () async {
    final ws = AgentWorkspaceService(supportRoot: support);
    final orphan = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-dead',
    );
    final live = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-live',
    );
    final user = await ws.createWorkspace(name: '用户工作区');

    await ws.purgeOrphans(liveTabIds: {'tab-live'});

    final ids = (await ws.workspaces()).map((item) => item.id).toList();
    expect(ids, contains(AgentWorkspaceService.defaultWorkspaceId));
    expect(ids, contains(live.id));
    expect(ids, contains(user.id));
    expect(ids, isNot(contains(orphan.id)));

    expect(
      await Directory('${support.path}/agent_workspaces/${orphan.id}').exists(),
      isFalse,
    );
    expect(
      await Directory('${support.path}/agent_workspaces/${live.id}').exists(),
      isTrue,
    );
    // 用户工作区与默认工作区目录不受影响。
    expect(
      await Directory('${support.path}/agent_workspaces/${user.id}').exists(),
      isTrue,
    );
    expect(
      (await ws.workspaces())
          .firstWhere((item) => item.id == AgentWorkspaceService.defaultWorkspaceId)
          .kind,
      AgentWorkspaceKind.defaultWorkspace,
    );
  });

  test('默认工作区不可回收', () async {
    final ws = AgentWorkspaceService(workspaceRoot: tmp, supportRoot: tmp);
    await expectLater(
      ws.trashOwnedWorkspace(
        AgentWorkspaceOwnerType.browserTab,
        AgentWorkspaceService.defaultWorkspaceId,
      ),
      throwsA(isA<AgentWorkspaceException>()),
    );
    expect(
      (await ws.workspaces()).any(
        (item) => item.id == AgentWorkspaceService.defaultWorkspaceId,
      ),
      isTrue,
    );
    expect(
      (await ws.listTrash()),
      isEmpty,
      reason: '默认工作区不应产生回收站记录',
    );
  });

  test('移除归属工作区同样清空审批 token', () async {
    final ws = AgentWorkspaceService(supportRoot: support);
    final info = await ws.ensureOwnedWorkspace(
      ownerType: AgentWorkspaceOwnerType.browserTab,
      ownerId: 'tab-4',
    );
    await ws.selectWorkspace(info.id);
    await ws.writeTextDirect(path: 'a.txt', content: 'a');
    await ws.createApproval(action: 'write', path: 'b.txt', content: 'b');
    expect(ws.debugApprovalCount, 1);

    await ws.removeWorkspace(info.id);
    expect(ws.debugApprovalCount, 0);
  });

  test('旧注册表（无 kind/owner 字段）仍可加载', () async {
    SharedPreferences.setMockInitialValues({
      'agent_workspaces_v1': jsonEncode([
        {
          'id': 'default',
          'name': '默认工作区',
          'createdAt': 1,
          'updatedAt': 1,
          'type': 'internal',
        },
        {
          'id': 'ws-1',
          'name': '旧工作区',
          'createdAt': 2,
          'updatedAt': 2,
          'type': 'internal',
        },
      ]),
    });
    final ws = AgentWorkspaceService(workspaceRoot: tmp, supportRoot: tmp);
    final list = await ws.workspaces();
    expect(list.map((item) => item.id), containsAll(['default', 'ws-1']));

    final def = list.firstWhere((item) => item.id == 'default');
    expect(def.kind, AgentWorkspaceKind.defaultWorkspace);
    expect(def.ownerType, isEmpty);
    expect(def.ownerId, isEmpty);
    expect(def.autoDelete, isFalse);

    final legacy = list.firstWhere((item) => item.id == 'ws-1');
    expect(legacy.kind, AgentWorkspaceKind.user);
    expect(legacy.isOwned, isFalse);
  });
}
