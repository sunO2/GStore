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

/// 比较两条历史 URL：忽略 hash 与末尾斜杠。
///
/// 页面常见 `https://a.com/x` 与 `https://a.com/x/`、带锚点等差异，
/// 若按字面比较会误判为新导航，导致前进记录被截断。
bool sameHistoryUrl(String a, String b) {
  String norm(String raw) {
    var value = raw.trim();
    final hash = value.indexOf('#');
    if (hash >= 0) value = value.substring(0, hash);
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  return norm(a) == norm(b);
}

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
  return sameHistoryUrl(urls[index], currentUrl);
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
/// - 与当前记录同页（忽略 hash/末尾斜杠）→ 只更新标题；
/// - 命中相邻记录 → 视为后退/前进，只移动指针；
/// - 仍在同一次加载中（重定向）→ 覆盖当前这条，不新增；
/// - 其它 → 丢掉前进记录后追加，并限制总条数。
BrowserNavStep applyHistoryNavigation({
  required List<BrowserSessionHistoryEntry> history,
  required int index,
  required String url,
  required String title,
  required bool loading,
  required bool entryInLoad,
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
