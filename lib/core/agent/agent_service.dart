// ignore: unnecessary_import
import 'dart:async';
// ignore: unnecessary_import
import 'dart:convert';
import 'dart:io';
import 'package:a2ui_agent/a2ui_agent.dart' as a2ui_agent;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_gen_ai_chat_ui/flutter_gen_ai_chat_ui.dart'
    hide AgentState;
import 'package:genkit/genkit.dart';
import 'package:genkit_middleware/genkit_middleware.dart';
import 'package:genkit_google_genai/genkit_google_genai.dart';
import 'package:genkit_openai/genkit_openai.dart';
import 'package:schemantic/schemantic.dart' show SchemanticType;
import 'package:installed_apps/installed_apps.dart';
import 'package:path_provider/path_provider.dart';
import 'package:gstore/core/agent/a2ui_inline.dart';
import 'package:gstore/core/agent/a2ui_render_validation.dart';
import 'package:gstore/core/agent/agent_approval.dart';
import 'package:gstore/core/agent/agent_inline_cards.dart';
import 'package:gstore/core/agent/agent_memory_store.dart';
import 'package:gstore/core/agent/agent_notification_service.dart';
import 'package:gstore/core/agent/agent_prompt.dart';
import 'package:gstore/core/agent/agent_http_client.dart';
import 'package:gstore/core/agent/genkit_read_only_shadow.dart';
import 'package:http/http.dart' as http;
import 'package:gstore/core/agent/agent_skills.dart';
import 'package:gstore/core/agent/agent_tool_module.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/agent_tool_scheduler.dart';
import 'package:gstore/core/agent/mcp/mcp_client.dart';
import 'package:gstore/core/agent/mcp/mcp_models.dart';
import 'package:gstore/core/agent/mcp/mcp_server_store.dart';
import 'package:gstore/core/agent/mcp/mcp_tool_registry.dart';
import 'package:gstore/core/agent/agent_tool_selector.dart';
import 'package:gstore/core/agent/sub_agent_orchestrator.dart';
import 'package:gstore/core/agent/tools/agent_file_tools.dart';
import 'package:gstore/core/agent/tools/agent_script_tools.dart';
import 'package:gstore/core/agent/tools/agent_subagent_tool.dart';
import 'package:gstore/core/agent/tools/agent_web_tools.dart';
import 'package:gstore/core/webview/browser_script_repository.dart';
import 'package:gstore/core/webview/webview_session_service.dart';
import 'package:gstore/core/agent/agent_trace.dart';
import 'package:gstore/core/agent/agent_trace_store.dart';
import 'package:gstore/core/security/secret_redactor.dart';
import 'package:gstore/core/agent/agent_context_budget.dart';
import 'package:gstore/core/agent/agent_history_selector.dart';
import 'package:gstore/core/websearch/web_search_service.dart';
import 'package:gstore/core/agent/js_channel_method_runner.dart';
import 'package:gstore/core/agent/think_parser.dart';
import 'package:gstore/core/agent/tools/builtin_tools.dart';
import 'package:gstore/core/snapshot/snapshot_service.dart';
import 'package:gstore/core/service/legacy_write_guard.dart';
import 'package:gstore/core/service/apk_browser_service.dart';
import 'package:gstore/core/service/apk_source_service.dart';
import 'package:gstore/core/rust/contract/ModuleTypes.dart' as mt;
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/module/app_modules.dart';
import 'package:gstore/page/cache_manage/cache_service.dart';
import 'package:gstore/page/cache_manage/state.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/script/script_api.dart';
import 'package:gstore/core/script/script_channel_service.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_state_store.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/strategy/impl/LocalDbDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/VivoDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/GitHubDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/HttpDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/FdroidDownloadStrategy.dart';
part 'agent_service_models.dart';
part 'agent_service_telemetry.dart';
part 'agent_service_context.dart';
part 'agent_service_session.dart';
part 'agent_service_mcp.dart';
part 'agent_service_approval.dart';
part 'agent_service_tools.dart';
part 'agent_service_actions.dart';
part 'agent_service_control_tools.dart';
part 'agent_service_download.dart';
part 'agent_service_async_tasks.dart';
part 'agent_service_app_tools.dart';
part 'agent_service_model.dart';
part 'agent_service_lifecycle.dart';
part 'agent_service_generation.dart';
part 'agent_service_a2ui.dart';
part 'agent_service_turn.dart';
part 'agent_service_messages.dart';


/// Agent 工具调用结果类型
enum AgentToolType {
  search,
  download,
  install,
  manageApp,
  appInfo,
  update,
  backup,
  manageDownload,
  theme,
  fdroid,
  webdav,
  installed,
  confirm,
  config,
  files,
  script,
  subagent,
  snapshot,
  mcp,
  web,
  webView,
  httpRequest,
  requestDebug,
  a2ui,
}

/// 工具执行状态
enum AgentToolStatus { running, done, error }


/// Agent 服务
/// 基于 Google Genkit 的对话式应用管理助手
/// 支持：
/// - 搜索应用（跨渠道）
/// - 下载应用
/// - 安装应用
/// 上一个回合是否刚渲染过 A2UI surface。
///
/// [messages] 末尾是本回合刚加入的用户消息；只回看它之前最多 6 条，
/// 命中即返回，遇到更早的用户消息就停，避免整段会话一直背着 A2UI 契约。
bool hasRecentA2uiSurface(List<AgentMessage> messages) {
  var i = messages.length - 1;
  // 跳过本回合刚加入的用户消息
  while (i >= 0 && !messages[i].isUser) {
    i--;
  }
  i--;
  for (var seen = 0; i >= 0 && seen < 6; i--, seen++) {
    final msg = messages[i];
    if (msg.isUser) return false;
    if (msg.isToolResult) continue;
    if (msg.a2uiMessages?.isNotEmpty ?? false) return true;
  }
  return false;
}

/// 历史分页状态（可监听）：页面顶部 loader / hasMoreHistory 响应式来源。
@immutable
class AgentHistoryPagination {
  const AgentHistoryPagination({
    this.hasMore = false,
    this.isLoading = false,
    this.loadedCount = 0,
  });

  /// 是否还有更早的历史消息可加载。
  final bool hasMore;

  /// 是否正在异步加载更早历史。
  final bool isLoading;

  /// 当前已加载的历史消息条数。
  final int loadedCount;

  AgentHistoryPagination copyWith({
    bool? hasMore,
    bool? isLoading,
    int? loadedCount,
  }) =>
      AgentHistoryPagination(
        hasMore: hasMore ?? this.hasMore,
        isLoading: isLoading ?? this.isLoading,
        loadedCount: loadedCount ?? this.loadedCount,
      );

  @override
  bool operator ==(Object other) =>
      other is AgentHistoryPagination &&
      other.hasMore == hasMore &&
      other.isLoading == isLoading &&
      other.loadedCount == loadedCount;

  @override
  int get hashCode => Object.hash(hasMore, isLoading, loadedCount);

  @override
  String toString() =>
      'AgentHistoryPagination(hasMore: $hasMore, isLoading: $isLoading, '
      'loadedCount: $loadedCount)';
}

class AgentService {
  AgentService({
    AgentSkillStore? skillStore,
    AgentWorkspaceService? workspaceService,
    BrowserScriptRepository? scriptRepository,
    SubAgentOrchestrator? subAgentOrchestrator,
    AgentProfile profile = AgentProfiles.assistant,
    this.pageContext,
    this.systemPromptOverride,
    Set<String>? toolAllowlist,
    this.ephemeral = false,
    this.interactiveSurface = false,
    this.confirmationHandler,
    this.webViewToolHandler,
    String? workspaceId,
    bool enableFileAccess = false,
    String? writeSubdir,
  })  : _skillStore = skillStore ?? AgentSkillStore(),
        _profile = profile,
        _workspaceService = workspaceService,
        _scriptRepository =
            scriptRepository ?? BrowserScriptRepository.instance,
        _subAgentOrchestrator = subAgentOrchestrator,
        _workspaceIdOverride = workspaceId,
        _writeSubdir = writeSubdir ?? profile.writeSubdir,
        _enableFileAccess = enableFileAccess,
        _toolAllowlist = _resolveToolAllowlist(toolAllowlist, profile);

  static Set<String>? _resolveToolAllowlist(
    Set<String>? explicit,
    AgentProfile profile,
  ) {
    final names = explicit ?? profile.toolNames;
    return names == null ? null : Set<String>.unmodifiable(names);
  }

  /// 当前场景配置（提示词/工具/技能/工作区策略）。
  final AgentProfile _profile;

  AgentProfile get profile => _profile;

  /// 页面问答的静态页面上下文（仅 [AgentPromptMode.pageQa] 使用）。
  final AgentPageContext? pageContext;

  /// 显式绑定的工作区（页面问答 = 当前 tab 工作区）。
  final String? _workspaceIdOverride;

  /// 文件写入相对子目录（页面问答 = scripts）。
  final String? _writeSubdir;

  /// 构造时是否直接开启文件访问（页面问答用）。
  final bool _enableFileAccess;

  /// 宿主是否是一个可见、可交互的 Agent 界面（页面问答 sheet / 内嵌 Surface）。
  ///
  /// 主助手用 [HomeTabVisibility] 判断；页面问答不在 AI 助手页，必须由宿主显式
  /// 声明，否则 `fileApprove` 等敏感工具会在进入确认前被后台安全门禁拦掉。
  final bool interactiveSurface;

  /// 跨会话确认代理（子 Agent 用）。
  ///
  /// 非空时，本会话所有需要用户确认的操作都转发给父会话，由父会话的 UI
  /// 统一展示；子 Agent 自身不再创建孤立、无人处理的确认卡片。
  final AgentConfirmationHandler? confirmationHandler;

  /// 覆盖 webView 工具的执行目标（网页问答直接操作当前浏览器标签页）。
  ///
  /// null 时走 [WebViewSessionService] 的后台无头 WebView。
  final Future<String> Function(Map<String, dynamic> params)?
      webViewToolHandler;

  /// 旁路会话（网页问答）的自定义系统提示词。
  ///
  /// 非空时不再使用应用市场助手提示词；网页正文也由调用方拼进这里。
  final String? systemPromptOverride;

  /// 旁路会话只允许下发的工具；null = 全部（普通 AI 助手）。
  final Set<String>? _toolAllowlist;

  /// 是否临时会话：不读写 AI 助手的会话/记忆/追踪/MCP 存储。
  ///
  /// 网页问答按浏览器标签页自行持久化，不能污染主对话列表。
  final bool ephemeral;

  /// 工具名称常量
  static const String searchToolName = 'searchApp';
  static const String webSearchToolName = 'webSearch';
  static const String webFetchToolName = 'webFetch';
  static const String httpRequestToolName = 'httpRequest';
  static const String webViewToolName = 'webView';
  static const String requestDebugToolName = 'requestDebug';
  static const String downloadToolName = 'downloadApp';
  static const String installToolName = 'installApp';
  static const String manageAppToolName = 'manageApp';
  static const String appInfoToolName = 'getAppInfo';
  static const String updateAppsToolName = 'updateApps';
  static const String backupToolName = 'backup';
  static const String manageDownloadToolName = 'manageDownload';
  static const String themeToolName = 'themeControl';
  static const String fdroidRepoToolName = 'fdroidRepo';
  static const String webdavSyncToolName = 'webdavSync';
  static const String installedAppsToolName = 'installedApps';
  static const String channelAppToolName = 'channelApp';
  static const String configManagerToolName = 'configManager';
  static const String runJsChannelToolName = 'runJsChannel';
  static const String cacheManageToolName = 'cacheManage';
  static const String loadProtocolToolName = 'loadProtocol';
  static const String useSkillToolName = 'use_skill';
  static const String rememberToolName = 'remember';
  static const String forgetToolName = 'forget';
  static const String appSnapshotToolName = 'appSnapshot';
  static const String snapshotCompareToolName = 'snapshotCompare';
  static const String apkBrowserToolName = 'apkBrowser';
  static const String renderA2uiToolName = 'renderA2ui';
  static const String showConfigSwitchToolName = 'showConfigSwitch';
  static const String showConfigControlToolName = 'showConfigControl';
  static const String fileListToolName = 'fileList';
  static const String fileReadToolName = 'fileRead';
  static const String fileApproveToolName = 'fileApprove';
  static const String fileWriteToolName = 'fileWrite';
  static const String fileEditToolName = 'fileEdit';
  static const String fileMkdirToolName = 'fileMkdir';
  static const String fileDeleteToolName = 'fileDelete';
  static const String fileMoveToolName = 'fileMove';
  static const String scriptListToolName = 'scriptList';
  static const String scriptReadToolName = 'scriptRead';
  static const String scriptValidateToolName = 'scriptValidate';
  static const String scriptInstallToolName = 'scriptInstall';
  static const String scriptUninstallToolName = 'scriptUninstall';
  static const String delegateTasksToolName = 'delegateTasks';

  /// 是否允许 AI 访问文件工作区（默认关闭，设置页可开）
  final ValueNotifier<bool> fileAccessEnabled = ValueNotifier(false);

  /// 当前会话绑定的工作区（UI 展示/切换）
  final ValueNotifier<AgentWorkspaceInfo?> currentWorkspace =
      ValueNotifier(null);

  AgentWorkspaceService? _workspaceService;
  final BrowserScriptRepository _scriptRepository;
  final SubAgentOrchestrator? _subAgentOrchestrator;
  AgentSubAgentTool? _subAgentToolInstance;
  AgentFileTools? _fileToolsInstance;
  AgentScriptTools? _scriptToolsInstance;
  AgentWebTools? _webToolsInstance;

  AgentSubAgentTool get _subAgentTool =>
      _subAgentToolInstance ??= AgentSubAgentTool(
        orchestrator: () => _subAgentOrchestrator,
        sessionStore: () => _sessionStore,
        currentSession: () => _sessionStore?.current,
        cancelled: () => _cancelRequested,
        requestConfirmation: () => _confirmTool,
        onSessionPrepared: _onSubAgentSessionPrepared,
      );

  /// 子任务一创建会话就回填到当前 `delegateTasks` 工具消息。
  ///
  /// 卡片据此在运行中就能显示“查看子 Agent 对话”，不必等整批任务结束。
  void _onSubAgentSessionPrepared(int index, String sessionId) {
    final message = _currentToolMsg;
    if (message == null) return;
    final sessions = message.subAgentSessions ??= <int, String>{};
    if (sessions[index] == sessionId) return;
    sessions[index] = sessionId;
    _notifyMessages();
  }

  Future<String> _confirmTool(
    String question, {
    List<String>? options,
    bool multiSelect = false,
  }) =>
      _requestUserConfirmation(
        question,
        options: options,
        multiSelect: multiSelect,
      );

  AgentFileTools get _fileTools => _fileToolsInstance ??= AgentFileTools(
        workspaceService: () => workspaceService,
        fileAccessEnabled: fileAccessEnabled,
        currentWorkspace: currentWorkspace,
        requestConfirmation: _confirmTool,
        writeSubdir: () => _writeSubdir,
      );

  AgentScriptTools get _scriptTools =>
      _scriptToolsInstance ??= AgentScriptTools(
        repository: _scriptRepository,
        fileAccessEnabled: fileAccessEnabled,
        workspaceService: () => workspaceService,
        requestConfirmation: _confirmTool,
      );

  AgentWebTools get _webTools => _webToolsInstance ??= AgentWebTools(
        webViewToolHandler: webViewToolHandler,
        pageUrl: () => pageContext?.url,
        confirmationSurfaceVisible: () => _isConfirmationSurfaceVisible,
        requestConfirmation: _confirmTool,
        sessionConfirmedCookies: _sessionConfirmedCookies,
      );

  /// 本次会话内用户已确认允许携带 Cookie 的域名（不落盘）。
  final Set<String> _sessionConfirmedCookies = <String>{};

  /// 文件工作区服务（懒加载）
  AgentWorkspaceService get workspaceService =>
      _workspaceService ??= AgentWorkspaceService();

  static const Set<String> _fileToolNames = {
    fileListToolName,
    fileReadToolName,
    fileApproveToolName,
    fileWriteToolName,
    fileEditToolName,
    fileMkdirToolName,
    fileDeleteToolName,
    fileMoveToolName,
  };


  // ==================== AIAgentResponse 对话全量日志 ====================
  //
  // 用途：排查「思考内容不显示 / 回复内容不对 / 工具没被调用」这类问题时，
  // 把每一次对话的**请求、思考分片、工具调用、最终结果**都落到日志里。
  // 日志查看器里搜 `AIAgentResponse` 即可过滤出完整的一轮。
  //
  // 记录策略：正文分片不逐片记（会刷屏），回合结束汇总；
  // 思考分片只记"首片到达"，用于确认 reasoning 到底有没有到 App。

  /// 日志 tag（LogManager 无独立 tag 字段，用消息前缀实现）
  static const String aiResponseLogTag = 'AIAgentResponse';



  /// 测试接缝：按当前会话重新同步历史并执行一次收尾（落库 + 压缩判断）。
  @visibleForTesting
  Future<void> debugFinalizeSessionTokens() async {
    final session = _sessionStore?.current;
    if (session == null) return;
    _syncSessionCache(session);
    _tokensSessionId = session.id;
    _refreshSessionContextTokens();
    await _finalizeSessionTokens();
  }

  /// 测试接缝：当前滚动摘要正文（不含 `[早期对话摘要]` 前缀）。
  @visibleForTesting
  String get debugSessionSummary => _sessionSummary;

  /// 测试接缝：本轮实际发给模型的 messages（含摘要/裁剪结果）。
  @visibleForTesting
  List<Message> get debugRequestMessages => _requestMessages;

  /// 测试接缝：当前可下发的工具名（文件访问开关生效后）。
  @visibleForTesting
  List<String> get debugSelectableToolNames =>
      _selectableToolSpecs().map((s) => s.name).toList(growable: false);

  /// 手动压缩当前会话上下文（更多菜单入口）。
  ///
  /// 与自动压缩同一套逻辑，但只保留最近 [_manualCompactKeepUserTurns] 个
  /// 用户回合，确保短会话也能看到压缩效果。返回是否真正执行了压缩。
  Future<bool> compactSessionNow() async {
    if (_busy) return false;
    final session = _sessionStore?.current;
    if (session == null) return false;
    _tokensSessionId = session.id;
    _syncSessionCache(session);
    _refreshSessionContextTokens();
    return _compactSession(
      session,
      keepUserTurns: _manualCompactKeepUserTurns,
    );
  }


  Genkit? _ai;

  /// 标准 SKILL.md 技能库（由 Genkit Skills Middleware 发现，本地执行器读取）。
  final AgentSkillStore _skillStore;

  /// OpenAI 兼容 provider 注入的 http.Client（标准 package:http；注入 Genkit
  /// 插件与自建模型）。dispose 时关闭。
  http.Client? _agentHttpClient;

  AgentModel? _model;

  /// 最近一回合的执行轨迹（P0 可观测性；调试页/测试可读）
  AgentTurnTrace? _lastTurnTrace;
  AgentTurnTrace? get lastTurnTrace => _lastTurnTrace;

  /// 上一回合下发的工具子集（异步续接沿用，避免工具集漂移）
  List<String> _lastTurnToolNames = const <String>[];

  /// 上一回合的扩展工具目录（动态模块工具，未进 AgentToolCatalog）
  String? _lastExtraToolLines;

  /// 上一回合用户输入（用于记忆相关性召回）
  String _lastTurnQuery = '';

  /// 本回合召回的长期记忆文本（FTS5 结果；continuation 复用）
  String? _turnMemoryText;

  AgentModelStore? _store;
  AgentSessionStore? _sessionStore;
  AgentMemoryStore? _memoryStore;
  AgentTraceStore? _traceStore;
  McpServerStore? _mcpStore;

  /// 回合记录存储（P3-1；null = 尚未初始化）
  AgentTraceStore? get traceStore => _traceStore;
  final Map<String, McpClient> _mcpClients = <String, McpClient>{};
  final Set<String> _registeredMcpNames = <String>{};
  List<Message> _messages = [];
  bool _initialized = false;
  String? _lastInitializeError;

  /// 最近一次初始化失败的原始错误（成功后清空）。
  String? get lastInitializeError => _lastInitializeError;

  /// 正在进行中的 [initialize]（并发调用复用同一任务，避免设置页返回时重复初始化）
  Future<bool>? _initializing;
  bool _busy = false;

  /// 是否已给当前 store 挂上变更监听
  bool _modelStoreListenerAttached = false;

  /// 上次已应用的模型签名（避免无变化时重复重配）
  String? _lastModelSignature;

  /// 忙碌期间检测到模型变化 → 有空后补一次重配
  bool _pendingModelReconfigure = false;

  /// reconfigure 重入保护
  bool _reconfiguring = false;

  /// 是否正在生成回复（响应式：页面/通知订阅，脱离页面仍可感知）
  final ValueNotifier<bool> busy = ValueNotifier(false);

  /// 是否已释放（旁路会话在初始化中途关闭 sheet 时避免写已销毁的通知器）
  bool _disposed = false;

  /// 已注册的 Agent 工具模块（内置 + 模块化热插拔工具）
  final List<AgentToolModule> _agentTools = [];

  /// 工具执行上下文（委托到 AgentService 内部实现）
  late final AgentToolContext _toolContext = AgentToolContext(
    executeDelegate: (toolName, params) => _executeTool(toolName, params),
    stopRequested: () => _cancelRequested,
  );

  /// 注册 Agent 工具模块（上线；幂等去重）
  void registerAgentTools(List<AgentToolModule> tools) {
    for (final tool in tools) {
      if (_agentTools.any((t) => t.toolName == tool.toolName)) continue;
      _agentTools.add(tool);
      appLog.info('AgentService: 工具上线 - ${tool.toolName}');
    }
  }

  /// 注销 Agent 工具模块（下线）
  void unregisterAgentTools(List<String> toolNames) {
    final names = toolNames.toSet();
    _agentTools.removeWhere((t) {
      final removed = names.contains(t.toolName);
      if (removed) {
        appLog.info('AgentService: 工具下线 - ${t.toolName}');
      }
      return removed;
    });
  }

  /// 当前全部已注册工具名（模型可调用清单）
  List<String> get registeredToolNames =>
      _agentTools.map((t) => t.toolName).toList();

  /// 模型实际可调用的工具名（已上线模块工具 + 元能力工具）
  ///
  /// 元能力工具（loadProtocol）不参与模块上下线，但必须暴露给模型，
  /// 否则"按需读取协议"的通道不可用。
  List<String> get _modelToolNames {
    final names = [...registeredToolNames];
    for (final s in AgentToolCatalog.enabled) {
      if (s.meta && !names.contains(s.name)) names.add(s.name);
    }
    return names;
  }

  /// 当前模型是否启用工具调用（function calling）。
  /// 本地小模型（OpenAI 兼容的 loopback 端点）默认关闭，走"无工具"降级模式。
  bool get toolsEnabled => _model?.toolsEnabled ?? true;


  /// 测试接缝：按 baseUrl 精确判定是否 loopback 本地模型端点（A1.4）。
  @visibleForTesting
  static bool debugIsLocalBaseUrl(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null || !uri.hasAuthority) return false;
    final host =
        uri.host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    return host == '127.0.0.1' || host == '::1' || host == 'localhost';
  }

  /// 本地小模型的精简系统提示（不含 16 条工具清单——那些对本地模型既不可用也极其占 token）
  static const String _localSystemPrompt = '''
你是 GStore 软件商店的智能助手，当前由**本地小模型**驱动（不具备工具调用能力）。
规则：
- 只做问答、解释与建议，**不要声称已经执行**搜索/下载/安装/备份等操作。
- 需要真正执行操作时，提示用户到对应页面操作，或改用云端模型。
- 回答简短、直接，避免长列表与冗长格式。''';

  /// 本地模型保留的历史轮数（1 轮 = 1 问 + 1 答）
  static const int _localKeepTurns = 3;



  /// 会话滚动摘要（随会话切换重载）
  String _sessionSummary = '';

  /// 上次已落库的摘要正文（去重写）
  String _summaryPersisted = '';

  /// 上次合并摘要时的 dropped 形状（同一回合内步进去重）
  String _lastSummaryShape = '';


  /// 执行工具（模块化工具委托入口；测试可直接调用）
  Future<String> runTool(String toolName, Map<String, dynamic> params) =>
      _executeTool(toolName, params);




  /// 用户选择是否为“确认/允许”（空/取消/拒绝等均视为否定）。
  static bool _isPositiveConfirmationChoice(String choice) {
    final c = choice.trim();
    if (c.isEmpty) return false;
    if (c == '取消' ||
        c == '用户已取消' ||
        c == '否' ||
        c == '拒绝' ||
        c == '不允许' ||
        c.contains('取消') ||
        c.contains('拒绝') ||
        c.contains('不允许')) {
      return false;
    }
    return true;
  }

  /// 下载文件选项前缀（与 _cacheManageAction 解析保持一致）
  static const String _dlFilePrefix = '[下载文件] ';


  /// 是否请求停止当前生成（用户点击停止按钮）
  bool _cancelRequested = false;

  /// 当前正在累积文本的流式助手消息
  /// 工具调用时将其"定稿"为独立 agent 消息，实现文本被工具调用分割
  AgentMessage? _activeStreamMsg;

  /// 阶段 B：本回合 A2UI processor/state；跨模型步共享 surface 状态。
  a2ui_agent.A2uiRequestProcessor? _a2uiTurnProcessor;
  a2ui_agent.RendererState? _a2uiTurnState;

  /// 本轮 A2UI surface 的宿主消息（可能不是最新的流式消息）。
  AgentMessage? _a2uiTurnMessage;

  /// 本轮注入的 A2UI 提示词（用于系统消息重建）。
  String? _lastA2uiPrompt;

  /// 本轮 A2UI 原始响应（用于定稿时重新解析出紧凑消息）。
  String _a2uiRawBuffer = '';

  /// 当前正在执行的下载任务状态（停止时取消）
  DownloadTask? _currentDownloadStatus;

  /// 当前工具下载进度订阅（taskId → subscription），终态后移除
  final Map<int, StreamSubscription<DownloadTask>> _downloadWatchSubs = {};

  /// 当前正在执行的工具消息（供下载等长任务通过 handler 回调实时更新进度卡）
  AgentMessage? _currentToolMsg;

  /// 当前正在执行的异步任务（下载等；完成回调经 onFinished 定位归属会话）
  AgentAsyncTask? _currentAsyncTask;

  /// 会话级异步任务表（key = sessionId → 该会话的任务列表）。
  ///
  /// 异步工具（下载等）启动时记录归属会话，完成时**只对归属会话生效**：
  /// - 更新归属会话的持久化工具消息（切走/重启后仍可见）
  /// - 仅当归属会话 == 当前会话且页面可见时，更新当前 UI 消息卡 + 触发 agent 续接
  /// 防止"会话 A 的任务结果串扰到会话 B"。
  final Map<String, List<AgentAsyncTask>> _sessionTasks = {};

  /// 当前活跃任务 ID → 任务（用于完成回调快速定位）
  final Map<String, AgentAsyncTask> _tasksById = {};


  /// 用户确认回调（view 注入，弹确认 UI）
  /// 参数为确认问题，返回 true=用户确认，false=取消
  Future<bool> Function(String question)? onConfirmRequest;

  /// 待确认的请求（key = 确认消息 id）
  /// UI 通过 [resolveConfirmation] 完成对应 Completer，
  /// 值为用户选择（多选一时为所选选项，二选一时为 '确认'/'取消'）
  final Map<String, Completer<String>> _pendingConfirmations = {};

  /// S1：敏感工具一次性审批台账（只在用户确认后签发，执行时校验并消费）。
  final AgentApprovalLedger _approvalLedger = AgentApprovalLedger();


  /// 模型工具回合的确认暂停（仅一条；用户处理后继续）。
  _ModelConfirmationPause? _modelConfirmationPause;

  /// 测试接缝：当前模型确认暂停的消息 ID。
  @visibleForTesting
  String? get debugPendingModelConfirmationId =>
      _modelConfirmationPause?.message.id;

  /// 测试接缝：确认恢复后最后一次模型响应。
  @visibleForTesting
  GenerateResult<dynamic>? debugLastModelConfirmationResponse;

  /// 工具名称常量：确认工具
  static const String confirmToolName = 'confirmAction';

  /// 工具执行控制器（AiActionProvider 原生工具调用）
  ActionController _actionController = ActionController();

  /// 工具执行控制器（view 注入，供 AiActionProvider 使用）
  ActionController get actionController => _actionController;

  /// 已持久化的工具消息 ID（避免同一工具运行→完成时重复新增记录）
  final Set<String> _persistedToolIds = {};

  /// 当前回合 ID（chat() 内设置，该轮的用户/助手/工具消息共享）
  String? _currentTurnId;

  /// 当前会话全量消息缓存（按 seq 排序），用于分页加载
  List<SessionMessage> _allSessionMessages = [];

  /// 已加载到 UI 的消息条数（从最新往前的数量）
  int _loadedMessageCount = 0;

  /// 分页加载初始条数
  /// 首次加载的完整回合数（每个回合 = 用户消息 + 对应 agent/工具回复）
  static const int initialTurnsCount = 5;

  /// 是否正在分页加载历史（分页期间禁止自动滚动到底，避免加载更多后跳回底部）
  bool isPaginatingHistory = false;

  /// 历史分页状态变更世代（会话切换/重载/清空时自增，丢弃过期异步加载）
  int _historyGeneration = 0;

  /// 历史分页状态（可监听）：页面顶部 loader / hasMoreHistory 响应式来源。
  final ValueNotifier<AgentHistoryPagination> historyPagination =
      ValueNotifier(const AgentHistoryPagination());

  /// 是否还有更早的历史消息可加载
  bool get hasMoreHistory => _loadedMessageCount < _allSessionMessages.length;

  /// 当前已加载的历史条数
  int get loadedHistoryCount => _loadedMessageCount;

  /// 是否初始化成功
  bool get isInitialized => _initialized;

  /// 是否正在生成回复
  bool get isBusy => _busy;

  /// 当前使用的模型
  AgentModel? get model => _model;

  /// 模型存储
  AgentModelStore? get store => _store;

  /// 会话存储
  AgentSessionStore? get sessionStore => _sessionStore;

  /// 当前会话
  AgentSession? get currentSession => _sessionStore?.current;

  /// 所有会话
  List<AgentSession> get sessions => _sessionStore?.sessions ?? [];

  /// 主助手会话（AI 助手页的会话列表；不含页面问答/子 Agent）。
  List<AgentSession> get assistantSessions =>
      _sessionStore?.sessionsFor(AgentOwner.assistant) ?? const [];

  /// 当前会话 ID
  String? get currentSessionId => _sessionStore?.currentSessionId;

  /// 对话消息（UI 监听；快照列表，元素对象引用稳定，字段变化后显式 notify）
  final ValueNotifier<List<AgentMessage>> messages = ValueNotifier(const []);

  /// 当前会话 token 统计（UI 监听：更多按钮进度环/菜单）
  final ValueNotifier<AgentSessionTokenStats> sessionTokens =
      ValueNotifier(AgentSessionTokenStats.empty);

  /// 统计所属会话 id（切会话后丢弃旧回合的迟到写入）
  String? _tokensSessionId;

  /// 本回合开始时所属会话 id（防止生成中切会话把 usage 记到新会话）
  String? _turnSessionId;

  /// 会话 token 统计的 meta key 前缀（`agent_meta` 表，兼容 JSON）
  static const String _sessionTokensMetaPrefix = 'session_tokens:';

  /// 自动压缩保留的最近用户回合数
  static const int _compactKeepUserTurns = 4;

  /// 手动压缩保留的最近用户回合数（更激进，保证短会话也能生效）
  static const int _manualCompactKeepUserTurns = 1;

  /// 测试接缝：上下文压缩阈值（默认 1M）
  @visibleForTesting
  int debugSessionContextLimitTokens = kAgentSessionContextLimitTokens;



  /// 初始化 Agent（加载模型存储并初始化当前选中模型）。
  ///
  /// 并发调用会复用同一个任务：设置页返回、模型 store 变更触发的
  /// reconfigure 与页面初始化不会同时跑两遍重初始化。
  Future<bool> initialize() {
    final active = _initializing;
    if (active != null) return active;
    final future = _doInitialize();
    _initializing = future;
    return future.whenComplete(() {
      if (identical(_initializing, future)) _initializing = null;
    });
  }


  /// 设置页返回等场景的轻量同步。
  ///
  /// 设置页内的改动都是即时生效的：
  /// - 模型切换 / 编辑由 [AgentModelStore] 监听器触发 [reconfigure]；
  /// - 联网检索配置写入 [WebSearchService]；
  /// - 文件权限直接更新 [fileAccessEnabled]。
  ///
  /// 因此这里不再无条件跑完整 [initialize]，只同步模型引用并等待可能正在
  /// 进行的重配，避免每次返回都重载会话/记忆/MCP/Genkit 造成掉帧。
  Future<bool> ensureCurrentModelReady() async {
    final store = _store;
    if (store == null) return initialize();
    _model = store.selected;
    if (_model == null) {
      _initialized = false;
      return false;
    }
    if (_initialized) return true;
    final active = _initializing;
    if (active != null) return active;
    return initialize();
  }



  /// 加载更早的一组完整对话（以用户消息为锚点）
  /// 从尾部未加载区域往前找最近的一条用户消息，
  /// 加载该用户消息及其后续全部消息（该用户回合的完整事件线），
  /// 保证每次加载都能补全一组完整对话，而非按固定条数切分。
  /// 返回本次新增的 AgentMessage 列表（view 用于增量同步到 controller）
  List<AgentMessage> loadMoreHistory() {
    if (_disposed) return const [];
    final range = _nextHistoryPageRange();
    if (range == null) {
      _publishHistoryPagination(isLoading: false);
      return const [];
    }
    final older = _buildAgentMessages(
      _allSessionMessages.sublist(range.from, range.from + range.count),
    );
    // 插入头部（更早消息在前）
    _prependMessages(older);
    _loadedMessageCount += range.count;
    _publishHistoryPagination(isLoading: false);
    appLog.info('AgentService: 加载更早历史 ${range.count} 条 (累计 $_loadedMessageCount)');
    return older;
  }

  /// 异步加载更早的一组完整对话（以用户消息为锚点）。
  ///
  /// - 调用瞬间同步置位 loading（防重入，页面可立刻显示顶部 loader）；
  /// - 在第一个 await 前让出事件循环，映射时按批让步，降低单帧峰值；
  /// - 会话切换/重载/清空后世代变化，过期结果直接丢弃，不写入新会话。
  Future<List<AgentMessage>> loadMoreHistoryAsync() async {
    if (_disposed) return const [];
    if (isPaginatingHistory || historyPagination.value.isLoading) {
      return const [];
    }
    if (_nextHistoryPageRange() == null) {
      _publishHistoryPagination(isLoading: false);
      return const [];
    }

    final generation = _historyGeneration;
    isPaginatingHistory = true;
    _publishHistoryPagination(isLoading: true);

    try {
      // 让出当前事件循环/帧，避免在触发加载的滚动/手势帧同步执行重活。
      await Future<void>.delayed(Duration.zero);
      if (_disposed || generation != _historyGeneration) return const [];

      // 重新计算范围，兼容让出期间同会话追加了新消息。
      final range = _nextHistoryPageRange();
      if (range == null) return const [];
      final slice = _allSessionMessages.sublist(
        range.from,
        range.from + range.count,
      );
      final older = await _buildAgentMessagesAsync(slice, generation);
      if (older == null || _disposed || generation != _historyGeneration) {
        return const [];
      }

      // 保持 isPaginatingHistory=true 贯穿 _prependMessages 的通知派发，
      // 让消息监听方跳过自动滚底；完成后再在 finally 复位。
      _prependMessages(older);
      _loadedMessageCount += older.length;
      appLog.info(
        'AgentService: 异步加载更早历史 ${older.length} 条 (累计 $_loadedMessageCount)',
      );
      return older;
    } catch (e) {
      if (!_disposed) {
        appLog.warning('AgentService: 异步加载更早历史失败 - $e');
      }
      return const [];
    } finally {
      // 仅当仍是同一会话世代时复位状态；过期加载的 loading 已由会话重载复位，
      // 不能覆盖新会话可能正在进行的另一轮加载。
      if (!_disposed && generation == _historyGeneration) {
        isPaginatingHistory = false;
        _publishHistoryPagination(isLoading: false);
      }
    }
  }


  /// 解析持久化的工具参数 JSON（失败返回 null，不抛）
  static Map<String, dynamic>? _decodeArgs(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final v = jsonDecode(raw);
      if (v is Map) {
        return v.map((k, val) => MapEntry(k.toString(), val));
      }
    } catch (_) {
      // 忽略：旧数据或异常格式
    }
    return null;
  }

  /// 工具类型枚举名 → AgentToolType
  static AgentToolType? _toolTypeFromName(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final t in AgentToolType.values) {
      if (t.name == name) return t;
    }
    return null;
  }

  /// 工具状态枚举名 → AgentToolStatus
  static AgentToolStatus? _toolStatusFromName(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final s in AgentToolStatus.values) {
      if (s.name == name) return s;
    }
    return null;
  }


  /// 一次性补全：不进对话历史、不挂工具、不触发 A2UI。
  ///
  /// 给「AI 写用户脚本 / 总结页面」这类旁路功能用。模型未配置或调用失败
  /// 时返回 null，由调用方展示提示。
  Future<String?> completeOnce(
    String prompt, {
    String? system,
  }) =>
      completeChat(
        turns: [(fromUser: true, text: prompt)],
        system: system,
      );

  /// 多轮旁路对话：同样不进入主对话历史、不挂工具。
  ///
  /// 用于「页面问答」：system 里带网页正文，turns 是用户/助手往返。
  Future<String?> completeChat({
    required List<({bool fromUser, String text})> turns,
    String? system,
  }) async {
    if (turns.isEmpty) return null;
    if (!_initialized) {
      final ok = await initialize();
      if (!ok) return null;
    }
    final configured = _model;
    if (configured == null || !configured.isConfigured) return null;
    http.Client? client;
    try {
      if (configured.provider == AgentLlmProvider.openai) {
        client = await buildAgentHttpClient();
      }
      final plugin = _buildPlugin(configured, httpClient: client);
      final ai = Genkit(plugins: [plugin]);
      final response = await ai.generate(
        model: _getModelRef(configured),
        system: system,
        messages: [
          for (final turn in turns)
            Message(
              role: turn.fromUser ? Role.user : Role.model,
              content: [TextPart(text: turn.text)],
            ),
        ],
      );
      final text = response.text.trim();
      return text.isEmpty ? null : text;
    } catch (error) {
      appLog.warning('AgentService: 旁路对话失败 - $error');
      return null;
    } finally {
      client?.close();
    }
  }


  /// 重新加载配置并初始化（保存新配置后调用）
  ///
  /// 带重入保护：重配过程中再次请求重配只置 pending，结束后自动补跑，
  /// 避免并发初始化互相覆盖 `_ai`。
  Future<bool> reconfigure() async {
    if (_reconfiguring) {
      _pendingModelReconfigure = true;
      return _initialized;
    }
    _reconfiguring = true;
    var result = _initialized;
    try {
      _initialized = false;
      _ai = null;
      _disposeAgentHttpClient();
      result = await initialize();
    } finally {
      _reconfiguring = false;
      if (_pendingModelReconfigure) {
        _pendingModelReconfigure = false;
        unawaited(reconfigure());
      }
    }
    return result;
  }


  /// 创建新会话
  Future<AgentSession> newSession() async {
    final store = _sessionStore;
    if (store == null) return AgentSession(id: '');
    final workspaceId = workspaceService.workspaceId;
    final session = await store.createSession(title: '新对话');
    await store.writeMeta('session_workspace:${session.id}', workspaceId);
    _switchToSession(session);
    return session;
  }

  /// 切换会话
  Future<void> switchSession(String id) async {
    final store = _sessionStore;
    if (store == null) return;
    await store.selectSession(id);
    final session = store.current;
    if (session != null) {
      _switchToSession(session);
    }
  }

  /// 删除会话
  Future<void> deleteSession(String id) async {
    final store = _sessionStore;
    if (store == null) return;
    await store.deleteSession(id);
    await store.writeMeta(_sessionTokensMetaKey(id), null);
    // 重新加载当前会话
    final session = store.current;
    if (session != null) {
      _switchToSession(session);
    } else {
      await newSession();
    }
  }


  /// 清空当前会话
  Future<void> clearCurrentSession() async {
    final store = _sessionStore;
    final session = store?.current;
    if (session == null) return;
    session.messages.clear();
    session.title = '新对话';
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    await store!.updateCurrent(session);
    await store.writeMeta(_sessionTokensMetaKey(session.id), null);
    await store.writeSummary(session.id, null);
    _sessionSummary = '';
    _summaryPersisted = '';
    _lastSummaryShape = '';
    _setSessionTokens(AgentSessionTokenStats.empty);
    _tokensSessionId = session.id;
    _switchToSession(session);
  }

  /// 旁路会话（网页问答）：恢复历史到 UI 和模型上下文。
  ///
  /// 工具消息只用于 UI 展示，不注入模型上下文（与主助手恢复逻辑一致）。
  void restoreConversation(List<AgentMessage> restored) {
    if (_disposed) return;
    _messages = [
      Message(
        role: Role.system,
        content: [TextPart(text: _systemPrompt)],
      ),
    ];
    for (final message in restored) {
      if (message.isToolResult || message.text.trim().isEmpty) continue;
      _messages.add(Message(
        role: message.isUser ? Role.user : Role.model,
        content: [TextPart(text: message.text)],
      ));
    }
    _allSessionMessages = [];
    _loadedMessageCount = 0;
    _historyGeneration++;
    isPaginatingHistory = false;
    _lastTurnToolNames = const <String>[];
    _sessionSummary = '';
    _summaryPersisted = '';
    _lastSummaryShape = '';
    messages.value = List<AgentMessage>.of(restored);
    _publishHistoryPagination(isLoading: false);
  }

  /// 旁路会话（网页问答）：清空 UI 与模型上下文。
  void clearConversation() {
    if (_disposed) return;
    _messages = [
      Message(
        role: Role.system,
        content: [TextPart(text: _systemPrompt)],
      ),
    ];
    _allSessionMessages = [];
    _loadedMessageCount = 0;
    _historyGeneration++;
    isPaginatingHistory = false;
    _lastTurnToolNames = const <String>[];
    _sessionSummary = '';
    _summaryPersisted = '';
    _lastSummaryShape = '';
    messages.value = const <AgentMessage>[];
    _publishHistoryPagination(isLoading: false);
  }


  /// 测试接缝：替换 MCP 客户端（注入 MockClient）
  @visibleForTesting
  McpClient Function(McpServerConfig server)? debugMcpClientFactory;

  /// 测试接缝：同步 MCP 工具并注册到目录
  @visibleForTesting
  Future<void> debugSyncMcpTools(McpServerStore store) async {
    _mcpStore = store;
    await _disposeMcpClients();
    await _syncMcpTools();
  }

  /// 测试接缝：直接调用 MCP 工具
  @visibleForTesting
  Future<String> debugCallMcpTool(
    AgentToolSpec spec,
    Map<String, dynamic> arguments,
  ) {
    return _callMcpTool(spec, arguments);
  }




  /// 处理用户确认结果（UI 调用）
  /// [msgId] 确认消息 id，[choice] 用户选择：
  /// - 多选一：所选选项字符串
  /// - 二选一：'确认' 或 '取消'
  /// - 空字符串视为取消
  void resolveConfirmation(String msgId, String choice) {
    if (_disposed) return;
    final paused = _modelConfirmationPause;
    if (paused != null && paused.message.id == msgId) {
      _modelConfirmationPause = null;
      final confirmed = _isPositiveConfirmationChoice(choice);
      if (confirmed) {
        _grantApprovalsForModelPause(paused);
      } else {
        _approvalLedger.clearForContext(
          sessionId: paused.sessionId,
          turnId: paused.turnId ?? '',
        );
      }
      _clearPendingConfirmation(msgId);
      AgentNotificationService.instance.onConfirmResolved();
      final responseText = _applyConfirmationChoice(
        paused.message,
        choice,
        paused.message.confirmOptions,
        paused.message.confirmMultiSelect,
      );
      unawaited(_resumeAfterModelConfirmation(
        paused,
        responseText,
        confirmed: confirmed,
      ));
      return;
    }

    final completer = _pendingConfirmations[msgId];
    if (completer != null && !completer.isCompleted) {
      completer.complete(choice);
    }
  }




  /// 回灌模型的工具结果字符上限（默认）
  static const int _maxToolResultChars = 32000;


  /// 测试接缝：按工具名执行与 [_runAction] 相同的回灌截断逻辑。
  @visibleForTesting
  String debugTruncateToolResult(String text, {String? toolName}) {
    return _truncateToolResult(
      text,
      spec: toolName == null ? null : AgentToolCatalog.byName(toolName),
    );
  }


  /// 测试接缝：验证模型参数归一化（字符串数字 / JSON 字符串等）。
  @visibleForTesting
  Map<String, dynamic> debugNormalizeParams(
    Map<String, dynamic> params,
    AgentToolSpec? spec,
  ) =>
      _normalizeParams(params, spec);


  /// 当前流式消息的原始文本缓冲（用于内联 think 标签的跨 chunk 解析）
  String _streamRaw = '';






  /// 构建 13 个工具对应的 AiAction（供 AiActionProvider 原生工具调用）
  /// handler 复用内部工具实现，返回 ActionResult
  /// 构建工具对应的 AiAction（供 AiActionProvider 原生工具调用）
  ///
  /// 描述/参数均取自协议注册表 [AgentToolSpec]（单一来源）。以下工具不注册为
  /// AiAction：`loadProtocol`（元能力，_defineTools 直接读注册表）、
  /// `confirmAction`（由 _confirmAction 内部处理）。下载工具保留专用 handler
  /// （需要进度回调与异步终态续接）。
  List<AiAction> buildActions() {
    final actions = <AiAction>[];
    for (final spec in AgentToolCatalog.enabled) {
      if (spec.meta || spec.name == confirmToolName) continue;
      if (spec.mcp) {
        actions.add(_buildMcpAction(spec));
        continue;
      }
      actions.add(spec.name == downloadToolName
          ? _buildDownloadAction(spec)
          : _buildStandardAction(spec));
    }
    // 模块化工具（热插拔）：协议注册表未声明的自定义工具
    actions.addAll(_extraActions());
    return actions;
  }









  // ---------------------------------------------------------------------------
  // AI 文件工作区工具
  // ---------------------------------------------------------------------------

  /// 开启/关闭 AI 文件访问（设置页调用）。
  Future<void> setFileAccessEnabled(bool enabled) async {
    if (_disposed) return;
    _setFileAccessEnabled(enabled);
    await AgentFileSettings.saveEnabled(enabled);
    if (!_disposed && enabled && _sessionStore?.current != null) {
      await _loadSessionWorkspace();
    }
  }

  /// 切换当前会话使用的工作区（生成中不允许切）。
  Future<bool> setWorkspaceForCurrentSession(String workspaceId) async {
    if (_busy) return false;
    final session = _sessionStore?.current;
    if (session == null) return false;
    final info = await workspaceService.selectWorkspace(workspaceId);
    if (info.isExternal &&
        (info.uri == null || !await SafWorkspaceFs.hasPermission(info.uri!))) {
      throw const AgentWorkspaceException('外部工作区授权已失效，请重新选择目录');
    }
    _setCurrentWorkspace(info);
    await _sessionStore?.writeMeta(
      'session_workspace:${session.id}',
      info.id,
    );
    return true;
  }

  /// Removes a workspace and rebinds the current session when it pointed at it.
  ///
  /// Returns false while a turn is generating (same guard as switching). The
  /// workspace service keeps at least the default workspace, so the session is
  /// rebound to the service's new current workspace (normally `default`).
  Future<bool> removeWorkspaceForCurrentSession(String workspaceId) async {
    if (_busy) return false;
    final session = _sessionStore?.current;
    await workspaceService.removeWorkspace(workspaceId);
    final info = await workspaceService.currentWorkspace();
    _setCurrentWorkspace(info);
    if (session != null) {
      final key = 'session_workspace:${session.id}';
      final bound = await _sessionStore?.readMeta(key);
      if (bound == workspaceId) {
        await _sessionStore?.writeMeta(key, info.id);
      }
    }
    return true;
  }




  /// 停止当前生成（对话流 + 工具调用）
  /// 由输入栏停止按钮 / AiChatWidget 停止按钮回调调用
  void stopGenerating() {
    if (_disposed) return;
    // 模型回合暂停等待确认时没有活跃的模型流：直接结束本轮，避免用户
    // 点了停止还要先处理确认框。
    final paused = _modelConfirmationPause;
    if (paused != null) {
      _modelConfirmationPause = null;
      _pendingConfirmations.remove(paused.message.id);
      _cancelPendingConfirmations();
      _clearPendingConfirmation(paused.message.id);
      AgentNotificationService.instance.onConfirmResolved();
      _updateToolMessage(
        paused.message,
        status: AgentToolStatus.error,
        detail: '已停止',
      );
      paused.trace.cancelled = true;
      paused.trace.finishedAt = DateTime.now();
      _lastTurnTrace = paused.trace;
      _logAi('⏱ 回合结束（确认等待中停止）', data: paused.trace.toJson());
      _persistTurnTrace(paused.trace);
      _activeStreamMsg = null;
      _setBusy(false);
      _approvalLedger.clear();
      final needsReconfigure = _pendingModelReconfigure;
      _pendingModelReconfigure = false;
      _currentTurnId = null;
      _cancelRequested = false;
      if (needsReconfigure) unawaited(reconfigure());
      unawaited(_finalizeSessionTokens());
      appLog.info('AgentService: 确认等待中停止生成');
      return;
    }

    _cancelRequested = true;
    _approvalLedger.clear();
    // 工具级确认（文件/Cookie 等 _requestUserConfirmation）正在等待时必须
    // 以“取消”完成，否则工具调用会永久挂起、无法结束本轮。
    _cancelPendingConfirmations();
    // 中断正在执行的下载工具
    final download = _currentDownloadStatus;
    if (download != null && download.isActive) {
      appLog.info('AgentService: 停止下载 - ${download.fileName}');
      final service = ModuleManager.instance.get<IDownloadService>();
      final id = download.id;
      if (service != null && id != null) {
        service.cancel(id);
      }
    }
    appLog.info('AgentService: 请求停止生成');
  }

  /// 自研 Agent Loop 的最大模型步数（一步 = 一次模型调用 + 工具执行）
  static const int _maxAgentSteps = 10;

  /// 测试接缝：提示字符统计
  @visibleForTesting
  int debugMessageChars(List<Message> messages) => _messageChars(messages);

  /// 测试接缝：替换 Genkit 实例（用 defineModel 注入假模型）
  @visibleForTesting
  Genkit? debugAiOverride;

  /// 测试接缝：替换一次模型调用（不触碰真实 Genkit/网络）
  @visibleForTesting
  Future<GenerateResult<dynamic>?> Function(
    List<Message> messages,
    List<String> toolNames,
    AgentTurnTrace trace,
  )? debugGenerateStepOverride;

  /// 测试接缝：替换工具执行
  @visibleForTesting
  Future<List<ToolResponsePart>> Function(List<ToolRequestPart> requests)?
      debugExecuteToolsOverride;

  /// 实验性只读 Shadow Runtime。
  ///
  /// 仅在 `--dart-define=GSTORE_GENKIT_READ_ONLY_SHADOW=true` 时启用，
  /// 且不进入正常聊天路径；用于对比 defineCustomAgent 与现有 loop。
  @visibleForTesting
  Future<ShadowAgentResult?> debugRunReadOnlyShadow(String text) async {
    if (!genkitReadOnlyShadowEnabled || !_initialized) return null;
    final configured = _model;
    if (configured == null || !configured.isConfigured) return null;

    http.Client? shadowHttpClient;
    try {
      if (configured.provider == AgentLlmProvider.openai) {
        shadowHttpClient = await buildAgentHttpClient();
      }
      final plugin = _buildPlugin(configured, httpClient: shadowHttpClient);
      final ai = Genkit(plugins: [plugin, SkillsPlugin()]);
      final skillDir = await _skillStore.ensureExtracted();
      final runtime = GenkitReadOnlyShadowRuntime.create(
        ai: ai,
        model: _getModelRef(configured),
        systemPrompt: AgentPrompt.build(
          PlatformArch.platformDescription,
          toolNames: genkitReadOnlyShadowTools,
        ),
        executeTool: _executeTool,
        skillDirectory: skillDir.path,
      );
      return runtime.run(text);
    } finally {
      shadowHttpClient?.close();
    }
  }

  /// 同一只读请求分别运行现有 Loop 与 defineCustomAgent，供诊断页对比。
  Future<({ShadowAgentResult legacy, ShadowAgentResult shadow})?>
      debugRunReadOnlyComparison(String text) async {
    if (!genkitReadOnlyShadowEnabled || !_initialized) return null;
    final configured = _model;
    if (configured == null || !configured.isConfigured) return null;

    http.Client? shadowHttpClient;
    try {
      if (configured.provider == AgentLlmProvider.openai) {
        shadowHttpClient = await buildAgentHttpClient();
      }
      final plugin = _buildPlugin(configured, httpClient: shadowHttpClient);
      final ai = Genkit(plugins: [plugin, SkillsPlugin()]);
      final skillDir = await _skillStore.ensureExtracted();
      final runtime = GenkitReadOnlyShadowRuntime.create(
        ai: ai,
        model: _getModelRef(configured),
        systemPrompt: AgentPrompt.build(
          PlatformArch.platformDescription,
          toolNames: genkitReadOnlyShadowTools,
        ),
        executeTool: _executeTool,
        skillDirectory: skillDir.path,
      );
      final legacy = await runtime.runLegacyLoop(text);
      final shadow = await runtime.run(text);
      return (legacy: legacy, shadow: shadow);
    } finally {
      shadowHttpClient?.close();
    }
  }

  /// 测试接缝：走与模型工具调用完全相同的敏感门禁 + UI 确认流程。
  @visibleForTesting
  Future<String> debugRunAction(
    String name,
    Map<String, dynamic> params,
  ) =>
      _runAction(name, params);

  /// 测试接缝：敏感工具审批台账（S1）。
  @visibleForTesting
  AgentApprovalLedger get debugApprovalLedger => _approvalLedger;

  /// 测试接缝：审批凭据绑定的当前 sessionId/turnId。
  @visibleForTesting
  String get debugApprovalSessionId => _approvalSessionId;

  @visibleForTesting
  String get debugApprovalTurnId => _approvalTurnId;

  /// 测试接缝：当前待确认请求数量。
  @visibleForTesting
  int get debugPendingConfirmationCount => _pendingConfirmations.length;

  /// 测试接缝：当前下载进度订阅数量。
  @visibleForTesting
  int get debugDownloadWatchSubCount => _downloadWatchSubs.length;

  /// 测试接缝：直接跑自定义 loop（不依赖 UI 初始化）
  @visibleForTesting
  Future<GenerateResult<dynamic>?> debugRunAgentLoop({
    required List<Message> initialMessages,
    required List<String> toolNames,
    required AgentTurnTrace trace,
  }) {
    debugLastModelConfirmationResponse = null;
    return _runAgentLoop(
      model: modelRef<dynamic>('debug/agent-model'),
      initialMessages: initialMessages,
      toolNames: toolNames,
      trace: trace,
    );
  }








  /// 发送用户消息并获取回复（流式输出）
  Future<void> chat(
    String userText, {
    String? displayText,
    bool addUserMessage = true,
  }) async {
    if (!_initialized) {
      final ok = await initialize();
      if (!ok) {
        _addAssistantMessage('请先在设置中配置 LLM 模型（我的 → AI 助手 → 设置）。',
            isToolResult: true);
        return;
      }
    }

    if (_busy) return;
    _setBusy(true);
    _approvalLedger.clear();

    // 开启新回合（该轮的用户/助手/工具消息共享 turnId）
    _currentTurnId = 'turn-${DateTime.now().millisecondsSinceEpoch}';
    _turnSessionId = _sessionStore?.current?.id;

    if (addUserMessage) _addUserMessage(displayText ?? userText);

    AgentTurnTrace? traceRef;
    try {
      _lastTurnQuery = userText;
      _turnMemoryText = ephemeral
          ? null
          : await _memoryStore?.renderForPromptAsync(query: userText);
      final restricted = _toolAllowlist;
      final selection = restricted == null
          ? AgentToolSelector.select(
              userText: userText,
              recentTexts: _recentSelectionTexts(),
              all: _selectableToolSpecs(),
            )
          : null;
      // 动态模块工具（perf 等）不在 AgentToolCatalog：始终附带，避免热插拔工具丢失
      // 旁路会话只允许白名单工具，不挂动态模块。
      final extraModules = <AgentToolModule>[
        if (restricted == null)
          for (final tool in _agentTools)
            if (tool.enabled && AgentToolCatalog.byName(tool.toolName) == null)
              tool,
      ];
      final extraToolLines = extraModules.isEmpty
          ? null
          : '▸ 扩展工具\n${extraModules.map((t) => '  • ${t.toolName} — ${t.toolDescription}').join('\n')}';
      // 三类信号任一命中就注入内联 A2UI：
      // 1) 文本里的界面意图；2) 本轮选中的工具会产出结构化结果；
      // 3) 上一个回合刚渲染过界面（用户大概率是在追加/修改条件）。
      final a2uiIntent = restricted != null
          ? false
          : A2uiInlineService.instance.shouldEnable(userText) ||
              A2uiInlineService.instance
                  .shouldEnableForTools(selection!.names) ||
              hasRecentA2uiSurface(messages.value);
      final selectedNames = <String>[
        if (toolsEnabled)
          if (restricted != null)
            ...restricted
          else
            for (final name in selection!.names)
              if (!a2uiIntent || name != renderA2uiToolName) name,
      ];
      final turnToolNames = <String>[
        ...selectedNames,
        for (final tool in extraModules)
          if (!selectedNames.contains(tool.toolName) &&
              !(a2uiIntent && tool.toolName == renderA2uiToolName))
            tool.toolName,
      ];
      _lastTurnToolNames = turnToolNames;
      _a2uiTurnProcessor =
          a2uiIntent ? A2uiInlineService.instance.createProcessor() : null;
      _a2uiTurnState = _a2uiTurnProcessor?.createState();
      _a2uiTurnMessage = null;
      _a2uiRawBuffer = '';
      _applyTurnSystemPrompt(
        selectedNames,
        extraToolLines: extraToolLines,
        a2uiPrompt:
            a2uiIntent ? A2uiInlineService.instance.promptSection() : null,
      );
      _logAi('◆ 工具选择', data: {
        'selected': turnToolNames.length,
        'total': AgentToolCatalog.enabled.length + extraModules.length,
        'tools': turnToolNames,
        'scores': {
          if (selection != null)
            for (final e in selection.scores.entries)
              if (e.value > 0) e.key: e.value,
        },
      });

      if (addUserMessage) {
        _messages.add(Message(
          role: Role.user,
          content: [TextPart(text: userText)],
        ));
      }

      final model = _getModelRef(_model!);
      final requestMessages = _withControlHint(_requestMessages, userText);
      final toolNames = turnToolNames;
      final trace = AgentTurnTrace(
        turnId: _currentTurnId!,
        provider: _model!.provider.name,
        model: _model!.effectiveModel,
        toolsEnabled: toolsEnabled,
        promptChars: _messageChars(requestMessages),
        messageCount: requestMessages.length,
        toolsOffered: toolNames.length,
      );
      _lastTurnTrace = trace;
      traceRef = trace;

      // 创建一条流式消息（初始为空）
      // 工具调用时会被"定稿"为独立消息并新建承接，实现分步展示
      _streamRaw = '';
      _activeStreamMsg = AgentMessage(
        isUser: false,
        text: '',
        turnId: _currentTurnId,
      );
      _addMessage(_activeStreamMsg!);

      _logAi('▶ 请求', data: {
        'turnId': _currentTurnId,
        'provider': _model!.provider.name,
        'model': _model!.effectiveModel,
        'baseUrl': _model!.effectiveBaseUrl,
        'customModel': false,
        'showReasoning': _model!.showReasoning,
        'toolsEnabled': toolsEnabled,
        'tools': toolNames,
        'maxSteps': _maxAgentSteps,
        'messages': _dumpMessagesLog(requestMessages),
      });

      final response = await _runAgentLoop(
        model: model,
        initialMessages: requestMessages,
        toolNames: toolNames,
        trace: trace,
      );

      // 模型请求 confirmAction：本轮已暂停，等待 resolveConfirmation 后续跑。
      if (_modelConfirmationPause != null) {
        _activeStreamMsg = null;
        return;
      }

      // 若已停止，不再等待最终响应
      if (_cancelRequested) {
        trace.cancelled = true;
        appLog.info('AgentService: 已停止生成，保留已输出内容');
        final msg = _activeStreamMsg;
        if (msg != null) {
          msg.text = msg.text.trim().isEmpty ? '（已停止生成）' : msg.text.trim();
          msg.reasoningDone = true;
          _notifyMessages();
          _persistStreamMessage(msg);
        }
        _persistA2uiTurnMessage();
        _activeStreamMsg = null;
        return;
      }

      if (response == null) {
        throw StateError('模型未返回响应（可能已取消）');
      }

      trace.finishReason = response.finishReason.value;
      if (response.finishReason == FinishReason.failed ||
          response.finishReason == FinishReason.blocked) {
        throw StateError(
          '模型生成失败（${response.finishReason.value}）'
          '${response.finishMessage == null ? '' : '：${response.finishMessage}'}',
        );
      }
      _messages = List.of(response.messages);
      // [UI hint] 是本轮临时注入，不进入下一轮历史（避免系统消息堆积）
      _stripTransientHints(_messages);
      // 补取思考内容（OpenAI 兼容端点的 reasoning_content 只在最终响应里）
      _backfillReasoning(response);

      // 最终文本兜底
      final msg = _activeStreamMsg;
      if (msg != null) {
        if (msg.text.trim().isEmpty &&
            msg.reasoning.isEmpty &&
            (msg.a2uiMessages?.isEmpty ?? true)) {
          // 既无正文、思考也无 A2UI 的残留空消息：移除，不展示
          _removeMessage(msg);
        } else {
          msg.text = msg.text.trim();
          msg.reasoningDone = true;
          _notifyMessages();
          // 持久化助手消息
          _persistStreamMessage(msg);
          _persistA2uiTurnMessage();
        }
      }
      _logAi('■ 响应', data: {
        'turnId': _currentTurnId,
        'textLen': msg?.text.length ?? 0,
        'reasoningLen': msg?.reasoning.length ?? 0,
        'text': _briefLog(msg?.text, max: 1500),
        'reasoning': _briefLog(msg?.reasoning, max: 1500),
        'rawProbe': _probeRawReasoning(response),
      });
      _activeStreamMsg = null;
    } catch (e) {
      traceRef?.error = _friendlyError(e);
      appLog.error('AgentService: 生成失败 - $e');
      _logAi('✗ 生成失败', data: {'error': e.toString()});
      // 定稿残留的"思考中"流式消息：接口中断/失败时，_activeStreamMsg 还停在
      // reasoningDone=false（UI 思考块会一直转圈"思考中…"）。这里收尾：
      // - 有内容（思考或正文）→ 标记 reasoningDone=true 定稿展示；
      // - 空消息 → 直接移除，不留空白气泡。
      final pending = _activeStreamMsg;
      if (pending != null) {
        pending.reasoningDone = true;
        if (pending.text.trim().isEmpty && pending.reasoning.isEmpty) {
          _removeMessage(pending);
        } else {
          _notifyMessages();
        }
      }
      _persistA2uiTurnMessage();
      _activeStreamMsg = null;
      // 错误提示独立展示（独立 turnId，不与失败的流式消息同回合；纯文本非工具）。
      // 用户可见文案保持简短，详细异常（含 GenkitException 上下文）已入 appLog。
      _addAssistantMessage('抱歉，请求失败：${_friendlyError(e)}',
          turnId: 'err-${DateTime.now().millisecondsSinceEpoch}');
    } finally {
      if (_modelConfirmationPause == null) {
        if (traceRef != null) {
          traceRef.finishedAt = DateTime.now();
          _lastTurnTrace = traceRef;
          _logAi('⏱ 回合结束', data: traceRef.toJson());
          _persistTurnTrace(traceRef);
        }
        _activeStreamMsg = null;
        _resetA2uiTurnState();
        _setBusy(false);
        _approvalLedger.clear();
        final needsReconfigure = _pendingModelReconfigure;
        _pendingModelReconfigure = false;
        _currentTurnId = null;
        _cancelRequested = false;
        if (needsReconfigure) unawaited(reconfigure());
        unawaited(_finalizeSessionTokens());
      } else {
        _activeStreamMsg = null;
        _cancelRequested = false;
      }
    }
  }




  @visibleForTesting
  bool debugIsTransientStreamFailure(String? message) =>
      _isTransientStreamFailure(message);

  @visibleForTesting
  String debugFriendlyError(Object error) => _friendlyError(error);


  /// 已安装应用查询
  Future<String> _installedApps(
      String action, String keyword, String packageName) async {
    try {
      switch (action) {
        case 'list':
          // 全量返回：列表类数据只给前 N 条会让模型基于残缺数据回答，
          // 该工具在协议里声明了 maxResultChars: 0（回灌模型不截断）。
          final apps = await InstalledApps.getInstalledApps();
          if (apps.isEmpty) return '未获取到已安装应用';
          final matched = keyword.isEmpty
              ? apps
              : apps
                  .where((a) =>
                      a.name.toLowerCase().contains(keyword.toLowerCase()) ||
                      a.packageName
                          .toLowerCase()
                          .contains(keyword.toLowerCase()))
                  .toList();
          if (matched.isEmpty) return '未找到包含"$keyword"的应用';
          final lines =
              matched.map((a) => '• ${a.name} (${a.packageName})').toList();
          final header = keyword.isEmpty
              ? '已安装应用共 ${matched.length} 个（完整列表）：'
              : '找到 ${matched.length} 个包含"$keyword"的应用（完整列表）：';
          return '$header\n${lines.join('\n')}';

        case 'check':
          if (packageName.isEmpty) return '检查需要 packageName';
          final isInstalled = await InstalledApps.isAppInstalled(packageName);
          return (isInstalled == true)
              ? '$packageName 已安装'
              : '$packageName 未安装';

        case 'uninstall':
        case 'clearData':
        case 'clearCache':
        case 'forceStop':
          if (packageName.isEmpty) return '$action 需要 packageName';
          return _manageInstalledPackage(action, packageName);

        default:
          return '未知操作: $action（支持 list/check/uninstall/clearData/clearCache/forceStop）';
      }
    } catch (e) {
      return '已安装应用操作失败: $e';
    }
  }

  /// 释放资源（模块下线时由 AgentToolsModule 调用；替代原 GetX onClose）
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    // A6.1：先完成等待中的工具确认，避免调用方永久挂起；后续写入由
    // _disposed 守卫拦截，不再触碰已 dispose 的 ValueNotifier。
    _cancelPendingConfirmations();
    _modelConfirmationPause = null;
    _approvalLedger.clear();

    // A6.1：取消下载进度订阅，避免 dispose 后继续回调/写通知器。
    final downloadSubs = _downloadWatchSubs.values.toList();
    _downloadWatchSubs.clear();
    for (final sub in downloadSubs) {
      try {
        unawaited(sub.cancel().then<void>((_) {}, onError: (Object _) {}));
      } catch (_) {
        // 忽略取消订阅异常（dispose 必须幂等、不抛出）
      }
    }
    _currentDownloadStatus = null;

    _ai = null;
    _disposeAgentHttpClient();
    unawaited(_disposeMcpClients());
    // 旁路会话不注册 MCP；不能顺手把主助手注册的工具删掉。
    if (!ephemeral) {
      for (final spec in AgentToolCatalog.all) {
        if (spec.mcp) AgentToolCatalog.unregister(spec.name);
      }
    }
    _store?.removeListener(_onModelStoreChanged);
    _modelStoreListenerAttached = false;
    _messages = [];
    _historyGeneration++;
    messages.dispose();
    busy.dispose();
    sessionTokens.dispose();
    fileAccessEnabled.dispose();
    currentWorkspace.dispose();
    historyPagination.dispose();
  }

}
