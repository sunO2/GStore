import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:gstore/core/webview/web_home.dart';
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
class _BrowserTabHandle {
  _BrowserTabHandle({
    required this.id,
    this.url,
    this.title,
    required this.lastUsed,
  });

  final int id;
  final GlobalKey<BrowserTabPageState> key = GlobalKey<BrowserTabPageState>();

  /// 标签页当前地址；为空表示主页（恢复时重新加载主页而不是 gstore.home）。
  String? url;
  String? title;

  /// 切换出去时抓的截图，标签页列表用它当缩略图。
  Uint8List? thumbnail;

  /// 缩略图在 `web_tabs/` 下的文件名（持久化用）。
  String thumbFile = '';

  /// 标签页内的前进/后退记录（持久化用，重启后还能继续后退）。
  List<BrowserSessionHistoryEntry> history =
      const <BrowserSessionHistoryEntry>[];
  int historyIndex = 0;

  /// 超出保活上限后释放 WebView，切回时按 [url] 重新加载。
  bool suspended = false;

  /// 防止同一标签页的截图任务并发重叠。
  bool capturing = false;

  int lastUsed;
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
  Timer? _thumbTimer;
  bool _tabsSheetOpen = false;
  _BrowserTabHandle? _lastClosed;
  int _lastClosedIndex = 0;

  /// 空闲抓图防抖：页面标题/URL 稳定 1.2s 后补一张缩略图。
  static const Duration _thumbRefreshDelay = Duration(milliseconds: 1200);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreTabs());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 退到后台就把会话（含前进/后退记录）落盘，避免进程被杀后丢历史。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      unawaited(_persistNow());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _persistTimer?.cancel();
    _thumbTimer?.cancel();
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
        '${[for (final t in session.tabs) '${t.id}:${t.history.length}@${t.historyIndex}'].join(',')}');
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
    for (final tab in _tabs) {
      _refreshTabMeta(tab);
    }
    debugPrint('[hist] persist '
        '${[for (final t in _tabs) '${t.id}:${t.history.length}@${t.historyIndex}'].join(',')}');
    await BrowserSessionStore.instance.save(
      tabs: [
        for (final tab in _tabs)
          BrowserSessionTab(
            id: tab.id,
            url: tab.url,
            title: tab.title ?? '',
            thumbFile: tab.thumbFile,
            history: tab.history,
            historyIndex: tab.historyIndex,
          ),
      ],
      active: _active,
    );
  }

  /// 抓缩略图（已降采样）并单独落盘，内存里只留小图。
  ///
  /// 截图先拿原始帧，随后在后台异步降采样/编码；同一标签页不并发。
  Future<void> _captureThumbnail(_BrowserTabHandle tab) async {
    if (tab.capturing) return;
    final state = tab.key.currentState;
    if (state == null) return;
    tab.capturing = true;
    try {
      final raw = await state.captureRawScreenshot();
      if (raw == null || raw.isEmpty) return;
      final bytes = await BrowserTabPageState.encodeThumbnail(raw);
      if (bytes == null || bytes.isEmpty || !mounted) return;
      tab.thumbnail = bytes;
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
    return _BrowserTabHandle(
      id: tabId,
      url: url,
      title: title,
      lastUsed: ++_clock,
    )
      ..history = history
      ..historyIndex = historyIndex;
  }

  void _syncCards() {
    _tabCards.value = [
      for (var index = 0; index < _tabs.length; index++)
        BrowserTabCardData(
          index: index,
          title: _tabs[index].title ?? '',
          url: _tabs[index].url ?? '',
          thumbnail: _tabs[index].thumbnail,
          active: index == _active,
          suspended: _tabs[index].suspended,
        ),
    ];
  }

  void _refreshTabMeta(_BrowserTabHandle tab) {
    final state = tab.key.currentState;
    if (state == null) return;
    tab.url = state.isShowingHome ? null : state.currentUrl;
    tab.title = state.currentTitle;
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
    await _enforceLimit();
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
    unawaited(_enforceLimit());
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
    await _enforceLimit();
  }

  Future<void> _closeTab(int index) async {
    if (index < 0 || index >= _tabs.length) return;
    if (_tabs.length == 1) {
      await BrowserSessionStore.instance.clear();
      await WebPageChatStore.instance.clearAll();
      if (!mounted) return;
      // 关掉标签页后就没有浏览器页面了：退到首页（同时把标签页面板一起关掉）。
      Navigator.of(context).popUntil((route) => route.isFirst);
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
    final title = (removed.title ?? '').trim();
    AppDialogs.showSuccess(
      '已关闭「${title.isEmpty ? '标签页' : title}」',
      actionLabel: '撤销',
      onAction: () => unawaited(_undoClose()),
    );
    await _enforceLimit();
  }

  Future<void> _undoClose() async {
    final closed = _lastClosed;
    if (closed == null || !mounted) return;
    _lastClosed = null;
    final handle = _createTab(
      id: closed.id,
      url: closed.url,
      title: closed.title,
    );
    handle.thumbnail = closed.thumbnail;
    handle.thumbFile = closed.thumbFile;
    setState(() {
      final index = _lastClosedIndex.clamp(0, _tabs.length);
      _tabs.insert(index, handle);
      _active = index;
    });
    _syncCards();
    _schedulePersist();
    _scheduleActiveThumbnail(_tabs[_active],
        delay: const Duration(milliseconds: 500));
    await _enforceLimit();
  }

  Future<void> _closeAllTabs() async {
    _thumbTimer?.cancel();
    final ok = await AppDialogs.showConfirmSheet(
      title: '关闭全部标签页',
      message: '将关闭所有标签页并退出浏览器。',
      confirmText: '关闭',
      isDangerous: true,
    );
    if (ok != true || !mounted) return;
    await BrowserSessionStore.instance.clear();
    await WebPageChatStore.instance.clearAll();
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  /// 超过保活上限时，把最久未使用的非活动标签页挂起。
  Future<void> _enforceLimit() async {
    final live = _tabs.where((tab) => !tab.suspended).toList();
    if (live.length <= _maxLiveTabs) return;
    final activeId = _tabs[_active].id;
    final candidates = live.where((tab) => tab.id != activeId).toList()
      ..sort((a, b) => a.lastUsed.compareTo(b.lastUsed));
    if (candidates.isEmpty) return;
    final victim = candidates.first;
    _refreshTabMeta(victim);
    await _captureThumbnail(victim);
    if (!mounted) return;
    setState(() => victim.suspended = true);
    _syncCards();
    _schedulePersist();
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
    if (tab.suspended) {
      return _SuspendedTab(
        title: tab.title,
        url: tab.url,
        thumbnail: tab.thumbnail,
        onRestore: () => unawaited(_activate(_tabs.indexOf(tab))),
        onClose: () => unawaited(_closeTab(_tabs.indexOf(tab))),
      );
    }
    return BrowserTabPage(
      key: tab.key,
      tabId: tab.id,
      initialUrl: tab.url,
      title: tab.title,
      tabCount: _tabs.length,
      initialHistory: tab.history,
      initialHistoryIndex: tab.historyIndex,
      onHistoryChanged: (history, index) {
        tab.history = history;
        tab.historyIndex = index;
        _schedulePersist();
      },
      onOpenTabs: () => unawaited(_openTabs()),
      onNewTab: () => unawaited(_newTab()),
      onOpenInNewTab: _openInNewTab,
      onTabMeta: (url, title) {
        tab.url = isWebHomeUrl(url) ? null : url;
        tab.title = title;
        _schedulePersist();
        if (identical(_tabs[_active], tab)) {
          _scheduleActiveThumbnail(tab);
        }
      },
    );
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
    if (mounted) Navigator.of(context).pop();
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
