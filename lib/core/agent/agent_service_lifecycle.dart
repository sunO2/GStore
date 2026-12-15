// AgentService 初始化流程（模型存储、会话/记忆/追踪/MCP、工具注册与上下文恢复）。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 初始化流程（模型存储、会话/记忆/追踪/MCP、工具注册与上下文恢复）。
extension _AgentServiceLifecyclePart on AgentService {
  Future<bool> _doInitialize() async {
    // 运行时提示词使用中文（AgentPrompt 是唯一提示词构建器，内容由协议注册表生成）
    AgentPrompt.useChinese();
    _lastInitializeError = null;
    final store = await AgentModelStore.load();
    if (_disposed) return false;
    if (!identical(_store, store)) {
      _store?.removeListener(_onModelStoreChanged);
      _modelStoreListenerAttached = false;
    }
    _store = store;
    _model = store.selected;
    _subscribeModelChanges();

    // 加载会话存储 + 长期记忆
    if (ephemeral) {
      // 旁路会话：只用内存里的消息，按标签页由调用方持久化。
      _sessionStore = null;
      _memoryStore = null;
      _traceStore = null;
      _mcpStore = null;
      _setFileAccessEnabled(_enableFileAccess);
      _messages = [];
      _allSessionMessages = [];
      _loadedMessageCount = 0;
      if (fileAccessEnabled.value) {
        await _bindExplicitWorkspace();
      }
    } else {
      _sessionStore = await AgentSessionStore.load();
      _memoryStore = await AgentMemoryStore.load();
      _traceStore = await AgentTraceStore.load();
      _mcpStore = await McpServerStore.load();
      _setFileAccessEnabled(await AgentFileSettings.loadEnabled());
      await _disposeMcpClients();
      await _syncMcpTools();
      // 确保有当前会话
      if (_sessionStore!.current == null) {
        await _sessionStore!.createSession(title: '新对话');
      }
      _loadSessionMessages();
      await _loadSessionTokens();
      await _loadSessionWorkspace();
      if (_workspaceIdOverride != null) {
        await _bindExplicitWorkspace();
      }
      if (_enableFileAccess) _setFileAccessEnabled(true);
    }

    if (_disposed) return false;
    if (_model == null || !_model!.isConfigured) {
      appLog.error('AgentService: 未配置模型');
      _initialized = false;
      return false;
    }

    try {
      // 检测当前设备 CPU 架构（用于 GitHub 下载匹配）
      await PlatformArch.detectAbi();

      // 网络层：OpenAI 兼容 provider 注入标准 http.Client（对流式 SSE 可靠解码，
      // 见 agent_http_client.dart 的回退说明；Google provider 插件硬编码内部 client）。
      // Google provider 插件硬编码内部 client，无注入点，保持默认。
      http.Client? agentHttpClient;
      if (_model!.provider == AgentLlmProvider.openai) {
        agentHttpClient = await buildAgentHttpClient();
        _agentHttpClient = agentHttpClient;
      }

      // 将内置 SKILL.md 资产解压到文件系统，供 Genkit Skills Middleware 扫描。
      await _skillStore.ensureExtracted();

      // 根据模型构建插件（使用局部变量让类型推断处理）
      final plugin = _buildPlugin(_model!, httpClient: agentHttpClient);
      _ai = Genkit(plugins: [plugin, SkillsPlugin()]);

      // 注册 Agent 工具模块（默认全部上线；优先从 ModuleManager 拉取已注册工具）
      if (_agentTools.isEmpty) {
        // 通过模块中心注册的工具模块
        final toolsModule = ModuleManager.instance.getModule('agent_tools');
        if (toolsModule is AgentToolsModule) {
          registerAgentTools(toolsModule.tools);
        }
        if (_agentTools.isEmpty) {
          registerAgentTools(BuiltinAgentTools.all);
        }
      }

      // 定义工具
      _defineTools();

      _messages = [
        Message(
          role: Role.system,
          content: [TextPart(text: _systemPrompt)],
        ),
      ];
      // 从当前会话加载历史消息到 Genkit 上下文
      _restoreMessagesFromSession();
      // 滚动上下文摘要（P3-2）：冷启动后复用上次压缩结果
      if (!ephemeral) await _loadSessionSummary();
      // 旁路会话可能因设置页返回而重新初始化：保留当前对话上下文。
      if (ephemeral && messages.value.isNotEmpty) {
        restoreConversation(List<AgentMessage>.of(messages.value));
      }

      if (_disposed) return false;
      _initialized = true;
      appLog.info(
          'AgentService: 初始化成功 provider=${_model!.provider.name} model=${_model!.effectiveModel} abi=${PlatformArch.abi} sessions=${_sessionStore?.sessions.length ?? 0}');
      return true;
    } catch (e) {
      _lastInitializeError = e.toString();
      appLog.error('AgentService: 初始化失败 - $e');
      _initialized = false;
      return false;
    }
  }
}
