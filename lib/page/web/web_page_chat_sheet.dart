import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/agent/agent_prompt.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/webview/web_page_chat_store.dart';
import 'package:gstore/core/webview/webview_session_service.dart';
import 'package:gstore/page/agent/chat_list_view.dart';
import 'package:gstore/page/agent/widgets/agent_capsule_input.dart';

/// 在浏览器页面上弹出一个底部 sheet，进行「页面问答」。
///
/// 不跳转独立页面：WebView 留在下方，sheet 里复用 AI 助手的消息列表与
/// 输入胶囊；工具调用过程会实时显示在 sheet 的消息流里。
Future<void> showWebPageChatSheet(
  BuildContext context, {
  required String text,
  String title = '',
  String url = '',
  int sessionId = 0,
  Future<String> Function(Map<String, dynamic> params)? pageToolHandler,
  ValueListenable<({String url, String title})>? pageMeta,
}) {
  return AppSheet.showCustom<void>(
    context: context,
    // 完全透明：操作页面时收起成悬浮球，webview 要能完整看见。
    barrierColor: Colors.transparent,
    // 收起成球时不能误点遮罩/下滑把 sheet 关掉（会中断进行中的请求）。
    isDismissible: false,
    enableDrag: false,
    builder: (sheetContext) => WebPageChatSheet(
      text: text,
      title: title,
      url: url,
      sessionId: sessionId,
      pageToolHandler: pageToolHandler,
      pageMeta: pageMeta,
    ),
  );
}

/// 页面问答 sheet 内容。
///
/// 后端是临时 [AgentService]（不进入主助手会话），只下发
/// WebView / HTTP 调试 / 联网检索工具，系统提示词携带网页正文。
class WebPageChatSheet extends StatefulWidget {
  const WebPageChatSheet({
    super.key,
    required this.text,
    this.title = '',
    this.url = '',
    this.sessionId = 0,
    this.pageToolHandler,
    this.pageMeta,
  });

  final String text;
  final String title;
  final String url;

  /// 绑定的标签页 id；0 表示不持久化。
  final int sessionId;

  /// 直接操作当前浏览器 WebView 的 webView 工具入口。
  ///
  /// 为空时（如阅读模式）退回后台无头 WebView。
  final Future<String> Function(Map<String, dynamic> params)? pageToolHandler;

  /// 当前标签页的实时 URL/标题（AI 跳转页面时更新 header）。
  final ValueListenable<({String url, String title})>? pageMeta;

  @override
  State<WebPageChatSheet> createState() => _WebPageChatSheetState();
}

class _WebPageChatSheetState extends State<WebPageChatSheet> {
  static const String _summaryPrompt = '请用中文总结这个页面的要点，分 3-6 条。';
  static const String _summaryDisplay = '总结这个页面';

  /// 网页问答可用的工具：只保留 WebView / HTTP 调试 / 联网检索。
  static const Set<String> _pageTools = {
    AgentService.webSearchToolName,
    AgentService.webFetchToolName,
    AgentService.httpRequestToolName,
    AgentService.webViewToolName,
    AgentService.requestDebugToolName,
    AgentService.loadProtocolToolName,
  };

  late final AgentService _service;

  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();

  Timer? _saveTimer;
  Timer? _expandTimer;
  bool _ready = false;
  bool _initializing = true;
  bool _initialized = false;
  bool _summaryRequested = false;

  /// 操作当前 WebView 时收起成悬浮球，让页面完整可见。
  bool _collapsed = false;

  @override
  void initState() {
    super.initState();
    _service = AgentService(
      ephemeral: true,
      systemPromptOverride: AgentPrompt.buildForPage(
        PlatformArch.platformDescription,
        title: widget.title.isEmpty ? '未命名页面' : widget.title,
        url: widget.url,
        pageText: widget.text,
        toolNames: _pageTools,
      ),
      toolAllowlist: _pageTools,
      webViewToolHandler: _runWebViewTool,
    );
    _service.busy.addListener(_onBusyChanged);
    _service.messages.addListener(_onMessagesChanged);
    widget.pageMeta?.addListener(_onPageMetaChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_start());
    });
  }

  void _onPageMetaChanged() {
    if (mounted) setState(() {});
  }

  /// webView 工具入口：交互类动作先把 sheet 收成悬浮球，结束再展开。
  Future<String> _runWebViewTool(Map<String, dynamic> params) async {
    final action = params['action']?.toString() ?? '';
    final pageHandler = widget.pageToolHandler;
    final interactive = pageHandler != null &&
        const {'open', 'click', 'type', 'scroll', 'eval'}.contains(action);
    if (interactive) {
      _expandTimer?.cancel();
      _focus.unfocus();
      if (mounted) setState(() => _collapsed = true);
      // 等 sheet 收起一帧，用户能看到页面开始变化。
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    try {
      if (pageHandler != null) return await pageHandler(params);
      return await WebViewSessionService.instance.handle(params);
    } finally {
      if (interactive && mounted) _scheduleExpand();
    }
  }

  /// 连续工具调用时不要把 sheet 抖来抖去：等 700ms 没有新操作再展开。
  void _scheduleExpand() {
    _expandTimer?.cancel();
    _expandTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _collapsed = false);
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _expandTimer?.cancel();
    _service.messages.removeListener(_onMessagesChanged);
    _service.busy.removeListener(_onBusyChanged);
    widget.pageMeta?.removeListener(_onPageMetaChanged);
    if (_service.busy.value) _service.stopGenerating();
    // 先把最后一帧落盘，再释放服务（服务会 dispose 消息通知器）。
    _persist();
    _service.dispose();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    var restored = <AgentMessage>[];
    if (widget.sessionId > 0) {
      final saved = await WebPageChatStore.instance.load(widget.sessionId);
      if (!mounted) return;
      if (saved != null && saved.messages.isNotEmpty) {
        // 会话绑定的是标签页，不是单个网址：AI 在当前窗口里跳转页面后，
        // 再次打开仍然接着聊。
        restored = [for (final m in saved.messages) _fromStore(m)];
      }
    }

    final ok = await _service.initialize();
    if (!mounted) return;
    setState(() {
      _ready = true;
      _initializing = false;
      _initialized = ok;
    });
    if (restored.isNotEmpty) {
      _service.restoreConversation(restored);
      _scrollToBottom();
      // 上次提问在收起 sheet / 退出应用时被打断：恢复后自动补跑这一轮，
      // 不再追加用户气泡（恢复出来的消息里已经有）。
      final last = restored.last;
      if (ok && last.isUser && !last.isToolResult) {
        final prompt =
            last.text == _summaryDisplay ? _summaryPrompt : last.text;
        await _service.chat(prompt, addUserMessage: false);
        _scrollToBottom();
      }
      return;
    }
    if (ok) await _askSummary();
  }

  Future<void> _openSettings() async {
    await appRouter.push(AppRoute.agentSettings);
    if (!mounted) return;
    setState(() {
      _initializing = true;
      _initialized = false;
    });
    final ok = await _service.initialize();
    if (!mounted) return;
    setState(() {
      _initializing = false;
      _initialized = ok;
    });
    if (ok && _service.messages.value.isEmpty) {
      await _askSummary();
    }
  }

  Future<void> _askSummary() async {
    if (_summaryRequested || !_initialized) return;
    _summaryRequested = true;
    await _service.chat(
      _summaryPrompt,
      displayText: _summaryDisplay,
    );
    _scrollToBottom();
  }

  void _send(String raw) {
    final text = raw.trim();
    if (text.isEmpty || !_initialized) return;
    if (_service.busy.value) return;
    _service.chat(text);
    _scrollToBottom();
  }

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _send(text);
  }

  void _restart() {
    if (_service.busy.value) return;
    unawaited(WebPageChatStore.instance.remove(widget.sessionId));
    _service.clearConversation();
    _summaryRequested = false;
    unawaited(_askSummary());
  }

  void _onBusyChanged() {
    if (!mounted) return;
    setState(() {});
    if (!_service.busy.value) {
      _expandTimer?.cancel();
      if (_collapsed) setState(() => _collapsed = false);
      _persist();
      _scrollToBottom();
    }
  }

  void _onMessagesChanged() {
    if (!mounted) return;
    _schedulePersist();
    if (!_scroll.hasClients || _scroll.offset < 120) {
      _scrollToBottom();
    }
  }

  void _schedulePersist() {
    if (widget.sessionId <= 0) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _persist);
  }

  /// 落盘当前对话；生成中跳过最后一条流式消息，避免恢复出半截回复。
  void _persist() {
    if (widget.sessionId <= 0) return;
    var messages = _service.messages.value;
    if (_service.busy.value && messages.isNotEmpty) {
      final last = messages.last;
      if (!last.isUser && !last.isToolResult) {
        messages = messages.sublist(0, messages.length - 1);
      }
    }
    if (messages.isEmpty) return;
    unawaited(
      WebPageChatStore.instance.save(
        widget.sessionId,
        WebPageChatSession(
          url: widget.url,
          title: widget.title,
          messages: [for (final message in messages) _toStore(message)],
        ),
      ),
    );
  }

  WebPageChatMessage _toStore(AgentMessage message) {
    return WebPageChatMessage(
      text: message.text,
      fromUser: message.isUser,
      isTool: message.isToolResult,
      toolName: message.toolName,
      toolType: message.toolType?.name,
      toolStatus: message.toolStatus?.name,
      toolDetail: message.toolDetail,
      toolResult: message.toolResult,
      toolArgs: message.toolArgs,
      reasoning: message.reasoning,
      reasoningDone: message.reasoningDone,
      timeMs: message.time.millisecondsSinceEpoch,
      turnId: message.turnId,
    );
  }

  AgentMessage _fromStore(WebPageChatMessage message) {
    return AgentMessage(
      isUser: message.fromUser,
      text: message.text,
      isToolResult: message.isTool,
      toolName: message.toolName,
      toolType: _toolTypeOf(message.toolType),
      toolStatus: _toolStatusOf(message.toolStatus),
      toolDetail: message.toolDetail,
      toolResult: message.toolResult,
      toolArgs: message.toolArgs,
      reasoning: message.reasoning,
      reasoningDone: message.reasoningDone,
      time: message.timeMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(message.timeMs)
          : null,
      turnId: message.turnId,
    );
  }

  AgentToolType? _toolTypeOf(String? name) {
    if (name == null) return null;
    for (final type in AgentToolType.values) {
      if (type.name == name) return type;
    }
    return null;
  }

  AgentToolStatus? _toolStatusOf(String? name) {
    if (name == null) return null;
    for (final status in AgentToolStatus.values) {
      if (status.name == name) return status;
    }
    return null;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      if (_scroll.offset < 24) {
        _scroll.jumpTo(0);
        return;
      }
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final sheetHeight = math.max(
      320.0,
      media.size.height * 0.52,
    );
    final meta = widget.pageMeta?.value;
    final String liveUrl =
        meta != null && meta.url.isNotEmpty ? meta.url : widget.url;
    final String liveTitle =
        meta != null && meta.title.isNotEmpty ? meta.title : widget.title;
    final host = Uri.tryParse(liveUrl)?.host ?? '';
    final busy = _service.busy.value;
    final subtitle =
        [liveTitle, host].where((value) => value.trim().isNotEmpty).join(' · ');
    final panel = AppSheetScaffold(
      title: '页面问答',
      subtitle:
          subtitle.length > 80 ? '${subtitle.substring(0, 79)}…' : subtitle,
      icon: const Icon(TablerIcons.sparkles),
      maxHeightFactor: 0.94,
      scrollable: false,
      showHandle: true,
      headerTrailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '收起为悬浮球',
            icon: const Icon(TablerIcons.chevron_down),
            onPressed: () {
              _focus.unfocus();
              setState(() => _collapsed = true);
            },
          ),
          IconButton(
            tooltip: '重新开始',
            icon: const Icon(TablerIcons.refresh),
            onPressed: _initialized && !busy ? _restart : null,
          ),
          IconButton(
            tooltip: '关闭',
            icon: const Icon(TablerIcons.x),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      content: SizedBox(
        height: sheetHeight,
        child: Column(
          children: [
            if (!_initialized) _buildStatusBanner(),
            Expanded(
              child: !_ready
                  ? const Center(child: AppLoading())
                  : AgentChatListView(
                      messages: _service.messages,
                      scrollController: _scroll,
                      isGenerating: busy,
                      hasMoreHistory: false,
                      onSendExample: _send,
                      bottomPadding: AppSpacing.sm,
                      welcome: const _PageChatWelcome(),
                    ),
            ),
            SafeArea(
              top: false,
              minimum: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: AgentCapsuleInput(
                controller: _input,
                focusNode: _focus,
                isGenerating: busy,
                enabled: _initialized && !_initializing,
                hint: _initialized ? '继续问这个页面…' : '配置模型后即可提问',
                onSend: _submit,
                onStop: _service.stopGenerating,
              ),
            ),
          ],
        ),
      ),
    );
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: _collapsed ? _buildCollapsedBall() : panel,
    );
  }

  /// 收起后的悬浮球：页面操作期间让 webview 完整可见，点一下重新展开。
  Widget _buildCollapsedBall() {
    final scheme = Theme.of(context).colorScheme;
    final busy = _service.busy.value;
    return Padding(
      padding: const EdgeInsets.only(
        right: AppSpacing.lg,
        bottom: 96,
      ),
      child: Align(
        alignment: Alignment.bottomRight,
        child: Tooltip(
          message: '展开页面问答',
          child: Material(
            color: scheme.primaryContainer,
            elevation: 6,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => setState(() => _collapsed = false),
              child: SizedBox(
                width: 62,
                height: 62,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (busy)
                      const AppLoading(size: AppLoadingSize.small)
                    else
                      Icon(
                        TablerIcons.sparkles,
                        size: 26,
                        color: scheme.onPrimaryContainer,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBanner() {
    final scheme = Theme.of(context).colorScheme;
    final text = _initializing ? '正在初始化 AI 助手…' : '请先配置 LLM 模型（API Key）';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.md,
        AppSpacing.xs,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: AppRadius.allMD,
      ),
      child: Row(
        children: [
          if (_initializing)
            const SizedBox(
              width: 16,
              height: 16,
              child: AppLoading(size: AppLoadingSize.small),
            )
          else
            Icon(
              TablerIcons.alert_triangle,
              size: AppTypography.iconMD,
              color: scheme.onPrimaryContainer,
            ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onPrimaryContainer),
            ),
          ),
          if (!_initializing)
            TextButton(
              onPressed: _openSettings,
              child: const Text('去设置'),
            ),
        ],
      ),
    );
  }
}

/// 页面问答空态（首次总结前/模型未配置时）。
class _PageChatWelcome extends StatelessWidget {
  const _PageChatWelcome();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              TablerIcons.message_chatbot,
              size: 44,
              color: scheme.primary,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('围绕这个页面提问', style: textTheme.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '可以继续追问页面内容，也可以让 AI 抓取接口或进一步查证。',
              textAlign: TextAlign.center,
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
