// AgentService 模型配置监听、Genkit 插件/模型引用构建与 HTTP 客户端释放。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 模型配置监听、Genkit 插件/模型引用构建与 HTTP 客户端释放。
extension _AgentServiceModelPart on AgentService {
  /// 是否本地小模型：loopback 端点，或显式关闭了工具调用。
  bool get _isLocalModel {
    final m = _model;
    if (m == null) return false;
    if (!m.toolsEnabled) return true;
    return AgentService.debugIsLocalBaseUrl(m.effectiveBaseUrl);
  }
  /// 根据模型构建 Genkit 插件
  dynamic _buildPlugin(AgentModel model, {http.Client? httpClient}) {
    switch (model.provider) {
      case AgentLlmProvider.google:
        // Google 插件硬编码内部 client（httpClientFromApiKey），无注入点；
        // 保持默认。
        return googleAI(apiKey: model.apiKey);
      case AgentLlmProvider.openai:
        // 注入标准 http.Client（对流式 SSE 可靠解码）
        return openAI(
          name: 'custom',
          apiKey: model.apiKey,
          baseUrl: model.effectiveBaseUrl,
          httpClient: httpClient,
        );
    }
  }

  /// 获取当前使用的模型引用
  ModelRef<dynamic> _getModelRef(AgentModel model) {
    switch (model.provider) {
      case AgentLlmProvider.google:
        return googleAI.gemini(model.effectiveModel) as ModelRef<dynamic>;
      case AgentLlmProvider.openai:
        // genkit_openai 1.x 已原生把 reasoning_content/reasoning 作为
        // ReasoningPart 流式下发，不再需要自建 model。
        return openAI.model(
          model.effectiveModel,
          namespace: 'custom',
        ) as ModelRef<dynamic>;
    }
  }
  /// 生成当前选中模型的签名（无模型时为 null）
  String? _modelSignature(AgentModelStore? store) {
    final model = store?.selected;
    if (model == null) return null;
    return '${model.id}|${model.provider.name}|${model.apiKey}|'
        '${model.model}|${model.baseUrl}|${model.toolsEnabled}|'
        '${model.showReasoning}|${model.contextWindow}';
  }

  /// 共享 store 变化回调：模型配置/选中项变化 → 主动重新初始化 Agent
  void _onModelStoreChanged() {
    final signature = _modelSignature(_store);
    if (signature == _lastModelSignature) return;
    _lastModelSignature = signature;
    if (_busy) {
      _pendingModelReconfigure = true;
      return;
    }
    unawaited(reconfigure());
  }

  /// 订阅共享 store：模型变化 → 主动重新初始化 Agent
  void _subscribeModelChanges() {
    final store = _store;
    if (store == null) return;
    if (!_modelStoreListenerAttached) {
      store.addListener(_onModelStoreChanged);
      _modelStoreListenerAttached = true;
    }
    _lastModelSignature = _modelSignature(store);
  }
  /// 释放 OpenAI 兼容 provider 注入的 http.Client
  void _disposeAgentHttpClient() {
    final client = _agentHttpClient;
    if (client != null) {
      _agentHttpClient = null;
      try {
        client.close();
      } catch (e) {
        appLog.warning('AgentService: 释放 agent http 客户端失败 - $e');
      }
    }
  }
}
