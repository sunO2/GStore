/// UI 与 Agent 运行时之间的会话级接口。
///
/// [AgentService] 负责模型/工具/回合执行；这个接口只暴露 UI 需要的状态与动作，
/// 让页面问答、AI 助手页、内嵌 Surface 都依赖同一个契约，而不是直接依赖
/// [AgentService] 的具体实现。
library;

import 'package:flutter/foundation.dart';

import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/agent_session_tokens.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';

/// 一次对话/一个 owner 的控制器。
abstract class AgentSessionController {
  /// owner key（`module:instance`），用于 UI 去重/归属展示。
  String get id;

  AgentProfile get profile;

  AgentOwner get owner;

  ValueListenable<List<AgentMessage>> get messages;

  ValueListenable<bool> get busy;

  ValueListenable<AgentSessionTokenStats> get sessionTokens;

  ValueListenable<AgentWorkspaceInfo?> get currentWorkspace;

  /// 文件访问开关（页面问答/工作区面板需要实时反映）。
  ValueListenable<bool> get fileAccessEnabled;

  AgentSession? get currentSession;

  String? get currentSessionId;

  AgentSessionStore? get sessionStore;

  AgentWorkspaceService get workspaceService;

  bool get isInitialized;

  bool get isBusy;

  /// 最近一次初始化失败的原始错误（未失败为 null）。
  ///
  /// 子 Agent 初始化失败时用它把真实原因带回主对话，而不是只显示
  /// “可能未配置模型”。
  String? get lastInitializeError;

  Future<bool> initialize();

  /// 发送一条消息。
  ///
  /// [addUserMessage] = false 用于「恢复上次被打断的用户消息」：文本仍然发给
  /// 模型，但不再追加用户气泡，避免 UI 重复。
  Future<void> send(
    String text, {
    String? displayText,
    bool addUserMessage = true,
  });

  void stop();

  /// 解析确认卡片（页面问答/内嵌 Surface 必须落到自己的 AgentService）。
  void resolveConfirmation(String msgId, String choice);

  Future<AgentSession> newSession();

  Future<void> switchSession(String id);

  Future<bool> compactSession();

  /// 切换当前会话的文件访问开关。
  ///
  /// 只影响会话内状态，不写入全局设置（旁路会话/页面问答用）；需要持久化
  /// 到设置页时直接调用 `AgentService.setFileAccessEnabled`。
  void setFileAccessEnabled(bool enabled);

  /// 恢复旁路会话历史（页面问答重新打开时用）。
  void restoreConversation(List<AgentMessage> messages);

  /// 清空 UI 与模型上下文（旁路会话「清空对话」）。
  void clearConversation();

  void dispose();
}

/// [AgentService] 的默认控制器适配器。
///
/// P5 第一阶段不重写 AgentService 内部回合循环；先把它包成统一契约，
/// UI 迁移完成后可以再把内部实现替换成 Runtime/Controller。
class AgentServiceSessionController implements AgentSessionController {
  AgentServiceSessionController(this.service, this.owner);

  final AgentService service;

  @override
  final AgentOwner owner;

  @override
  String get id => owner.key;

  @override
  AgentProfile get profile => service.profile;

  @override
  String? get lastInitializeError => service.lastInitializeError;

  @override
  ValueListenable<List<AgentMessage>> get messages => service.messages;

  @override
  ValueListenable<bool> get busy => service.busy;

  @override
  ValueListenable<AgentSessionTokenStats> get sessionTokens =>
      service.sessionTokens;

  @override
  ValueListenable<AgentWorkspaceInfo?> get currentWorkspace =>
      service.currentWorkspace;

  @override
  ValueListenable<bool> get fileAccessEnabled => service.fileAccessEnabled;

  @override
  AgentSession? get currentSession => service.currentSession;

  @override
  String? get currentSessionId => service.currentSessionId;

  @override
  AgentSessionStore? get sessionStore => service.sessionStore;

  @override
  AgentWorkspaceService get workspaceService => service.workspaceService;

  @override
  bool get isInitialized => service.isInitialized;

  @override
  bool get isBusy => service.isBusy;

  @override
  Future<bool> initialize() => service.initialize();

  @override
  Future<void> send(
    String text, {
    String? displayText,
    bool addUserMessage = true,
  }) =>
      service.chat(
        text,
        displayText: displayText,
        addUserMessage: addUserMessage,
      );

  @override
  void stop() => service.stopGenerating();

  @override
  void resolveConfirmation(String msgId, String choice) =>
      service.resolveConfirmation(msgId, choice);

  @override
  Future<AgentSession> newSession() => service.newSession();

  @override
  Future<void> switchSession(String id) => service.switchSession(id);

  @override
  Future<bool> compactSession() => service.compactSessionNow();

  @override
  void setFileAccessEnabled(bool enabled) {
    // 只切换当前会话的开关：旁路会话（页面问答）不应改写全局设置，
    // 需要持久化时请调用 `AgentService.setFileAccessEnabled`。
    service.fileAccessEnabled.value = enabled;
  }

  @override
  void restoreConversation(List<AgentMessage> messages) =>
      service.restoreConversation(messages);

  @override
  void clearConversation() => service.clearConversation();

  @override
  void dispose() => service.dispose();
}
