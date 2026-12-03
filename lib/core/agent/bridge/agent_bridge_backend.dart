/// Agent Bridge 后端抽象。
///
/// 把 `AgentService` 收窄成端口服务需要的最小能力，便于单测注入 fake，
/// 也避免 HTTP 层直接依赖 Genkit/Flutter 插件。
library;

import 'package:gstore/core/agent/agent_event.dart';
import 'package:gstore/core/agent/agent_model_store.dart';
import 'package:gstore/core/agent/agent_profile.dart'
    show AgentConfirmationHandler;
import 'package:gstore/core/agent/agent_service.dart'
    show AgentMessage, AgentService;
import 'package:gstore/core/agent/agent_tool_spec.dart';

/// 端口服务依赖的 Agent 能力。
abstract class AgentBridgeBackend {
  /// 回合事件广播（需按 `turnId` 过滤）。
  Stream<AgentEvent> get events;

  bool get isBusy;

  bool get isInitialized;

  /// 最近一次初始化失败原因（未失败为 null）。
  String? get lastInitializeError;

  String? get sessionId;

  AgentModel? get model;

  /// 当前消息快照（回合结束时用于取最终文本/思考）。
  List<AgentMessage> get messages;

  /// 当前可下发的工具（含只读标记）。
  List<AgentToolSpec> get tools;

  Future<List<AgentModel>> listModels();

  Future<bool> ensureInitialized();

  /// 发送一轮对话。
  ///
  /// [turnId] 由调用方生成，用于从广播事件里过滤本轮；
  /// [toolAllowlist] 非空时覆盖服务默认的工具清单；
  /// [onConfirmation] 非空时替代 UI 确认节点。
  Future<void> chat(
    String text, {
    required String turnId,
    Set<String>? toolAllowlist,
    AgentConfirmationHandler? onConfirmation,
  });

  void stop();

  Future<String> runTool(
    String name,
    Map<String, dynamic> params, {
    AgentConfirmationHandler? onConfirmation,
  });
}

/// `AgentService` 的默认适配器。
class AgentServiceBridgeBackend implements AgentBridgeBackend {
  AgentServiceBridgeBackend(this._service);

  final AgentService _service;

  @override
  Stream<AgentEvent> get events => _service.events;

  @override
  bool get isBusy => _service.isBusy;

  @override
  bool get isInitialized => _service.isInitialized;

  @override
  String? get lastInitializeError => _service.lastInitializeError;

  @override
  String? get sessionId => _service.currentSessionId;

  @override
  AgentModel? get model => _service.model;

  @override
  List<AgentMessage> get messages => _service.messages.value;

  @override
  List<AgentToolSpec> get tools => AgentToolCatalog.enabled;

  @override
  Future<List<AgentModel>> listModels() async {
    final store = _service.store ?? await AgentModelStore.load();
    return List<AgentModel>.of(store.models);
  }

  @override
  Future<bool> ensureInitialized() async {
    if (_service.isInitialized) return true;
    return _service.initialize();
  }

  @override
  Future<void> chat(
    String text, {
    required String turnId,
    Set<String>? toolAllowlist,
    AgentConfirmationHandler? onConfirmation,
  }) {
    return _service.chat(
      text,
      turnId: turnId,
      toolAllowlist: toolAllowlist,
      turnConfirmationHandler: onConfirmation,
    );
  }

  @override
  void stop() => _service.stopGenerating();

  @override
  Future<String> runTool(
    String name,
    Map<String, dynamic> params, {
    AgentConfirmationHandler? onConfirmation,
  }) {
    return _service.runTool(
      name,
      params,
      turnConfirmationHandler: onConfirmation,
    );
  }
}
