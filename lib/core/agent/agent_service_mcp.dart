// AgentService MCP 客户端生命周期、工具同步与调用（含断线重连一次）。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService MCP 客户端生命周期、工具同步与调用（含断线重连一次）。
extension _AgentServiceMcpPart on AgentService {
  McpClient _newMcpClient(McpServerConfig server) {
    final factory = debugMcpClientFactory;
    if (factory != null) return factory(server);
    return McpClient(
      url: server.url,
      headers: server.headers,
      timeoutSeconds: server.timeoutSeconds,
    );
  }

  Future<void> _disposeMcpClients() async {
    for (final client in _mcpClients.values) {
      await client.close();
    }
    _mcpClients.clear();
  }

  /// 连接已启用的 MCP 服务器并注册工具（失败只记录日志，不阻塞对话）
  Future<void> _syncMcpTools() async {
    // 清理所有 MCP 工具（可能来自上一个 AgentService 实例）
    final stale = <String>[
      for (final spec in AgentToolCatalog.all)
        if (spec.mcp) spec.name,
    ];
    for (final name in stale) {
      AgentToolCatalog.unregister(name);
    }
    _registeredMcpNames.clear();

    final servers = _mcpStore?.enabled ?? const <McpServerConfig>[];
    if (servers.isEmpty) return;

    await Future.wait(servers.map((server) async {
      try {
        final client = _newMcpClient(server);
        _mcpClients[server.id] = client;
        await client.connect().timeout(const Duration(seconds: 8));
        final tools =
            await client.listTools().timeout(const Duration(seconds: 8));
        for (final tool in tools) {
          final spec = McpToolRegistry.toSpec(server: server, tool: tool);
          if (_registeredMcpNames.contains(spec.name)) continue;
          AgentToolCatalog.register(spec);
          _registeredMcpNames.add(spec.name);
        }
        appLog.info(
            'AgentService: MCP 服务器 ${server.name} 已连接，注册 ${tools.length} 个工具');
      } catch (e) {
        appLog.warning('AgentService: MCP 服务器 ${server.name} 连接失败 - $e');
      }
    }));
  }

  Future<String> _callMcpTool(
    AgentToolSpec spec,
    Map<String, dynamic> arguments,
  ) async {
    final serverId = spec.mcpServerId;
    final toolName = spec.mcpToolName;
    if (serverId == null || toolName == null) return 'MCP 工具未绑定服务器';

    var client = _mcpClients[serverId];
    if (client == null) {
      final store = _mcpStore ??= await McpServerStore.load();
      McpServerConfig? config;
      for (final server in store.all) {
        if (server.id == serverId) {
          config = server;
          break;
        }
      }
      if (config == null) return 'MCP 服务器不存在或已删除';
      client = _newMcpClient(config);
      _mcpClients[serverId] = client;
    }

    try {
      final result = await client.callTool(toolName, arguments);
      return result.isError ? 'MCP 工具返回错误：${result.text}' : result.text;
    } on McpException catch (error) {
      // 会话过期/服务重启：重连一次再试
      try {
        await client.close();
        await client.connect();
        final result = await client.callTool(toolName, arguments);
        return result.isError ? 'MCP 工具返回错误：${result.text}' : result.text;
      } catch (retryError) {
        return 'MCP 调用失败：${error.message}；重连后仍失败：$retryError';
      }
    } catch (e) {
      return 'MCP 调用失败：$e';
    }
  }
}
