/// 可复用的 Agent 对话 Surface（消息列表 + 输入胶囊）。
///
/// 页面问答 sheet、内嵌助手、AI 助手页等宿主共用这一套 UI，
/// 只依赖 [AgentSessionController] 契约，不直接依赖 `AgentService`。
///
/// 设计约定：
/// - 消息列表复用 [AgentChatListView]（item 缓存 + 签名 diff，流式更新不整树重排）；
/// - 输入复用 [AgentCapsuleInput]（同一套磨砂胶囊/发送停止按钮）；
/// - 内部创建的 controller / focus / scroll 由本组件 dispose，
///   外部传入的一律不 dispose（所有权归宿主）；
/// - [mode] 只影响默认间距等外观，颜色/字体全部走 `Theme.of(context)` 令牌；
/// - 自动滚底逻辑参考 `WebPageChatSheet`：贴近底部时跟随，用户上滑读历史不打扰。
library;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/foundation.dart' show ValueListenable;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import 'chat_list_view.dart';
import 'widgets/agent_capsule_input.dart';

/// Surface 的宿主形态（只影响默认间距/外观，不影响行为）。
enum AgentSurfaceMode {
  /// 独立页面（AI 助手页、页面问答全屏页）：铺满可用高度，底部让出安全区。
  page,

  /// 底部弹层（页面问答 sheet）：更紧凑的左右/底部间距。
  sheet,

  /// 内嵌卡片（侧栏、卡片内的迷你助手）：最小间距，不处理安全区。
  inline,
}

/// 可复用的 Agent 对话界面。
///
/// 用法（页面问答 sheet 迁移示例）：
/// ```dart
/// AgentSurface(
///   controller: sessionController,
///   mode: AgentSurfaceMode.sheet,
///   showHeader: true,
///   header: myHeader,
///   welcome: const PageChatWelcome(),
///   inputHint: '继续问这个页面…',
///   onOpenSettings: _openSettings,
///   initialized: _initialized,
/// )
/// ```
class AgentSurface extends StatefulWidget {
  const AgentSurface({
    super.key,
    required this.controller,
    this.mode = AgentSurfaceMode.page,
    this.header,
    this.welcome,
    this.inputHint,
    this.showHeader = false,
    this.showInput = true,
    this.bottomPadding,
    this.onOpenSettings,
    this.scrollController,
    this.inputController,
    this.inputFocusNode,
    this.initialized,
    this.hasMoreHistory = false,
    this.isLoadingHistory = false,
    this.onLoadMore,
    this.uiPaused = false,
    this.uiPausedListenable,
    this.autoScroll = true,
    this.onSendExample,
  });

  /// 会话控制器（外部持有，本组件不 dispose）。
  final AgentSessionController controller;

  /// 宿主形态。
  final AgentSurfaceMode mode;

  /// 顶部自定义区域（宿主负责标题/按钮等）；[showHeader] 为 true 时渲染。
  final Widget? header;

  /// 空态视图；null 时使用 [AgentChatListView] 默认欢迎页。
  final Widget? welcome;

  /// 输入框占位文案；null 时用默认文案（未初始化时固定为配置提示）。
  final String? inputHint;

  /// 是否渲染 [header]。
  final bool showHeader;

  /// 是否渲染输入胶囊。
  final bool showInput;

  /// 消息列表底部内边距（让出输入胶囊）；null 时按 [mode] 取默认值。
  final double? bottomPadding;

  /// 未配置模型时的「去设置」入口；null 时不显示设置按钮。
  final VoidCallback? onOpenSettings;

  /// 外部滚动控制器（宿主持有，本组件不 dispose）。
  final ScrollController? scrollController;

  /// 外部输入控制器（宿主持有，本组件不 dispose）。
  final TextEditingController? inputController;

  /// 外部焦点节点（宿主持有，本组件不 dispose）。
  final FocusNode? inputFocusNode;

  /// 宿主视角的初始化状态；null 时回退 [AgentSessionController.isInitialized]。
  ///
  /// [AgentSessionController] 的初始化状态没有 notifier，初始化完成后
  /// 控制器自身不会触发重建；宿主 setState 后经这里把最新状态传下来。
  final bool? initialized;

  /// 是否还有更早历史（AI 助手页分页用）。
  final bool hasMoreHistory;

  /// 顶部历史是否正在加载（透传给消息列表顶部加载指示；默认 false）。
  final bool isLoadingHistory;

  /// 顶部加载更早历史。
  final VoidCallback? onLoadMore;

  /// 用户交互期间挂起流式 UI（读历史零打扰）；由宿主手势状态机驱动。
  final bool uiPaused;

  /// 可监听的挂起状态（优先于 [uiPaused]）。AI 助手页传
  /// `AgentNotifier.uiPausedListenable`，手势状态变化不触发整页重建。
  final ValueListenable<bool>? uiPausedListenable;

  /// 是否由 Surface 自动滚底。
  ///
  /// AI 助手页自己维护滚动策略（手势挂起/位置补偿），传 false 避免双份滚动。
  final bool autoScroll;

  /// 空态示例/建议点击；null 时直接走 `controller.send`。
  final ValueChanged<String>? onSendExample;

  /// 消息列表定位标识（测试/宿主滚动定位用）。
  static const Key messageListKey = Key('agent-surface-message-list');

  /// 输入胶囊定位标识。
  static const Key inputKey = Key('agent-surface-input');

  /// 未配置模型时的设置入口标识（[onOpenSettings] 非 null 才存在）。
  static const Key settingsButtonKey = Key('agent-surface-settings-button');

  /// 发送按钮标识（与 [AgentCapsuleInput] 内部 key 保持一致）。
  static const Key sendButtonKey = Key('page-chat-send-button');

  /// 停止按钮标识（与 [AgentCapsuleInput] 内部 key 保持一致）。
  static const Key stopButtonKey = Key('page-chat-stop-button');

  /// 默认输入占位文案。
  static const String defaultInputHint = '输入你的需求...';

  /// 未配置模型时的输入占位文案。
  static const String unconfiguredHint = '配置模型后即可提问';

  @override
  State<AgentSurface> createState() => _AgentSurfaceState();
}

class _AgentSurfaceState extends State<AgentSurface> {
  /// 内部自建的输入控制器（外部传入时保持 null）。
  TextEditingController? _ownedInput;

  /// 内部自建的焦点节点（外部传入时保持 null）。
  FocusNode? _ownedFocus;

  /// 内部自建的滚动控制器（外部传入时保持 null）。
  ScrollController? _ownedScroll;

  TextEditingController get _input => widget.inputController ?? _ownedInput!;
  FocusNode get _focus => widget.inputFocusNode ?? _ownedFocus!;
  ScrollController get _scroll => widget.scrollController ?? _ownedScroll!;

  /// 宿主优先；未显式传入时回退控制器状态。
  bool get _initialized =>
      widget.initialized ?? widget.controller.isInitialized;

  @override
  void initState() {
    super.initState();
    _syncOwnedResources();
    widget.controller.messages.addListener(_onMessagesChanged);
    widget.controller.busy.addListener(_onBusyChanged);
  }

  @override
  void didUpdateWidget(covariant AgentSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.messages.removeListener(_onMessagesChanged);
      oldWidget.controller.busy.removeListener(_onBusyChanged);
      widget.controller.messages.addListener(_onMessagesChanged);
      widget.controller.busy.addListener(_onBusyChanged);
    }
    if (oldWidget.inputController != widget.inputController ||
        oldWidget.inputFocusNode != widget.inputFocusNode ||
        oldWidget.scrollController != widget.scrollController) {
      _syncOwnedResources();
    }
  }

  /// 外部资源从「未提供 → 提供」时释放内部替代品；反向时补建。
  void _syncOwnedResources() {
    if (widget.inputController == null) {
      _ownedInput ??= TextEditingController();
    } else {
      _ownedInput?.dispose();
      _ownedInput = null;
    }
    if (widget.inputFocusNode == null) {
      _ownedFocus ??= FocusNode();
    } else {
      _ownedFocus?.dispose();
      _ownedFocus = null;
    }
    if (widget.scrollController == null) {
      _ownedScroll ??= ScrollController();
    } else {
      _ownedScroll?.dispose();
      _ownedScroll = null;
    }
  }

  @override
  void dispose() {
    widget.controller.messages.removeListener(_onMessagesChanged);
    widget.controller.busy.removeListener(_onBusyChanged);
    // 只释放自己创建的资源；外部传入的归宿主所有。
    _ownedInput?.dispose();
    _ownedFocus?.dispose();
    _ownedScroll?.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 自动滚底
  // -------------------------------------------------------------------------

  /// 新消息到达：只有贴近底部（reverse 列表 offset 小）时才跟随，
  /// 用户上滑读历史时保持静默。
  void _onMessagesChanged() {
    if (!mounted || !widget.autoScroll) return;
    final scroll = _scroll;
    if (!scroll.hasClients || scroll.offset < 120) _scrollToBottom();
  }

  /// 开始生成：无论当前滚动位置都回到最新消息（发送后的预期行为）。
  void _onBusyChanged() {
    if (!mounted || !widget.autoScroll) return;
    if (widget.controller.busy.value) _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final scroll = _scroll;
      if (!scroll.hasClients) return;
      final position = scroll.position;
      // reverse 列表 offset 0 = 最新消息：已在底部就无需动画。
      if (position.pixels <= 0) return;
      if (position.pixels < 24) {
        scroll.jumpTo(0);
        return;
      }
      unawaited(
        scroll.animateTo(
          0,
          duration: AppMotion.medium,
          curve: AppMotion.standard,
        ),
      );
    });
  }

  // -------------------------------------------------------------------------
  // 发送
  // -------------------------------------------------------------------------

  /// 输入胶囊发送：清空输入后交给控制器。
  void _submit() {
    final input = _input;
    final text = input.text.trim();
    if (text.isEmpty) return;
    if (!_canSend) return;
    input.clear();
    _send(text);
  }

  /// 示例问题/建议/欢迎页点击：直接发送文本。
  void _send(String raw) {
    final text = raw.trim();
    if (text.isEmpty || !_canSend) return;
    unawaited(widget.controller.send(text));
    if (widget.autoScroll) _scrollToBottom();
  }

  bool get _canSend => _initialized && !widget.controller.isBusy;

  // -------------------------------------------------------------------------
  // 布局
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final initialized = _initialized;
    return ValueListenableBuilder<bool>(
      valueListenable: controller.busy,
      builder: (context, busy, _) {
        return Column(
          children: [
            if (widget.showHeader && widget.header != null)
              _buildHeader(context),
            if (!initialized) _buildSetupBanner(context),
            Expanded(
              // 消息列表自身订阅 messages（item 级刷新），这里不再包一层
              // ValueListenableBuilder：否则每个流式 chunk 都会额外重建整个
              // 列表 widget，和列表内部的 setState 重复。
              child: AgentChatListView(
                key: AgentSurface.messageListKey,
                messages: controller.messages,
                scrollController: _scroll,
                isGenerating: busy,
                hasMoreHistory: widget.hasMoreHistory,
                isLoadingHistory: widget.isLoadingHistory,
                uiPaused: widget.uiPaused,
                uiPausedListenable: widget.uiPausedListenable,
                onLoadMore: widget.onLoadMore,
                onSendExample: widget.onSendExample ?? _send,
                bottomPadding: _resolvedBottomPadding,
                welcome: widget.welcome,
                onResolveConfirmation: controller.resolveConfirmation,
              ),
            ),
            if (widget.showInput) _buildInput(context, busy),
          ],
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: _resolvedInsets,
      child: widget.header,
    );
  }

  /// 未配置模型提示条：文案与输入 hint 区分（避免重复），
  /// 只有在宿主提供 [AgentSurface.onOpenSettings] 时才出现「去设置」。
  Widget _buildSetupBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final onOpenSettings = widget.onOpenSettings;
    return Container(
      width: double.infinity,
      margin: _resolvedInsets,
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
          Icon(
            TablerIcons.alert_triangle,
            size: AppTypography.iconMD,
            color: scheme.onPrimaryContainer,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '请先配置 LLM 模型（API Key）',
              style: textTheme.bodySmall
                  ?.copyWith(color: scheme.onPrimaryContainer),
            ),
          ),
          if (onOpenSettings != null)
            TextButton(
              key: AgentSurface.settingsButtonKey,
              onPressed: onOpenSettings,
              child: const Text('去设置'),
            ),
        ],
      ),
    );
  }

  Widget _buildInput(BuildContext context, bool busy) {
    final initialized = _initialized;
    final hint = initialized
        ? (widget.inputHint ?? AgentSurface.defaultInputHint)
        : AgentSurface.unconfiguredHint;
    final capsule = AgentCapsuleInput(
      key: AgentSurface.inputKey,
      controller: _input,
      focusNode: _focus,
      isGenerating: busy,
      enabled: initialized,
      hint: hint,
      onSend: _submit,
      onStop: widget.controller.stop,
    );
    if (widget.mode == AgentSurfaceMode.inline) {
      // 内嵌场景由宿主管安全区。
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.xs),
        child: capsule,
      );
    }
    return SafeArea(
      top: false,
      minimum: EdgeInsets.only(bottom: _resolvedSafeAreaBottom),
      child: capsule,
    );
  }

  /// 消息列表底部留白（输入胶囊在 Column 内，不是悬浮层，取值较小）。
  double get _resolvedBottomPadding =>
      widget.bottomPadding ??
      switch (widget.mode) {
        AgentSurfaceMode.page => AppSpacing.md,
        AgentSurfaceMode.sheet => AppSpacing.sm,
        AgentSurfaceMode.inline => AppSpacing.xs,
      };

  /// header / 提示条的横向边距。
  EdgeInsetsGeometry get _resolvedInsets => switch (widget.mode) {
        AgentSurfaceMode.page => const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.xs,
          ),
        AgentSurfaceMode.sheet => const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
        AgentSurfaceMode.inline => const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs,
          ),
      };

  /// 输入胶囊下方的安全区让位。
  double get _resolvedSafeAreaBottom => switch (widget.mode) {
        AgentSurfaceMode.page => AppSpacing.sm,
        AgentSurfaceMode.sheet => AppSpacing.xs,
        AgentSurfaceMode.inline => 0,
      };
}
