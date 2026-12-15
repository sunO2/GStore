import 'browser_session_store.dart';

/// 标签页前进/后退记录的计算结果。
///
/// 只做纯数据计算，方便单测；页面层负责把结果落盘和通知 shell。
class BrowserNavStep {
  const BrowserNavStep({
    required this.history,
    required this.index,
    required this.entryInLoad,
  });

  final List<BrowserSessionHistoryEntry> history;
  final int index;

  /// 本次加载中是否已经记了一条（用于合并重定向链）。
  final bool entryInLoad;
}

/// 规范化历史 URL：去掉空 fragment（单独的 `#`）与末尾斜杠。
///
/// [keepHash] 为 false 时把 hash 整个去掉（用于判断「是不是同一个页面」）。
String _normalizeHistoryUrl(String raw, {bool keepHash = true}) {
  var value = raw.trim();
  final hash = value.indexOf('#');
  if (hash >= 0) {
    final fragment = value.substring(hash + 1);
    if (!keepHash || fragment.isEmpty) value = value.substring(0, hash);
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// 比较两条历史 URL（hash 参与比较：`#/a` 和 `#/b` 是两条路由）。
///
/// 末尾斜杠与空的 `#` 忽略，避免 `https://a.com/x` 与 `https://a.com/x/`
/// 被当成两次导航、前进记录被截断。
bool sameHistoryUrl(String a, String b) =>
    _normalizeHistoryUrl(a) == _normalizeHistoryUrl(b);

/// 两个地址是不是同一个页面（忽略 hash，只看页面本身）。
bool sameHistoryDocument(String a, String b) =>
    _normalizeHistoryUrl(a, keepHash: false) ==
    _normalizeHistoryUrl(b, keepHash: false);

/// 原生栈里的相邻项是不是「当前页面内的另一条路由」。
///
/// Vue/React 的 hash 路由（`/istore/#/a` → `/istore/#/b`）会在原生栈里
/// 生成多条记录，但它们属于同一个页面。这种一步直接交给原生走，
/// 不占用按「页面」记录的历史。
bool isInPageHistoryStep({
  required List<String> urls,
  required int currentIndex,
  required int delta,
  required String currentUrl,
}) {
  final index = currentIndex + delta;
  if (index < 0 || index >= urls.length) return false;
  return sameHistoryDocument(urls[index], currentUrl);
}

/// 在原生历史栈里定位「记录里的目标页」，返回需要移动的步数（负数=后退）。
///
/// 原生栈里可能夹着重定向页（我们记录时合并成了一条），所以允许一次跳过
/// 若干条，只要落点 URL 和记录一致即可。找不到返回 null，交给本地记录跳转。
int? nativeHistorySteps({
  required List<String> urls,
  required int currentIndex,
  required int delta,
  required String targetUrl,
  int maxSkip = 6,
}) {
  if (delta == 0) return null;
  if (currentIndex < 0 || currentIndex >= urls.length) return null;
  for (var step = 1; step <= maxSkip; step++) {
    final index = currentIndex + delta * step;
    if (index < 0 || index >= urls.length) return null;
    if (sameHistoryUrl(urls[index], targetUrl)) return delta * step;
  }
  return null;
}

/// 把一次「导航落定」应用到前进/后退记录上。
///
/// 规则：
/// - 与当前记录同一条（忽略末尾斜杠/空 `#`）→ 只更新标题；
/// - 命中相邻记录 → 视为后退/前进，只移动指针；
/// - 仍在同一次加载中（重定向）→ 覆盖当前这条，不新增；
/// - [lengthDelta] == 0（`history.length` 没变）→ `replaceState` 或
///   replace 路由：改写当前这条，不新增；
/// - 其它 → 丢掉前进记录后追加，并限制总条数。
///
/// [lengthDelta] 由页面层读 `history.length` 得到（未知时传 null），
/// 用来区分 SPA 的 `pushState`（+1）和 `replaceState`（0）。
BrowserNavStep applyHistoryNavigation({
  required List<BrowserSessionHistoryEntry> history,
  required int index,
  required String url,
  required String title,
  required bool loading,
  required bool entryInLoad,
  int? lengthDelta,
  int maxEntries = BrowserSessionTab.maxHistory,
}) {
  final safeIndex = history.isEmpty ? 0 : index.clamp(0, history.length - 1);
  if (history.isEmpty) {
    return BrowserNavStep(
      history: [BrowserSessionHistoryEntry(url: url, title: title)],
      index: 0,
      entryInLoad: loading,
    );
  }
  if (sameHistoryUrl(url, history[safeIndex].url)) {
    final next = List<BrowserSessionHistoryEntry>.of(history);
    next[safeIndex] = BrowserSessionHistoryEntry(
      url: next[safeIndex].url,
      title: title,
    );
    return BrowserNavStep(
        history: next, index: safeIndex, entryInLoad: entryInLoad);
  }
  if (safeIndex > 0 && sameHistoryUrl(history[safeIndex - 1].url, url)) {
    return BrowserNavStep(
        history: history, index: safeIndex - 1, entryInLoad: false);
  }
  if (safeIndex + 1 < history.length &&
      sameHistoryUrl(history[safeIndex + 1].url, url)) {
    return BrowserNavStep(
        history: history, index: safeIndex + 1, entryInLoad: false);
  }
  // 重定向：本次加载中已经记了一条，覆盖它。
  if (loading && entryInLoad) {
    final next = List<BrowserSessionHistoryEntry>.of(history);
    next[safeIndex] = BrowserSessionHistoryEntry(url: url, title: title);
    return BrowserNavStep(history: next, index: safeIndex, entryInLoad: true);
  }
  // SPA 的 replaceState / replace 路由：地址变了但没新增历史条目。
  if (lengthDelta == 0) {
    final next = List<BrowserSessionHistoryEntry>.of(history);
    next[safeIndex] = BrowserSessionHistoryEntry(url: url, title: title);
    return BrowserNavStep(
        history: next, index: safeIndex, entryInLoad: entryInLoad);
  }
  final next = safeIndex + 1 < history.length
      ? history.sublist(0, safeIndex + 1)
      : List<BrowserSessionHistoryEntry>.of(history);
  next.add(BrowserSessionHistoryEntry(url: url, title: title));
  var nextIndex = next.length - 1;
  if (maxEntries > 0 && next.length > maxEntries) {
    final overflow = next.length - maxEntries;
    next.removeRange(0, overflow);
    nextIndex -= overflow;
  }
  return BrowserNavStep(
    history: next,
    index: nextIndex,
    entryInLoad: loading,
  );
}

/// 恢复会话时把「当前地址」对齐到记录里的位置。
///
/// 返回 (history, index)：当前地址不在记录里时补一条，避免恢复后
/// 后退/前进的指针和页面不一致。
({List<BrowserSessionHistoryEntry> history, int index}) alignRestoredHistory({
  required List<BrowserSessionHistoryEntry> restored,
  required int index,
  required String? currentUrl,
  required String title,
}) {
  if (restored.isEmpty) {
    if (currentUrl == null || currentUrl.isEmpty) {
      return (history: const [], index: 0);
    }
    return (
      history: [BrowserSessionHistoryEntry(url: currentUrl, title: title)],
      index: 0,
    );
  }
  final history = List<BrowserSessionHistoryEntry>.of(restored);
  var safeIndex = index.clamp(0, history.length - 1);
  if (currentUrl != null &&
      currentUrl.isNotEmpty &&
      !sameHistoryUrl(history[safeIndex].url, currentUrl)) {
    final at = history.lastIndexWhere(
      (entry) => sameHistoryUrl(entry.url, currentUrl),
    );
    if (at >= 0) {
      safeIndex = at;
    } else {
      history.add(BrowserSessionHistoryEntry(url: currentUrl, title: title));
      safeIndex = history.length - 1;
    }
  }
  return (history: history, index: safeIndex);
}

/// 标签页前进/后退状态控制器。
///
/// 封装页面内历史列表、当前指针、本次加载合并标记与原生 `history.length`
/// 变化量，底层规则仍复用本文件的纯函数 [applyHistoryNavigation] /
/// [alignRestoredHistory]，便于单测且不改变既有行为。
class BrowserTabHistoryController {
  List<BrowserSessionHistoryEntry> _history =
      const <BrowserSessionHistoryEntry>[];
  int _index = 0;

  /// 当前这条记录是不是「本次加载中」新建的；用于把重定向链合并成一条。
  bool _entryInLoad = false;

  /// 上一次读到的 `history.length`；用来区分 SPA 的 push 和 replace。
  int? _nativeHistoryLength;

  List<BrowserSessionHistoryEntry> get history => _history;
  int get index => _index;
  bool get isEmpty => _history.isEmpty;
  int get length => _history.length;

  /// 恢复会话里的前进/后退记录，并保证「当前地址」在记录里。
  void restore({
    required List<BrowserSessionHistoryEntry> restored,
    required int index,
    required String? currentUrl,
    required String title,
  }) {
    final aligned = alignRestoredHistory(
      restored: restored,
      index: index,
      currentUrl: currentUrl,
      title: title,
    );
    _history = aligned.history;
    _index = aligned.index;
    _entryInLoad = false;
    _nativeHistoryLength = null;
  }

  /// 记录一次 `history.length` 读取结果，返回相对上一次的增长量。
  ///
  /// `length` 为 null 时保持上一次值不变；旧逻辑仅在非 null 时更新。
  int? updateNativeHistoryLength(int? length) {
    if (length == null) return null;
    final last = _nativeHistoryLength;
    _nativeHistoryLength = length;
    if (last != null && length >= last) return length - last;
    return null;
  }

  /// 应用一次导航落定。返回记录是否发生需要通知外部的变化。
  bool recordNavigation({
    required String url,
    required String title,
    required bool loading,
    int? lengthDelta,
  }) {
    if (url.isEmpty) return false;
    final step = applyHistoryNavigation(
      history: _history,
      index: _index,
      url: url,
      title: title,
      loading: loading,
      entryInLoad: _entryInLoad,
      lengthDelta: lengthDelta,
      maxEntries: BrowserSessionTab.maxHistory,
    );
    final changed = step.index != _index ||
        step.history.length != _history.length ||
        step.history[_index].title != _history[_index].title;
    _history = step.history;
    _index = step.index;
    _entryInLoad = step.entryInLoad;
    return changed;
  }

  /// 只更新当前记录的标题；有变化返回 true。
  bool updateCurrentTitle(String rawTitle) {
    if (_index < 0 || _index >= _history.length) return false;
    final title = rawTitle.trim();
    if (title.isEmpty || _history[_index].title == title) return false;
    final next = List<BrowserSessionHistoryEntry>.of(_history);
    next[_index] = BrowserSessionHistoryEntry(
      url: next[_index].url,
      title: title,
    );
    _history = next;
    return true;
  }

  /// 本地记录跳转后移动指针（调用方负责边界检查）。
  void jumpTo(int target) {
    if (target < 0 || target >= _history.length) return;
    _index = target;
  }

  /// 页面加载结束：结束「本次加载中」标记。
  void clearEntryInLoad() {
    _entryInLoad = false;
  }
}
