import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/sub_agent_orchestrator.dart';

void main() {
  test('delegateTasks 的 tasks 参数在 schema 中是数组', () {
    final spec = AgentToolCatalog.byName('delegateTasks');
    expect(spec, isNotNull);
    final schema = toolParamsJsonSchema(spec!.params);
    final properties = schema['properties'] as Map<String, Object?>;
    final tasks = properties['tasks'] as Map<String, Object?>;
    expect(tasks['type'], 'array');
  });

  test('delegateTasks 解析 tasks 并交给编排器', () async {
    final seen = <SubAgentTask>[];
    final orchestrator = SubAgentOrchestrator(
      runner: (task, {required cancelled}) async {
        seen.add(task);
        return SubAgentRunResult(output: 'result:${task.task}');
      },
    );
    final service = AgentService(subAgentOrchestrator: orchestrator);
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': [
        {'agent': 'researcher', 'name': 'sources', 'task': '查资料'},
        {'agent': 'app_analyst', 'task': '对比应用'},
      ],
    });

    expect(seen, hasLength(2));
    expect(seen.first.agent, 'researcher');
    expect(seen.first.name, 'sources');
    expect(result, contains('researcher / sources'));
    expect(result, contains('result:查资料'));
  });

  test('ActionController 接受 tasks 数组并落到编排器', () async {
    final seen = <SubAgentTask>[];
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          seen.add(task);
          return const SubAgentRunResult(output: 'ok');
        },
      ),
    );
    addTearDown(service.dispose);

    for (final action in service.buildActions()) {
      if (action.name == 'delegateTasks') {
        service.actionController.registerAction(action);
      }
    }
    final result = await service.actionController.executeAction(
      'delegateTasks',
      {
        'tasks': [
          {'agent': 'researcher', 'task': '查资料'},
        ],
      },
    );

    expect(result.success, isTrue);
    expect(seen, hasLength(1));
    expect(seen.single.agent, 'researcher');
  });

  test('delegateTasks 拒绝超过 3 个任务', () async {
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async =>
            const SubAgentRunResult(output: 'ok'),
      ),
    );
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': [
        for (var i = 0; i < 4; i++) {'agent': 'researcher', 'task': 'task$i'},
      ],
    });
    expect(result, contains('最多 3 个'));
  });

  test('delegateTasks 接受 JSON 字符串形式的 tasks', () async {
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async =>
            SubAgentRunResult(output: 'ok:${task.agent}'),
      ),
    );
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': '[{"agent":"researcher","task":"x"}]',
    });
    expect(result, contains('researcher'));
    expect(result, contains('ok:researcher'));
  });

  test('delegateTasks 兼容对象包装 {"tasks":[...]}', () async {
    final seen = <SubAgentTask>[];
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          seen.add(task);
          return SubAgentRunResult(output: 'ok:${task.agent}');
        },
      ),
    );
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': {
        'tasks': [
          {'agent': 'researcher', 'task': '查资料'},
        ],
      },
    });
    expect(seen, hasLength(1));
    expect(result, contains('ok:researcher'));
  });

  test('delegateTasks 兼容被 datasource 逼成的数字键对象', () async {
    final seen = <SubAgentTask>[];
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          seen.add(task);
          return SubAgentRunResult(output: 'ok:${task.agent}');
        },
      ),
    );
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': {
        '0': {'agent': 'app_analyst', 'task': '对比应用'},
        '1': {'agent': 'researcher', 'task': '查资料'},
      },
    });
    expect(seen, hasLength(2));
    expect(result, contains('ok:app_analyst'));
    expect(result, contains('ok:researcher'));
  });

  test('delegateTasks 兼容单个任务对象', () async {
    final seen = <SubAgentTask>[];
    final service = AgentService(
      subAgentOrchestrator: SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          seen.add(task);
          return SubAgentRunResult(output: 'ok:${task.agent}');
        },
      ),
    );
    addTearDown(service.dispose);

    final result = await service.runTool('delegateTasks', {
      'tasks': {'agent': 'researcher', 'task': '查资料'},
    });
    expect(seen, hasLength(1));
    expect(result, contains('ok:researcher'));
  });
}
