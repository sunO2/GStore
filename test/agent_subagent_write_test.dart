import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/sub_agent_orchestrator.dart';

void main() {
  test('script_author Profile 只拿到脚本库工具与脚本 Skill', () {
    const profile = AgentProfiles.subAgentScriptAuthor;
    expect(profile.id, 'assistant.subagent.script_author');
    expect(
        profile.toolNames, containsAll(<String>['scriptList', 'scriptRead']));
    expect(profile.toolNames,
        containsAll(<String>['scriptValidate', 'scriptInstall']));
    expect(profile.toolNames, isNot(contains('fileWrite')));
    expect(profile.toolNames, isNot(contains('delegateTasks')));
    expect(profile.skillIds, {'browser-userscript'});
    expect(AgentProfiles.all, contains(profile));
  });

  test('子 Agent 的确认请求会代理给父会话', () async {
    String? seenQuestion;
    List<String>? seenOptions;

    final service = AgentService(
      profile: AgentProfiles.subAgentScriptAuthor,
      confirmationHandler: (question, {options, multiSelect = false}) async {
        seenQuestion = question;
        seenOptions = options;
        return '安装';
      },
    );
    addTearDown(service.dispose);

    final choice = await service.runTool('confirmAction', {
      'question': 'AI 请求安装用户脚本\n名称：demo',
      'options': ['安装', '取消'],
    });

    expect(choice, '安装');
    expect(seenQuestion, contains('安装用户脚本'));
    expect(seenOptions, ['安装', '取消']);
  });

  test('编排器接受 script_author 任务', () async {
    final seen = <SubAgentTask>[];
    final orchestrator = SubAgentOrchestrator(
      runner: (task, {required cancelled}) async {
        seen.add(task);
        return const SubAgentRunResult(output: 'script ok');
      },
    );

    final batch = await orchestrator.run(const [
      SubAgentTask(agent: 'script_author', name: 'demo', task: '写一个 demo 脚本'),
    ]);

    expect(seen, hasLength(1));
    expect(seen.single.agent, 'script_author');
    expect(batch.results.single.ok, isTrue);
    expect(batch.toText(), contains('script_author / demo'));
    expect(batch.toText(), contains('script ok'));
  });
}
