import 'dart:typed_data';

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'browser_session_store.dart';
import 'web_site_color.dart';

/// 一个标签页的运行时状态。
///
/// 地址、标题、站点主题色、前进/后退记录、缩略图都放在同一个对象里：
/// 页面（`BrowserTabPage`）直接写它，shell 和标签页列表直接读它，
/// 不再靠分散的回调把同一份数据抄到几个地方。
///
/// 颜色和「在哪个地址取到的」绑在一起（[siteColorUrl]），换页后可以判断
/// 是否过期——中间页/重定向页不会再沿用上一个页面的颜色。
class BrowserTabState extends ChangeNotifier {
  BrowserTabState({
    required this.id,
    String? url,
    String title = '',
    List<BrowserSessionHistoryEntry> history = const [],
    int historyIndex = 0,
    this.suspended = false,
    this.thumbnail,
    this.thumbFile = '',
  })  : _url = url,
        _title = title,
        _history = history,
        _historyIndex = historyIndex;

  /// 标签页 id（跨重启稳定），页面问答按它绑定会话。
  final int id;

  String? _url;
  String _title;
  String _host = '';
  Color? _siteColor;
  String _siteColorUrl = '';

  /// 当前颜色是这一页现取的（true），还是从域名缓存套上的（false）。
  bool _siteColorFromProbe = false;
  List<BrowserSessionHistoryEntry> _history;
  int _historyIndex;

  /// 超出保活上限后释放 WebView，切回时按 [url] 重新加载。
  bool suspended;

  /// 切换出去时抓的截图，标签页列表用它当缩略图。
  Uint8List? thumbnail;

  /// 缩略图在 `web_tabs/` 下的文件名（持久化用）。
  String thumbFile;

  String? get url => _url;
  String get title => _title;

  /// 当前文档的 host（用于判断「换站了」）。
  String get host => _host;

  Color? get siteColor => _siteColor;

  /// 取到 [siteColor] 时所在的地址。
  String get siteColorUrl => _siteColorUrl;

  /// 颜色是不是当前页面现取到的（false 表示来自缓存）。
  bool get siteColorFromProbe => _siteColorFromProbe;

  /// 底栏 / 状态栏 / 标签卡实际用的底色；null 表示没有站点色（用主题色）。
  Color? get barColor => _siteColor == null ? null : siteBarColor(_siteColor!);

  List<BrowserSessionHistoryEntry> get history => _history;
  int get historyIndex => _historyIndex;

  bool get canGoBack => _historyIndex > 0;
  bool get canGoForward => _historyIndex < _history.length - 1;

  /// 地址 / 标题变化（网页回调）。
  void setLocation({String? url, required String title}) {
    final nextUrl = (url == null || url.trim().isEmpty) ? null : url;
    if (nextUrl == _url && title == _title) return;
    _url = nextUrl;
    _title = title;
    notifyListeners();
  }

  /// 页面切换时调用：刷新 host，并按域名缓存先上色。
  ///
  /// 同一站点的子页面默认保留当前颜色（SPA 内跳转居多），等探测结果再更新。
  void applyLocationColor(String url, Color? cached) {
    final nextHost = siteHostOf(url);
    final sameSite = nextHost == _host;
    _host = nextHost;
    if (sameSite && _siteColor != null) {
      // 颜色仍然是上一页取到的，是否「过期」交给 clearSiteColorIfStale 判断。
      return;
    }
    final nextUrl = cached == null ? '' : url;
    if (_siteColor == cached && _siteColorUrl == nextUrl) return;
    _siteColor = cached;
    _siteColorUrl = nextUrl;
    _siteColorFromProbe = false;
    notifyListeners();
  }

  /// 探测到的站点色；[url] 是取色时所在的页面。
  void setSiteColor(Color? color, {required String url}) {
    final nextUrl = color == null ? '' : url;
    final fromProbe = color != null;
    if (_siteColor == color &&
        _siteColorUrl == nextUrl &&
        _siteColorFromProbe == fromProbe) {
      return;
    }
    _siteColor = color;
    _siteColorUrl = nextUrl;
    _siteColorFromProbe = color != null;
    notifyListeners();
  }

  /// 直接清掉站点色（探测确认这个页面没有主色时用）。
  void clearSiteColor() {
    if (_siteColor == null) return;
    _siteColor = null;
    _siteColorUrl = '';
    _siteColorFromProbe = false;
    notifyListeners();
  }

  /// 换页后颜色已经不属于当前页面（探测也没拿到新颜色）就清掉。
  ///
  /// 只比较「文档」（协议 + host + path），hash/query 变化不清理，
  /// 这样 SPA 路由切换不会闪一下。
  void clearSiteColorIfStale(String url) {
    if (_siteColor == null) return;
    if (isSameSiteDocument(_siteColorUrl, url)) return;
    _siteColor = null;
    _siteColorUrl = '';
    _siteColorFromProbe = false;
    notifyListeners();
  }

  /// 前进/后退记录变化（页面侧维护，shell 负责落盘）。
  void setHistory(List<BrowserSessionHistoryEntry> history, int index) {
    _history = history;
    _historyIndex = index;
    notifyListeners();
  }
}

/// 取 URL 的 host（去掉 `www.`、转小写）；解析不了返回空串。
String siteHostOf(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return '';
  return uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
}

/// 取色脚本的结果是否来自期望的页面。
///
/// 导航过程中 JS 可能还在上一个页面上执行，那样的结果不能记到新域名头上，
/// 否则会把上一页的颜色缓存给新站（切到搜索页还留着旧颜色就是这么来的）。
bool siteColorPayloadMatchesHost(Object? payload, String host) {
  if (payload is! Map) return false;
  final href = payload['href']?.toString().trim() ?? '';
  if (href.isEmpty) return false;
  return siteHostOf(href) == host;
}

/// 两个地址是不是同一个「文档」：忽略 query / hash / 末尾斜杠。
bool isSameSiteDocument(String a, String b) {
  final ua = Uri.tryParse(a.trim());
  final ub = Uri.tryParse(b.trim());
  if (ua == null || ub == null) return a.trim() == b.trim();
  if (ua.host.isEmpty || ub.host.isEmpty) return a.trim() == b.trim();
  String trimPath(String path) {
    var value = path;
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  return ua.scheme == ub.scheme &&
      ua.host.toLowerCase() == ub.host.toLowerCase() &&
      trimPath(ua.path) == trimPath(ub.path);
}
