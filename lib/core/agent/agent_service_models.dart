// AgentService 对外数据模型（AgentAsyncTask、AgentMessage、模型确认暂停态）。
// 本文件是 agent_service.dart 的 part，与主库共享类型定义与导入。
part of 'agent_service.dart';

/// AgentService 对外数据模型（AgentAsyncTask、AgentMessage、模型确认暂停态）。
///
/// 通过 `part of` 保持在原库内导出，公开类名与行为不变。
/// Agent 会话级异步任务（下载等长任务）
///
/// 与 [AgentSession] 绑定（sessionId），完成回调只影响归属会话，
/// 防止会话切换时任务结果串扰。
class AgentAsyncTask {
  /// 任务唯一 ID
  final String id;

  /// 归属会话 ID（关键：防串扰）
  final String sessionId;

  /// 工具名（如 downloadApp）
  final String toolName;

  /// 启动时的回合 ID（绑定对话轮次）
  final String? turnId;

  /// 初始描述（如"下载 X"）
  final String detail;

  /// 是否已结束
  bool finished = false;

  /// 是否成功
  bool success = false;

  /// 终态消息（成功/失败描述）
  String message = '';

  /// 下载进度（下载工具专用，UI 进度条实时更新）
  DownloadTask? downloadStatus;

  AgentAsyncTask({
    required this.id,
    required this.sessionId,
    required this.toolName,
    this.turnId,
    required this.detail,
  });
}

/// 模型工具调用触发的确认暂停。
///
/// 与直接调用 `runTool('confirmAction')` 的阻塞式确认不同：这里保存完整
/// 工具回合上下文，用户选择后继续同一轮模型调用。
class _ModelConfirmationPause {
  _ModelConfirmationPause({
    required this.message,
    required this.requests,
    required this.conversation,
    required this.model,
    required this.toolNames,
    required this.trace,
    required this.turnId,
    required this.sessionId,
  });

  final AgentMessage message;
  final List<ToolRequestPart> requests;
  final List<Message> conversation;
  final ModelRef<dynamic> model;
  final List<String> toolNames;
  final AgentTurnTrace trace;
  final String? turnId;

  /// 暂停时所属会话 ID（用于审批凭据绑定，防止切会话后复用）。
  final String sessionId;
}

/// Agent 对话消息（UI 层模型）
/// 支持流式文本更新与工具调用状态展示
class AgentMessage {
  /// 唯一 ID（用于流式更新）
  final String id;

  final bool isUser;

  /// 文本内容（可流式追加）
  String text;

  /// 工具类型
  final AgentToolType? toolType;

  /// 工具执行状态
  AgentToolStatus? toolStatus;

  /// 工具调用参数描述（如关键词/应用名）
  String? toolDetail;

  /// 工具名（function calling 名，如 downloadApp）
  final String? toolName;

  /// 工具调用参数（结构化，供详情面板展示）
  Map<String, dynamic>? toolArgs;

  /// 工具执行结果（原始返回文本）
  String? toolResult;

  /// 工具执行耗时（毫秒）
  int? durationMs;

  /// 思考过程（reasoning / 内联 think 内容，流式累积）
  String reasoning;

  /// 思考是否已结束（用于 UI 折叠态）
  bool reasoningDone;

  /// 下载状态（下载工具使用，用于显示进度）
  DownloadTask? downloadStatus;

  final DateTime time;

  /// 是否是工具消息
  final bool isToolResult;

  /// 消息序号（用于持久化后恢复顺序，实时按创建顺序递增）
  final int seq;

  /// 回合 ID（同一轮对话共享，用于绑定工具调用记录）
  final String? turnId;

  /// 确认工具的选项列表（多选一时使用；二选一时为 null）
  /// 仅运行时使用，不持久化（恢复历史时确认已解决，无需选项）
  List<String>? confirmOptions;

  /// 是否为多选模式（勾选多个选项后统一确认）。
  /// 仅运行时使用，不持久化（恢复历史时确认已解决）。
  bool confirmMultiSelect = false;

  /// 已勾选项集合（多选模式 UI 回传选中结果后置空）。
  List<String>? confirmSelected;

  /// 阶段 B：内联 A2UI 原始消息（按到达顺序累积）。
  List<Map<String, Object?>>? a2uiMessages;

  /// 内联 A2UI 修订号（用于聊天列表缓存失效）。
  int a2uiRevision;

  /// 运行中的子 Agent 会话索引（任务下标 → 子会话 ID）。
  ///
  /// 子任务一创建会话就回填，聊天卡片无需等 `delegateTasks` 结束就能进入
  /// 对应会话；完成后同一份索引还会写进 `toolResult` 的「子 Agent 会话」块。
  Map<int, String>? subAgentSessions;

  AgentMessage({
    String? id,
    required this.isUser,
    required this.text,
    this.toolType,
    this.toolStatus,
    this.toolDetail,
    this.toolName,
    this.toolArgs,
    this.toolResult,
    this.durationMs,
    this.reasoning = '',
    this.reasoningDone = false,
    this.downloadStatus,
    this.isToolResult = false,
    DateTime? time,
    int? seq,
    this.turnId,
    this.confirmOptions,
    this.a2uiMessages,
    this.a2uiRevision = 0,
  })  : id = id ?? _generateId(),
        time = time ?? DateTime.now(),
        seq = seq ?? _seqCounter++;

  static int _idCounter = 0;
  static String _generateId() =>
      'msg-${DateTime.now().microsecondsSinceEpoch}-${_idCounter++}';

  /// 全局序号计数器（跨会话递增，保证顺序唯一）
  static int _seqCounter = 0;

  /// 从持久化的 [SessionMessage] 还原 UI 消息。
  ///
  /// 会话中心、子 Agent 会话查看与主助手恢复共用同一套映射，避免工具类型/
  /// 状态/确认选项在不同入口还原不一致。
  factory AgentMessage.fromSessionMessage(SessionMessage m) {
    if (m.isToolResult) {
      final message = AgentMessage(
        isUser: false,
        text: m.text,
        toolType: AgentService._toolTypeFromName(m.toolType),
        toolStatus: AgentService._toolStatusFromName(m.toolStatus),
        toolDetail: m.toolDetail,
        toolName: m.toolName,
        toolArgs: AgentService._decodeArgs(m.toolArgs),
        toolResult: m.toolResult,
        isToolResult: true,
        time: DateTime.fromMillisecondsSinceEpoch(m.time),
        seq: m.seq,
        turnId: m.turnId,
        confirmOptions: m.confirmOptions,
      );
      // 多选标记（运行时字段，持久化恢复后补设）
      if (m.confirmMultiSelect) {
        message.confirmMultiSelect = true;
      }
      return message;
    }
    final a2ui = A2uiInlineCodec.decode(m.toolResult);
    final message = AgentMessage(
      isUser: m.isUser,
      text: m.text,
      isToolResult: false,
      reasoning: m.reasoning ?? '',
      time: DateTime.fromMillisecondsSinceEpoch(m.time),
      seq: m.seq,
      turnId: m.turnId,
      a2uiMessages: a2ui,
      a2uiRevision: a2ui?.length ?? 0,
    );
    message.reasoningDone = true;
    return message;
  }

  /// 追加流式文本
  void appendText(String t) {
    text += t;
  }
}
