/// 自绘 AI 对话消息列表（替代 flutter_gen_ai_chat_ui 的 AiChatWidget）。
///
/// 为什么自绘：
/// 库的 AiChatWidget 用 `ListenableBuilder(listenable: controller)` 包住整棵树，
/// 任何一条消息的流式更新（updateMessage → notifyListeners）都会触发**整个
/// 消息列表**重建 → 所有历史消息的 markdown 全部重新解析 → 视觉跳动。
///
/// 本组件改用 **item 缓存 + 签名 diff**：
/// - 消息列表按 turnId 分组（同回合 agent 文本 + 工具调用串成时间轴）；
/// - 每个 item 的渲染结果按"内容签名"缓存成**同一 Widget 实例**；
/// - 流式 chunk 到达时只重建**签名变化**的那个 item，其余 item 返回缓存中
///   的同一实例 → Flutter `Element.updateChild` 因 identical 跳过重建，
///   markdown 不再重复解析，未读历史零重建。
library;

import 'package:a2ui_core/a2ui_core.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter/services.dart';
import 'package:gstore/core/agent/agent_suggestions.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/security/secret_redactor.dart';

import 'a2ui_inline_card.dart';
import 'a2ui_tool_card.dart';
import 'inline_card_registry.dart';
import 'step_text.dart';
import 'sub_agent_tasks_card.dart';
import 'user_bubble.dart';
import 'widgets/agent_control_card.dart';
import 'widgets/quick_jump_bar.dart';

/// 自绘 AI 对话消息列表。
class AgentChatListView extends StatefulWidget {
  /// 消息列表（AgentService.messages，ValueNotifier 快照）
  final ValueListenable<List<AgentMessage>> messages;

  /// 滚动控制器（由 AgentNotifier 持有，页面手势/自动滚底共用）
  final ScrollController scrollController;

  /// 生成中（底部思考指示器）
  final bool isGenerating;

  /// **流式 UI 挂起标志**（来自 AgentNotifier.uiPaused）。
  /// 用户交互期间（手指按下/滑动阅读）为 true → 跳过同步/重建（UI 冻结，
  /// 读历史零打扰）；解除时一次性重建。简单宿主可只传 bool；
  /// AI 助手页传 [uiPausedListenable]，避免手势状态变化触发整页重建。
  final bool uiPaused;

  /// 可监听的流式 UI 挂起状态（优先于 [uiPaused]）。
  final ValueListenable<bool>? uiPausedListenable;

  /// 是否还有更早历史（顶部加载更多）
  final bool hasMoreHistory;

  /// 是否正在加载更早历史（异步分页中；显示顶部加载态且禁用重复触发）
  final bool isLoadingHistory;

  /// 顶部加载更早历史（reverse 列表滚到顶部时触发）
  final VoidCallback? onLoadMore;

  /// 点击示例问题发送
  final ValueChanged<String>? onSendExample;

  /// 列表底部内边距（悬浮输入栏避让）
  final double bottomPadding;

  /// 空态视图；null 时使用 AI 助手的默认欢迎页。
  final Widget? welcome;

  /// 确认卡片解析入口。
  ///
  /// 页面问答/内嵌 Surface 使用 ephemeral `AgentService`，不能走
  /// `ModuleManager.get<AgentService>()`（那是主助手实例）。为 null 时回退
  /// 到主助手实例，保持既有页面行为。
  final void Function(String msgId, String choice)? onResolveConfirmation;

  const AgentChatListView({
    super.key,
    required this.messages,
    required this.scrollController,
    required this.isGenerating,
    required this.hasMoreHistory,
    this.isLoadingHistory = false,
    this.uiPaused = false,
    this.uiPausedListenable,
    this.onLoadMore,
    this.onSendExample,
    this.bottomPadding = 0,
    this.welcome,
    this.onResolveConfirmation,
  });

  @override
  State<AgentChatListView> createState() => AgentChatListViewState();
}

/// 列表状态（公开以便测试注入）
class AgentChatListViewState extends State<AgentChatListView> {
  /// 分组后的条目（每组 = 独立消息 或 同回合时间轴）
  List<_ChatItem> _items = const [];

  /// item 缓存：渲染 key → 已构建的 Widget 实例（签名未变时复用同一实例，
  /// Flutter element 因 identical 跳过重建 → 未读历史零重建）
  final Map<String, Widget> _widgetCache = {};

  /// item 签名：渲染 key → 内容签名（text/reasoning/status 等变化时重建）
  final Map<String, String> _signatures = {};

  /// 渲染 key 顺序（reverse 列表：index 0 = 底部最新）
  List<String> _keys = const [];

  /// 待重建的 item key（_syncNow 标记，_renderItem build 阶段消费）
  final Set<String> _dirtyKeys = {};

  /// 当前展示的尾部建议（缓存，避免 build 与 findChildIndexCallback 重复计算）。
  List<AgentSuggestion> _suggestions = const [];

  /// item key → 当前 reverse 列表中的下标（给 findChildIndexCallback 用，
  /// 保证插入新消息/建议时已有 item 的 Element 不被按位置错配重建）。
  Map<String, int> _itemIndexByKey = const {};

  /// 上次成功同步后的消息快照（仅保存引用；用于判定「头部纯 prepend」）。
  List<AgentMessage>? _lastSyncedMessages;

  /// 上次同步时的生成态（生成态变化会影响最新回合的签名，需走全量路径）。
  bool _lastSyncedGenerating = false;

  /// 订阅句柄
  VoidCallback? _messagesSub;

  /// 挂起状态监听（可选）。
  VoidCallback? _pauseSub;

  /// 整块列表区域的渲染锚点（用于快捷定位时计算当前视口位置）。
  final GlobalKey _viewportKey = GlobalKey(debugLabel: 'agent-list-viewport');

  /// 每个 item 的稳定锚点（GlobalKey 按 item key 复用，不参与内容签名）。
  final Map<String, GlobalKey> _itemAnchors = {};

  /// 是否显示「上一条提问」快捷入口（按当前视口上方是否还有用户提问计算）。
  bool _showPrevQuestionJump = false;

  /// 快捷定位显隐检查是否已排入下一帧。
  bool _quickJumpCheckScheduled = false;

  /// 快捷定位动画/翻页进行中，避免重复触发。
  bool _quickJumpRunning = false;

  /// 流式 UI 合并窗口：首个 chunk 立即上屏，窗口内的后续 chunk 合并到一次
  /// setState/Markdown 解析（默认 ~12fps），避免每个 token 都重排整页。
  static const Duration _syncInterval = Duration(milliseconds: 80);

  Timer? _syncTimer;
  bool _syncPending = false;
  DateTime _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(0);

  static const String _bottomListKey = 'agent-list-bottom';
  static const String _suggestionsListKey = 'agent-list-suggestions';
  static const String _topListKey = 'agent-list-top';
  static const String _itemKeyPrefix = 'agent-item:';

  bool get _paused => widget.uiPausedListenable?.value ?? widget.uiPaused;

  /// 测试辅助：读取 item 缓存快照（key → widget 实例）。
  /// 用于验证"未变化的 item 保持同一 identity（零重建）"。
  @visibleForTesting
  Map<String, Widget> debugWidgetCacheSnapshot() => Map.of(_widgetCache);

  @override
  void initState() {
    super.initState();
    _bindMessages(widget.messages);
    _bindPause(widget.uiPausedListenable);
    widget.scrollController.addListener(_onScrollForQuickJump);
    // 首次必须同步出数据（即使初始传入 uiPaused=true，也要展示已有内容）。
    _syncNow(notify: false, allowWhilePaused: true);
  }

  @override
  void didUpdateWidget(covariant AgentChatListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    bool needSync = false;
    // 消息数据源引用变化（会话切换等）→ 重新订阅并清空 item 缓存，
    // 防止不同会话复用同一批 widget / 旧签名。
    if (oldWidget.messages != widget.messages) {
      _bindMessages(widget.messages);
      _widgetCache.clear();
      _signatures.clear();
      _dirtyKeys.clear();
      _keys = const [];
      _itemIndexByKey = const {};
      _lastSyncedMessages = null;
      _lastSyncedGenerating = false;
      needSync = true;
    }
    final oldPaused = oldWidget.uiPausedListenable?.value ?? oldWidget.uiPaused;
    if (oldWidget.uiPausedListenable != widget.uiPausedListenable) {
      _bindPause(widget.uiPausedListenable);
    }
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onScrollForQuickJump);
      widget.scrollController.addListener(_onScrollForQuickJump);
      _scheduleQuickJumpCheck();
    }
    if (oldWidget.isGenerating != widget.isGenerating) {
      needSync = true;
    }
    // 生成结束 / 挂起解除：立即把挂起期积攒的最后内容一次性同步上屏。
    if (oldPaused && !_paused) {
      needSync = true;
    }
    if (needSync && !_paused) {
      _syncTimer?.cancel();
      _syncTimer = null;
      _syncPending = false;
      // didUpdateWidget 之后马上会 build：直接更新数据、不额外 setState。
      _syncNow(notify: false);
    }
  }

  void _bindMessages(ValueListenable<List<AgentMessage>> messages) {
    _messagesSub?.call();
    _messagesSub = () => messages.removeListener(_onMessages);
    messages.addListener(_onMessages);
  }

  void _bindPause(ValueListenable<bool>? listenable) {
    _pauseSub?.call();
    _pauseSub = null;
    if (listenable == null) return;
    void listener() => _onPauseChanged();
    _pauseSub = () => listenable.removeListener(listener);
    listenable.addListener(listener);
  }

  void _onPauseChanged() {
    if (!mounted) return;
    if (_paused) {
      // 挂起：取消 pending 的流式同步窗口，避免稍后 Timer 仍触发 setState。
      _syncTimer?.cancel();
      _syncTimer = null;
      _syncPending = false;
      return;
    }
    // 恢复：把挂起期间积攒的内容一次性渲染（即使数据无变化也强制重建，
    // 保证冻结期间的布局/状态与恢复时一致）。
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncPending = false;
    _syncNow(forceNotify: true);
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScrollForQuickJump);
    _messagesSub?.call();
    _pauseSub?.call();
    _syncTimer?.cancel();
    super.dispose();
  }

  /// 消息变化：首个 chunk 立即同步；80ms 窗口内的后续 chunk 合并。
  ///
  /// 流式输出时 Markdown 解析 + 列表布局是主要成本；合并后每秒最多约 12 次
  /// UI 更新，文本增长速度不变的观感下，CPU/掉帧显著下降。
  /// 用户手势挂起期间完全不做同步/分组（读历史零主线程开销、零内容跳动）。
  void _onMessages() {
    if (_paused) {
      // 挂起期只让数据变化，不做分组/签名/缓存更新与 UI 重建。
      return;
    }
    // 非流式（用户/工具消息、会话切换）立即刷新；只合并生成中的高频 chunk。
    if (!widget.isGenerating) {
      _flushSync();
      return;
    }
    final elapsed = DateTime.now().difference(_lastSyncAt);
    if (elapsed >= _syncInterval) {
      _syncTimer?.cancel();
      _syncTimer = null;
      _syncPending = false;
      _syncNow();
      return;
    }
    if (_syncPending) return;
    _syncPending = true;
    _syncTimer = Timer(_syncInterval - elapsed, () {
      _syncTimer = null;
      _syncPending = false;
      if (!mounted) return;
      if (_paused) return;
      _syncNow();
    });
  }

  void _flushSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncPending = false;
    if (_paused) return;
    if (mounted) _syncNow();
  }

  // -------------------------------------------------------------------------
  // 长会话快捷定位（上一条提问）
  // -------------------------------------------------------------------------

  void _onScrollForQuickJump() => _scheduleQuickJumpCheck();

  void _scheduleQuickJumpCheck() {
    if (_quickJumpCheckScheduled || !mounted) return;
    _quickJumpCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _quickJumpCheckScheduled = false;
      if (!mounted) return;
      final shouldShow = _findPreviousUserTargetKey() != null;
      if (shouldShow != _showPrevQuestionJump) {
        setState(() => _showPrevQuestionJump = shouldShow);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  GlobalKey _anchorForItem(String itemKey) => _itemAnchors.putIfAbsent(
    itemKey,
    () => GlobalKey(debugLabel: 'agent-item-anchor-$itemKey'),
  );

  /// 当前视口上方的最近一条用户提问对应的 item key；没有时返回 null。
  String? _findPreviousUserTargetKey() {
    if (_items.isEmpty) return null;
    final viewportBox = _viewportKey.currentContext?.findRenderObject();
    if (viewportBox is! RenderBox || !viewportBox.hasSize) return null;
    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewportBox.size.height;
    if (viewportBottom <= viewportTop) return null;

    int? topMostVisibleIndex;
    for (final entry in _itemAnchors.entries) {
      final index = _itemIndexByKey[entry.key];
      if (index == null) continue;
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      // 与视口有交集即视为可见（含部分可见）。
      if (bottom > viewportTop + 0.5 && top < viewportBottom - 0.5) {
        if (topMostVisibleIndex == null || index > topMostVisibleIndex) {
          topMostVisibleIndex = index;
        }
      }
    }
    if (topMostVisibleIndex == null) return null;
    // reverse 列表 index 越大越靠视觉上方（越旧）：取视口上方最近一条用户提问。
    for (var i = topMostVisibleIndex + 1; i < _items.length; i++) {
      if (_isUserItem(_items[i])) return _items[i].key;
    }
    return null;
  }

  Future<void> _jumpToPreviousQuestion() async {
    if (_quickJumpRunning) return;
    final targetKey = _findPreviousUserTargetKey();
    if (targetKey == null) return;
    _quickJumpRunning = true;
    try {
      // 预建锚点：目标尚未布局时，构建后会直接复用该 GlobalKey。
      final anchor = _anchorForItem(targetKey);
      if (anchor.currentContext != null) {
        await _revealAnchor(anchor);
        return;
      }
      final controller = widget.scrollController;
      if (!controller.hasClients || !mounted) return;
      // 目标未布局：向视觉上方（reverse 列表 offset 增大方向）翻页，
      // 直到目标进入构建范围后再平滑定位。
      var attempts = 0;
      const maxAttempts = 32;
      while (mounted &&
          anchor.currentContext == null &&
          attempts < maxAttempts) {
        attempts++;
        final position = controller.position;
        final current = position.pixels;
        final maxExtent = position.maxScrollExtent;
        if (current >= maxExtent - 1) break;
        final page = position.viewportDimension * 0.8;
        final next = (current + page).clamp(0.0, maxExtent);
        if (next <= current + 0.5) break;
        await controller.animateTo(
          next,
          duration: AppMotion.fast,
          curve: AppMotion.standard,
        );
        if (!mounted) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
      if (!mounted) return;
      if (anchor.currentContext != null) {
        await _revealAnchor(anchor);
      }
    } finally {
      _quickJumpRunning = false;
      _scheduleQuickJumpCheck();
    }
  }

  Future<void> _revealAnchor(GlobalKey anchor) async {
    final anchorContext = anchor.currentContext;
    if (anchorContext == null) return;
    await Scrollable.ensureVisible(
      anchorContext,
      duration: AppMotion.medium,
      curve: AppMotion.standard,
      alignment: 0.05,
    );
  }

  /// 当前实际展示的建议（生成中隐藏）。
  List<AgentSuggestion> get _visibleSuggestions =>
      (!widget.isGenerating && _items.isNotEmpty)
      ? _suggestions
      : const <AgentSuggestion>[];

  void _refreshSuggestions() {
    _suggestions = (!widget.isGenerating && _items.isNotEmpty)
        ? _tailSuggestions(_items.first)
        : const <AgentSuggestion>[];
  }

  /// 消息变化：重新分组 + 签名 diff，标记需要重建的 item。
  /// **不在回调里构建 widget**（此时 context 不可用 / MediaQuery 报错），
  /// 只记录 key 与签名；_renderItem 在 build 阶段按需重建。
  ///
  /// **挂起态（_paused）：跳过全部同步工作**，等恢复时一次性处理，
  /// 既冻结 UI 读历史零打扰，也避免流式高频 chunk 在滑动时占用主线程。
  void _syncNow({
    bool notify = true,
    bool allowWhilePaused = false,
    bool forceNotify = false,
  }) {
    if (_paused && !allowWhilePaused) {
      return;
    }
    _lastSyncAt = DateTime.now();
    final msgs = widget.messages.value;
    // 头部纯 prepend（加载更早历史）快速路径：复用已有 items / 签名 / widget
    // 缓存，只分组并登记新增的历史条目，避免历史越长每次加载越 O(n) 的全量
    // 分组与签名计算。
    if (_trySyncPrependOnly(msgs, notify: notify)) {
      return;
    }
    final grouped = _groupTimeline(msgs);
    // reverse 列表：index 0 = 视觉底部 = 最新消息。
    // 分组结果是时间正序（旧→新），需反转让最新消息位于列表 index 0。
    final items = grouped.reversed.toList();
    _items = items;
    _refreshSuggestions();

    final newKeys = <String>[];
    final newSigs = <String, String>{};
    final nextIndex = <String, int>{};
    var dirtyAdded = false;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final key = item.key;
      // 生成态只影响当前最新回合（reverse index 0）：旧回合保持非流式渲染，
      // 不因新一轮开始生成而整套重建（否则历史代码块/可选择性都会闪烁）。
      final sig = _signatureOf(
        item,
        activeGenerating: widget.isGenerating && i == 0 && !_isUserItem(item),
      );
      newKeys.add(key);
      newSigs[key] = sig;
      nextIndex[key] = i;
      if (_signatures[key] != sig) {
        // 签名变化 → 标记待重建（_renderItem 构建时重建该 item）
        _dirtyKeys.add(key);
        dirtyAdded = true;
      }
    }

    final keysChanged = !_listEquals(_keys, newKeys);
    // 清理已删除的 key（不依赖条目数是否变化：同长度替换也要清理）。
    if (_widgetCache.isNotEmpty) {
      _widgetCache.removeWhere((k, _) => !newSigs.containsKey(k));
    }
    if (_signatures.isNotEmpty) {
      _signatures.removeWhere((k, _) => !newSigs.containsKey(k));
    }
    if (_dirtyKeys.isNotEmpty) {
      _dirtyKeys.removeWhere((k) => !newSigs.containsKey(k));
    }
    if (_itemAnchors.isNotEmpty) {
      _itemAnchors.removeWhere((k, _) => !newSigs.containsKey(k));
    }

    _keys = newKeys;
    _itemIndexByKey = nextIndex;
    _signatures
      ..clear()
      ..addAll(newSigs);
    _lastSyncedMessages = List<AgentMessage>.of(msgs);
    _lastSyncedGenerating = widget.isGenerating;
    // 仅在有可见变化时 setState；挂起态不重建。
    if (notify &&
        !_paused &&
        mounted &&
        (keysChanged || dirtyAdded || forceNotify)) {
      setState(() {});
    }
    _scheduleQuickJumpCheck();
  }

  /// 尝试走「仅头部 prepend」快速路径。
  ///
  /// 判定条件（保守，任一不满足即返回 false 走全量同步）：
  /// - 已有同步快照且此前列表非空；
  /// - 新列表比旧列表长，且旧消息按引用（identical）完整位于新列表尾部；
  /// - 旧列表首条是用户消息：`_groupTimeline` 遇到用户消息会 flush 当前
  ///   turn 并重置 lastUserText，因此新前置段与旧段的分组互不影响；若旧段
  ///   从非用户消息开始，跨边界可能落在同一 turn 或继承前置段的 userText，
  ///   必须退回全量分组；
  /// - 生成态未变化（旧 item 的 activeGenerating 签名依赖它）；
  /// - 新增条目的 key 不与现有 key 冲突。
  ///
  /// 通过后仅对新增前置消息分组、反转后追加到 reverse 列表尾部（视觉顶部），
  /// 已有 item 的下标/缓存/签名/锚点全部保持不动。
  bool _trySyncPrependOnly(List<AgentMessage> msgs, {required bool notify}) {
    final old = _lastSyncedMessages;
    if (old == null || old.isEmpty) return false;
    if (_keys.isEmpty) return false;
    if (msgs.length <= old.length) return false;
    if (widget.isGenerating != _lastSyncedGenerating) return false;
    if (!old.first.isUser) return false;
    final addedCount = msgs.length - old.length;
    // 旧消息必须原样（同一实例）位于新列表尾部。
    for (var i = 0; i < old.length; i++) {
      if (!identical(msgs[addedCount + i], old[i])) return false;
    }
    final prefix = msgs.sublist(0, addedCount);
    final grouped = _groupTimeline(prefix);
    if (grouped.isEmpty) return false;
    final prependedItems = grouped.reversed.toList();
    // key 冲突保护（正常分页不会重复，防御异常历史）。
    for (final item in prependedItems) {
      if (_signatures.containsKey(item.key)) return false;
    }

    final oldItemCount = _items.length;
    final nextItems = List<_ChatItem>.of(_items)..addAll(prependedItems);
    final nextKeys = List<String>.of(_keys);
    final nextIndex = Map<String, int>.of(_itemIndexByKey);
    for (var i = 0; i < prependedItems.length; i++) {
      final item = prependedItems[i];
      final key = item.key;
      final index = oldItemCount + i;
      final sig = _signatureOf(item, activeGenerating: false);
      nextKeys.add(key);
      nextIndex[key] = index;
      _signatures[key] = sig;
      _dirtyKeys.add(key);
    }
    _items = nextItems;
    _keys = nextKeys;
    _itemIndexByKey = nextIndex;
    _refreshSuggestions();
    _lastSyncedMessages = List<AgentMessage>.of(msgs);
    _lastSyncedGenerating = widget.isGenerating;
    if (notify && !_paused && mounted) {
      setState(() {});
    }
    _scheduleQuickJumpCheck();
    return true;
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 渲染一个 item（签名变化的 build 阶段重建，其余复用缓存实例）。
  ///
  /// 外层用稳定的 ValueKey 包装，并配合 findChildIndexCallback：新增消息/
  /// 建议时 Flutter 按 key 复用已有 Element，而不是按位置错配导致历史 item
  /// 重建、Markdown 重解析与滚动位置抖动。
  Widget _renderItem(int index) {
    final key = _keys[index];
    if (_dirtyKeys.remove(key) || !_widgetCache.containsKey(key)) {
      _widgetCache[key] = KeyedSubtree(
        key: ValueKey('$_itemKeyPrefix$key'),
        child: KeyedSubtree(
          key: _anchorForItem(key),
          child: _buildItemWidget(_items[index]),
        ),
      );
    }
    return _widgetCache[key]!;
  }

  int? _findChildIndex(Key key) {
    if (key is! ValueKey<String>) return null;
    final value = key.value;
    if (value == _bottomListKey) return 0;
    final extra = _visibleSuggestions.isEmpty ? 0 : 1;
    if (value == _suggestionsListKey) return extra == 1 ? 1 : null;
    if (value == _topListKey) return 1 + extra + _items.length;
    if (!value.startsWith(_itemKeyPrefix)) return null;
    final itemIndex = _itemIndexByKey[value.substring(_itemKeyPrefix.length)];
    if (itemIndex == null) return null;
    return 1 + extra + itemIndex;
  }

  bool _isUserItem(_ChatItem item) => item.turnMsgs == null && item.msg!.isUser;

  /// 构建 item widget（按类型：用户气泡 / 时间轴 / 工具聚合）
  Widget _buildItemWidget(_ChatItem item) {
    final msgs = item.turnMsgs ?? [item.msg!];
    final first = msgs.first;
    // 仅最新条目（reverse index 0）感知生成态：旧回合若也传
    // isGenerating=true，其最后一个文本会被误判为流式（关闭选择/代码卡片
    // 退化成 compact），且每轮生成都要重建全部历史消息。
    final activeGenerating =
        widget.isGenerating &&
        _items.isNotEmpty &&
        identical(_items.first, item);
    if (item.turnMsgs == null && first.isUser) {
      return AgentUserBubble(
        text: first.text,
        timeLabel: _formatTime(first.time),
        maxWidth: MediaQuery.sizeOf(context).width * 0.85,
      );
    }
    if (item.turnMsgs == null && first.isToolResult) {
      final a2ui = _a2uiToolCard(
        first,
        enabled: !activeGenerating,
        onSendText: widget.onSendExample,
      );
      if (a2ui != null) return a2ui;
      // 仅当 Agent 显式调用 showConfigControl/showConfigSwitch 时渲染配置控件卡片。
      final spec = controlForInlineCard(first);
      if (spec != null) {
        return _buildSingleControlCard(context, first, spec);
      }
      return _ToolBubble(msg: first);
    }
    return _TurnTimeline(
      turnMsgs: msgs,
      userText: item.userText,
      onSendText: widget.onSendExample,
      isGenerating: activeGenerating,
      onResolveConfirmation: widget.onResolveConfirmation,
    );
  }

  Widget _buildSingleControlCard(
    BuildContext context,
    AgentMessage msg,
    AgentInlineSwitchSpec spec,
  ) {
    return Padding(
      padding: const EdgeInsets.only(left: 8, top: 4, bottom: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.93,
          ),
          child: AgentControlCard(
            key: ValueKey('agent-control-${msg.id}'),
            spec: spec,
            onShowDetail: () => _showToolDetailSheet(context, msg),
          ),
        ),
      ),
    );
  }

  /// 给列表固定槽位加稳定 ValueKey，配合 findChildIndexCallback 让插入/
  /// 删除消息时 Flutter 按 key 复用已有 Element，而不是按位置错配重建。
  Widget _keyedSlot(String key, Widget child) =>
      KeyedSubtree(key: ValueKey<String>(key), child: child);

  @override
  Widget build(BuildContext context) {
    final showWelcome = _items.isEmpty;
    // 最新回合的可点击建议（独立条目渲染：不参与 item 缓存，
    // 历史消息的 widget identity 不受影响）
    final suggestions = _visibleSuggestions;
    final extra = suggestions.isEmpty ? 0 : 1;
    final listView = ListView.builder(
      // 保守预取：既保证快速滑动不露白，又降低加载更早历史后首帧同时
      // 构建多个新回合（Markdown/A2UI）的峰值。
      scrollCacheExtent: const ScrollCacheExtent.pixels(300),
      controller: widget.scrollController,
      reverse: true,
      // 按 key 定位已有 item 的当前下标：新增消息/建议导致下标变化时，
      // 已有 Element 可被复用，历史 item 不重建、Markdown 不重解析、
      // 滚动位置不跳动。
      findChildIndexCallback: _findChildIndex,
      // 底部避让悬浮输入栏（reverse 列表：bottom padding 在视觉底部，
      // 即 offset 0 一端 = 最新消息下方留白）
      padding: EdgeInsets.only(
        left: 8,
        right: 8,
        top: 8,
        bottom: widget.bottomPadding,
      ),
      // 顶部加载指示（最早历史） + 消息 + 建议条 + 底部生成指示
      itemCount: _items.length + 2 + extra,
      itemBuilder: (context, index) {
        if (index == 0) {
          // reverse 列表 index 0 = 视觉底部：生成指示 / 空态
          return _keyedSlot(_bottomListKey, _buildBottomIndicator(showWelcome));
        }
        if (extra == 1 && index == 1) {
          // 最新回复下方（reverse 列表 index 1 = 视觉倒数第二）
          return _keyedSlot(
            _suggestionsListKey,
            _SuggestionChips(
              suggestions: suggestions,
              onSend: widget.onSendExample,
            ),
          );
        }
        final itemIndex = index - 1 - extra;
        if (itemIndex == _items.length) {
          // reverse 列表末尾 = 视觉顶部：加载更早历史
          return _keyedSlot(_topListKey, _buildTopLoader());
        }
        return _renderItem(itemIndex);
      },
    );
    return Stack(
      key: _viewportKey,
      fit: StackFit.expand,
      children: [
        listView,
        if (_showPrevQuestionJump)
          Positioned(
            top: 8,
            right: 8,
            child: QuickJumpBar(
              onJumpToPreviousQuestion: _jumpToPreviousQuestion,
            ),
          ),
      ],
    );
  }

  /// 最新条目若是助手回合，提取其回复正文里的建议。
  List<AgentSuggestion> _tailSuggestions(_ChatItem item) {
    final msgs = item.turnMsgs;
    if (msgs == null || msgs.isEmpty) return const [];
    final text = msgs
        .where((m) => !m.isToolResult)
        .map((m) => m.text)
        .join('\n');
    return AgentSuggestions.extract(text);
  }

  /// 底部（视觉最下）：生成中指示 / 空态欢迎
  Widget _buildBottomIndicator(bool showWelcome) {
    if (showWelcome) {
      return widget.welcome ??
          _WelcomeView(onSendExample: widget.onSendExample);
    }
    if (widget.isGenerating) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppLoading(size: AppLoadingSize.small, lightweight: true),
            SizedBox(width: 8),
            Text('思考中…', style: TextStyle(fontSize: 13)),
          ],
        ),
      );
    }
    return const SizedBox(height: 8);
  }

  /// 顶部加载区固定高度（AppSpacing.xl * 2 + AppSpacing.sm = 48）：
  /// 加载态/可点击态切换时保持高度一致，减少 maxScrollExtent 抖动。
  static const double _topLoaderHeight = AppSpacing.xl * 2 + AppSpacing.sm;

  /// 顶部（视觉最上）：加载更早历史触发区 / 加载中指示 / 无更多占位
  Widget _buildTopLoader() {
    if (widget.isLoadingHistory) {
      // 加载中：固定高度 + 不可点击，避免重复触发分页回调。
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      return SizedBox(
        height: _topLoaderHeight,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const RepaintBoundary(
                  child: AppLoading(
                    size: AppLoadingSize.small,
                    lightweight: true,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    '正在加载更早消息…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (!widget.hasMoreHistory) {
      // 已无更早历史：小占位而非 shrink，避免列表末尾高度突变。
      return const SizedBox(height: AppSpacing.sm);
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      height: _topLoaderHeight,
      width: double.infinity,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onLoadMore,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Text(
              '加载更早消息',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 分组与签名（纯函数，便于单测）
  // -------------------------------------------------------------------------

  /// 内容签名：参与重建的字段（text/reasoning/状态/进度/确认选项等）
  String _signatureOf(_ChatItem item, {bool activeGenerating = false}) {
    final msgs = item.turnMsgs ?? [item.msg!];
    final buf = StringBuffer();
    for (final m in msgs) {
      buf
        ..write(m.id)
        ..write('|u=${m.isUser ? 1 : 0}')
        ..write('|t=${m.isToolResult ? 1 : 0}')
        ..write('|txt=${m.text.length}')
        ..write('|rs=${m.reasoning.length}')
        ..write('|rd=${m.reasoningDone ? 1 : 0}')
        ..write('|ts=${m.toolStatus?.name ?? ''}')
        ..write('|tt=${m.toolType?.name ?? ''}')
        ..write('|td=${m.toolDetail?.length ?? 0}')
        ..write('|a2ui=${m.a2uiRevision}:${m.a2uiMessages?.length ?? 0}');
      // 最新条目是否处于生成态：影响 streaming 渲染分支 / A2UI enabled。
      if (activeGenerating) buf.write('|g=1');
      final dl = m.downloadStatus;
      if (dl != null) {
        buf
          ..write('|dl=${dl.status.name}/${dl.received}/${dl.total}')
          ..write('|fn=${dl.fileName}');
      }
      final opts = m.confirmOptions;
      if (opts != null) buf.write('|op=${opts.length}:${opts.join(',')}');
      buf.write(';');
    }
    buf.write('|ut=${item.userText ?? ''}');
    return buf.toString();
  }

  String _formatTime(DateTime time) {
    final h = time.hour.toString().padLeft(2, '0');
    final m = time.minute.toString().padLeft(2, '0');
    final now = DateTime.now();
    final isToday =
        time.year == now.year && time.month == now.month && time.day == now.day;
    if (isToday) return '$h:$m';
    return '${time.month}/${time.day} $h:$m';
  }
}

/// 分组条目：独立消息 或 同回合时间轴（agent 文本 + 工具消息）
class _ChatItem {
  final AgentMessage? msg;
  final List<AgentMessage>? turnMsgs;

  /// 该回合对应的用户文本（用于控件兜底入口识别）。
  final String? userText;

  const _ChatItem({this.msg, this.turnMsgs, this.userText});

  String get key =>
      turnMsgs != null ? 'timeline_${turnMsgs!.first.id}' : msg!.id;
}

/// 按 turnId 分组：同回合 agent 文本 + 工具消息合并为时间轴；用户消息独立。
List<_ChatItem> _groupTimeline(List<AgentMessage> messages) {
  final result = <_ChatItem>[];
  var currentTurnId = '';
  var currentTurn = <AgentMessage>[];
  var lastUserText = '';

  void flushTurn() {
    if (currentTurn.isNotEmpty) {
      currentTurn.sort((a, b) => a.seq.compareTo(b.seq));
      result.add(
        _ChatItem(turnMsgs: List.of(currentTurn), userText: lastUserText),
      );
      currentTurn = [];
    }
    currentTurnId = '';
  }

  for (final msg in messages) {
    if (msg.isUser) {
      flushTurn();
      lastUserText = msg.text;
      result.add(_ChatItem(msg: msg));
    } else {
      final turnId = msg.turnId ?? '';
      if (currentTurn.isNotEmpty &&
          turnId != currentTurnId &&
          turnId.isNotEmpty) {
        flushTurn();
      }
      if (currentTurnId.isEmpty) currentTurnId = turnId;
      currentTurn.add(msg);
    }
  }
  flushTurn();
  return result;
}

/// 空态欢迎页（替代库的 WelcomeMessageConfig）
class _WelcomeView extends StatelessWidget {
  final ValueChanged<String>? onSendExample;

  const _WelcomeView({this.onSendExample});

  static const _questions = ['帮我找一个截图工具', '帮我下载 Termux', '检查我的应用是否有更新'];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(TablerIcons.robot, size: 56, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            'GStore AI 助手',
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 24),
          Text(
            '可以试试这样问我：',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          for (final q in _questions)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: ActionChip(
                label: Text(q),
                onPressed: () => onSendExample?.call(q),
              ),
            ),
        ],
      ),
    );
  }
}

/// A2UI action → 回传给 Agent 的用户消息。
String _a2uiActionMessage(A2uiRendererAction action) {
  final label = action.userMessage?.trim();
  final contextJson = action.context.isEmpty
      ? ''
      : ' context=${jsonEncode(action.context)}';
  return (label == null || label.isEmpty)
      ? '我已点击 A2UI 界面中的“${action.name}”按钮'
            '（action=${action.name}$contextJson）。请根据这个操作继续。'
      : '$label（action=${action.name}$contextJson）。请根据这个操作继续。';
}

/// 显式 `renderA2ui` 工具结果渲染为 A2UI 卡片；payload 存在 toolArgs 中。
Widget? _a2uiToolCard(
  AgentMessage msg, {
  required bool enabled,
  required ValueChanged<String>? onSendText,
}) {
  if (msg.toolName != AgentService.renderA2uiToolName ||
      msg.toolStatus != AgentToolStatus.done) {
    return null;
  }
  final payload = msg.toolArgs?['payload'];
  final raw = payload is String
      ? payload
      : (payload == null ? '' : jsonEncode(payload));
  if (raw.trim().isEmpty) return null;
  return A2uiToolCard(
    key: ValueKey('a2ui-${msg.id}'),
    payload: raw,
    title: msg.toolArgs?['title']?.toString(),
    enabled: enabled,
    onAction: (action) => onSendText?.call(_a2uiActionMessage(action)),
  );
}

/// 时间轴渲染条目：单条消息 或 连续普通工具调用组。
class _TimelineEntry {
  final AgentMessage? msg;
  final List<AgentMessage>? toolGroup;

  const _TimelineEntry.message(this.msg) : toolGroup = null;
  const _TimelineEntry.group(this.toolGroup) : msg = null;
}

/// 回合时间轴（竖向时间线）：同回合 agent 文本与工具调用按序串联
class _TurnTimeline extends StatefulWidget {
  final List<AgentMessage> turnMsgs;

  /// 该回合对应的用户文本（用于控件兜底入口识别）。
  final String? userText;

  /// A2UI action 回传（与聊天页发送文本复用同一入口）。
  final ValueChanged<String>? onSendText;

  /// 当前是否正在生成（生成中禁用 A2UI 操作）。
  final bool isGenerating;

  /// 确认卡片解析入口（页面问答交给自己的 ephemeral service）。
  final void Function(String msgId, String choice)? onResolveConfirmation;

  const _TurnTimeline({
    required this.turnMsgs,
    this.userText,
    this.onSendText,
    this.isGenerating = false,
    this.onResolveConfirmation,
  });

  @override
  State<_TurnTimeline> createState() => _TurnTimelineState();
}

class _TurnTimelineState extends State<_TurnTimeline> {
  /// 连续普通工具调用折叠阈值：≥3 个合并为单个摘要步骤；1-2 个保持原样。
  ///
  /// 选 3 而非 2：保留既有「两个工具胶囊并排（如网页调试/HTTP 接口）」的
  /// 可辨识展示与已有测试语义，同时长会话连续多工具仍能显著压缩高度。
  static const int _collapseThreshold = 3;

  /// 已展开的工具组（key = 组内首条工具消息 id）。
  ///
  /// 展开态属于纯 UI 内部状态，不进入 [_signatureOf]，避免展开/收起导致
  /// item 缓存重建或历史消息重新解析。
  final Set<String> _expandedGroups = {};

  List<AgentMessage> get turnMsgs => widget.turnMsgs;
  String? get userText => widget.userText;
  ValueChanged<String>? get onSendText => widget.onSendText;
  bool get isGenerating => widget.isGenerating;
  void Function(String msgId, String choice)? get onResolveConfirmation =>
      widget.onResolveConfirmation;

  /// 该回合时间轴的可渲染步骤：连续普通工具调用合并成组。
  List<_TimelineEntry> _buildEntries() {
    final entries = <_TimelineEntry>[];
    List<AgentMessage>? openGroup;
    for (final msg in turnMsgs) {
      if (_isCollapsibleTool(msg)) {
        if (openGroup == null) {
          openGroup = <AgentMessage>[];
          entries.add(_TimelineEntry.group(openGroup));
        }
        openGroup.add(msg);
        continue;
      }
      // 任何非普通工具消息（文本、特殊工具、含内联 A2UI 的消息）都按时间
      // 顺序独立展示，并切断当前工具组，避免把工具前/后的内容重排。
      openGroup = null;
      entries.add(_TimelineEntry.message(msg));
    }
    // 未达到折叠阈值的短工具组还原为独立步骤（每个工具保留完整胶囊）。
    final flattened = <_TimelineEntry>[];
    for (final entry in entries) {
      final group = entry.toolGroup;
      if (group != null && group.length < _collapseThreshold) {
        for (final msg in group) {
          flattened.add(_TimelineEntry.message(msg));
        }
      } else {
        flattened.add(entry);
      }
    }
    return flattened;
  }

  bool _isCollapsibleTool(AgentMessage msg) {
    if (!msg.isToolResult) return false;
    // 确认卡片（含待确认/选项）保留独立审批交互。
    if (msg.toolType == AgentToolType.confirm) return false;
    if (msg.confirmOptions != null) return false;
    // A2UI 工具卡片永不折叠。
    if (msg.toolType == AgentToolType.a2ui) return false;
    if (msg.toolName == AgentService.renderA2uiToolName) return false;
    // 子 Agent 任务卡永不折叠。
    if (msg.toolType == AgentToolType.subagent) return false;
    // 配置控件卡片永不折叠。
    if (controlForInlineCard(msg) != null) return false;
    return true;
  }

  void _toggleGroup(String groupKey) {
    setState(() {
      if (!_expandedGroups.remove(groupKey)) {
        _expandedGroups.add(groupKey);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final existingKeys = <String>{};
    for (final m in turnMsgs) {
      final spec = controlForInlineCard(m);
      if (spec != null) existingKeys.add(spec.configKey);
      // 其他工具（configManager get、类型不匹配的控件调用、运行中的控件）
      // 已引用同一配置时，不再用文字兜底重复出卡。
      if (m.isToolResult) {
        final referenced = AgentInlineCards.controlForKey(
          m.toolArgs?['key']?.toString(),
        );
        if (referenced != null) existingKeys.add(referenced.configKey);
      }
    }
    final assistantText = turnMsgs
        .where((m) => !m.isToolResult)
        .map((m) => m.text)
        .join('\n');
    final manualSpecs = AgentInlineCards.controlsInText(
      '${userText ?? ''}\n$assistantText',
    ).where((s) => !existingKeys.contains(s.configKey)).toList();
    final entries = _buildEntries();

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 8, top: 4, bottom: 8),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.93,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < entries.length; i++)
                _buildEntry(
                  context,
                  entries[i],
                  isLast: i == entries.length - 1,
                  stepNumber: i + 1,
                ),
              if (manualSpecs.isNotEmpty)
                Padding(
                  // 28 = 20px 轨道 + 8px 间距，与步骤内容左对齐
                  padding: const EdgeInsets.only(left: 28, top: 4, bottom: 8),
                  child: Column(
                    children: [
                      // 模型只回了文字、没有显式出卡时，按对话中提到的白名单
                      // 配置直接渲染控件（不再要求用户先点“显示控件”）。
                      for (final spec in manualSpecs)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: AgentControlCard(
                            key: ValueKey('auto-control-${spec.configKey}'),
                            spec: spec,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEntry(
    BuildContext context,
    _TimelineEntry entry, {
    required bool isLast,
    required int stepNumber,
  }) {
    final group = entry.toolGroup;
    if (group != null && group.length >= _collapseThreshold) {
      return _buildToolGroupStep(
        context,
        group,
        isLast: isLast,
        stepNumber: stepNumber,
      );
    }
    final msg = entry.msg ?? group!.first;
    return _buildStep(context, msg, isLast, stepNumber);
  }

  Widget _buildStep(
    BuildContext context,
    AgentMessage msg,
    bool isLast,
    int stepNumber,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isTool = msg.isToolResult;
    final toolColors = isTool
        ? _timelineToolColors(scheme, msg.toolType)
        : (color: scheme.primary, onColor: scheme.onPrimary);
    final content = isTool
        ? (msg.toolType == AgentToolType.confirm
              ? _buildConfirmNode(context, msg)
              : _buildToolOrControl(context, msg))
        : _buildText(context, msg, streaming: isGenerating && isLast);
    return _buildStepShell(
      context,
      nodeColor: toolColors.color,
      onNodeColor: toolColors.onColor,
      content: content,
      isLast: isLast,
      stepNumber: stepNumber,
    );
  }

  Widget _buildToolGroupStep(
    BuildContext context,
    List<AgentMessage> tools, {
    required bool isLast,
    required int stepNumber,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final groupKey = tools.first.id;
    final expanded = _expandedGroups.contains(groupKey);
    final hasRunning = tools.any(
      (t) => t.toolStatus == AgentToolStatus.running,
    );
    final errorCount = tools
        .where((t) => t.toolStatus == AgentToolStatus.error)
        .length;
    final toolColors = _timelineToolColors(scheme, tools.last.toolType);
    final hasError = errorCount > 0 && !hasRunning;
    final summaryColor = hasError ? scheme.error : toolColors.color;

    final summary = GestureDetector(
      key: ValueKey('agent-tool-group-summary-$groupKey'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _toggleGroup(groupKey),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: summaryColor.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: summaryColor.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasRunning)
              SizedBox(
                width: 12,
                height: 12,
                child: AppLoading(
                  size: AppLoadingSize.small,
                  color: summaryColor,
                  lightweight: true,
                ),
              )
            else
              Icon(
                errorCount > 0
                    ? TablerIcons.alert_circle
                    : TablerIcons.circle_check,
                size: 14,
                color: summaryColor,
              ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _toolGroupSummaryLabel(
                  tools,
                  hasRunning: hasRunning,
                  errorCount: errorCount,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: summaryColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: AppMotion.fast,
              curve: AppMotion.standard,
              child: Icon(
                TablerIcons.chevron_down,
                size: 14,
                color: summaryColor,
              ),
            ),
          ],
        ),
      ),
    );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        summary,
        AnimatedSize(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.hardEdge,
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < tools.length; i++)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: i == tools.length - 1 ? 0 : 6,
                          ),
                          child: _buildToolChip(context, tools[i]),
                        ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity, height: 0),
        ),
      ],
    );

    return _buildStepShell(
      context,
      nodeColor: toolColors.color,
      onNodeColor: toolColors.onColor,
      content: content,
      isLast: isLast,
      stepNumber: stepNumber,
    );
  }

  String _toolGroupSummaryLabel(
    List<AgentMessage> tools, {
    required bool hasRunning,
    required int errorCount,
  }) {
    final base = '执行了 ${tools.length} 个工具';
    if (hasRunning) {
      final running = tools.lastWhere(
        (t) => t.toolStatus == AgentToolStatus.running,
        orElse: () => tools.last,
      );
      return '$base · 执行中 · ${_timelineToolLabel(running.toolType)}';
    }
    if (errorCount > 0) {
      return '$base · $errorCount 个失败';
    }
    return '$base · 已完成 · ${_timelineToolLabel(tools.last.toolType)}';
  }

  Widget _buildStepShell(
    BuildContext context, {
    required Color nodeColor,
    required Color onNodeColor,
    required Widget content,
    required bool isLast,
    required int stepNumber,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final node = Container(
      width: 18,
      height: 18,
      margin: const EdgeInsets.only(top: 4),
      decoration: BoxDecoration(shape: BoxShape.circle, color: nodeColor),
      child: Center(
        child: Text(
          '$stepNumber',
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.bold,
            color: onNodeColor,
          ),
        ),
      ),
    );

    // 统一用 Stack + Positioned 画时间轴竖线，高度由内容自然撑开：
    // 1) A2UI surface 内含 TextField/List 等不支持 intrinsic 尺寸的组件，
    //    放进 IntrinsicHeight 会导致高度算小、后续步骤压到卡片上；
    // 2) 普通步骤也省掉 IntrinsicHeight 的额外布局 pass（流式高频更新时
    //    每个 step 一次 intrinsic 计算是主要列表布局开销之一）。
    return Stack(
      children: [
        if (!isLast)
          Positioned(
            left: 9,
            top: 22,
            bottom: 0,
            child: Container(
              width: 2,
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 20,
              child: Align(alignment: Alignment.topCenter, child: node),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: isLast ? 0 : 16),
                child: content,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildText(
    BuildContext context,
    AgentMessage msg, {
    bool streaming = false,
  }) {
    final showReasoning =
        ModuleManager.instance.get<AgentService>()?.model?.showReasoning ??
        true;
    final textBlock = AgentStepTextBlock(
      // 建议行已经渲染成下面的可点击按钮，正文里不再重复
      text: AgentSuggestions.stripStructuredLine(msg.text),
      reasoning: msg.reasoning,
      reasoningDone: msg.reasoningDone,
      showReasoning: showReasoning,
      streaming: streaming,
    );
    final a2ui = msg.a2uiMessages;
    if (a2ui == null || a2ui.isEmpty) return textBlock;
    final card = A2uiInlineCard(
      key: ValueKey('a2ui-inline-${msg.id}'),
      messages: a2ui,
      revision: msg.a2uiRevision,
      enabled: !isGenerating,
      onAction: onSendText == null
          ? null
          : (action) => onSendText!(_a2uiActionMessage(action)),
    );
    if (msg.text.trim().isEmpty && msg.reasoning.isEmpty) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [textBlock, card],
    );
  }

  Widget _buildConfirmNode(BuildContext context, AgentMessage msg) {
    final scheme = Theme.of(context).colorScheme;
    final pending = msg.toolStatus == AgentToolStatus.running;
    final confirmed = msg.toolStatus == AgentToolStatus.done;
    final question = msg.toolDetail ?? msg.text;
    final options = msg.confirmOptions ?? const <String>[];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: pending
            ? scheme.primaryContainer.withValues(alpha: 0.6)
            : scheme.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: pending ? scheme.primary : scheme.outlineVariant,
          width: pending ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                pending
                    ? TablerIcons.help_circle
                    : (confirmed
                          ? TablerIcons.circle_check_filled
                          : TablerIcons.circle_x),
                size: 16,
                color: pending
                    ? scheme.primary
                    : (confirmed ? scheme.primary : scheme.error),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  pending
                      ? question
                      : (msg.toolDetail ?? '已${confirmed ? "确认" : "取消"}'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: pending ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          if (pending && options.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...options.map((opt) => _buildOptionItem(context, msg, opt)),
          ],
          if (pending && options.isEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    onPressed: () => _resolve(context, msg.id, '确认'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                    ),
                    child: const Text('确认'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _resolve(context, msg.id, '取消'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                    ),
                    child: const Text('取消'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOptionItem(
    BuildContext context,
    AgentMessage msg,
    String option,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () => _resolve(context, msg.id, option),
          icon: const Icon(TablerIcons.circle, size: 16),
          label: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              option,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurface),
            ),
          ),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            alignment: Alignment.centerLeft,
            backgroundColor: scheme.surface.withValues(alpha: 0.6),
            side: BorderSide(color: scheme.outlineVariant),
          ),
        ),
      ),
    );
  }

  void _resolve(BuildContext context, String msgId, String choice) {
    final handler = onResolveConfirmation;
    if (handler != null) {
      handler(msgId, choice);
      return;
    }
    final service = ModuleManager.instance.get<AgentService>();
    if (service == null) {
      AppDialogs.showError('Agent 模块未启用');
      return;
    }
    service.resolveConfirmation(msgId, choice);
  }

  /// 工具节点：显式 `showConfigControl`/`showConfigSwitch` 消息渲染为配置控件卡片，
  /// 其余保持原工具胶囊。
  Widget _buildToolOrControl(BuildContext context, AgentMessage msg) {
    // 子 Agent（delegateTasks）：还原任务列表 + 逐任务结果，替代一行工具胶囊。
    if (msg.toolType == AgentToolType.subagent) {
      return SubAgentTasksCard(
        key: SubAgentTasksCard.cardKey(msg.id),
        message: msg,
      );
    }
    final a2ui = _a2uiToolCard(
      msg,
      enabled: !isGenerating,
      onSendText: onSendText,
    );
    if (a2ui != null) return a2ui;
    final spec = controlForInlineCard(msg);
    if (spec == null) return _buildToolChip(context, msg);
    return AgentControlCard(
      key: ValueKey('agent-control-${msg.id}'),
      spec: spec,
      onShowDetail: () => _showToolDetailDialog(context, msg),
    );
  }

  Widget _buildToolChip(BuildContext context, AgentMessage tool) {
    final scheme = Theme.of(context).colorScheme;
    final color = _timelineToolColor(scheme, tool.toolType);
    final isRunning = tool.toolStatus == AgentToolStatus.running;
    final isError = tool.toolStatus == AgentToolStatus.error;

    return GestureDetector(
      onTap: () => _showToolDetailDialog(context, tool),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isError
                  ? TablerIcons.alert_circle
                  : _timelineToolIcon(tool.toolType),
              size: 14,
              color: isError ? scheme.error : color,
            ),
            const SizedBox(width: 4),
            Text(
              _timelineToolLabel(tool.toolType),
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: color, fontWeight: FontWeight.w600),
            ),
            if (isRunning) ...[
              const SizedBox(width: 4),
              SizedBox(
                width: 10,
                height: 10,
                child: AppLoading(
                  size: AppLoadingSize.small,
                  color: color,
                  lightweight: true,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showToolDetailDialog(BuildContext context, AgentMessage tool) {
    _showToolDetailSheet(context, tool);
  }
}

/// 展示工具调用详情（统一底部弹层）。
///
/// 提取为顶层函数，供时间轴与独立工具消息（含配置控件卡片）共用，
/// 保证内联卡片仍可查看原始工具调用参数与结果。
void _showToolDetailSheet(BuildContext context, AgentMessage tool) {
  final detailText = _buildToolDetailText(
    tool,
    _timelineToolLabel(tool.toolType),
  );

  AppSheet.show<void>(
    context: context,
    title: _timelineToolLabel(tool.toolType),
    icon: Icon(_timelineToolIcon(tool.toolType)),
    iconColor: _timelineToolColor(Theme.of(context).colorScheme, tool.toolType),
    content: SelectableText(
      detailText,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    actions: [
      TextButton.icon(
        onPressed: () {
          Clipboard.setData(ClipboardData(text: detailText));
          AppDialogs.showSuccess('工具调用详情已复制到剪贴板');
        },
        icon: const Icon(TablerIcons.copy, size: 16),
        label: const Text('复制'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  );
}

/// 工具调用聚合容器（圆形卡片堆叠/展开动画）——简化版：单工具胶囊卡片
class _ToolBubble extends StatelessWidget {
  final AgentMessage msg;

  const _ToolBubble({required this.msg});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = _toolColorOf(scheme, msg.toolType);
    final isRunning = msg.toolStatus == AgentToolStatus.running;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 16),
        padding: EdgeInsets.zero,
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.85,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: AppSpacing.horizontalMD_verticalSM,
              child: Row(
                children: [
                  isRunning
                      ? const AppLoading(
                          size: AppLoadingSize.small,
                          lightweight: true,
                        )
                      : Icon(
                          msg.toolStatus == AgentToolStatus.error
                              ? TablerIcons.alert_circle
                              : TablerIcons.circle_check,
                          size: 16,
                          color: msg.toolStatus == AgentToolStatus.error
                              ? scheme.error
                              : color,
                        ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Row(
                      children: [
                        Text(
                          _toolLabelOf(msg.toolType),
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: color,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          isRunning ? '执行中...' : '完成',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: msg.toolStatus == AgentToolStatus.error
                                    ? scheme.error
                                    : scheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (msg.downloadStatus != null)
              _buildDownloadProgress(context, msg.downloadStatus!),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadProgress(BuildContext context, DownloadTask task) {
    final total = task.total;
    final count = task.received;
    final progress = total > 0 ? (count / total).clamp(0.0, 1.0) : 0.0;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: LinearProgressIndicator(
          value: progress,
          minHeight: 6,
          backgroundColor: Theme.of(context)
              .colorScheme
              .surfaceContainerHighest,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  static Color _toolColorOf(ColorScheme scheme, AgentToolType? type) =>
      _timelineToolColor(scheme, type);
}

// ---------------------------------------------------------------------------
// 工具图标/标签/颜色（共享）
// ---------------------------------------------------------------------------

// 工具色一律映射到当前主题 ColorScheme 语义角色（适配亮/暗主题）。
// 图标、胶囊、时间轴节点共用同一套 role，节点序号文字使用对应 on* 色保证对比度。
({Color color, Color onColor}) _timelineToolColors(
  ColorScheme scheme,
  AgentToolType? type,
) {
  switch (type) {
    case AgentToolType.search:
    case AgentToolType.install:
    case AgentToolType.update:
    case AgentToolType.fdroid:
    case AgentToolType.installed:
    case AgentToolType.script:
    case AgentToolType.snapshot:
    case AgentToolType.web:
    case AgentToolType.webView:
    case AgentToolType.httpRequest:
    case AgentToolType.requestDebug:
    case AgentToolType.a2ui:
      return (color: scheme.primary, onColor: scheme.onPrimary);
    case AgentToolType.download:
    case AgentToolType.manageDownload:
    case AgentToolType.backup:
    case AgentToolType.theme:
    case AgentToolType.appInfo:
    case AgentToolType.files:
      return (color: scheme.tertiary, onColor: scheme.onTertiary);
    case AgentToolType.manageApp:
    case AgentToolType.webdav:
    case AgentToolType.config:
    case AgentToolType.subagent:
    case AgentToolType.mcp:
    case AgentToolType.confirm:
    case null:
      return (color: scheme.secondary, onColor: scheme.onSecondary);
  }
}

Color _timelineToolColor(ColorScheme scheme, AgentToolType? type) =>
    _timelineToolColors(scheme, type).color;

IconData _timelineToolIcon(AgentToolType? type) {
  switch (type) {
    case AgentToolType.search:
      return TablerIcons.search;
    case AgentToolType.download:
      return TablerIcons.download;
    case AgentToolType.install:
      return TablerIcons.device_mobile_down;
    case AgentToolType.manageApp:
      return TablerIcons.apps_filled;
    case AgentToolType.appInfo:
      return TablerIcons.info_circle;
    case AgentToolType.update:
      return TablerIcons.refresh_dot;
    case AgentToolType.backup:
      return TablerIcons.cloud_upload;
    case AgentToolType.manageDownload:
      return TablerIcons.download;
    case AgentToolType.theme:
      return TablerIcons.palette;
    case AgentToolType.fdroid:
      return TablerIcons.brand_android;
    case AgentToolType.webdav:
      return TablerIcons.cloud;
    case AgentToolType.installed:
      return TablerIcons.circle_check;
    case AgentToolType.config:
      return TablerIcons.settings;
    case AgentToolType.files:
      return TablerIcons.folder;
    case AgentToolType.script:
      return TablerIcons.code;
    case AgentToolType.subagent:
      return TablerIcons.users;
    case AgentToolType.snapshot:
      return TablerIcons.camera;
    case AgentToolType.mcp:
      return TablerIcons.plug_connected;
    case AgentToolType.web:
      return TablerIcons.world;
    case AgentToolType.webView:
      return TablerIcons.browser;
    case AgentToolType.httpRequest:
      return TablerIcons.api;
    case AgentToolType.requestDebug:
      return TablerIcons.bookmark;
    case AgentToolType.a2ui:
      return TablerIcons.layout_grid;
    case null:
    case AgentToolType.confirm:
      return TablerIcons.help_circle;
  }
}

String _timelineToolLabel(AgentToolType? type) {
  switch (type) {
    case AgentToolType.search:
      return '搜索应用';
    case AgentToolType.download:
      return '下载应用';
    case AgentToolType.install:
      return '安装应用';
    case AgentToolType.manageApp:
      return '管理应用';
    case AgentToolType.appInfo:
      return '应用详情';
    case AgentToolType.update:
      return '检查更新';
    case AgentToolType.backup:
      return '备份管理';
    case AgentToolType.manageDownload:
      return '下载管理';
    case AgentToolType.theme:
      return '主题设置';
    case AgentToolType.fdroid:
      return 'F-Droid 仓库';
    case AgentToolType.webdav:
      return 'WebDAV 同步';
    case AgentToolType.installed:
      return '已安装应用';
    case AgentToolType.config:
      return '配置管理';
    case AgentToolType.files:
      return '文件工作区';
    case AgentToolType.script:
      return '用户脚本';
    case AgentToolType.subagent:
      return '子 Agent';
    case AgentToolType.snapshot:
      return '应用快照';
    case AgentToolType.mcp:
      return 'MCP 工具';
    case AgentToolType.web:
      return '联网检索';
    case AgentToolType.webView:
      return '网页调试';
    case AgentToolType.httpRequest:
      return 'HTTP 接口';
    case AgentToolType.requestDebug:
      return '请求调试';
    case AgentToolType.a2ui:
      return '生成界面';
    case null:
    case AgentToolType.confirm:
      return '确认操作';
  }
}

String _toolLabelOf(AgentToolType? type) => _timelineToolLabel(type);

String _buildToolDetailText(AgentMessage msg, String label) {
  final buffer = StringBuffer();
  buffer.writeln('工具：$label');
  if (msg.toolName != null && msg.toolName!.isNotEmpty) {
    buffer.writeln('标识：${msg.toolName}');
  }
  final statusText = switch (msg.toolStatus) {
    AgentToolStatus.running => '执行中',
    AgentToolStatus.done => '完成',
    AgentToolStatus.error => '失败',
    null => '未知',
  };
  buffer.writeln('状态：$statusText');
  if (msg.durationMs != null) {
    buffer.writeln('耗时：${(msg.durationMs! / 1000).toStringAsFixed(2)} s');
  }
  final args = msg.toolArgs;
  if (args != null && args.isNotEmpty) {
    final safeArgs = SecretRedactor.redactJson(args, redactStrings: true);
    buffer.writeln('参数：');
    buffer.writeln(const JsonEncoder.withIndent('  ').convert(safeArgs));
  }
  final result = msg.toolResult ?? msg.toolDetail;
  if (result != null && result.isNotEmpty) {
    buffer.writeln('结果：');
    buffer.writeln(SecretRedactor.redactText(result));
  }
  if (msg.downloadStatus != null) {
    buffer.writeln('下载状态：${_downloadStatusLabel(msg.downloadStatus!.status)}');
  }
  return buffer.toString().trimRight();
}

String _downloadStatusLabel(DownloadStatusEnum status) {
  switch (status) {
    case DownloadStatusEnum.queued:
    case DownloadStatusEnum.connecting:
      return '队列中';
    case DownloadStatusEnum.downloading:
      return '下载中';
    case DownloadStatusEnum.paused:
      return '已暂停';
    case DownloadStatusEnum.completed:
      return '已完成';
    case DownloadStatusEnum.failed:
      return '失败';
    case DownloadStatusEnum.cancelled:
      return '已取消';
  }
}

/// 回复末尾的可点击建议（点击后作为用户消息发送）
class _SuggestionChips extends StatelessWidget {
  final List<AgentSuggestion> suggestions;
  final ValueChanged<String>? onSend;

  const _SuggestionChips({required this.suggestions, this.onSend});

  @override
  Widget build(BuildContext context) {
    final onSend = this.onSend;
    if (onSend == null || suggestions.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      // 28 = 20px 轨道 + 8px 间距，与步骤内容左对齐
      padding: const EdgeInsets.only(left: 28, top: 6, bottom: 4),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [
          for (final suggestion in suggestions)
            ActionChip(
              key: ValueKey('agent-suggestion-${suggestion.sendText}'),
              avatar: Icon(
                TablerIcons.arrow_right,
                size: 16,
                color: scheme.primary,
              ),
              label: Text(suggestion.label),
              onPressed: () => onSend(suggestion.sendText),
            ),
        ],
      ),
    );
  }
}
