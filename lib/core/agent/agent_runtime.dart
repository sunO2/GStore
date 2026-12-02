/// Agent 运行时工厂（P5）
///
/// 页面不再直接 `new AgentService(...)`；通过 [AgentRuntime] 按
/// Profile + Owner + 工作区创建会话控制器，UI 只依赖
/// [AgentSessionController]。
library;

import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_controller.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/agent_skills.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:gstore/core/webview/browser_script_repository.dart';

/// 会话控制器工厂：把 Profile/Owner/工作区组合成 [AgentSessionController]。
///
/// 页面只描述「我是谁、属于哪个 owner、用哪个工作区」，不再关心
/// [AgentService] 的构造细节。
class AgentRuntime {
  const AgentRuntime();

  static const AgentRuntime instance = AgentRuntime();

  /// 通用工厂。
  ///
  /// [owner] 默认是 AI 助手主会话；页面问答等旁路场景必须显式传入自己的
  /// owner（`browser.page_qa/tab:<id>`），否则会话会归到助手名下。
  AgentSessionController create({
    required AgentProfile profile,
    AgentOwner owner = AgentOwner.assistant,
    AgentPageContext? pageContext,
    String? workspaceId,
    bool enableFileAccess = false,
    String? writeSubdir,
    bool ephemeral = false,
    bool interactiveSurface = false,
    AgentConfirmationHandler? confirmationHandler,
    Future<String> Function(Map<String, dynamic> params)? webViewToolHandler,
    AgentWorkspaceService? workspaceService,
    BrowserScriptRepository? scriptRepository,
    AgentSkillStore? skillStore,
    String? systemPromptOverride,
    Set<String>? toolAllowlist,
  }) {
    final service = AgentService(
      profile: profile,
      pageContext: pageContext,
      workspaceId: workspaceId,
      enableFileAccess: enableFileAccess,
      writeSubdir: writeSubdir,
      ephemeral: ephemeral,
      interactiveSurface: interactiveSurface,
      confirmationHandler: confirmationHandler,
      webViewToolHandler: webViewToolHandler,
      workspaceService: workspaceService,
      scriptRepository: scriptRepository,
      skillStore: skillStore,
      systemPromptOverride: systemPromptOverride,
      toolAllowlist: toolAllowlist,
    );
    return AgentServiceSessionController(service, owner);
  }

  /// AI 助手主会话。
  AgentSessionController assistant({
    AgentWorkspaceService? workspaceService,
    AgentSkillStore? skillStore,
  }) {
    return create(
      profile: AgentProfiles.assistant,
      owner: AgentOwner.assistant,
      workspaceService: workspaceService,
      skillStore: skillStore,
    );
  }

  /// 浏览器页面问答：一个 tab 一个 owner + 一个工作区。
  ///
  /// [workspaceId] 为空表示当前标签页没有可用工作区（例如没有持久化
  /// sessionId），此时默认关闭文件访问，避免文件工具落到全局默认工作区。
  AgentSessionController pageQa({
    required int tabId,
    required AgentPageContext context,
    String? workspaceId,
    AgentWorkspaceService? workspaceService,
    bool? enableFileAccess,
    Future<String> Function(Map<String, dynamic> params)? webViewToolHandler,
    BrowserScriptRepository? scriptRepository,
  }) {
    final resolvedWorkspaceId = workspaceId?.trim();
    final hasWorkspace =
        resolvedWorkspaceId != null && resolvedWorkspaceId.isNotEmpty;
    return create(
      profile: AgentProfiles.browserPageQa,
      owner: AgentOwner('browser.page_qa', 'tab:$tabId'),
      pageContext: context,
      workspaceId: hasWorkspace ? resolvedWorkspaceId : null,
      enableFileAccess: enableFileAccess ?? hasWorkspace,
      writeSubdir: AgentProfiles.browserPageQa.writeSubdir,
      ephemeral: true,
      interactiveSurface: true,
      webViewToolHandler: webViewToolHandler,
      workspaceService: workspaceService,
      scriptRepository: scriptRepository,
    );
  }
}
