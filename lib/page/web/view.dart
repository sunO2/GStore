import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/browser/browser_open_requests.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:gstore/core/webview/browser_tab_state.dart';
import 'package:gstore/core/webview/web_page_chat_store.dart';

import 'browser_tab_page.dart';
import 'browser_tabs_sheet.dart';

/// 内置浏览器（AI 回复里的链接、外部跳转都走这里）。
///
/// 地址/搜索（必应建议）、历史、书签、页内查找、夜间模式、电脑模式、
/// 字体大小、查看源码、页面信息、资源嗅探、用户脚本、多标签页。
///
/// 本类是**标签页外壳**：每个标签页是一个独立的 [BrowserTabPage]，
/// 放进 IndexedStack 保活；切换/关闭/新建由这里统一管理。
class WebPage extends StatefulWidget {
  const WebPage({super.key, this.url, this.title});

  /// 要打开的地址；可以是裸域名，内部会补 `https://`。
  final String? url;

  /// 标题栏文案；为空时用网页标题或域名。
  final String? title;

  @override
  State<WebPage> createState() => _WebPageState();
}

/// 一个标签页在外壳里的句柄。
/// shell 侧的标签页句柄：状态（地址/标题/站点色/历史/缩略图）都在
/// [BrowserTabState] 里，这里只额外挂 UI 相关的东西（key、LRU 时钟）。
class _BrowserTabHandle extends BrowserTabState {
  _BrowserTabHandle({
    required super.id,
    super.url,
    super.title,
    super.history,
    super.historyIndex,
    required this.lastUsed,
  });

  final GlobalKey<BrowserTabPageState> key = GlobalKey<BrowserTabPageState>();

  /// 防止同一标签页的截图任务并发重叠。
  bool capturing = false;

  int lastUsed;

  /// 缓存的子树：切标签只改 IndexedStack.index，复用同一个 widget 实例后
  /// Flutter 会跳过该子树的 build，其它标签不再跟着整页重建。
  Widget? child;

  /// [child] 是按哪种状态构建的；挂起状态或标签数量变了才需要重建。
  bool? childSuspended;
  int? childTabCount;

  /// [thumbnail] 是在哪个地址截的；地址没变就不必在挂起前重复截屏。
  String? thumbUrl;
}

class _WebPageState extends State<WebPage> with WidgetsBindingObserver {
  /// 同时保活的 WebView 上限；超出的按 LRU 释放（保留标签页与缩略图）。
  static const int _maxLiveTabs = 5;

  final List<_BrowserTabHandle> _tabs = <_BrowserTabHandle>[];
  final ValueNotifier<List<BrowserTabCardData>> _tabCards =
      ValueNotifier<List<BrowserTabCardData>>(const []);
  int _active = 0;
  int _nextId = 1;
  int _clock = 0;
  Timer? _persistTimer;

  /// 正在落盘（期间各标签页的 meta 刷新不再重排落盘）。
  bool _persisting = false;
  Timer? _thumbTimer;

  /// 延迟执行的 LRU 释放：快速切页/连续新建时先不销毁 WebView。
  Timer? _limitTimer;
  bool _enforcingLimit = false;
  Timer? _workspacePurgeTimer;
  bool _tabsSheetOpen = false;
  _BrowserTabHandle? _lastClosed;
  int _lastClosedIndex = 0;

  /// 浏览器 tab 工作区：懒创建 + 关闭后 30s 回收站。
  final AgentWorkspaceService _agentWorkspace = AgentWorkspaceService();

  /// 空闲抓图防抖：页面标题/URL 稳定 1.2s 后补一张缩略图。
  static const Duration _thumbRefreshDelay = Duration(milliseconds: 1200);

  /// 切页/新建停稳后再做 LRU 淘汰，避免来回切标签时反复销毁/重建 WebView。
  static const Duration _limitEnforceDelay = Duration(milliseconds: 800);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppShellNavigator.browserVisible.addListener(_onBrowserVisibilityChanged);
    unawaited(_restoreTabs().whenComplete(() {
      _attachBrowserRequests();
      _onBrowserVisibilityChanged();
    }));
  }

  /// 切回首页分支时暂停 WebView（保留页面状态，停止脚本/媒体/定时器）。
  void _onBrowserVisibilityChanged() {
    if (!mounted) return;
    final visible = AppShellNavigator.browserVisible.value;
    for (var i = 0; i < _tabs.length; i++) {
      final state = _tabs[i].key.currentState;
      if (state == null) continue;
      if (visible && i == _active) {
        unawaited(state.resumeWebView());
      } else if (!visible) {
        unawaited(state.pauseWebView());
      }
    }
  }

  /// 恢复完成后再监听外部打开请求（恢复期间的请求由 [_onBrowserOpenRequest]
  /// 首次消费，不会丢）。
  void _attachBrowserRequests() {
    if (!mounted) return;
    BrowserOpenRequests.addListener(_onBrowserOpenRequest);
    _onBrowserOpenRequest();
  }

  /// 外部链接/AI 链接：在浏览器常驻分支里新开标签页。
  void _onBrowserOpenRequest() {
    final request = BrowserOpenRequests.consume();
    if (request == null || !mounted) return;
    final url = request.url.trim();
    if (url.isEmpty) return;
    final handle = _createTab(url: url, title: request.title);
    setState(() {
      if (_tabs.isEmpty) {
        _tabs.add(handle);
        _active = 0;
      } else {
        _tabs.insert(_active + 1, handle);
        _active = _tabs.indexOf(handle);
      }
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 400));
    _scheduleEnforceLimit();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台就把会话（含前进/后退记录）落盘，避免进程被杀后丢历史。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(_persistNow());
    }
  }

  /// 回首页分支：不销毁 WebPage/WebView，浏览器状态保留。
  void _goHome() {
    if (!mounted) return;
    AppShellNavigator.showHome();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppShellNavigator.browserVisible
        .removeListener(_onBrowserVisibilityChanged);
    BrowserOpenRequests.removeListener(_onBrowserOpenRequest);
    _persistTimer?.cancel();
    _thumbTimer?.cancel();
    _limitTimer?.cancel();
    _workspacePurgeTimer?.cancel();
    // 退出浏览器时把当前标签页落盘，下次打开继续。
    unawaited(_persistNow());
    _tabCards.dispose();
    super.dispose();
  }

  /// 恢复上次的标签页；外部链接会作为新标签页追加在恢复的会话上。
  Future<void> _restoreTabs() async {
    final session = await BrowserSessionStore.instance.load();
    if (!mounted) return;
    debugPrint('[hist] restore-session '
        '${[
      for (final t in session.tabs)
        '${t.id}:${t.history.length}@${t.historyIndex}'
    ].join(',')}');
    final handles = <_BrowserTabHandle>[];
    final usedIds = <int>{};
    for (final saved in session.tabs) {
      // 复用保存的 id：页面问答会话就是按它绑定的；老数据可能没有 id
      // 或重复，这时重新分配。
      final keepId = saved.id > 0 && !usedIds.contains(saved.id);
      final handle = _createTab(
        id: keepId ? saved.id : null,
        url: saved.url,
        title: saved.title.isEmpty ? null : saved.title,
        history: saved.history,
        historyIndex: saved.historyIndex,
      );
      usedIds.add(handle.id);
      handle.thumbFile = saved.thumbFile;
      // 恢复时先全部挂起，只让活动页真正创建 WebView。
      handle.suspended = true;
      handles.add(handle);
    }
    final externalUrl = (widget.url ?? '').trim();
    if (externalUrl.isNotEmpty) {
      handles.add(_createTab(url: externalUrl, title: widget.title));
    } else if (handles.isEmpty) {
      handles.add(_createTab());
    }
    var active = externalUrl.isNotEmpty
        ? handles.length - 1
        : session.active.clamp(0, handles.length - 1);
    handles[active].suspended = false;
    setState(() {
      _tabs
        ..clear()
        ..addAll(handles);
      _active = active;
    });
    _syncCards();
    _schedulePersist();
    // 清掉已关闭窗口残留的问答会话。
    unawaited(WebPageChatStore.instance.retainOnly(usedIds));
    // 清理没有对应 tab 的工作区；回收站中超过 30s 的也一并清理。
    final liveTabIds = {for (final tab in _tabs) '${tab.id}'};
    unawaited(_agentWorkspace.purgeOrphans(liveTabIds: liveTabIds));
    unawaited(_agentWorkspace.purgeTrash());
    if (session.tabs.isNotEmpty) {
      unawaited(_loadRestoredThumbnails(session.tabs));
    }
  }

  /// 缩略图目录异步可用，读到后补进卡片（不阻塞恢复）。
  Future<void> _loadRestoredThumbnails(
    List<BrowserSessionTab> saved,
  ) async {
    final thumbnails = await BrowserSessionStore.instance.readThumbnails(saved);
    if (!mounted || thumbnails.isEmpty) return;
    for (var index = 0; index < saved.length && index < _tabs.length; index++) {
      final bytes = thumbnails[saved[index].id];
      if (bytes == null) continue;
      _tabs[index].thumbnail = bytes;
      _tabs[index].thumbUrl = _tabs[index].url;
      unawaited(_precache(bytes));
    }
    _syncCards();
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (_tabs.isEmpty) return;
    _persisting = true;
    try {
      for (final tab in _tabs) {
        _refreshTabMeta(tab);
      }
    } finally {
      _persisting = false;
    }
    debugPrint('[hist] persist '
        '${[
      for (final t in _tabs) '${t.id}:${t.history.length}@${t.historyIndex}'
    ].join(',')}');
    await BrowserSessionStore.instance.save(
      tabs: [
        for (final tab in _tabs)
          BrowserSessionTab(
            id: tab.id,
            url: tab.url,
            title: tab.title,
            thumbFile: tab.thumbFile,
            history: tab.history,
            historyIndex: tab.historyIndex,
          ),
      ],
      active: _active,
    );
  }

  /// 抓缩略图并单独落盘，内存里只留小图。
  ///
  /// 原生侧已经缩到 320px 宽并压成 JPEG，Dart 不再解码/重编码；同一标签页不并发。
  Future<void> _captureThumbnail(_BrowserTabHandle tab) async {
    if (tab.capturing) return;
    final state = tab.key.currentState;
    if (state == null) return;
    tab.capturing = true;
    try {
      final capturedUrl = tab.url;
      final bytes = await state.captureThumbnailBytes();
      if (bytes == null || bytes.isEmpty || !mounted) return;
      tab.thumbnail = bytes;
      // 记录截图时所在的地址：中途导航过的话，挂起前还会再补一张。
      tab.thumbUrl = capturedUrl;
      // 先把图解码进 ImageCache，标签页面板打开时就不用现场解码。
      unawaited(_precache(bytes));
      final thumbFile =
          await BrowserSessionStore.instance.saveThumbnail(tab.id, bytes);
      if (!mounted) return;
      tab.thumbFile = thumbFile;
      _syncCards();
      _schedulePersist();
    } finally {
      tab.capturing = false;
    }
  }

  /// 只有当前活动页才值得补图；防抖后如果已经切走就放弃。
  void _scheduleActiveThumbnail(
    _BrowserTabHandle tab, {
    Duration delay = _thumbRefreshDelay,
  }) {
    if (tab.suspended) return;
    _thumbTimer?.cancel();
    _thumbTimer = Timer(delay, () {
      if (!mounted || tab.suspended || _tabs.isEmpty) return;
      if (!identical(_tabs[_active], tab)) return;
      unawaited(_captureThumbnail(tab));
    });
  }

  /// 标签页面板打开后（动画结束）补抓当前页，卡片会通过 tabCards 实时刷新。
  Future<void> _captureActiveAfterSheet() async {
    await Future<void>.delayed(const Duration(milliseconds: 260));
    if (!mounted || !_tabsSheetOpen || _tabs.isEmpty) return;
    final tab = _tabs[_active];
    if (!tab.suspended) await _captureThumbnail(tab);
  }

  Future<void> _precache(Uint8List bytes) async {
    if (!mounted) return;
    try {
      await precacheImage(MemoryImage(bytes), context);
    } catch (_) {
      // 解码失败不影响主流程。
    }
  }

  _BrowserTabHandle _createTab({
    int? id,
    String? url,
    String? title,
    List<BrowserSessionHistoryEntry> history =
        const <BrowserSessionHistoryEntry>[],
    int historyIndex = 0,
  }) {
    final tabId = id ?? _nextId;
    if (tabId >= _nextId) _nextId = tabId + 1;
    final handle = _BrowserTabHandle(
      id: tabId,
      url: url,
      title: title ?? '',
      history: history,
      historyIndex: historyIndex,
      lastUsed: ++_clock,
    );
    // 页面直接改这个对象；shell 负责刷新卡片和落盘（都做了防抖）。
    handle.addListener(() => _onTabChanged(handle));
    return handle;
  }

  void _onTabChanged(_BrowserTabHandle tab) {
    if (!mounted) return;
    _syncCards();
    // 落盘时会顺手刷新各标签页的 meta，会再次触发通知；这里不再重排落盘。
    if (!_persisting) _schedulePersist();
    if (!tab.suspended && _tabs.isNotEmpty && identical(_tabs[_active], tab)) {
      _scheduleActiveThumbnail(tab);
    }
  }

  void _syncCards() {
    _tabCards.value = [
      for (var index = 0; index < _tabs.length; index++)
        BrowserTabCardData(
          index: index,
          title: _tabs[index].title,
          url: _tabs[index].url ?? '',
          thumbnail: _tabs[index].thumbnail,
          active: index == _active,
          suspended: _tabs[index].suspended,
          siteColor: _tabs[index].siteColor,
        ),
    ];
  }

  void _refreshTabMeta(_BrowserTabHandle tab) {
    final state = tab.key.currentState;
    if (state == null) return;
    tab.setLocation(
      url: state.isShowingHome ? null : state.currentUrl,
      title: state.currentTitle,
    );
  }

  Future<void> _newTab() async {
    if (!mounted) return;
    setState(() {
      final handle = _createTab();
      _tabs.insert(_active + 1, handle);
      _active = _tabs.indexOf(handle);
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 500));
    _scheduleEnforceLimit();
  }

  /// 网页里的 `target=_blank` / `window.open`：在相邻位置开新标签页。
  void _openInNewTab(String url) {
    if (!mounted) return;
    final handle = _createTab(url: url);
    setState(() {
      _tabs.insert(_active + 1, handle);
      _active = _tabs.indexOf(handle);
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 500));
    _scheduleEnforceLimit();
  }

  Future<void> _activate(int index) async {
    if (index == _active || index < 0 || index >= _tabs.length) return;
    final outgoing = _tabs[_active];
    _refreshTabMeta(outgoing);
    // 切页不再等待截屏：缩略图由空闲防抖/打开面板时异步补。
    _thumbTimer?.cancel();
    setState(() {
      final target = _tabs[index];
      target.suspended = false;
      target.lastUsed = ++_clock;
      _active = index;
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(
      _tabs[index],
      delay: const Duration(milliseconds: 350),
    );
    _scheduleEnforceLimit();
    final state = _tabs[index].key.currentState;
    if (state != null) {
      if (AppShellNavigator.browserVisible.value) {
        unawaited(state.resumeWebView());
      } else {
        unawaited(state.pauseWebView());
      }
    }
  }

  Future<void> _closeTab(int index) async {
    if (index < 0 || index >= _tabs.length) return;
    if (_tabs.length == 1) {
      await _trashTabWorkspace(_tabs[index].id);
      await BrowserSessionStore.instance.clear();
      await WebPageChatStore.instance.clearAll();
      if (!mounted) return;
      // 关掉最后一个标签页：给浏览器留一个空白新标签页，切回首页分支。
      _resetToNewTab();
      _goHome();
      return;
    }
    final removed = _tabs[index];
    final removedIndex = index;
    setState(() {
      _tabs.removeAt(index);
      if (_active >= _tabs.length) {
        _active = _tabs.length - 1;
      } else if (index < _active) {
        _active -= 1;
      }
      _tabs[_active].suspended = false;
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 500));
    _lastClosed = removed;
    _lastClosedIndex = removedIndex;
    await _trashTabWorkspace(removed.id);
    unawaited(WebPageChatStore.instance.archiveTab(removed.id));
    final title = removed.title.trim();
    AppDialogs.showSuccess(
      '已关闭「${title.isEmpty ? '标签页' : title}」',
      actionLabel: '撤销',
      onAction: () => unawaited(_undoClose()),
    );
    _scheduleEnforceLimit();
  }

  Future<void> _undoClose() async {
    final closed = _lastClosed;
    if (closed == null || !mounted) return;
    _lastClosed = null;
    await _restoreTabWorkspace(closed.id);
    unawaited(WebPageChatStore.instance.restoreTab(closed.id));
    final handle = _createTab(
      id: closed.id,
      url: closed.url,
      title: closed.title,
    );
    handle.thumbnail = closed.thumbnail;
    handle.thumbFile = closed.thumbFile;
    handle.thumbUrl = closed.thumbUrl;
    setState(() {
      final index = _lastClosedIndex.clamp(0, _tabs.length);
      _tabs.insert(index, handle);
      _active = index;
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 500));
    _scheduleEnforceLimit();
  }

  Future<void> _closeAllTabs() async {
    _thumbTimer?.cancel();
    final ok = await AppDialogs.showConfirmSheet(
      title: '关闭全部标签页',
      message: '将关闭所有标签页并回到首页。',
      confirmText: '关闭',
      isDangerous: true,
    );
    if (ok != true || !mounted) return;
    for (final tab in _tabs) {
      await _trashTabWorkspace(tab.id);
    }
    await BrowserSessionStore.instance.clear();
    await WebPageChatStore.instance.clearAll();
    if (!mounted) return;
    _resetToNewTab();
    _goHome();
  }

  /// 清空后保留一个空白标签页；切回首页再回来时浏览器可用。
  void _resetToNewTab() {
    setState(() {
      _tabs
        ..clear()
        ..add(_createTab());
      _active = 0;
    });
    _syncCards();
    _schedulePersist();
  }

  /// 关闭 tab 时把工作区移入回收站；30s 后清理，撤销期间可恢复。
  Future<void> _trashTabWorkspace(int tabId) async {
    try {
      await _agentWorkspace.trashOwnedWorkspace(
        AgentWorkspaceOwnerType.browserTab,
        '$tabId',
      );
    } catch (error) {
      debugPrint('WebPage: 回收 tab 工作区失败 - $error');
    }
    _workspacePurgeTimer?.cancel();
    _workspacePurgeTimer = Timer(const Duration(seconds: 30), () {
      unawaited(_agentWorkspace.purgeTrash());
    });
  }

  Future<void> _restoreTabWorkspace(int tabId) async {
    _workspacePurgeTimer?.cancel();
    try {
      await _agentWorkspace.restoreOwnedWorkspace(
        AgentWorkspaceOwnerType.browserTab,
        '$tabId',
      );
    } catch (error) {
      debugPrint('WebPage: 恢复 tab 工作区失败 - $error');
    }
  }

  /// 超过保活上限时，把最久未使用的非活动标签页挂起。
  ///
  /// 由 [_scheduleEnforceLimit] 延迟触发：快速切标签时不会边切边销毁 WebView，
  /// 等操作停稳后一次把超出的标签都释放掉。
  Future<void> _enforceLimit() async {
    if (_enforcingLimit) return;
    _enforcingLimit = true;
    try {
      while (mounted) {
        final live = _tabs.where((tab) => !tab.suspended).toList();
        if (live.length <= _maxLiveTabs) return;
        final activeId = _tabs[_active].id;
        final candidates = live.where((tab) => tab.id != activeId).toList()
          ..sort((a, b) => a.lastUsed.compareTo(b.lastUsed));
        if (candidates.isEmpty) return;
        final victim = candidates.first;
        _refreshTabMeta(victim);
        // 已经有当前地址的缩略图就不再截屏：原生截图要主线程整页 draw，
        // 每挂起一个标签都截一次会明显抢正在浏览页面的资源。
        final hasThumbnail = victim.thumbnail != null &&
            victim.thumbnail!.isNotEmpty &&
            victim.thumbUrl == victim.url;
        if (!hasThumbnail) {
          await _captureThumbnail(victim);
        }
        if (!mounted) return;
        setState(() => victim.suspended = true);
        _syncCards();
        _schedulePersist();
      }
    } finally {
      _enforcingLimit = false;
    }
  }

  void _scheduleEnforceLimit() {
    _limitTimer?.cancel();
    _limitTimer = Timer(_limitEnforceDelay, () {
      if (mounted) unawaited(_enforceLimit());
    });
  }

  Future<void> _openTabs() async {
    final current = _tabs[_active];
    _refreshTabMeta(current);
    _syncCards();
    if (!mounted) return;
    _thumbTimer?.cancel();
    _tabsSheetOpen = true;
    // 先让面板立即出现；动画结束后再补当前页快照，避免和弹出动画抢线程。
    unawaited(_captureActiveAfterSheet());
    try {
      await showBrowserTabsSheet(
        context,
        cards: _tabCards,
        onSelect: (index) => unawaited(_activate(index)),
        onClose: (index) => unawaited(_closeTab(index)),
        onNewTab: () => unawaited(_newTab()),
        onCloseAll: () => unawaited(_closeAllTabs()),
        onUndo: () => unawaited(_undoClose()),
      );
    } finally {
      _tabsSheetOpen = false;
    }
    if (mounted) _syncCards();
  }

  Widget _buildTab(_BrowserTabHandle tab) {
    // 切标签时 IndexedStack 的 children 会被重新生成；复用同一个 widget 实例，
    // Element 会直接跳过该子树的 build。只有标签增删（tabCount 变）或挂起状态
    // 变化时才真正重建，切页成本从「所有存活标签」降到「目标标签」。
    final cached = tab.child;
    if (cached != null &&
        tab.childSuspended == tab.suspended &&
        tab.childTabCount == _tabs.length) {
      return cached;
    }
    final Widget child;
    if (tab.suspended) {
      child = _SuspendedTab(
        title: tab.title,
        url: tab.url,
        thumbnail: tab.thumbnail,
        onRestore: () => unawaited(_activate(_tabs.indexOf(tab))),
        onClose: () => unawaited(_closeTab(_tabs.indexOf(tab))),
      );
    } else {
      child = BrowserTabPage(
        key: tab.key,
        tab: tab,
        initialUrl: tab.url,
        title: tab.title.isEmpty ? null : tab.title,
        tabCount: _tabs.length,
        onOpenTabs: () => unawaited(_openTabs()),
        onNewTab: () => unawaited(_newTab()),
        onOpenInNewTab: _openInNewTab,
      );
    }
    tab
      ..child = child
      ..childSuspended = tab.suspended
      ..childTabCount = _tabs.length;
    return child;
  }

  /// 系统返回：地址条 → 网页历史 → 退出浏览器。
  ///
  /// 顶栏和底部前进/后退按钮已移除：网页历史交给系统返回，退出浏览器
  /// 通过长按底部「更多」；这里保留历史优先，符合 Android 浏览器习惯。
  void _handleSystemBack() {
    final state = _tabs[_active].key.currentState;
    if (state != null && state.isAddressBarOpen) {
      state.closeAddressBarForBack();
      return;
    }
    if (state != null && state.canGoBackNow) {
      unawaited(state.goBackForBack());
      return;
    }
    if (mounted) _goHome();
  }

  @override
  Widget build(BuildContext context) {
    if (_tabs.isEmpty) {
      // 会话恢复很快（prefs + 小缩略图）；这里不放 spinner，避免无谓的
      // 无限动画，恢复失败时也能直接看到真正的页面。
      return const Scaffold(body: SizedBox.shrink());
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleSystemBack();
      },
      child: IndexedStack(
        // 每页都是 Scaffold，必须拿到紧约束，否则会被压成内容高度。
        sizing: StackFit.expand,
        index: _active.clamp(0, _tabs.length - 1),
        children: [for (final tab in _tabs) _buildTab(tab)],
      ),
    );
  }
}

/// 被释放的标签页占位（正常情况下不会被选中，选中前会先恢复）。
class _SuspendedTab extends StatelessWidget {
  const _SuspendedTab({
    required this.title,
    required this.url,
    required this.thumbnail,
    required this.onRestore,
    required this.onClose,
  });

  final String? title;
  final String? url;
  final Uint8List? thumbnail;
  final VoidCallback onRestore;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final host = Uri.tryParse(url ?? '')?.host ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Text(
          (title == null || title!.trim().isEmpty) ? '标签页' : title!,
        ),
        actions: [
          IconButton(
            tooltip: '关闭标签页',
            icon: const Icon(TablerIcons.x),
            onPressed: onClose,
          ),
        ],
      ),
      body: Center(
        child: InkWell(
          onTap: onRestore,
          borderRadius: AppRadius.allSM,
          child: Padding(
            padding: AppSpacing.allLG,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (thumbnail != null)
                  ClipRRect(
                    borderRadius: AppRadius.allSM,
                    child: Image.memory(
                      thumbnail!,
                      width: 180,
                      fit: BoxFit.cover,
                    ),
                  )
                else
                  Icon(
                    TablerIcons.photo,
                    size: 48,
                    color: scheme.onSurfaceVariant,
                  ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  host.isEmpty ? '已释放的标签页' : host,
                  style: textTheme.titleSmall,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '点按重新加载',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
