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

class _StubModule extends AppModule {
  _StubModule(this.moduleName);

  @override
  final String moduleName;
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

  test('registerAgentTools 过滤非 AgentToolModule 项且不重复注册同名工具', () {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    final ctx = app.buildModuleContext(manager);

    ctx.registerAgentTools!(<dynamic>[
      _FakeTool('dupTool'),
      _FakeTool('dupTool'),
      'not-a-tool',
      42,
    ]);

    expect(
      agent.registeredToolNames.where((n) => n == 'dupTool').length,
      1,
      reason: '同一 toolName 只注册一次',
    );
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

  test('混合注销名单：保留 agent_tools 持有的工具，仅注销外部工具', () async {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    final toolsModule = AgentToolsModule();
    await manager.registerModule(toolsModule);
    agent.registerAgentTools(<AgentToolModule>[
      ...toolsModule.tools,
      _FakeTool('customTool'),
    ]);
    final perfNames = PerfTools().tools.map((t) => t.toolName).toList();

    final ctx = app.buildModuleContext(manager);
    ctx.unregisterAgentTools!(<String>[...perfNames, 'customTool']);

    expect(agent.registeredToolNames, containsAll(perfNames));
    expect(agent.registeredToolNames, isNot(contains('customTool')));
  });

  test('非 AgentToolsModule 持有的工具仍可正常注销', () {
    final agent = AgentService();
    manager.bind<AgentService>(agent);
    agent.registerAgentTools(<AgentToolModule>[_FakeTool('customTool')]);
    final ctx = app.buildModuleContext(manager);

    ctx.unregisterAgentTools!(<String>['customTool']);

    expect(agent.registeredToolNames, isNot(contains('customTool')));
  });

  test('AgentToolsModule 上线/下线/重上线：工具全量注册、无重复、无残留', () async {
    manager.injectContext(app.buildModuleContext(manager));
    manager.registerKnownModules(() => <AppModule>[
          _StubModule('config'),
          _StubModule('channel'),
          AgentToolsModule(),
        ]);
    await manager.registerModule(_StubModule('config'));
    await manager.registerModule(_StubModule('channel'));
    final firstModule = AgentToolsModule();
    await manager.registerModule(firstModule);
    await manager.initializeModule('agent_tools');

    final expected = firstModule.tools.map((t) => t.toolName).toList();
    expect(expected.toSet().length, expected.length,
        reason: 'AgentToolsModule.tools 自身不应含重复工具名');
    expect(expected, containsAll(<String>[
      'perfDeviceSnapshot',
      'perfThirdPartyMetrics',
      'perfFrameStats',
      'perfTunables',
      'perfControl',
    ]));

    final firstAgent = manager.get<AgentService>();
    expect(firstAgent, isNotNull);
    expect(firstAgent!.registeredToolNames, unorderedEquals(expected));

    // 下线：注销全部工具并解绑/释放 AgentService。
    expect(await manager.setModuleEnabled('agent_tools', false), isTrue);
    expect(manager.get<AgentService>(), isNull);
    expect(firstAgent.registeredToolNames, isEmpty);

    // 重上线：新 AgentService 从单一清单重新注册，工具数量不翻倍。
    expect(await manager.setModuleEnabled('agent_tools', true), isTrue);
    final secondAgent = manager.get<AgentService>();
    expect(secondAgent, isNotNull);
    expect(secondAgent, isNot(same(firstAgent)));
    final names = secondAgent!.registeredToolNames;
    expect(names, unorderedEquals(expected));
    expect(names.length, expected.length);
  });

  test('PerfMonitorModule 不重复注册/注销 Agent 工具（单一来源在 AgentToolsModule）',
      () async {
    final perfModule = PerfMonitorModule();
    var registerCalls = 0;
    var unregisterCalls = 0;
    final ctx = ModuleContext(
      config: null,
      registerAgentTools: (_) => registerCalls++,
      unregisterAgentTools: (_) => unregisterCalls++,
    );

    await perfModule.onInit(ctx);
    await perfModule.onUnregister(ctx);

    expect(registerCalls, 0,
        reason: 'perf 工具已并入 AgentToolsModule.tools，不得双份注册');
    expect(unregisterCalls, 0,
        reason: 'PerfMonitorModule 下线不得注销其他模块持有的工具名');
  });
}
