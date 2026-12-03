/// Agent 场景配置（Profile）
///
/// 一个 [AgentProfile] 描述“这个 Agent 是谁、能用哪些工具/技能、怎么用工作区”。
/// [AgentService] 只负责执行；页面问答、AI 助手等场景通过 Profile 选配能力，
/// 避免把“哪些工具属于哪个场景”散落在调用方。
library;

import 'agent_prompt.dart';

/// 用户确认代理。
///
/// 子 Agent 没有自己的 UI；需要用户确认的操作（安装脚本、写文件等）通过
/// 这个回调转发给父会话的确认界面，保证"谁发起、谁确认"不丢归属。
typedef AgentConfirmationHandler = Future<String> Function(
  String question, {
  List<String>? options,
  bool multiSelect,
});

/// 系统提示词类型。
enum AgentPromptMode {
  /// 软件商店 AI 助手。
  assistant,

  /// 浏览器页面问答（网页正文 + WebView 工具）。
  pageQa,
}

/// 工作区策略。
enum AgentWorkspacePolicy {
  /// 不使用工作区。
  none,

  /// 绑定到会话（现有 AI 助手行为）。
  session,

  /// 绑定到浏览器标签页（一个 tab 一个工作区）。
  tab,

  /// 由调用方显式传入 workspaceId。
  explicit,
}

/// 页面问答的静态上下文。
///
/// 只在会话初始化时注入一次；页面跳转后的最新内容由 webView 工具结果更新。
class AgentPageContext {
  const AgentPageContext({
    required this.title,
    required this.url,
    required this.pageText,
  });

  final String title;
  final String url;
  final String pageText;
}

/// Agent 场景配置。
class AgentProfile {
  const AgentProfile({
    required this.id,
    required this.name,
    required this.promptMode,
    this.toolNames,
    this.skillIds,
    this.allowFileTools = false,
    this.writeSubdir,
    this.workspacePolicy = AgentWorkspacePolicy.none,
  });

  /// 稳定的场景 ID（用于会话归属、Skill 目录、埋点）。
  final String id;

  /// 展示名。
  final String name;

  /// 提示词类型。
  final AgentPromptMode promptMode;

  /// 允许下发的工具；null = 全量（AI 助手保持现状）。
  final Set<String>? toolNames;

  /// 允许加载的 Skill；null = 全量；空集 = 不加载。
  final Set<String>? skillIds;

  /// 是否允许文件工具（仍需 fileAccessEnabled 打开）。
  final bool allowFileTools;

  /// 文件写入相对子目录；null = 工作区根目录。
  ///
  /// 页面问答限制为 `scripts`，避免网页 prompt injection 改写工作区其他文件。
  final String? writeSubdir;

  /// 工作区绑定策略。
  final AgentWorkspacePolicy workspacePolicy;

  /// 构建系统提示词。
  String buildSystemPrompt({
    required String platformDescription,
    Iterable<String>? toolNames,
    String? memories,
    String? extraToolLines,
    AgentPageContext? pageContext,
  }) {
    switch (promptMode) {
      case AgentPromptMode.assistant:
        return AgentPrompt.build(
          platformDescription,
          toolNames: toolNames,
          memories: memories,
          extraToolLines: extraToolLines,
        );
      case AgentPromptMode.pageQa:
        return AgentPrompt.buildForPage(
          platformDescription,
          title: pageContext?.title ?? '未命名页面',
          url: pageContext?.url ?? '',
          pageText: pageContext?.pageText ?? '',
          toolNames: toolNames ?? this.toolNames ?? const <String>{},
        );
    }
  }
}

/// 内置 Profile。
class AgentProfiles {
  AgentProfiles._();

  /// AI 助手：保持现有行为（全量工具/技能，工作区按会话绑定）。
  static const AgentProfile assistant = AgentProfile(
    id: 'assistant',
    name: 'AI 助手',
    promptMode: AgentPromptMode.assistant,
    workspacePolicy: AgentWorkspacePolicy.session,
  );

  /// 外部端口调用（Agent Bridge）默认只读工具集。
  ///
  /// 端口暴露的是设备能力，默认不让外部请求触发下载/安装/写文件/改配置。
  /// 设置页显式打开「允许写操作」后，Bridge 会改为下发全量工具。
  static const AgentProfile externalApi = AgentProfile(
    id: 'agent.external_api',
    name: '外部接口',
    promptMode: AgentPromptMode.assistant,
    toolNames: {
      'searchApp',
      'getAppInfo',
      'installedApps',
      'fdroidRepo',
      'webSearch',
      'webFetch',
      'fileList',
      'fileRead',
      'loadProtocol',
      'use_skill',
    },
    skillIds: {},
  );

  /// 浏览器页面问答：独立提示词、独立工具集、只加载脚本 Skill。
  static const AgentProfile browserPageQa = AgentProfile(
    id: 'browser.page_qa',
    name: '页面问答',
    promptMode: AgentPromptMode.pageQa,
    toolNames: {
      'webSearch',
      'webFetch',
      'httpRequest',
      'webView',
      'requestDebug',
      'loadProtocol',
      'fileList',
      'fileRead',
      'fileApprove',
      'fileWrite',
      'fileEdit',
      'fileMkdir',
      'fileDelete',
      'fileMove',
      // P2 注册后自动生效；未注册时 AgentToolCatalog 会过滤掉。
      'scriptList',
      'scriptRead',
      'scriptValidate',
      'scriptInstall',
      'scriptUninstall',
    },
    skillIds: {'browser-userscript'},
    allowFileTools: true,
    writeSubdir: 'scripts',
    workspacePolicy: AgentWorkspacePolicy.tab,
  );

  /// 只读研究子 Agent：联网检索 / 网页读取，不写文件。
  static const AgentProfile subAgentResearcher = AgentProfile(
    id: 'assistant.subagent.researcher',
    name: '研究员',
    promptMode: AgentPromptMode.assistant,
    toolNames: {
      'webSearch',
      'webFetch',
      'webView',
      'loadProtocol',
    },
    skillIds: {},
  );

  /// 应用分析子 Agent：应用搜索/详情/已安装列表 + 联网补充。
  static const AgentProfile subAgentAppAnalyst = AgentProfile(
    id: 'assistant.subagent.app_analyst',
    name: '应用分析员',
    promptMode: AgentPromptMode.assistant,
    toolNames: {
      'searchApp',
      'getAppInfo',
      'installedApps',
      'webSearch',
      'webFetch',
      'loadProtocol',
    },
    skillIds: {},
  );

  /// 写脚本子 Agent：脚本库读取/校验/安装；安装仍会冒泡到父会话确认。
  static const AgentProfile subAgentScriptAuthor = AgentProfile(
    id: 'assistant.subagent.script_author',
    name: '脚本作者',
    promptMode: AgentPromptMode.assistant,
    toolNames: {
      'loadProtocol',
      'scriptList',
      'scriptRead',
      'scriptValidate',
      'scriptInstall',
    },
    skillIds: {'browser-userscript'},
  );

  /// 全部内置 Profile。
  static const List<AgentProfile> all = [
    assistant,
    browserPageQa,
    subAgentResearcher,
    subAgentAppAnalyst,
    subAgentScriptAuthor,
  ];

  /// 按 ID 查找；未知 ID 回退到 AI 助手。
  static AgentProfile byId(String id) {
    for (final profile in all) {
      if (profile.id == id) return profile;
    }
    return assistant;
  }
}
