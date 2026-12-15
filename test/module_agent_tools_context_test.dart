// WS-E A3：main 注入 ModuleContext 的 Agent 工具回调（单一清单来源/防误删）。

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_tool_module.dart';
import 'package:gstore/core/agent/tools/perf_tools.dart';
import 'package:gstore/core/module/app_modules.dart';
import 'package:gstore/core/module/module.dart';
import 'package:gstore/main.dart' as app;

class _FakeTool extends AgentToolModule {
  _FakeTool(this.toolName);

  @override
  final String toolName;

  @override
  String get toolDescription => 'fake tool';

  @override
  Future<String> execute(
          AgentToolContext context, Map<String, dynamic> params) async =>
      'ok';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ModuleManager manager;

  setUp(() async {
    manager = ModuleManager.instance;
    await manager.clear();
    manager.injectContext(null);
  });

  tearDown(() async {
    await manager.clear();
    manager.injectContext(null);
  });

  test('注入的 registerAgentTools 转发到已绑定 AgentService', () async {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    final ctx = app.buildModuleContext(manager);

    ctx.registerAgentTools!(<dynamic>[_FakeTool('fakeTool')]);

    expect(agent.registeredToolNames, contains('fakeTool'));
  });

  test('AgentService 未绑定时 registerAgentTools 安全忽略', () {
    final ctx = app.buildModuleContext(manager);
    expect(
      () => ctx.registerAgentTools!(<dynamic>[_FakeTool('orphanTool')]),
      returnsNormally,
    );
  });

  test('agent_tools 在线时 unregister 不会误删 AgentToolsModule 仍持有的工具', () async {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    final toolsModule = AgentToolsModule();
    // 仅登记模块对象（不初始化），模拟 agent_tools 仍在线持有工具清单。
    await manager.registerModule(toolsModule);
    agent.registerAgentTools(toolsModule.tools);
    final perfNames = PerfTools().tools.map((t) => t.toolName).toList();
    expect(perfNames, isNotEmpty);

    final ctx = app.buildModuleContext(manager);
    ctx.unregisterAgentTools!(perfNames);

    expect(agent.registeredToolNames, containsAll(perfNames),
        reason: 'agent_tools 仍在线时，其工具清单为单一来源，不得被其他模块下线删掉');
  });

  test('非 AgentToolsModule 持有的工具仍可正常注销', () {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    agent.registerAgentTools(<AgentToolModule>[_FakeTool('customTool')]);
    final ctx = app.buildModuleContext(manager);

    ctx.unregisterAgentTools!(<String>['customTool']);

    expect(agent.registeredToolNames, isNot(contains('customTool')));
  });
}
