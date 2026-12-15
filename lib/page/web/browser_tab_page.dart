import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/webview/web_browser_store.dart';
import 'package:gstore/core/webview/web_favicon_store.dart';
import 'package:gstore/core/webview/browser_nav_history.dart';
import 'package:gstore/core/webview/browser_tab_state.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:gstore/core/webview/web_download.dart';
import 'package:gstore/core/webview/web_search_history_store.dart';
import 'package:gstore/core/webview/web_share.dart';
import 'package:gstore/core/webview/web_site_color.dart';
import 'package:gstore/core/webview/web_site_color_store.dart';
import 'package:gstore/core/webview/web_suggestions.dart';
import 'package:gstore/core/webview/site_permission_runtime.dart';
import 'package:gstore/core/webview/site_permissions_store.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:gstore/core/webview/web_download_saver.dart';
import 'package:gstore/core/webview/webview_models.dart';
import 'package:gstore/core/webview/webview_request_store.dart';
import 'package:gstore/core/webview/webview_scripts.dart';
import 'package:gstore/core/webview/webview_warmup.dart';
import 'package:gstore/core/webview/web_home.dart';
import 'package:gstore/core/webview/web_userscript.dart';
import 'package:gstore/core/webview/web_userscript_store.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:gstore/core/webview/webview_bridge_security.dart';
import 'package:gstore/core/webview/webview_url_normalizer.dart';

import 'web_address_bar.dart';
import 'web_site_permissions.dart';
import 'web_page_chat_sheet.dart';
import 'web_sheets.dart';
import 'web_tools_sheets.dart';
import 'web_userscript_sheets.dart';

/// 单个标签页的浏览内容（不含标签管理）。
///
/// 每个标签页拥有独立的 WebView、地址条、页内查找和用户脚本注入状态；
/// 由 [WebPage] 放进 IndexedStack 保活。
class BrowserTabPage extends StatefulWidget {
  const BrowserTabPage({
    super.key,
    this.initialUrl,
    this.title,
    required this.tab,
    required this.tabCount,
    required this.onOpenTabs,
    required this.onNewTab,
    required this.onOpenInNewTab,
  });

  /// 要打开的地址；可以是裸域名，内部会补 `https://`。为空时从主页开始。
  final String? initialUrl;

  /// 标题栏文案；为空时用网页标题或域名。
  final String? title;

  /// 这个标签页的运行时状态：地址/标题/站点色/历史都写在这一个对象里。
  final BrowserTabState tab;

  /// 当前标签页总数（底部标签按钮上的数字）。
  final int tabCount;

  final VoidCallback onOpenTabs;
  final VoidCallback onNewTab;

  /// 命中 `target=_blank` / `window.open` 时让 shell 开一个新标签页。
  final ValueChanged<String> onOpenInNewTab;

  @override
  State<BrowserTabPage> createState() => BrowserTabPageState();
}

class BrowserTabPageState extends State<BrowserTabPage> {
  static const String _nightCss = '''
html { filter: invert(1) hue-rotate(180deg) !important; background: #111 !important; }
img, video, picture, canvas, svg, iframe {
  filter: invert(1) hue-rotate(180deg) !important;
}
''';

  static const String _resourceScript = r'''
(function () {
  var out = [];
  var seen = {};
  function add(u) {
    if (!u) return;
    if (!/^https?:/i.test(u)) return;
    if (seen[u]) return;
    seen[u] = 1;
    out.push(u);
  }
  document.querySelectorAll('img[src]').forEach(function (e) {
    add(e.currentSrc || e.src);
  });
  document.querySelectorAll('video[src], audio[src], source[src]').forEach(function (e) {
    add(e.src);
  });
  document.querySelectorAll('a[href]').forEach(function (e) {
    var u = e.href;
    if (/\.(apk|zip|pdf|mp4|webm|mp3|m4a|png|jpe?g|gif|webp|svg)(\?|$)/i.test(u)) add(u);
  });
  return JSON.stringify(out.slice(0, 100));
})();
''';

  InAppWebViewController? _controller;

  /// 入口原始地址。
  late final String _rawUrl = (widget.initialUrl ?? '').trim();

  /// 从外部/地址栏打开的 `.user.js`：不加载源码，直接走安装确认。
  late final bool _startsWithUserScript = looksLikeUserScriptUrl(_rawUrl);

  /// 没有传 url（点「主页」/ 新标签页）时从内置主页开始。
  late final bool _startsAtHome = _rawUrl.isEmpty || _startsWithUserScript;
  late final String? _initialUrl =
      _startsAtHome ? null : normalizeWebViewUrl(widget.initialUrl);

  WebHomeConfig _homeConfig = WebHomeConfig.defaults;
  bool _homeReady = false;

  String _currentUrl = '';

  /// WebView 原生历史栈的前进/后退可用性（SPA 页内路由只存在于原生栈）。
  bool _canGoBack = false;
  bool _canGoForward = false;
  String _pageTitle = '';
  double _progress = 0;
  // WebView 首次创建（系统 WebView 冷启动）期间不会有任何回调，
  // 先按加载中处理，避免用户看到空白页。
  bool _loading = true;

  /// 当前显示的是不是主页（内置 / 在线主题 / 本地 HTML）。
  bool _atHome = false;

  /// 命中当前页面的用户脚本（用于导航头角标与「本页脚本」面板）。
  List<WebUserScript> _pageScripts = const [];
  bool _scriptsReady = false;

  /// 每个脚本一枚 token，只出现在注入脚本的闭包里；桥调用据此反查脚本。
  final Map<String, String> _userScriptTokens = <String, String>{};

  /// 内建 JS Bridge 的每标签页能力令牌：只注入主框架脚本闭包，页面拿不到。
  final String _bridgeToken = newWebViewBridgeToken();

  /// `blob:` 下载的分片缓冲与 Dart 端边界守卫（20MB / 分片数 / id 生命周期）。
  final BlobTransferGuard _blobTransfers = BlobTransferGuard();
  bool _isBookmarked = false;

  /// 标签页内的前进/后退记录。WebView 重启后原生栈是空的，
  /// 靠这份记录继续后退/前进（也持久化到会话里）。
  List<BrowserSessionHistoryEntry> _history =
      const <BrowserSessionHistoryEntry>[];
  int _historyIndex = 0;

  /// 当前这条记录是不是「本次加载中」新建的；用于把重定向链合并成一条，
  /// 而不是每次 302 都记一条（termux.dev/ → termux.dev/en/ 之类）。
  bool _historyEntryInLoad = false;

  /// 上一次读到的 `history.length`；用来区分 SPA 的 push 和 replace。
  int? _nativeHistoryLength;

  static const int _maxHistoryEntries = BrowserSessionTab.maxHistory;

  WebViewSettings _settings = WebViewSettings.defaults;
  bool _settingsReady = false;

  /// 页面问答直接操作当前 WebView 时捕获的请求/控制台日志。
  final WebViewRequestStore _toolRequests = WebViewRequestStore();
  final List<WebViewConsoleEntry> _toolLogs = <WebViewConsoleEntry>[];
  bool _toolCaptureEnabled = false;
  bool _toolHookAdded = false;
  Completer<void>? _toolLoad;

  /// 页面问答打开期间给 sheet 推送实时 URL/标题（AI 跳转后 header 跟着变）。
  ValueNotifier<({String url, String title})>? _pageChatMeta;

  /// 页面下滑时收起底部操作区，上滑时展开。
  bool _bottomBarHidden = false;

  /// 正在等待用户输入的 HTTP 认证；并发 challenge 共用一个弹层。
  Future<HttpAuthResponse>? _pendingHttpAuth;

  bool _addressVisible = false;

  /// 取色节流：同一域名 1.5s 内只探测一次。
  String _siteColorProbeHost = '';
  DateTime? _siteColorProbeAt;

  /// 取色请求序号：切页后丢弃过期结果。
  int _siteColorRequestId = 0;

  bool _findVisible = false;
  bool _findHasQuery = false;
  final TextEditingController _findController = TextEditingController();
  final FocusNode _findFocus = FocusNode();

  /// 内置主页模板（`assets/web/home.html`）。
  String _homeTemplate = '';

  /// 构建好的 WebView。`initial*` 参数只在创建时生效，页面自身的 setState
  /// （加载进度、标题、底栏收起等）不应该反复构造 platform view、序列化设置
  /// 和注入脚本，所以这里只建一次。
  InAppWebView? _webView;

  /// 内置主页 HTML 缓存（按主题缓存，重建 WebView/重新回主页时不用重拼）。
  String? _homeDocumentCache;
  ColorScheme? _homeDocumentScheme;
  bool? _homeDocumentDark;

  @override
  void initState() {
    super.initState();
    // 标签页状态（地址/标题/站点色/历史）是唯一数据源，外部（取色、前进后退、
    // 标签页卡片）改了它，这里就刷新一次，不依赖「碰巧来了个 setState」。
    widget.tab.addListener(_onTabStateChanged);
    _restoreHistory();
    _atHome = _startsAtHome;
    _currentUrl = _initialUrl ?? (_startsAtHome ? kWebHomeOrigin : '');
    _isBookmarked = WebBrowserStore.instance.isBookmarked(_currentUrl);
    WebBrowserStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() {
        _isBookmarked = WebBrowserStore.instance.isBookmarked(_currentUrl);
      });
    });
    WebViewSettingsStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() {
        _settings = WebViewSettingsStore.instance.settings;
        _settingsReady = true;
      });
    });
    unawaited(WebSearchHistoryStore.instance.load());
    unawaited(
      WebSiteColorStore.instance.load().then((_) {
        if (!mounted) return;
        _syncSiteColorCache(_currentUrl);
        setState(() {});
      }),
    );
    if (_startsWithUserScript) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_installUserScript(_rawUrl));
      });
    }
    unawaited(WebFaviconStore.instance.load());
    WebUserScriptStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() {
        _scriptsReady = true;
        _pageScripts = WebUserScriptStore.instance.scriptsForUrl(
          _currentUrl.isEmpty ? null : _currentUrl,
        );
      });
    });
    _prepareHome();
  }

  /// 启动主页：配置 + 内置模板都准备好之后再创建 WebView，避免先闪一下
  /// 默认主页再跳到用户配置的在线主题。
  Future<void> _prepareHome() async {
    if (!_startsAtHome) {
      _homeReady = true;
      unawaited(
        WebHomeStore.instance.load().then((_) {
          if (mounted) {
            setState(() => _homeConfig = WebHomeStore.instance.config);
          }
        }),
      );
      return;
    }
    await WebHomeStore.instance.load();
    final config = WebHomeStore.instance.config;
    if (_startsAtHome && config.entryUrl == null) {
      try {
        _homeTemplate = await primeWebHomeTemplate();
      } catch (error) {
        debugPrint('WebPage: 读取内置主页失败 - $error');
      }
    }
    if (!mounted) return;
    setState(() {
      _homeConfig = config;
      _homeReady = true;
      _atHome = _startsAtHome;
      _currentUrl = _initialUrl ?? (_atHome ? _homeAddress : '');
    });
  }

  @override
  void dispose() {
    widget.tab.removeListener(_onTabStateChanged);
    // 销毁后让所有进行中的异步回调失效，并清掉分片下载/脚本令牌/抓包缓存。
    _siteColorRequestId++;
    _blobTransfers.clear();
    _userScriptTokens.clear();
    _toolRequests.clear();
    _toolLogs.clear();
    _toolCaptureEnabled = false;
    _toolHookAdded = false;
    _pageChatMeta = null;
    final pendingLoad = _toolLoad;
    if (pendingLoad != null && !pendingLoad.isCompleted) {
      pendingLoad.completeError(StateError('页面已关闭'));
      // 若 _toolOpen 尚未走到 await load.future，先挂一个忽略监听，避免
      // Completer 错误在销毁时序里变成未处理异步异常。
      pendingLoad.future.ignore();
    }
    _toolLoad = null;
    _controller = null;
    _webView = null;
    _findController.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  void _onTabStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// 当前地址（shell 用来做标签页卡片）。
  String get currentUrl => _currentUrl;

  /// 当前标题（shell 用来做标签页卡片）。
  String get currentTitle => _displayTitle;

  bool get isShowingHome => _atHome;

  /// 地址条是否打开（系统返回先关地址条）。
  bool get isAddressBarOpen => _addressVisible;

  bool get canGoBackNow =>
      _atHome ? _history.isNotEmpty : (_canGoBack || _historyIndex > 0);

  bool get canGoForwardNow =>
      !_atHome && (_canGoForward || _historyIndex + 1 < _history.length);

  /// 后退：优先让 WebView 在原生历史栈里走（有 BFCache，不重新请求），
  /// 原生栈对不上（重启恢复、重定向页）才用本地记录重新加载。
  Future<void> goBackForBack() async {
    if (_atHome) {
      // 主页不占历史记录：后退回到进主页之前的那个网页。
      if (_history.isEmpty) return;
      final target = _historyIndex.clamp(0, _history.length - 1);
      final controller = _controller;
      final native =
          controller == null ? null : await _nativeHistory(controller);
      final steps = native == null
          ? null
          : nativeHistorySteps(
              urls: native.urls,
              currentIndex: native.currentIndex,
              delta: -1,
              targetUrl: _history[target].url,
            );
      if (steps != null) {
        await controller!.goBackOrForward(steps: steps);
        return;
      }
      await _loadHistoryUrl(target);
      return;
    }
    await _navigateHistory(-1);
  }

  Future<void> goForward() => _navigateHistory(1);

  Future<void> _navigateHistory(int delta) async {
    final controller = _controller;
    final native = controller == null ? null : await _nativeHistory(controller);
    if (native != null) {
      // 1) 同一页面内的路由（Vue hash / 同文档 pushState）：直接走原生，
      //    不占用按「页面」记录的历史。
      if (isInPageHistoryStep(
        urls: native.urls,
        currentIndex: native.currentIndex,
        delta: delta,
        currentUrl: _currentUrl,
      )) {
        await controller!.goBackOrForward(steps: delta);
        return;
      }
      // 2) 记录里的上一页/下一页，允许跳过重定向中间页。
      final target = _historyIndex + delta;
      if (target >= 0 && target < _history.length) {
        final steps = nativeHistorySteps(
          urls: native.urls,
          currentIndex: native.currentIndex,
          delta: delta,
          targetUrl: _history[target].url,
        );
        if (steps != null) {
          await controller!.goBackOrForward(steps: steps);
          return;
        }
      }
    }
    // 3) 原生栈对不上（重启恢复、重定向页）：用记录重新加载。
    await _jumpHistory(delta);
  }

  Future<({List<String> urls, int currentIndex})?> _nativeHistory(
    InAppWebViewController controller,
  ) async {
    try {
      final history = await controller.getCopyBackForwardList();
      final items = history?.list;
      if (items == null) return null;
      return (
        urls: [for (final item in items) item.url?.toString() ?? ''],
        currentIndex: history?.currentIndex ?? -1,
      );
    } catch (_) {
      return null;
    }
  }

  /// 刷新原生前进/后退可用状态（SPA 页内路由只存在于原生栈）。
  Future<void> _syncNativeHistory(InAppWebViewController controller) async {
    final back = await controller.canGoBack();
    final forward = await controller.canGoForward();
    if (!mounted) return;
    if (back == _canGoBack && forward == _canGoForward) return;
    setState(() {
      _canGoBack = back;
      _canGoForward = forward;
    });
  }

  /// 用本地历史记录跳转（WebView 原生栈已经到底 / 重启后为空）。
  Future<void> _jumpHistory(int delta) =>
      _loadHistoryUrl(_historyIndex + delta);

  /// 用本地记录里的地址重新加载（原生栈对不上时的兜底）。
  Future<void> _loadHistoryUrl(int target) async {
    if (target < 0 || target >= _history.length) return;
    final controller = _controller;
    if (controller == null) return;
    _historyIndex = target;
    _notifyHistory();
    if (mounted) setState(() {});
    await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(_history[target].url)));
  }

  /// 恢复会话里的前进/后退记录，并保证「当前地址」在记录里。
  void _restoreHistory() {
    final tab = widget.tab;
    final aligned = alignRestoredHistory(
      restored: tab.history,
      index: tab.historyIndex,
      currentUrl: _initialUrl,
      title: widget.title ?? tab.title,
    );
    _history = aligned.history;
    _historyIndex = aligned.index;
  }

  /// 导航落定后更新记录。先读一下 `history.length`：SPA 的 `replaceState`
  /// 也会触发 onUpdateVisitedHistory，但不会新增条目，不能当成新页面。
  Future<void> _recordNavigationWithLength(
    InAppWebViewController controller,
    String? rawUrl, {
    required bool isReload,
  }) async {
    int? delta;
    if (!isReload) {
      final length = await _readHistoryLength(controller);
      if (length != null) {
        final last = _nativeHistoryLength;
        _nativeHistoryLength = length;
        if (last != null && length >= last) delta = length - last;
      }
    }
    if (!mounted) return;
    _recordTabNavigation(rawUrl, isReload: isReload, lengthDelta: delta);
  }

  Future<int?> _readHistoryLength(InAppWebViewController controller) async {
    try {
      final value =
          await controller.evaluateJavascript(source: 'history.length');
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '');
    } catch (_) {
      return null;
    }
  }

  /// 导航落定后更新标签页内的前进/后退记录。
  void _recordTabNavigation(
    String? rawUrl, {
    bool isReload = false,
    int? lengthDelta,
  }) {
    final url = rawUrl?.trim() ?? '';
    if (url.isEmpty || isWebHomeUrl(url)) return;
    if (isReload) {
      _updateCurrentHistoryTitle();
      return;
    }
    final step = applyHistoryNavigation(
      history: _history,
      index: _historyIndex,
      url: url,
      title: _pageTitle,
      loading: _loading,
      entryInLoad: _historyEntryInLoad,
      lengthDelta: lengthDelta,
      maxEntries: _maxHistoryEntries,
    );
    final changed = step.index != _historyIndex ||
        step.history.length != _history.length ||
        step.history[_historyIndex].title != _history[_historyIndex].title;
    _history = step.history;
    _historyIndex = step.index;
    _historyEntryInLoad = step.entryInLoad;
    if (changed) _notifyHistory();
  }

  void _updateCurrentHistoryTitle() {
    if (_historyIndex < 0 || _historyIndex >= _history.length) return;
    final title = _pageTitle.trim();
    if (title.isEmpty || _history[_historyIndex].title == title) return;
    final next = List<BrowserSessionHistoryEntry>.of(_history);
    next[_historyIndex] = BrowserSessionHistoryEntry(
      url: next[_historyIndex].url,
      title: title,
    );
    _history = next;
    _notifyHistory();
  }

  void _notifyHistory() {
    widget.tab.setHistory(List.unmodifiable(_history), _historyIndex);
  }

  void closeAddressBarForBack() {
    if (_addressVisible) _closeAddressBar();
  }

  /// 缩略图截图宽度（点）：卡片只有半屏宽，320 已经足够清晰。
  ///
  /// 不按 devicePixelRatio 折算：iOS 的 snapshotWidth 单位是点、Android
  /// 会再乘 pixelRatio，取 320 两边都能保证至少 320 物理像素宽。
  static const int thumbnailSnapshotWidth = 320;

  /// 缩略图 JPEG 质量（卡片尺寸下肉眼几乎无差别，压缩快很多）。
  static const int _thumbnailJpegQuality = 82;

  /// 抓当前页的缩略图字节：让原生侧缩到 [thumbnailSnapshotWidth] 宽并压成
  /// JPEG，Dart 侧不再解码全尺寸 PNG 再重编码。
  ///
  /// 原生实现是在 Android 主线程 `webView.draw()` 后压缩；全尺寸 PNG
  /// （1080×2400 位图 + PNG 100）会和 UI/合成抢线程，是切页卡顿的来源之一。
  Future<Uint8List?> captureThumbnailBytes() async {
    final controller = _controller;
    if (controller == null || !mounted) return null;
    try {
      return await controller
          .takeScreenshot(
            screenshotConfiguration: ScreenshotConfiguration(
              snapshotWidth: thumbnailSnapshotWidth.toDouble(),
              compressFormat: CompressFormat.JPEG,
              quality: _thumbnailJpegQuality,
            ),
          )
          .timeout(const Duration(milliseconds: 900), onTimeout: () => null);
    } catch (error) {
      debugPrint('WebPage: 截屏失败 - $error');
      return null;
    }
  }

  /// 只抓原始截屏（平台调用），不做解码/编码。
  ///
  /// 切换标签时先拿到这一帧就可以立刻切页，降采样/PNG 编码放到后台异步做，
  /// 避免整页快照拖慢标签切换。带超时，截屏卡住时不阻塞交互。
  Future<Uint8List?> captureRawScreenshot() async {
    final controller = _controller;
    if (controller == null) return null;
    try {
      return await controller
          .takeScreenshot()
          .timeout(const Duration(milliseconds: 900), onTimeout: () => null);
    } catch (error) {
      debugPrint('WebPage: 截屏失败 - $error');
      return null;
    }
  }

  /// 缩略图降采样 + PNG 编码（纯引擎侧异步处理，可在切页后继续）。
  static Future<Uint8List?> encodeThumbnail(
    Uint8List raw, {
    int targetWidth = 320,
  }) async {
    try {
      final codec = await ui.instantiateImageCodec(
        raw,
        targetWidth: targetWidth,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      frame.image.dispose();
      codec.dispose();
      return data?.buffer.asUint8List();
    } catch (error) {
      debugPrint('WebPage: 缩略图编码失败 - $error');
      return null;
    }
  }

  /// 兼容入口：截屏 + 编码（挂起标签页等确需完整结果的场景）。
  Future<Uint8List?> captureThumbnail({int targetWidth = 320}) async {
    final raw = await captureRawScreenshot();
    if (raw == null || raw.isEmpty) return null;
    return encodeThumbnail(raw, targetWidth: targetWidth);
  }

  void _onPageScroll(dynamic yRaw, dynamic dirRaw) {
    if (!mounted) return;
    final y =
        yRaw is num ? yRaw.toDouble() : double.tryParse('${yRaw ?? ''}') ?? 0;
    final dir =
        dirRaw is num ? dirRaw.toInt() : int.tryParse('${dirRaw ?? ''}') ?? 0;
    final hidden = y <= 4
        ? false
        : (dir > 0 ? true : (dir < 0 ? false : _bottomBarHidden));
    if (hidden != _bottomBarHidden) {
      setState(() => _bottomBarHidden = hidden);
    }
  }

  void _notifyMeta() {
    if (!mounted) return;
    _pageChatMeta?.value = (url: _currentUrl, title: _displayTitle);
    widget.tab.setLocation(
      url: _atHome ? null : _currentUrl,
      title: _displayTitle,
    );
  }

  Brightness? _lastBrightness;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = Theme.of(context).brightness;
    final changed = _lastBrightness != null && _lastBrightness != brightness;
    _lastBrightness = brightness;
    if (changed && _atHome && _controller != null) {
      _applyHomeTheme();
    }
  }

  InAppWebViewSettings _webViewSettings({int? textZoom, String? userAgent}) =>
      InAppWebViewSettings(
        javaScriptEnabled: _settings.javaScriptEnabled,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        mediaPlaybackRequiresUserGesture: true,
        allowFileAccess: _homeConfig.mode == WebHomeMode.local,
        allowContentAccess: false,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: _settings.thirdPartyCookies,
        cacheEnabled: _settings.cacheEnabled,
        blockNetworkImage: !_settings.loadImages,
        safeBrowsingEnabled: true,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
        textZoom: textZoom ?? _settings.textZoom,
        userAgent: userAgent ?? _settings.effectiveUserAgent,
        // 网页问答打开时才开启 XHR 拦截，避免日常浏览的无谓开销。
        useShouldInterceptAjaxRequest: _toolCaptureEnabled,
        interceptOnlyAsyncAjaxRequests: true,
        // TLHC（SurfaceAndroidView）而不是默认的 HC/ExpensiveAndroidView。
        // HC 会把 Flutter Raster 线程和 Platform 线程合并，叠层动画/弹层明显卡；
        // Android 14+ 若开启 HCPP，会在 TLHC 基础上升级为 HCPP。
        useHybridComposition: false,
      );

  String get _displayTitle {
    if (_atHome) return '新标签页';
    final explicit = widget.title?.trim();
    if (_pageTitle.trim().isNotEmpty) return _pageTitle.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final host = Uri.tryParse(_currentUrl)?.host ?? '';
    return host.isEmpty ? '浏览器' : host;
  }

  String get _host {
    if (_atHome) return '';
    final uri = Uri.tryParse(_currentUrl);
    if (uri == null || uri.host.isEmpty) return _currentUrl;
    return uri.host;
  }

  // ==================== 主页 ====================

  /// 当前主页地址：内置主页是伪 origin，在线主题/本地 HTML 是真实地址。
  String get _homeAddress {
    return _homeConfig.entryUrl ?? kWebHomeOrigin;
  }

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  /// 把 App 主题映射成主页的 CSS 变量，保证主页和 App 观感一致。
  Map<String, String> _homeThemeCss() {
    final scheme = Theme.of(context).colorScheme;
    String css(Color color) =>
        '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    return {
      '--bg': css(scheme.surface),
      '--surface': css(scheme.surfaceContainer),
      '--surface-2': css(scheme.surfaceContainerHigh),
      '--fg': css(scheme.onSurface),
      '--muted': css(scheme.onSurfaceVariant),
      '--primary': css(scheme.primary),
      '--outline': css(scheme.outlineVariant),
    };
  }

  bool _isHomeAddress(String? url) => isAllowedHomeUrl(
        url,
        homeOrigin: kWebHomeOrigin,
        builtin: _homeConfig.mode == WebHomeMode.builtin,
        entryUrl: _homeConfig.entryUrl,
      );

  bool _isAllowedCurrentDocument() => isAllowedDocumentUrl(
        _currentUrl,
        homeOrigin: kWebHomeOrigin,
        builtinHome: _homeConfig.mode == WebHomeMode.builtin,
        homeEntryUrl: _homeConfig.entryUrl,
      );

  /// 内建桥接只接受主框架文档来源：普通 http(s) 页面或应用主页。
  bool _isBridgeDocumentAllowed() => mounted && _isAllowedCurrentDocument();

  bool _checkBridgeToken(Object? token) =>
      mounted && isValidBridgeToken(token, _bridgeToken);

  bool _isHomeDocumentAllowed() =>
      mounted && _atHome && _isHomeAddress(_currentUrl);

  /// 构建内置主页文档（主题变量直接写进首帧，避免闪白）。
  String _buildHomeDocument() {
    if (_homeTemplate.isEmpty) return '';
    final scheme = Theme.of(context).colorScheme;
    final dark = _isDark;
    final cached = _homeDocumentCache;
    if (cached != null &&
        _homeDocumentScheme == scheme &&
        _homeDocumentDark == dark) {
      return cached;
    }
    final html = buildWebHomeHtml(css: _homeThemeCss(), dark: dark);
    _homeDocumentCache = html;
    _homeDocumentScheme = scheme;
    _homeDocumentDark = dark;
    return html;
  }

  InAppWebViewInitialData? _initialHomeData() {
    if (!_atHome) return null;
    if (_homeConfig.entryUrl != null) return null;
    final html = _buildHomeDocument();
    if (html.isEmpty) return null;
    return InAppWebViewInitialData(
      data: html,
      baseUrl: WebUri(kWebHomeOrigin),
      historyUrl: WebUri(kWebHomeOrigin),
    );
  }

  /// 回到主页（更多菜单 / 刷新主页时调用）。
  Future<void> _openHome() async {
    await WebHomeStore.instance.load(force: true);
    if (!mounted) return;
    final config = WebHomeStore.instance.config;
    final controller = _controller;
    _blobTransfers.clear();
    setState(() {
      _homeConfig = config;
      _atHome = true;
      _currentUrl = config.entryUrl ?? kWebHomeOrigin;
      _loading = true;
      _progress = 0;
      _isBookmarked = false;
    });
    if (controller == null) return;
    if (config.entryUrl == null) {
      if (_homeTemplate.isEmpty) {
        try {
          _homeTemplate = await primeWebHomeTemplate();
        } catch (error) {
          debugPrint('WebPage: 读取内置主页失败 - $error');
        }
      }
      if (!mounted) return;
      await controller.loadData(
        data: _buildHomeDocument(),
        baseUrl: WebUri(kWebHomeOrigin),
        historyUrl: WebUri(kWebHomeOrigin),
        mimeType: 'text/html',
        encoding: 'utf-8',
      );
      return;
    }
    if (config.mode == WebHomeMode.local) {
      // 本地 HTML 需要相对资源（css/js/图片），只在用户显式选择本地模式时
      // 打开 file:// 访问；远程页面仍然会被 shouldOverrideUrlLoading 拦住。
      await controller.setSettings(settings: _webViewSettings());
    }
    await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(config.entryUrl!)));
  }

  /// 主题变化时把新的变量推给已打开的主页。
  Future<void> _applyHomeTheme() async {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;
    final payload = jsonEncode({
      'dark': _isDark,
      'css': _homeThemeCss(),
    });
    try {
      await controller.evaluateJavascript(
        source: 'window.__gstoreHome && window.__gstoreHome.setTheme($payload);',
      );
    } catch (error) {
      debugPrint('WebPage: 同步主页主题失败 - $error');
    }
  }

  /// 分批抓 favicon（每次 3 个并发），抓到后推给主页替换首字母块。
  Future<void> _warmFavicons(List<String> hosts) async {
    const batchSize = 3;
    for (var start = 0; start < hosts.length; start += batchSize) {
      if (!mounted) return;
      final end =
          start + batchSize > hosts.length ? hosts.length : start + batchSize;
      await Future.wait([
        for (final host in hosts.sublist(start, end)) _warmFavicon(host),
      ]);
    }
  }

  Future<void> _warmFavicon(String host) async {
    if (!WebFaviconStore.instance.needsFetch(host)) return;
    final ok = await WebFaviconStore.instance.fetch(host);
    if (!ok || !mounted) return;
    final icon = WebFaviconStore.instance.dataUriFor(host);
    final controller = _controller;
    if (icon == null || controller == null) return;
    try {
      await controller.evaluateJavascript(
        source: 'window.__gstoreHome && window.__gstoreHome.setIcon('
            '${jsonEncode(host)}, ${jsonEncode(icon)});',
      );
    } catch (_) {
      // 页面已经切走：忽略。
    }
  }

  /// 主页拉取的数据：常用网站（按 host 聚合历史）+ 书签 + 主题 + 引擎名。
  Map<String, Object?> _homeData() {
    if (!mounted) return const {};
    final counts = <String, int>{};
    final latest = <String, WebPageEntry>{};
    for (final entry in WebBrowserStore.instance.history) {
      final host = entry.host.toLowerCase();
      if (host.isEmpty) continue;
      // WebView 的错误页也会被记成一次访问（标题是「网页无法打开」），
      // 这类条目放进常用网站只会得到一个打不开的入口。
      if (_isErrorPageTitle(entry.title)) continue;
      counts[host] = (counts[host] ?? 0) + 1;
      latest.putIfAbsent(host, () => entry);
    }
    final hosts = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    Map<String, Object?> item(WebPageEntry entry) => {
          'url': entry.url,
          'title': entry.title,
          'host': entry.host,
        };
    final shortcuts = [for (final host in hosts.take(8)) latest[host]!];
    // 没缓存的图标后台补抓，抓到一张就推一张给页面。
    unawaited(_warmFavicons([for (final entry in shortcuts) entry.host]));
    return {
      'engine': kSearchEngineLabels[_settings.searchEngine] ?? '必应',
      'placeholder': '搜索或输入网址',
      'shortcuts': [
        for (final entry in shortcuts)
          {
            ...item(entry),
            'icon': WebFaviconStore.instance.dataUriFor(entry.host),
          },
      ],
      'bookmarks': [
        for (final entry in WebBrowserStore.instance.bookmarks.take(8))
          item(entry),
      ],
      'theme': {'dark': _isDark, 'css': _homeThemeCss()},
    };
  }

  bool _isErrorPageTitle(String title) {
    final text = title.trim();
    if (text.isEmpty) return true;
    return text.contains('网页无法打开') ||
        text.contains('Web page not available') ||
        text.contains('Webpage not available');
  }

  // ==================== 用户脚本 ====================

  String _tokenForScript(String scriptId) =>
      _userScriptTokens.putIfAbsent(scriptId, newUserScriptToken);

  String? _scriptIdForToken(String token) {
    if (token.isEmpty) return null;
    for (final entry in _userScriptTokens.entries) {
      if (entry.value == token) return entry.key;
    }
    return null;
  }

  WebUserScript? _scriptById(String id) {
    for (final script in WebUserScriptStore.instance.scripts) {
      if (script.id == id) return script;
    }
    return null;
  }

  /// 把 `target=_blank` / `window.open` 交给 shell 开新标签页。
  ///
  /// 令牌放在闭包变量里，只有主框架注入的这份脚本能取到。
  String _linkHookScript(String token) => r'''
(function () {
  if (window.__gstoreLinkHook) return;
  window.__gstoreLinkHook = true;
  var __gsToken = __TOKEN__;
  function open(url) {
    try {
      var href = String(url || '');
      if (!/^https?:/i.test(href)) return false;
      window.flutter_inappwebview.callHandler('gstoreOpenLink', href, __gsToken);
      return true;
    } catch (e) {
      return false;
    }
  }
  document.addEventListener('click', function (e) {
    var node = e.target;
    while (node && node !== document) {
      if (node.tagName === 'A') break;
      node = node.parentNode;
    }
    if (!node || node.tagName !== 'A') return;
    var target = (node.getAttribute('target') || '').toLowerCase();
    if (target !== '_blank' && target !== '_new') return;
    var href = node.href || node.getAttribute('href');
    if (open(href)) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, true);
  var origOpen = window.open;
  window.open = function (url) {
    if (open(url)) return null;
    return origOpen ? origOpen.apply(window, arguments) : null;
  };
})();
'''.replaceFirst('__TOKEN__', jsonEncode(token));

  /// 把 `blob:` 下载（导出 CSV/PDF、画布图片等）分片交给 Dart 落盘。
  String _blobHookScript(String token) => r'''
(function () {
  if (window.__gstoreBlobHook) return;
  window.__gstoreBlobHook = true;
  var __gsToken = __TOKEN__;
  function closestLink(node) {
    while (node && node !== document) {
      if (node.tagName === 'A') return node;
      node = node.parentNode;
    }
    return null;
  }
  function transfer(url, name) {
    var id = 'b' + Date.now() + '_' + Math.floor(Math.random() * 1000);
    fetch(url).then(function (response) {
      return response.blob();
    }).then(function (blob) {
      if (blob.size > 20 * 1024 * 1024) {
        try {
          window.flutter_inappwebview.callHandler('gstoreBlobTooLarge', {
            name: name, size: blob.size, token: __gsToken
          });
        } catch (e) {}
        return;
      }
      var reader = new FileReader();
      reader.onload = function () {
        var dataUrl = String(reader.result || '');
        var comma = dataUrl.indexOf(',');
        var payload = comma >= 0 ? dataUrl.substring(comma + 1) : '';
        var chunk = 300 * 1024;
        var index = 0;
        for (var i = 0; i < payload.length; i += chunk) {
          var last = i + chunk >= payload.length;
          try {
            window.flutter_inappwebview.callHandler('gstoreBlobChunk', {
              id: id, name: name, mime: blob.type || '', index: index,
              last: last, data: payload.substring(i, i + chunk),
              token: __gsToken
            });
          } catch (e) { return; }
          index++;
        }
        if (payload.length === 0) {
          try {
            window.flutter_inappwebview.callHandler('gstoreBlobChunk', {
              id: id, name: name, mime: blob.type || '', index: 0,
              last: true, data: '', token: __gsToken
            });
          } catch (e) {}
        }
      };
      reader.readAsDataURL(blob);
    }).catch(function () {});
  }
  document.addEventListener('click', function (e) {
    var link = closestLink(e.target);
    if (!link) return;
    var href = link.href || '';
    if (!/^blob:/i.test(href)) return;
    e.preventDefault();
    e.stopPropagation();
    var name = link.getAttribute('download') || ('download-' + Date.now());
    transfer(href, name);
  }, true);
})();
'''.replaceFirst('__TOKEN__', jsonEncode(token));

  List<UserScript> _buildUserScripts() {
    final result = <UserScript>[
      // 内建：新窗口链接 → 新标签页。只注入主框架，闭包携带能力令牌。
      UserScript(
        source: _linkHookScript(_bridgeToken),
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        allowedOriginRules: const {'*'},
        forMainFrameOnly: true,
      ),
      // 内建：blob: 下载分片回传。只注入主框架，闭包携带能力令牌。
      UserScript(
        source: _blobHookScript(_bridgeToken),
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        allowedOriginRules: const {'*'},
        forMainFrameOnly: true,
      ),
      // 内建：页面滚动方向 → 收起/展开底部操作区。只注入主框架。
      UserScript(
        source: buildWebViewScrollHookScript(token: _bridgeToken),
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        allowedOriginRules: const {'*'},
        forMainFrameOnly: true,
      ),
    ];
    for (final script in WebUserScriptStore.instance.enabledScripts) {
      final source = buildUserScriptBootstrap(
        script,
        token: _tokenForScript(script.id),
      );
      if (source.isEmpty) continue;
      result.add(
        UserScript(
          source: source,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          allowedOriginRules: script.originRules,
          // 桥令牌只出现在主框架闭包里，避免子框架借脚本令牌调用原生桥。
          forMainFrameOnly: true,
        ),
      );
    }
    return result;
  }

  /// 重建注入列表：GM_setValue 的值是内联进脚本的，页面加载后刷新一次，
  /// 下一次导航就能读到最新值。
  Future<void> _refreshUserScripts() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.removeAllUserScripts();
      for (final script in _buildUserScripts()) {
        await controller.addUserScript(userScript: script);
      }
    } catch (error) {
      debugPrint('WebPage: 刷新用户脚本失败 - $error');
    }
  }

  void _registerUserScriptBridge(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'gstoreBlobChunk',
      callback: (args) {
        if (!_isBridgeDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        if (!_checkBridgeToken(raw['token'])) return null;
        final id = raw['id']?.toString() ?? '';
        if (id.isEmpty) return null;
        final data = raw['data']?.toString() ?? '';
        final indexRaw = raw['index'];
        final index = indexRaw is num
            ? indexRaw.toInt()
            : int.tryParse('${indexRaw ?? ''}');
        if (index == null || index < 0) return null;
        final result = _blobTransfers.addChunk(
          id: id,
          data: data,
          index: index,
          last: raw['last'] == true,
          name: raw['name']?.toString() ?? '',
          mime: raw['mime']?.toString() ?? '',
        );
        if (result.status == BlobChunkStatus.tooLarge) {
          if (mounted) {
            AppDialogs.showWarning('文件太大，网页直接生成的下载暂只支持 20MB 以内');
          }
          return null;
        }
        if (result.completed && mounted) {
          unawaited(_finishBlobDownload(
            <Object?, Object?>{
              'name': result.name ?? raw['name'],
              'mime': result.mime ?? raw['mime'],
            },
            result.bytes ?? Uint8List(0),
          ));
        }
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreBlobTooLarge',
      callback: (args) {
        if (!_isBridgeDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        if (!_checkBridgeToken(raw['token'])) return null;
        final size = (raw['size'] as num?)?.toInt();
        if (mounted) {
          final mb = size == null
              ? ''
              : '（${(size / 1024 / 1024).toStringAsFixed(1)}MB）';
          AppDialogs.showWarning('文件太大$mb，网页直接生成的下载暂只支持 20MB 以内');
        }
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreOpenLink',
      callback: (args) {
        if (!_isBridgeDocumentAllowed()) return null;
        final token = args.length > 1 ? args[1] : null;
        if (!_checkBridgeToken(token)) return null;
        final url = parseBridgeOpenUrl(args.isNotEmpty ? args.first : null);
        if (url != null && mounted) {
          widget.onOpenInNewTab(url.toString());
        }
        return null;
      },
    );
    // 页面问答的 webView 工具：抓取当前页面的 fetch 请求。
    controller.addJavaScriptHandler(
      handlerName: 'gstoreWebviewRequest',
      callback: _onToolFetchPayload,
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreScroll',
      callback: (args) {
        if (!_isBridgeDocumentAllowed()) return null;
        final token = args.length > 2 ? args[2] : null;
        if (!_checkBridgeToken(token)) return null;
        _onPageScroll(
          args.isNotEmpty ? args[0] : null,
          args.length > 1 ? args[1] : null,
        );
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreUserscript',
      callback: (args) async {
        if (!mounted) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        final payload =
            raw.map((key, value) => MapEntry(key.toString(), value));
        final scriptId = _scriptIdForToken(payload['token']?.toString() ?? '');
        if (scriptId == null) return null;
        if (!_isAllowedCurrentDocument()) return null;
        final script = _scriptById(scriptId);
        if (script == null ||
            !script.enabled ||
            !script.matchesUrl(_currentUrl)) {
          return null;
        }
        switch (payload['op']?.toString() ?? '') {
          case 'value.set':
            await WebUserScriptStore.instance.setValue(
              scriptId,
              payload['key']?.toString() ?? '',
              payload['value'],
            );
            return true;
          case 'value.delete':
            await WebUserScriptStore.instance.deleteValue(
              scriptId,
              payload['key']?.toString() ?? '',
            );
            return true;
          case 'log':
            final parts = payload['args'];
            debugPrint(
              '[userscript] ${parts is List ? parts.join(' ') : '$parts'}',
            );
            return null;
          case 'notify':
            if (mounted) {
              final title = payload['title']?.toString() ?? '';
              final text = payload['text']?.toString() ?? '';
              AppDialogs.showSuccess(text.isEmpty ? title : '$title：$text');
            }
            return null;
          case 'open':
            final url = parseBridgeOpenUrl(payload['url']);
            if (mounted && url != null) {
              await _loadUrl(url.toString());
            }
            return null;
          case 'clipboard':
            if (!mounted) return null;
            await Clipboard.setData(
              ClipboardData(text: payload['text']?.toString() ?? ''),
            );
            return null;
          case 'xhr':
            return _userscriptXhr(payload, scriptId: scriptId);
        }
        return null;
      },
    );
  }

  Future<Map<String, Object?>> _userscriptXhr(
    Map<String, Object?> payload, {
    required String scriptId,
  }) async {
    final uri = parseUserscriptRequestUrl(payload['url']);
    final method = sanitizeUserscriptMethod(payload['method']);
    final headers = sanitizeUserscriptRequestHeaders(payload['headers']);
    final script = _scriptById(scriptId);
    final authorized = script != null &&
        script.enabled &&
        script.matchesUrl(_currentUrl);
    // 仅当目标与当前页面严格同源且脚本仍获授权时，才附带 WebView Cookie；
    // 跨站/跨子域请求退化为匿名请求，避免脚本借 GM_xmlhttpRequest 读取他站 Cookie。
    if (userscriptCanUseWebViewCookies(
      target: uri,
      pageUrl: _currentUrl,
      scriptAuthorized: authorized,
    )) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(uri.toString()),
        );
        final pairs = <String>[];
        for (final cookie in cookies) {
          final pair = sanitizeCookiePair(
            cookie.name,
            cookie.value?.toString() ?? '',
          );
          if (pair != null) pairs.add(pair);
        }
        if (pairs.isNotEmpty) {
          headers['Cookie'] = pairs.join('; ');
        }
      } catch (_) {
        // 读不到 Cookie 就退化成匿名请求。
      }
    }
    final timeoutMs = (payload['timeout'] as num?)?.toInt() ?? 30000;
    final response = await WebUserScriptFetcher.request(
      method: method,
      url: uri.toString(),
      headers: headers,
      data: payload['data']?.toString(),
      timeout: Duration(milliseconds: timeoutMs.clamp(1000, 120000)),
    );
    return {
      'status': response.status,
      'statusText': response.statusText,
      'responseText': response.body,
      'responseHeaders': response.headers,
      'finalUrl': response.url,
    };
  }

  Future<void> _installUserScript(String url) async {
    AppDialogs.showLoading(message: '正在获取脚本…');
    WebUserScriptParseResult parsed;
    try {
      parsed = await WebUserScriptFetcher.fetch(url);
    } catch (error) {
      AppDialogs.dismissLoading();
      if (mounted) AppDialogs.showError('获取脚本失败：$error');
      return;
    }
    AppDialogs.dismissLoading();
    if (!mounted) return;
    final script = parsed.script;
    if (script == null) {
      AppDialogs.showError(parsed.error ?? '不是用户脚本');
      return;
    }
    final update = WebUserScriptStore.instance.scripts
        .any((item) => item.key == script.key);
    final ok = await showUserScriptInstallSheet(
      context,
      script,
      update: update,
    );
    if (ok != true || !mounted) return;
    final result = await WebUserScriptStore.instance.upsert(script);
    if (!mounted) return;
    setState(() {
      _pageScripts = WebUserScriptStore.instance.scriptsForUrl(_currentUrl);
    });
    await _refreshUserScripts();
    if (!mounted) return;
    AppDialogs.showSuccess(
      result.updated
          ? '已更新：${result.script.name}'
          : '已安装：${result.script.name}',
      actionLabel: '刷新页面',
      onAction: () => _controller?.reload(),
    );
  }

  Future<void> _showPageScripts() async {
    await showPageUserScriptsSheet(
      context,
      url: _currentUrl,
      onChanged: () async {
        await _refreshUserScripts();
        if (!mounted) return;
        setState(() {
          _pageScripts = WebUserScriptStore.instance.scriptsForUrl(_currentUrl);
        });
      },
      onManage: () => unawaited(_manageUserScripts()),
    );
  }

  Future<void> _manageUserScripts() async {
    await context.push(AppRoute.webViewUserscripts);
    if (!mounted) return;
    await WebUserScriptStore.instance.load(force: true);
    await _refreshUserScripts();
    if (!mounted) return;
    setState(() {
      _pageScripts = WebUserScriptStore.instance.scriptsForUrl(_currentUrl);
    });
  }

  bool _looksLikeUserScriptRequest(DownloadStartRequest request) {
    if (looksLikeUserScriptUrl(request.url.toString())) return true;
    final name = request.suggestedFilename?.toLowerCase() ?? '';
    return name.endsWith('.user.js');
  }

  void _registerHomeBridge(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'gstoreHome',
      callback: (args) {
        // 主页桥只允许主页文档调用（内置伪 origin / 在线主题 / 本地 HTML），
        // 普通网页即使能调用 flutter_inappwebview 也会被来源白名单拒绝。
        if (!_isHomeDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        switch (raw['action']?.toString() ?? '') {
          case 'data':
            return _homeData();
          case 'address':
            if (mounted) _openAddressBar();
            return null;
          case 'open':
            final url = parseBridgeOpenUrl(raw['url']);
            if (mounted && url != null) {
              unawaited(_submitAddress(url.toString()));
            }
            return null;
          case 'bookmarks':
            if (mounted) _openEntries(bookmarks: true);
            return null;
          case 'history':
            if (mounted) _openEntries(bookmarks: false);
            return null;
          case 'settings':
            if (mounted) _openSettings();
            return null;
        }
        return null;
      },
    );
  }

  void _syncUrl(String? url) {
    final next = url?.toString();
    if (next == null) return;
    final home = _isHomeAddress(next);
    if (!home && next == _currentUrl) return;
    if (next != _currentUrl) _blobTransfers.clear();
    _currentUrl = next;
    _atHome = home;
    _isBookmarked = home ? false : WebBrowserStore.instance.isBookmarked(next);
    _pageScripts = WebUserScriptStore.instance.scriptsForUrl(next);
    _notifyMeta();
    _syncSiteColorCache(next);
  }

  /// 跳到另一个站点时立刻换成缓存的站点色（没缓存就先回到主题色），
  /// 避免短时间显示上一个站点的颜色。
  ///
  /// 颜色存在标签页对象里（[BrowserTabState]），标签页列表读同一份。
  void _syncSiteColorCache(String url) {
    if (_atHome) {
      widget.tab.setSiteColor(null, url: url);
      widget.tab.applyLocationColor(kWebHomeOrigin, null);
      return;
    }
    final host = _hostOf(url);
    final cached =
        host.isEmpty ? null : WebSiteColorStore.instance.colorFor(host);
    widget.tab.applyLocationColor(url, cached);
  }

  String _hostOf(String? url) {
    final uri = Uri.tryParse(url?.trim() ?? '');
    if (uri == null || uri.host.isEmpty) return '';
    return uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  }

  /// 取站点主色并上色：`meta theme-color` → 页面顶部实际颜色 → header/nav → body。
  ///
  /// 只在页面加载完 / SPA 换了地址时跑一次 JS，同一域名 1.5s 内不重复取；
  /// 第一次没取到时（SPA 顶栏可能比 load 事件晚一帧）会隔 700ms 再补一次。
  Future<bool> _refreshSiteColor(
    InAppWebViewController controller,
    String? url, {
    bool allowRetry = true,
    bool force = false,
  }) async {
    if (!_settings.siteColorEnabled) return false;
    if (_atHome) return false;
    final host = _hostOf(url ?? _currentUrl);
    if (host.isEmpty) return false;
    final now = DateTime.now();
    final last = _siteColorProbeAt;
    if (!force &&
        last != null &&
        host == _siteColorProbeHost &&
        now.difference(last) < const Duration(milliseconds: 1500)) {
      return widget.tab.siteColor != null;
    }
    _siteColorProbeAt = now;
    _siteColorProbeHost = host;
    final id = ++_siteColorRequestId;
    final pageUrl = url ?? _currentUrl;
    if (await _probeSiteColor(controller, host, id, pageUrl)) return true;
    // 期间又开始了新的取色/跳转：交给后来者处理，不要清色。
    if (!mounted || id != _siteColorRequestId) return true;
    // SPA 的首屏常常比 onLoadStop 晚：多补两次再下结论。
    if (allowRetry) {
      for (final delay in const [
        Duration(milliseconds: 700),
        Duration(milliseconds: 1500),
      ]) {
        await Future<void>.delayed(delay);
        if (!mounted || id != _siteColorRequestId) return true;
        if (await _probeSiteColor(controller, host, id, pageUrl)) return true;
        if (!mounted || id != _siteColorRequestId) return true;
      }
    }
    if (widget.tab.host != host) return false;
    // 这个页面没有主色：只清「上一页留下的」颜色，缓存按域名共享，
    // 不要因为一次探测失败就把整站的颜色删掉（慢 SPA 会误伤）。
    widget.tab.clearSiteColorIfStale(pageUrl);
    return false;
  }

  /// 跑一次取色脚本，命中可用颜色时返回 true。
  Future<bool> _probeSiteColor(
    InAppWebViewController controller,
    String host,
    int id,
    String url,
  ) async {
    final raw = await controller.evaluateJavascript(
      source: siteColorProbeScript,
    );
    if (!mounted || id != _siteColorRequestId) return false;
    final text = raw?.toString() ?? '';
    if (text.isEmpty) return false;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return false;
    }
    if (!siteColorPayloadMatchesHost(decoded, host)) return false;
    final picked = pickSiteColor(decoded);
    if (picked == null) return false;
    unawaited(WebSiteColorStore.instance.put(host, picked));
    if (!mounted || widget.tab.host != host) return false;
    widget.tab.setSiteColor(picked, url: url);
    return true;
  }

  void _recordVisit() {
    if (_atHome) return;
    final url = _currentUrl;
    if (url.isEmpty) return;
    // http→https 之类的重定向中间页会带 "Redirecting…" 标题，
    // 记进去会多出一条无意义的重复记录。
    final title = _pageTitle.trim();
    if (title.startsWith('Redirecting') ||
        title.contains('重定向') ||
        title.contains('正在跳转')) {
      return;
    }
    WebBrowserStore.instance.recordVisit(url, title);
  }

  Future<void> _copyUrl() async {
    if (_atHome) return;
    final url = _currentUrl.isNotEmpty ? _currentUrl : (_initialUrl ?? '');
    if (url.isEmpty) return;
    // 先给反馈再写剪贴板：平台通道偶尔失败时用户仍然知道动作被触发了。
    if (mounted) AppDialogs.showSuccess('已复制链接');
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (error) {
      debugPrint('WebPage: 复制链接失败 - $error');
    }
  }

  /// 网页请求摄像头/麦克风：先看站点级决定，再申请 Android 权限。
  Future<PermissionResponse?> _handleSitePermissionRequest(
    PermissionRequest request,
  ) async {
    final kinds = <SitePermissionKind>[];
    for (final resource in request.resources) {
      if (resource == PermissionResourceType.CAMERA) {
        kinds.add(SitePermissionKind.camera);
      } else if (resource == PermissionResourceType.MICROPHONE) {
        kinds.add(SitePermissionKind.microphone);
      } else if (resource == PermissionResourceType.CAMERA_AND_MICROPHONE) {
        kinds
          ..add(SitePermissionKind.camera)
          ..add(SitePermissionKind.microphone);
      }
    }
    if (kinds.isEmpty) {
      return PermissionResponse(action: PermissionResponseAction.DENY);
    }
    final allowed =
        await _ensureSitePermission(request.origin.toString(), kinds);
    return PermissionResponse(
      action: allowed
          ? PermissionResponseAction.GRANT
          : PermissionResponseAction.DENY,
      resources: request.resources,
    );
  }

  Future<GeolocationPermissionShowPromptResponse?> _handleGeolocationPrompt(
    String origin,
  ) async {
    final allowed = await _ensureSitePermission(
      origin.isEmpty ? _currentUrl : origin,
      [SitePermissionKind.geolocation],
    );
    return GeolocationPermissionShowPromptResponse(
      origin: origin,
      allow: allowed,
      retain: true,
    );
  }

  /// 站点级决定（询问/允许/拒绝）+ 系统运行时权限。
  Future<bool> _ensureSitePermission(
    String origin,
    List<SitePermissionKind> kinds,
  ) async {
    await SitePermissionStore.instance.load();
    final normalized = SitePermissionStore.originOf(origin);
    final records = [
      for (final kind in kinds)
        SitePermissionStore.instance.recordFor(normalized, kind),
    ];
    if (records.any((r) => r?.decision == SitePermissionDecision.deny)) {
      // 已拒绝：只更新时间/次数，不再打扰用户。
      await SitePermissionStore.instance.record(
        origin: normalized,
        kinds: kinds,
        allow: false,
        persistent: records.every((r) => r?.persistent == true),
      );
      return false;
    }
    if (records.any(
      (r) => r == null || r.decision == SitePermissionDecision.ask,
    )) {
      if (!mounted) return false;
      final allow = await showSitePermissionSheet(
        context,
        origin: normalized,
        kinds: kinds,
      );
      if (!mounted || allow != true) return false;
    } else {
      // 已允许：记录本次申请的时间与次数。
      await SitePermissionStore.instance.record(
        origin: normalized,
        kinds: kinds,
        allow: true,
        persistent: records.every((r) => r?.persistent == true),
      );
    }
    final granted = await SitePermissionRuntime.ensure(kinds);
    if (!granted && mounted) {
      AppDialogs.showWarning('系统没有授予对应权限，网站无法使用该功能');
    }
    return granted;
  }

  Future<void> _finishBlobDownload(
    Map<Object?, Object?> meta,
    Uint8List bytes,
  ) async {
    if (!mounted || bytes.isEmpty) return;
    final rawName = (meta['name']?.toString() ?? '').trim();
    final name = _safeFileName(rawName.isEmpty ? 'download' : rawName);
    try {
      final support = await getApplicationSupportDirectory();
      if (!mounted) return;
      final directory = Directory('${support.path}/blob_downloads');
      await directory.create(recursive: true);
      final path = '${directory.path}/$name';
      await File(path).writeAsBytes(bytes, flush: true);
      await WebDownloadLocationStore.instance.load();
      if (!mounted) return;
      final location = WebDownloadLocationStore.instance.location;
      if (location.isSaf) {
        await WebDownloadSaver.instance.saveFileTo(
          location,
          sourcePath: path,
          fileName: name,
        );
      } else if (mounted) {
        AppDialogs.showSuccess('已保存：$name');
      }
    } catch (error) {
      if (mounted) AppDialogs.showError('保存下载失败：$error');
    }
  }

  Future<void> _handleDownload(DownloadStartRequest request) async {
    if (!mounted) return;
    final url = request.url.toString();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      AppDialogs.showError('不支持下载该链接');
      return;
    }
    if (!mounted) return;
    final service = ModuleManager.instance.get<IDownloadService>();
    if (service == null) {
      AppDialogs.showError('下载模块未启用');
      return;
    }
    final name = resolveWebDownloadFileName(
      suggestedFilename: request.suggestedFilename,
      contentDisposition: request.contentDisposition,
      mimeType: request.mimeType,
      url: Uri.tryParse(url) ?? Uri(),
    );
    final host = request.url.host;

    await WebDownloadLocationStore.instance.load();
    var location = WebDownloadLocationStore.instance.location;
    var needsPicker = location.askEachTime;
    if (!needsPicker && location.isSaf) {
      try {
        needsPicker = !await SafWorkspaceFs.hasPermission(location.treeUri);
      } catch (_) {
        needsPicker = true;
      }
    }
    if (needsPicker && mounted) {
      final choice = await showWebDownloadSheet(
        context,
        fileName: name,
        host: host,
        size: request.contentLength > 0 ? request.contentLength : null,
        initial: location,
      );
      if (choice == null || !mounted) return;
      location = choice.location;
      if (choice.remember) {
        await WebDownloadLocationStore.instance.save(choice.location);
      }
    }

    try {
      final task = await service.download(
        'web:${host.isEmpty ? 'download' : host}',
        name,
        '',
        url,
        name,
        downloadSize: request.contentLength > 0 ? request.contentLength : null,
        installAfterDownload: false,
      );
      if (location.isSaf) {
        // 下载本体仍在应用目录；完成后异步复制一份到用户选的文件夹。
        unawaited(
          WebDownloadSaver.instance.saveWhenCompleted(task, location),
        );
      }
      if (!mounted) return;
      AppDialogs.showSuccess(
        '已加入下载：$name',
        actionLabel: '查看',
        onAction: () {
          if (mounted) context.push(AppRoute.downloadCenter);
        },
      );
    } catch (error) {
      if (mounted) AppDialogs.showError('下载失败：$error');
    }
  }

  AgentService? get _agent => ModuleManager.instance.get<AgentService>();

  /// 页面问答：抽正文 → 打开多轮对话页（自动先总结，然后可继续追问）。
  Future<void> _aiOpenPageChat() async {
    final controller = _controller;
    if (controller == null || _atHome) return;
    final agent = _agent;
    if (agent == null) {
      AppDialogs.showError('AI 助手未启用');
      return;
    }
    var text = '';
    try {
      final raw = await controller.evaluateJavascript(
        source: webViewContentTextScript(readable: true),
      );
      text = (_decodeJsMap(raw)['text']?.toString() ?? '').trim();
    } catch (_) {
      text = '';
    }
    if (!mounted) return;
    if (text.length < 120) {
      AppDialogs.showError('这个页面没有可提取的正文');
      return;
    }
    if (text.length > 12000) text = text.substring(0, 12000);
    await _setToolCapture(true);
    if (!mounted) {
      await _setToolCapture(false);
      return;
    }
    final meta = ValueNotifier<({String url, String title})>(
      (url: _currentUrl, title: _displayTitle),
    );
    _pageChatMeta = meta;
    try {
      await showWebPageChatSheet(
        context,
        title: _displayTitle,
        url: _currentUrl,
        text: text,
        sessionId: widget.tab.id,
        pageToolHandler: _handlePageWebViewTool,
        pageMeta: meta,
      );
    } finally {
      _pageChatMeta = null;
      meta.dispose();
      await _setToolCapture(false);
    }
  }

  // ==================== 页面问答：直接操作当前 WebView ====================

  static const String _performanceResourcesScript = r'''
(function () {
  try {
    var out = [];
    performance.getEntriesByType('resource').forEach(function (e) {
      if (!/^https?:/i.test(e.name)) return;
      out.push({
        url: e.name,
        type: e.initiatorType || '',
        duration: Math.round(e.duration || 0),
        size: e.transferSize || 0
      });
    });
    return JSON.stringify(out.slice(-100));
  } catch (e) {
    return '[]';
  }
})();
''';

  /// 打开/关闭页面问答抓包。只在 sheet 打开期间开启，日常浏览零开销。
  Future<void> _setToolCapture(bool enabled) async {
    _toolCaptureEnabled = enabled;
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.setSettings(settings: _webViewSettings());
    } catch (error) {
      debugPrint('WebPage: 更新抓包设置失败 - $error');
    }
    if (!enabled) return;
    _toolRequests.clear();
    _toolLogs.clear();
    try {
      if (!_toolHookAdded) {
        _toolHookAdded = true;
        await controller.addUserScript(
          userScript: UserScript(
            source: buildWebViewFetchHookScript(token: _bridgeToken),
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
            forMainFrameOnly: true,
          ),
        );
      }
      // 当前文档的 fetch 已经被原始脚本包过；补挂一次，覆盖打开面板之前的
      // 页面外，也保证单页应用后续请求能被捕获。
      await controller.evaluateJavascript(
        source: buildWebViewFetchHookScript(token: _bridgeToken),
      );
      await _seedToolResources();
    } catch (error) {
      debugPrint('WebPage: 注入页面问答抓包钩子失败 - $error');
    }
  }

  Future<void> _seedToolResources() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final raw = await controller.evaluateJavascript(
        source: _performanceResourcesScript,
      );
      if (!mounted) return;
      final text = raw is String ? raw : '';
      final decoded = jsonDecode(text);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is! Map) continue;
        final url = item['url']?.toString() ?? '';
        if (url.isEmpty) continue;
        _toolRequests.begin(
          url: url,
          method: 'GET',
          resourceType: item['type']?.toString(),
        );
      }
    } catch (_) {
      // Resource Timing 不可用很常见，不影响后续 XHR/fetch 抓包。
    }
  }

  Future<AjaxRequestAction?> _onToolAjax(
    InAppWebViewController controller,
    AjaxRequest request,
  ) async {
    if (!_toolCaptureEnabled) return null;
    if (request.readyState != AjaxRequestReadyState.DONE) return null;
    final url =
        request.responseURL?.toString() ?? request.url?.toString() ?? '';
    if (url.isEmpty) return null;
    _toolRequests.complete(
      source: WebViewRequestSource.xhr,
      url: url,
      method: request.method ?? 'GET',
      requestHeaders: request.headers?.getHeaders(),
      requestBody: request.data,
      status: request.status,
      responseHeaders: request.responseHeaders,
      responseBody: request.responseText ?? request.response,
    );
    return null;
  }

  dynamic _onToolFetchPayload(List<dynamic> args) {
    if (!_toolCaptureEnabled || !mounted) return null;
    final raw = args.isNotEmpty ? args.first : null;
    if (raw is! Map) return null;
    final payload = raw.map((key, value) => MapEntry(key.toString(), value));
    if (!_checkBridgeToken(payload['token'])) return null;
    if (!_isAllowedCurrentDocument()) return null;
    final url = payload['url']?.toString() ?? '';
    if (url.isEmpty) return null;
    Map<String, dynamic>? mapOf(Object? value) {
      if (value is! Map) return null;
      return value.map((key, value) => MapEntry(key.toString(), value));
    }

    _toolRequests.complete(
      source: WebViewRequestSource.fetch,
      url: url,
      method: payload['method']?.toString() ?? 'GET',
      requestHeaders: mapOf(payload['requestHeaders']),
      requestBody: payload['requestBody'],
      status: (payload['status'] as num?)?.toInt(),
      responseHeaders: mapOf(payload['responseHeaders']),
      responseBody: payload['responseBody'],
      durationMs: (payload['durationMs'] as num?)?.toInt(),
      error: payload['error']?.toString(),
    );
    return null;
  }

  void _onToolConsole(
    InAppWebViewController controller,
    ConsoleMessage message,
  ) {
    if (!_toolCaptureEnabled) return;
    final level = switch (message.messageLevel) {
      ConsoleMessageLevel.ERROR => 'error',
      ConsoleMessageLevel.WARNING => 'warn',
      ConsoleMessageLevel.DEBUG => 'debug',
      ConsoleMessageLevel.TIP => 'tip',
      _ => 'log',
    };
    _toolLogs.add(
      WebViewConsoleEntry(
        time: DateTime.now(),
        level: level,
        message: message.message,
      ),
    );
    if (_toolLogs.length > 50) _toolLogs.removeAt(0);
  }

  String _formatToolLogs() {
    if (_toolLogs.isEmpty) return '[WebView 控制台] 暂无日志';
    final buffer = StringBuffer('[WebView 控制台] 最近 ${_toolLogs.length} 条\n');
    for (final entry in _toolLogs.reversed.take(20)) {
      final text = entry.message;
      buffer.writeln(
        '[${entry.level}] ${text.length > 500 ? '${text.substring(0, 500)}…' : text}',
      );
    }
    return buffer.toString().trimRight();
  }

  /// 页面问答的 webView 工具：在当前标签页上执行，而不是另开无头 WebView。
  Future<String> _handlePageWebViewTool(Map<String, dynamic> params) async {
    final action = params['action']?.toString().trim() ?? '';
    final controller = _controller;
    if (controller == null) return '当前标签页还没有 WebView';
    try {
      switch (action) {
        case 'open':
          return await _toolOpen(params);
        case 'content':
          return await _toolContent(params);
        case 'requests':
          return _toolRequests.format(
            filter: params['filter']?.toString(),
            method: params['method']?.toString(),
            includeBodies: params['includeBodies'] != false,
            limit: _toolInt(params['limit'], 20, 1, 50),
          );
        case 'eval':
          return await _toolEval(params, controller);
        case 'click':
          return await _toolClick(params);
        case 'type':
          return await _toolType(params);
        case 'wait':
          return await _toolWait(params);
        case 'scroll':
          return await _toolScroll(params);
        case 'har':
          if (_toolRequests.length == 0) {
            return '[WebView HAR] 当前没有捕获到请求';
          }
          return _toolRequests.toHar(
            limit: _toolInt(params['limit'], 200, 1, 500),
          );
        case 'status':
          return await _toolStatus();
        case 'logs':
          return _formatToolLogs();
        case 'close':
          return '当前标签页不会被关闭；如需关闭请使用标签页管理。';
        default:
          return '未知 action：$action（当前页面支持 '
              'open/content/requests/eval/click/type/wait/scroll/har/status/logs）';
      }
    } catch (error) {
      return 'WebView 失败：$error';
    }
  }

  Future<String> _toolOpen(Map<String, dynamic> params) async {
    final raw = params['url']?.toString().trim() ?? '';
    if (looksLikeUserScriptUrl(raw)) {
      return 'open 不支持 .user.js 安装链接';
    }
    final url = normalizeWebViewUrl(raw);
    if (url == null) return 'open 需要合法的 http/https 地址';
    _toolRequests.clear();
    _toolLogs.clear();
    final load = Completer<void>();
    _toolLoad = load;
    await _loadUrl(url);
    final timeoutMs = _toolInt(params['timeoutMs'], 20000, 3000, 60000);
    try {
      await load.future.timeout(Duration(milliseconds: timeoutMs));
    } on TimeoutException {
      return '页面加载超时（${timeoutMs}ms）';
    } on StateError catch (error) {
      return '页面加载失败：${error.message}';
    } finally {
      if (identical(_toolLoad, load)) _toolLoad = null;
    }
    final settleMs = _toolInt(params['settleMs'], 700, 0, 10000);
    if (settleMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: settleMs));
    }
    final info = await _toolPageInfo();
    final title = info['title']?.toString() ?? _displayTitle;
    final current = info['url']?.toString() ?? _currentUrl;
    final preview = await _toolEvalMap(
      webViewContentTextScript(readable: false),
    );
    final body = preview['text']?.toString() ?? '';
    final clipped = body.length > 600 ? '${body.substring(0, 600)}…' : body;
    return '[WebView] 已在当前标签页打开\n'
        'URL：$current\n'
        '标题：$title\n'
        '请求：${_toolRequests.length} 条\n'
        '正文预览：\n$clipped';
  }

  Future<String> _toolContent(Map<String, dynamic> params) async {
    final format = params['format']?.toString() ?? 'text';
    final maxChars = _toolInt(params['maxChars'], 32000, 500, 64000);
    final source = format == 'html'
        ? webViewContentHtmlScript
        : webViewContentTextScript(readable: format == 'readability');
    final data = await _toolEvalMap(source);
    final text = data['text']?.toString() ?? data['html']?.toString() ?? '';
    final title = data['title']?.toString() ?? _displayTitle;
    final url = data['url']?.toString() ?? _currentUrl;
    final clipped =
        text.length > maxChars ? '${text.substring(0, maxChars)}…<截断>' : text;
    return '[WebView 内容｜$format]\nURL：$url\n标题：$title\n\n$clipped';
  }

  Future<String> _toolEval(
    Map<String, dynamic> params,
    InAppWebViewController controller,
  ) async {
    final script = params['script']?.toString().trim() ?? '';
    if (script.isEmpty) return 'eval 需要 script';
    final result = await controller.callAsyncJavaScript(
      functionBody: 'return await (async () => { $script })();',
    );
    if (result == null) return 'eval 没有返回值';
    if (result.error != null && result.error!.isNotEmpty) {
      return 'eval 失败：${result.error}';
    }
    final maxChars = _toolInt(params['maxChars'], 32000, 500, 64000);
    final value = result.value;
    final text = value is String ? value : jsonEncode(value);
    return text.length > maxChars
        ? '${text.substring(0, maxChars)}…<截断>'
        : text;
  }

  Future<String> _toolClick(Map<String, dynamic> params) async {
    final selector = params['selector']?.toString().trim() ?? '';
    if (selector.isEmpty) return 'click 需要 selector';
    final index = _toolInt(params['index'], 0, 0, 100);
    final force = params['force'] == true;
    final result = await _toolEvalMap(
      webViewClickScript(selector, index, force),
    );
    if (result['ok'] != true) {
      return '点击失败：${result['error'] ?? '未找到元素'}（匹配 ${result['count'] ?? 0} 个）';
    }
    final waitMs = _toolInt(params['waitMs'], 500, 0, 5000);
    if (waitMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
    final info = await _toolPageInfo();
    return '已点击 $selector（${result['method']}）\n'
        'URL：${info['url'] ?? _currentUrl}\n'
        '标题：${info['title'] ?? _displayTitle}\n'
        '请求：${_toolRequests.length} 条';
  }

  Future<String> _toolType(Map<String, dynamic> params) async {
    final selector = params['selector']?.toString().trim() ?? '';
    final text = params['text']?.toString() ?? '';
    if (selector.isEmpty) return 'type 需要 selector';
    final result = await _toolEvalMap(
      webViewTypeScript(
        selector,
        _toolInt(params['index'], 0, 0, 100),
        text,
        params['submit'] == true,
      ),
    );
    if (result['ok'] != true) {
      return '输入失败：${result['error'] ?? '未找到元素'}（匹配 ${result['count'] ?? 0} 个）';
    }
    final waitMs = _toolInt(params['waitMs'], 400, 0, 5000);
    if (waitMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
    return '已输入 $selector\n'
        'URL：${await _toolCurrentUrl()}\n'
        '标题：${await _toolCurrentTitle()}';
  }

  Future<String> _toolWait(Map<String, dynamic> params) async {
    final selector = params['selector']?.toString().trim() ?? '';
    if (selector.isNotEmpty) {
      final timeoutMs = _toolInt(params['timeoutMs'], 10000, 1000, 60000);
      final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
      while (DateTime.now().isBefore(deadline)) {
        final raw = await _controller?.evaluateJavascript(
          source: webViewWaitSelectorScript(selector),
        );
        if (raw == true) return '已找到元素：$selector';
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      return '等待超时：未找到 $selector（${timeoutMs}ms）';
    }
    final ms = _toolInt(params['ms'], 0, 0, 30000);
    if (ms > 0) await Future<void>.delayed(Duration(milliseconds: ms));
    return '已等待 ${ms > 0 ? '${ms}ms' : '页面稳定'}';
  }

  Future<String> _toolScroll(Map<String, dynamic> params) async {
    final selector = params['selector']?.toString().trim() ?? '';
    final x = _toolInt(params['x'], 0, -100000, 100000);
    final y = _toolInt(params['y'], 700, -100000, 100000);
    final result = await _toolEvalMap(webViewScrollScript(selector, x, y));
    if (result['ok'] != true) {
      return '滚动失败：${result['error'] ?? '未知错误'}';
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final info = await _toolPageInfo();
    return '已滚动${selector.isNotEmpty ? '到 $selector' : '（x=$x, y=$y）'}\n'
        'URL：${info['url'] ?? _currentUrl}\n'
        '标题：${info['title'] ?? _displayTitle}';
  }

  Future<String> _toolStatus() async {
    final info = await _toolPageInfo();
    return '[WebView 状态]\n'
        'URL：${info['url'] ?? _currentUrl}\n'
        '标题：${info['title'] ?? _displayTitle}\n'
        'readyState：${info['readyState'] ?? ''}\n'
        '请求：${_toolRequests.length} 条\n'
        '控制台：${_toolLogs.length} 条';
  }

  Future<Map<String, dynamic>> _toolEvalMap(String source) async {
    final raw = await _controller?.evaluateJavascript(source: source);
    final decoded = _decodeJsMap(raw);
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  Future<Map<String, dynamic>> _toolPageInfo() async {
    Map<String, dynamic> info;
    try {
      info = await _toolEvalMap(webViewPageInfoScript);
    } catch (_) {
      info = <String, dynamic>{
        'url': _currentUrl,
        'title': _displayTitle,
        'readyState': '',
      };
    }
    _pageChatMeta?.value = (
      url: info['url']?.toString() ?? _currentUrl,
      title: info['title']?.toString() ?? _displayTitle,
    );
    return info;
  }

  Future<String> _toolCurrentUrl() async =>
      (await _toolPageInfo())['url']?.toString() ?? _currentUrl;

  Future<String> _toolCurrentTitle() async =>
      (await _toolPageInfo())['title']?.toString() ?? _displayTitle;

  int _toolInt(Object? raw, int fallback, int min, int max) {
    final parsed = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (parsed == null) return fallback;
    return parsed.clamp(min, max);
  }

  /// 阅读模式：抓正文，用原生阅读页展示。
  Future<void> _openReader() async {
    final controller = _controller;
    if (controller == null || _atHome) return;
    final raw = await controller.evaluateJavascript(
      source: webViewContentTextScript(readable: true),
    );
    final data = _decodeJsMap(raw);
    var text = (data['text']?.toString() ?? '').trim();
    if (text.length > 300000) text = text.substring(0, 300000);
    if (!mounted) return;
    if (text.length < 120) {
      AppDialogs.showError('这个页面没有可提取的正文');
      return;
    }
    final title = (data['title']?.toString() ?? '').trim();
    await context.push(AppRoute.webReader, extra: {
      'title': title.isEmpty ? _displayTitle : title,
      'url': _currentUrl,
      'text': text,
      'sessionId': widget.tab.id,
    });
  }

  /// 打印 / 导出 PDF：交给系统打印框架（Android 打印面板里有「另存为 PDF」）。
  Future<void> _printPage() async {
    final controller = _controller;
    if (controller == null || _atHome) return;
    try {
      await controller.printCurrentPage();
    } catch (error) {
      if (mounted) AppDialogs.showError('无法打开打印面板：$error');
    }
  }

  /// 保存网页（MHTML）到应用私有目录，再按需复制到 SAF 文件夹。
  Future<void> _savePage() async {
    final controller = _controller;
    if (controller == null || _atHome) return;
    try {
      final support = await getApplicationSupportDirectory();
      final directory = Directory('${support.path}/browser_saves');
      await directory.create(recursive: true);
      final name =
          '${_safeFileName(_pageTitle.trim().isEmpty ? _host : _pageTitle)}'
          '-${DateTime.now().millisecondsSinceEpoch}.mhtml';
      final saved = await controller.saveWebArchive(
        filePath: '${directory.path}/$name',
      );
      if (saved == null) {
        if (mounted) AppDialogs.showError('保存网页失败');
        return;
      }
      if (!mounted) return;
      AppDialogs.showSuccess(
        '已保存网页：$name',
        actionLabel: '保存到文件夹',
        onAction: () => unawaited(_savePageToFolder(saved, name)),
      );
    } catch (error) {
      if (mounted) AppDialogs.showError('保存网页失败：$error');
    }
  }

  Future<void> _savePageToFolder(String path, String name) async {
    await WebDownloadLocationStore.instance.load();
    var location = WebDownloadLocationStore.instance.location;
    if (!location.isSaf) {
      try {
        final picked = await SafWorkspaceFs.pickDirectory();
        if (picked == null) return;
        location = location.copyWith(
          target: WebDownloadTarget.safDirectory,
          treeUri: picked.uri,
          label: picked.name,
        );
      } catch (error) {
        if (mounted) AppDialogs.showError('选择文件夹失败：$error');
        return;
      }
    }
    await WebDownloadSaver.instance.saveFileTo(
      location,
      sourcePath: path,
      fileName: name,
    );
  }

  /// 只清当前站点的 Cookie 与本地存储（不动其它站点）。
  Future<void> _clearSiteData() async {
    if (_currentUrl.isEmpty || _atHome) return;
    final uri = Uri.tryParse(_currentUrl);
    if (uri == null || uri.host.isEmpty) return;
    final origin = '${uri.scheme}://${uri.host}';
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '清除本站数据',
      message: '将清除 $origin 的 Cookie、本地存储和站点数据，该站点会退出登录。',
      confirmText: '清除',
      isDangerous: true,
    );
    if (confirmed != true || !mounted) return;
    try {
      await CookieManager.instance().deleteCookies(
        url: WebUri('$origin/'),
        path: '/',
      );
      await WebStorageManager.instance().deleteOrigin(origin: origin);
    } catch (error) {
      debugPrint('WebPage: 清除本站数据失败 - $error');
    }
    if (!mounted) return;
    AppDialogs.showSuccess('已清除 $origin 的数据');
    await _controller?.reload();
  }

  String _safeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_').trim();
    if (cleaned.isEmpty) return 'page';
    return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
  }

  Future<void> _showQrCode() async {
    if (_currentUrl.isEmpty || _atHome) return;
    await showWebQrSheet(context, url: _currentUrl, title: _displayTitle);
  }

  /// `evaluateJavascript` 返回的 JSON 对象解析；失败返回空 map。
  Map<String, Object?> _decodeJsMap(dynamic raw) {
    Map<String, Object?> fromMap(Map map) =>
        map.map((key, value) => MapEntry(key.toString(), value));

    // 插件有时直接返回 Map，有时返回 JSON 字符串（甚至双重编码）。
    if (raw is Map) return fromMap(raw);
    final text = raw?.toString() ?? '';
    if (text.isEmpty) return const {};
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const {};
    }
    if (decoded is Map) return fromMap(decoded);
    if (decoded is String) {
      try {
        final again = jsonDecode(decoded);
        if (again is Map) return fromMap(again);
      } catch (_) {
        return const {};
      }
    }
    return const {};
  }

  Future<HttpAuthResponse> _handleHttpAuth(
    URLAuthenticationChallenge challenge,
  ) {
    final pending = _pendingHttpAuth;
    if (pending != null) return pending;
    final future = _promptHttpAuth(challenge);
    _pendingHttpAuth = future;
    future.whenComplete(() => _pendingHttpAuth = null);
    return future;
  }

  Future<HttpAuthResponse> _promptHttpAuth(
    URLAuthenticationChallenge challenge,
  ) async {
    if (!mounted) return HttpAuthResponse();
    final space = challenge.protectionSpace;
    final credentials = await showWebHttpAuthSheet(
      context,
      host: space.host,
      realm: space.realm,
    );
    if (!mounted || credentials == null) return HttpAuthResponse();
    return HttpAuthResponse(
      action: HttpAuthResponseAction.PROCEED,
      username: credentials.username,
      password: credentials.password,
      permanentPersistence: true,
    );
  }

  Future<void> _loadUrl(String url) async {
    if (!mounted) return;
    // 地址栏粘贴 / 书签 / 历史里也可能是安装链接，统一走安装确认。
    if (looksLikeUserScriptUrl(url)) {
      await _installUserScript(url);
      return;
    }
    final controller = _controller;
    if (controller == null) return;
    _blobTransfers.clear();
    setState(() {
      _currentUrl = url;
      _atHome = false;
      // 地址栏/书签跳转直接改 _currentUrl，onLoadStart 里 _syncUrl 会因为
      // 地址相同提前返回，这里要自己同步一次站点色，否则会沿用上一个站点的颜色。
      _syncSiteColorCache(url);
      _notifyMeta();
      _loading = true;
      _progress = 0;
      _bottomBarHidden = false;
      _isBookmarked = WebBrowserStore.instance.isBookmarked(url);
    });
    await controller.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
  }

  void _openAddressBar() {
    if (_findVisible) _closeFind();
    setState(() => _addressVisible = true);
  }

  void _closeAddressBar() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!mounted) return;
    setState(() => _addressVisible = false);
  }

  Future<void> _submitAddress(String raw) async {
    _closeAddressBar();
    final text = raw.trim();
    // 不是网址 → 当作搜索词记进搜索记录（地址栏联想会用到）。
    if (text.isNotEmpty && !looksLikeWebUrl(text)) {
      unawaited(WebSearchHistoryStore.instance.record(text));
    }
    final resolved = resolveWebInput(
      text,
      searchTemplate: _settings.searchTemplate,
    );
    if (resolved == null) {
      AppDialogs.showError('这个地址不能打开');
      return;
    }
    await _loadUrl(resolved);
  }

  /// 地址栏联想：本地（搜索记录/书签/历史/常用站点）+ 搜索引擎联想。
  Future<List<WebSuggestion>> _loadAddressSuggestions(String query) async {
    final local = searchLocalSuggestions(
      query: query,
      sources: _settings.searchSources,
      searchHistory: WebSearchHistoryStore.instance.entries,
      history: WebBrowserStore.instance.history,
      bookmarks: WebBrowserStore.instance.bookmarks,
    );
    if (local.length >= 8) return local;
    final remote = await fetchSearchSuggestions(
      query,
      engine: _settings.searchEngine,
    );
    final out = <WebSuggestion>[...local];
    final seen = {
      for (final item in out) (item.url ?? item.text).toLowerCase(),
    };
    for (final text in remote) {
      if (out.length >= 8) break;
      if (!seen.add(text.toLowerCase())) continue;
      out.add(WebSuggestion(text: text, kind: WebSuggestionKind.search));
    }
    return out;
  }

  /// 地址栏地球按钮切换搜索引擎。
  Future<void> _changeSearchEngine(WebSearchEngine engine) async {
    // 自定义引擎还没有模板：去设置页填写，回来再刷新设置。
    if (engine == WebSearchEngine.custom &&
        !_settings.customSearchTemplate.contains('%s')) {
      await context.push(AppRoute.webViewSettings);
      if (!mounted) return;
      await WebViewSettingsStore.instance.load(force: true);
      if (!mounted) return;
      setState(() => _settings = WebViewSettingsStore.instance.settings);
      return;
    }
    final next = _settings.copyWith(searchEngine: engine);
    setState(() => _settings = next);
    await WebViewSettingsStore.instance.save(next);
  }

  Future<void> _openEntries({required bool bookmarks}) async {
    final entry = await showWebEntriesSheet(context, bookmarks: bookmarks);
    if (entry == null) return;
    await _loadUrl(entry.url);
  }

  Future<void> _toggleBookmark() async {
    final url = _currentUrl;
    if (url.isEmpty || _atHome) return;
    final saved =
        await WebBrowserStore.instance.toggleBookmark(url, _pageTitle);
    if (!mounted) return;
    setState(() => _isBookmarked = saved);
    AppDialogs.showSuccess(saved ? '已收藏' : '已取消收藏');
  }

  // ==================== 工具菜单动作 ====================

  Future<void> _toggleNightMode() async {
    final next = _settings.copyWith(nightMode: !_settings.nightMode);
    setState(() => _settings = next);
    await WebViewSettingsStore.instance.save(next);
    await _applyNightMode();
    if (mounted) {
      AppDialogs.showSuccess(next.nightMode ? '已开启夜间模式' : '已关闭夜间模式');
    }
  }

  Future<void> _applyNightMode() async {
    if (!mounted) return;
    final controller = _controller;
    // 主页是 App 自己的界面，跟随主题，不做反色。
    if (controller == null || _atHome) return;
    final css = jsonEncode(_nightCss);
    final enabled = _settings.nightMode ? 'true' : 'false';
    try {
      await controller.evaluateJavascript(
        source: '''
(function () {
  var id = '__gs_night_mode';
  var old = document.getElementById(id);
  if (old) old.remove();
  if (!$enabled) return;
  var style = document.createElement('style');
  style.id = id;
  style.textContent = $css;
  (document.head || document.documentElement).appendChild(style);
})();
''',
      );
    } catch (error) {
      debugPrint('WebPage: 同步夜间模式失败 - $error');
    }
  }

  Future<void> _toggleDesktopMode() async {
    final controller = _controller;
    if (controller == null) return;
    final enable = !_settings.desktopMode;
    final next = _settings.copyWith(
      desktopMode: enable,
      // 电脑模式与自定义 UA 互斥：开启电脑模式时回到系统 UA。
      userAgent: enable ? '' : null,
    );
    setState(() => _settings = next);
    await WebViewSettingsStore.instance.save(next);
    if (!mounted) return;
    await controller.setSettings(settings: _webViewSettings());
    if (!mounted) return;
    await controller.reload();
    if (mounted) {
      AppDialogs.showSuccess(enable ? '已切换到电脑模式' : '已切回手机模式');
    }
  }

  Future<void> _changeFontSize(int value) async {
    final next = _settings.copyWith(textZoom: value);
    setState(() => _settings = next);
    await WebViewSettingsStore.instance.save(next);
    await _controller?.setSettings(settings: _webViewSettings());
  }

  Future<void> _openFind() async {
    setState(() => _findVisible = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
    });
  }

  Future<void> _closeFind() async {
    // ignore: deprecated_member_use
    await _controller?.clearMatches();
    if (!mounted) return;
    setState(() {
      _findVisible = false;
      _findHasQuery = false;
      _findController.clear();
    });
  }

  Future<void> _find({required bool forward}) async {
    final text = _findController.text.trim();
    final controller = _controller;
    if (text.isEmpty || controller == null) return;
    if (_findHasQuery) {
      // findNext/findAllAsync 在 6.x 标记为 deprecated，但替代的
      // FindInteractionController 还没有挂到 InAppWebViewController。
      // ignore: deprecated_member_use
      await controller.findNext(forward: forward);
    } else {
      // ignore: deprecated_member_use
      await controller.findAllAsync(find: text);
      _findHasQuery = true;
    }
  }

  Future<void> _showSource() async {
    final raw = await _controller?.evaluateJavascript(
      source: 'document.documentElement.outerHTML',
    );
    final html = _decodeJsString(raw);
    if (!mounted) return;
    // 页面正在导航/重载时 DOM 可能还是空的，直接提示稍后再试。
    if (html.trim().isEmpty ||
        html.contains('<body></body>') ||
        html.length < 120) {
      AppDialogs.showError('页面还没加载完成，请稍后再试');
      return;
    }
    await showWebSourceSheet(context, html: html, url: _currentUrl);
  }

  Future<void> _showPageInfo() async {
    SslCertificate? certificate;
    try {
      certificate = await _controller?.getCertificate();
    } catch (_) {
      certificate = null;
    }
    if (!mounted) return;
    await SitePermissionStore.instance.load();
    if (!mounted) return;
    await showWebInfoSheet(
      context,
      title: _pageTitle,
      url: _currentUrl,
      certificate: certificate,
      permissions: SitePermissionStore.instance.recordsFor(_currentUrl),
    );
  }

  Future<void> _showResources() async {
    final raw = await _controller?.evaluateJavascript(source: _resourceScript);
    var urls = <String>[];
    try {
      final decoded = jsonDecode(_decodeJsString(raw));
      if (decoded is List) {
        urls = [for (final item in decoded) item.toString()];
      }
    } catch (_) {
      urls = <String>[];
    }
    if (!mounted) return;
    await showWebResourcesSheet(
      context,
      urls: urls,
      onOpen: _loadUrl,
    );
  }

  Future<void> _openSettings() async {
    final before = _settings;
    final beforeHome = _homeConfig;
    final beforeScripts = _scriptsSignature(_pageScripts);
    await context.push(AppRoute.webViewSettings);
    if (!mounted) return;

    await WebViewSettingsStore.instance.load(force: true);
    await WebHomeStore.instance.load(force: true);
    await WebUserScriptStore.instance.load(force: true);
    if (!mounted) return;

    final next = WebViewSettingsStore.instance.settings;
    final home = WebHomeStore.instance.config;
    final scripts = WebUserScriptStore.instance.scriptsForUrl(_currentUrl);
    final homeChanged =
        beforeHome.mode != home.mode || beforeHome.location != home.location;
    final settingsChanged =
        jsonEncode(next.toJson()) != jsonEncode(before.toJson());
    final scriptsChanged = _scriptsSignature(scripts) != beforeScripts;

    // 只是进去看了一眼就返回：不重建页面、不碰 WebView。
    // （之前无条件重建整页 + setSettings + removeAll/addUserScripts，
    // 这些全落在返回转场上，表现为卡几百毫秒。）
    if (!settingsChanged && !homeChanged && !scriptsChanged) return;

    // 等返回转场（Material 300ms）跑完再应用，避免和路由动画抢帧。
    await Future<void>.delayed(const Duration(milliseconds: 320));
    if (!mounted) return;

    setState(() {
      _settings = next;
      _homeConfig = home;
      _pageScripts = scripts;
    });
    if (homeChanged && _atHome) {
      await _openHome();
      return;
    }
    final controller = _controller;
    if (controller == null) return;
    if (settingsChanged) {
      await controller.setSettings(settings: _webViewSettings());
    }
    if (scriptsChanged) {
      await _refreshUserScripts();
    }
    if (before.nightMode != next.nightMode) {
      await _applyNightMode();
    }
    if (before.userAgent != next.userAgent ||
        before.desktopMode != next.desktopMode ||
        before.javaScriptEnabled != next.javaScriptEnabled ||
        before.cacheEnabled != next.cacheEnabled ||
        before.thirdPartyCookies != next.thirdPartyCookies ||
        before.loadImages != next.loadImages) {
      await controller.reload();
    }
  }

  /// 用户脚本「是否需要重新注入」的签名（列表或启用状态变化才算变）。
  String _scriptsSignature(List<WebUserScript> scripts) =>
      scripts.map((s) => '${s.id}:${s.enabled}:${s.updatedAt}').join('|');

  String _decodeJsString(dynamic raw) {
    final text = raw?.toString() ?? '';
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is String) return decoded;
      } catch (_) {
        // 保留原始值
      }
    }
    return text;
  }

  Future<void> _handleMore() async {
    final action = await showWebMoreSheet(
      context,
      hasUrl: !_atHome && _currentUrl.isNotEmpty,
      nightMode: _settings.nightMode,
      desktopMode: _settings.desktopMode,
      bookmarked: _isBookmarked,
      pageScriptCount: _pageScripts.where((script) => script.enabled).length,
      canGoBack: canGoBackNow,
      canGoForward: canGoForwardNow,
      textZoom: _settings.textZoom,
      onTextZoomChanged: _changeFontSize,
    );
    if (action == null || !mounted) return;
    switch (action) {
      case WebMoreAction.bookmarks:
        await _openEntries(bookmarks: true);
      case WebMoreAction.history:
        await _openEntries(bookmarks: false);
      case WebMoreAction.downloads:
        await context.push(AppRoute.downloadCenter);
      case WebMoreAction.findInPage:
        await _openFind();
      case WebMoreAction.nightMode:
        await _toggleNightMode();
      case WebMoreAction.desktopMode:
        await _toggleDesktopMode();
      case WebMoreAction.viewSource:
        await _showSource();
      case WebMoreAction.pageInfo:
        await _showPageInfo();
      case WebMoreAction.resources:
        await _showResources();
      case WebMoreAction.bookmarkPage:
        await _toggleBookmark();
      case WebMoreAction.reader:
        await _openReader();
      case WebMoreAction.qrCode:
        await _showQrCode();
      case WebMoreAction.print:
        await _printPage();
      case WebMoreAction.savePage:
        await _savePage();
      case WebMoreAction.clearSiteData:
        await _clearSiteData();
      case WebMoreAction.aiSummary:
        await _aiOpenPageChat();
      case WebMoreAction.pageScripts:
        await _showPageScripts();
      case WebMoreAction.settings:
        await _openSettings();
      case WebMoreAction.goBack:
        await goBackForBack();
      case WebMoreAction.goForward:
        await goForward();
      case WebMoreAction.share:
        await _sharePage();
      case WebMoreAction.reload:
        _reloadOrStop();
    }
  }

  /// 分享当前页面链接。
  Future<void> _sharePage() async {
    final url = _currentUrl;
    if (url.isEmpty) return;
    final ok = await WebShare.shareText(
      url,
      subject: _displayTitle,
      title: '分享链接',
    );
    if (!ok && mounted) AppDialogs.showError('没有可用的分享应用');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final barColor = _effectiveBarColor(scheme);
    final barIconBrightness = siteBarIconBrightness(barColor);
    final initialUrl = _initialUrl;
    // 注意：不要在这里读 MediaQuery.viewInsets —— 键盘逐帧变化会让整个
    // 页面（包括 InAppWebView 及其 initialSettings）逐帧重建。
    // 依赖键盘的只有地址栏覆盖层，放到 _AddressBarOverlay 里单独订阅。

    // 只有「传了 url 但解析不出来」才显示错误页；没传 url 是新标签页。
    if (!_startsAtHome && initialUrl == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.title ?? '浏览器')),
        body: Center(
          child: Padding(
            padding: AppSpacing.allXL,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  TablerIcons.link_off,
                  size: 40,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  '这个链接不能在内置浏览器打开',
                  style: textTheme.titleSmall,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.xs),
                SelectableText(
                  widget.initialUrl ?? '',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (!_settingsReady || !_homeReady || !_scriptsReady) {
      // 进入浏览器时先给空白底 + 顶部细进度条。
      // 这里不能用 AppLoading：它在 WebView 创建前闪一下会很突兀，
      // 而且居中 spinner 会遮住整页切换。
      return Scaffold(
        body: SafeArea(
          top: true,
          bottom: false,
          child: Column(
            children: [
              const LinearProgressIndicator(minHeight: 2),
              Expanded(child: ColoredBox(color: scheme.surface)),
            ],
          ),
        ),
      );
    }

    // 内置主页模板读不到（极少数资源损坏场景）：给一个明确的错误页，
    // 而不是创建一只什么都不显示的 WebView。
    if (_startsAtHome &&
        _homeConfig.entryUrl == null &&
        _homeTemplate.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('浏览器')),
        body: Center(
          child: Padding(
            padding: AppSpacing.allXL,
            child: Text(
              '主页加载失败，请到浏览器设置里切换主页来源',
              style: Theme.of(context).textTheme.titleSmall,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    // 无顶栏：标题/刷新收在底部胶囊里；系统返回负责网页历史，
    // 长按底部「更多」退出浏览器。
    return AnnotatedRegion<SystemUiOverlayStyle>(
      // 状态栏透明（edge-to-edge），只切换图标明暗；底色由 Flutter 自己画。
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: barIconBrightness,
        statusBarBrightness: barIconBrightness,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: barIconBrightness,
      ),
      child: Scaffold(
        backgroundColor: scheme.surface,
        // 键盘不要压缩整个 body：否则 InAppWebView 平台视图会逐帧 resize，
        // 地址栏弹出/键盘上推时会出现几百毫秒的卡顿。地址栏改为手动跟随
        // viewInsets.bottom 上移。
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 状态栏区域在 SafeArea 之外，单独铺一层站点色；WebView 不会盖住它。
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.paddingOf(context).top,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  color: barColor,
                  child: _addressVisible
                      ? ColoredBox(
                          color: scheme.scrim.withValues(alpha: 0.25),
                        )
                      : null,
                ),
              ),
            ),
            SafeArea(
              top: true,
              bottom: false,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: Column(
                      children: [
                        if (_findVisible) _buildFindBar(scheme, textTheme),
                        Expanded(
                          child: Stack(
                            children: [
                              // 只构建一次（含 initialSettings/注入脚本/主页 HTML）；
                              // 页面自身 setState 时直接复用缓存的 widget 实例。
                              _webView ??= InAppWebView(
                                key: const ValueKey('gstore-webview'),
                                initialUrlRequest: _startsAtHome
                                    ? (_homeConfig.entryUrl != null
                                        ? URLRequest(
                                            url: WebUri(_homeConfig.entryUrl!))
                                        : null)
                                    : URLRequest(url: WebUri(initialUrl!)),
                                initialData: _initialHomeData(),
                                initialSettings: _webViewSettings(),
                                initialUserScripts:
                                    UnmodifiableListView(_buildUserScripts()),
                                onWebViewCreated: (controller) {
                                  _controller = controller;
                                  _registerHomeBridge(controller);
                                  _registerUserScriptBridge(controller);
                                  // 真正的浏览器 WebView 已就绪：释放预热实例，避免常驻。
                                  unawaited(WebViewWarmup.instance.release());
                                },
                                onAjaxReadyStateChange: _onToolAjax,
                                onConsoleMessage: _onToolConsole,
                                onLoadStart: (controller, url) {
                                  if (!mounted) return;
                                  // 主文档导航开始：上一页未完成的 blob 分片全部作废。
                                  _blobTransfers.clear();
                                  setState(() {
                                    _loading = true;
                                    _progress = 0;
                                    _bottomBarHidden = false;
                                    _syncUrl(url?.toString());
                                  });
                                },
                                onProgressChanged: (controller, progress) {
                                  if (!mounted) return;
                                  setState(() => _progress = progress / 100);
                                },
                                onLoadStop: (controller, url) {
                                  final load = _toolLoad;
                                  if (load != null && !load.isCompleted) {
                                    load.complete();
                                  }
                                  if (!mounted) return;
                                  // 页面问答开启抓包后，每次导航都重新挂 fetch 钩子。
                                  if (_toolCaptureEnabled) {
                                    unawaited(
                                      controller.evaluateJavascript(
                                        source: buildWebViewFetchHookScript(
                                          token: _bridgeToken,
                                        ),
                                      ),
                                    );
                                    unawaited(_seedToolResources());
                                  }
                                  _historyEntryInLoad = false;
                                  setState(() {
                                    _loading = false;
                                    _progress = 1;
                                    _syncUrl(url?.toString());
                                  });
                                  _recordVisit();
                                  unawaited(_syncNativeHistory(controller));
                                  unawaited(
                                    _refreshSiteColor(
                                        controller, url?.toString()),
                                  );
                                  // GM 存储值是内联进脚本的：页面加载完后重建一次，
                                  // 下次导航就是最新值。
                                  unawaited(_refreshUserScripts());
                                  if (_atHome) {
                                    _applyHomeTheme();
                                  } else if (_settings.nightMode) {
                                    // 注入样式只对当前文档生效，换页后需要重新注入。
                                    _applyNightMode();
                                  }
                                },
                                onTitleChanged: (controller, title) {
                                  final text = title?.trim() ?? '';
                                  if (!mounted || text.isEmpty) return;
                                  setState(() => _pageTitle = text);
                                  _updateCurrentHistoryTitle();
                                  _notifyMeta();
                                  _recordVisit();
                                },
                                onUpdateVisitedHistory:
                                    (controller, url, isReload) {
                                  if (!mounted) return;
                                  setState(() => _syncUrl(url?.toString()));
                                  unawaited(
                                    _recordNavigationWithLength(
                                      controller,
                                      url?.toString(),
                                      isReload: isReload ?? false,
                                    ),
                                  );
                                  unawaited(_syncNativeHistory(controller));
                                  unawaited(
                                    _refreshSiteColor(
                                        controller, url?.toString()),
                                  );
                                },
                                shouldOverrideUrlLoading:
                                    (controller, action) async {
                                  final raw = action.request.url;
                                  if (raw == null) {
                                    return NavigationActionPolicy.ALLOW;
                                  }
                                  final uri = Uri.tryParse(raw.toString());
                                  if (uri == null) {
                                    return NavigationActionPolicy.CANCEL;
                                  }
                                  final scheme = uri.scheme.toLowerCase();
                                  // Greasy Fork 之类的「安装」按钮就是一个 .user.js
                                  // 导航；拦下来走安装确认，而不是把源码当网页打开。
                                  if (looksLikeUserScriptUrl(raw.toString())) {
                                    unawaited(
                                        _installUserScript(raw.toString()));
                                    return NavigationActionPolicy.CANCEL;
                                  }
                                  if (scheme == 'about' ||
                                      scheme == 'http' ||
                                      scheme == 'https') {
                                    return NavigationActionPolicy.ALLOW;
                                  }
                                  // 本地 HTML 主页自己的相跳（同目录文件）放行；其他
                                  // file:// 一律拦掉，避免页面借机打开本地文件。
                                  if (scheme == 'file' &&
                                      _homeConfig.mode == WebHomeMode.local &&
                                      _isHomeAddress(raw.toString())) {
                                    return NavigationActionPolicy.ALLOW;
                                  }
                                  // mailto:/tel:/intent: 等交给系统会跳出 App，这里直接忽略。
                                  return NavigationActionPolicy.CANCEL;
                                },
                                onDownloadStartRequest: (controller, request) {
                                  if (_looksLikeUserScriptRequest(request)) {
                                    unawaited(
                                      _installUserScript(
                                          request.url.toString()),
                                    );
                                    return;
                                  }
                                  _handleDownload(request);
                                },
                                onReceivedHttpAuthRequest:
                                    (controller, challenge) =>
                                        _handleHttpAuth(challenge),
                                onPermissionRequest: (controller, request) =>
                                    _handleSitePermissionRequest(request),
                                onGeolocationPermissionsShowPrompt:
                                    (controller, origin) =>
                                        _handleGeolocationPrompt(origin),
                                onReceivedClientCertRequest:
                                    (controller, challenge) async {
                                  if (mounted) {
                                    AppDialogs.showWarning('该网站要求客户端证书，暂不支持');
                                  }
                                  return ClientCertResponse(
                                    action: ClientCertResponseAction.CANCEL,
                                    certificatePath: '',
                                  );
                                },
                                onReceivedError: (controller, request, error) {
                                  // 只处理主文档失败；子资源失败不影响整页。
                                  if (request.isForMainFrame != true) return;
                                  final load = _toolLoad;
                                  if (load != null && !load.isCompleted) {
                                    load.completeError(
                                        StateError(error.description));
                                  }
                                  if (!mounted) return;
                                  setState(() => _loading = false);
                                },
                              ),
                              // 进度条和 WebView 同一层，盖在顶部，不占布局高度。
                              if (_loading)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  top: 0,
                                  child: IgnorePointer(
                                    child: LinearProgressIndicator(
                                      value: _progress > 0 && _progress < 1
                                          ? _progress
                                          : null,
                                      minHeight: 2,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 底部操作区：标题胶囊 + 标签页 + 更多。
                  // 页面下滑时收起，WebView 真正铺满全屏；上滑时重新展开。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: AnimatedSlide(
                      offset: Offset(0, _bottomBarHidden ? 1 : 0),
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: IgnorePointer(
                        ignoring: _bottomBarHidden,
                        child: RepaintBoundary(
                          child: _buildBottomBar(context, scheme, barColor),
                        ),
                      ),
                    ),
                  ),
                  if (_addressVisible) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _closeAddressBar,
                        // 遮罩是静态的，单独缓存一层，地址栏动画时不用整屏重绘。
                        child: RepaintBoundary(
                          child: ColoredBox(
                            color: scheme.scrim.withValues(alpha: 0.25),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: _AddressBarOverlay(
                        initialText: _atHome ? '' : _currentUrl,
                        onSubmit: _submitAddress,
                        searchEngine: _settings.searchEngine,
                        onSearchEngineChanged: _changeSearchEngine,
                        suggestionLoader: _loadAddressSuggestions,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 底栏 / 状态栏实际使用的底色：取到什么颜色就用什么颜色。
  Color _effectiveBarColor(ColorScheme scheme) {
    if (!_settings.siteColorEnabled) return scheme.surface;
    return widget.tab.barColor ?? scheme.surface;
  }

  Widget _buildBottomBar(
    BuildContext context,
    ColorScheme scheme,
    Color barColor,
  ) {
    final theme = Theme.of(context);
    final tinted = widget.tab.siteColor != null && _settings.siteColorEnabled;
    // 站点色可能很亮也可能很暗：整条底栏（文字/图标/描边）统一用派生前景色，
    // 不再假设是浅色主题。
    final onBar = tinted ? siteBarForeground(barColor) : scheme.onSurface;
    final barScheme = tinted
        ? scheme.copyWith(
            surface: barColor,
            onSurface: onBar,
            onSurfaceVariant: onBar.withValues(alpha: 0.75),
            // 标题胶囊：在同色上压一点，保留层级且不牺牲对比度。
            surfaceContainerHighest: siteBarCapsuleColor(barColor, onBar),
            outline: onBar.withValues(alpha: 0.42),
          )
        : scheme;

    final bar = AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      color: barColor,
      // 透明 Material 撑起 InkWell 的水波纹（底色在下面一层）。
      child: Material(
        type: MaterialType.transparency,
        child: Builder(
          builder: (barContext) => SafeArea(
            top: false,
            minimum: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            child: Row(
              children: [
                Expanded(child: _buildTitleCapsule(barContext)),
                const SizedBox(width: AppSpacing.xs),
                _TabsButton(
                  count: widget.tabCount,
                  onPressed: widget.onOpenTabs,
                  onLongPress: _openHome,
                ),
                _buildMoreButton(barContext),
              ],
            ),
          ),
        ),
      ),
    );

    if (!tinted) return bar;
    return Theme(
      data: theme.copyWith(
        colorScheme: barScheme,
        iconTheme: IconThemeData(color: onBar),
        textTheme: theme.textTheme.apply(bodyColor: onBar, displayColor: onBar),
      ),
      child: bar,
    );
  }

  Widget _buildTitleCapsule(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      height: 44,
      decoration: BoxDecoration(
        // 无边框小圆角胶囊。
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: _openAddressBar,
              onLongPress: _atHome ? null : _copyUrl,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: _loading ? '停止' : '刷新',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 36, height: 36),
            padding: EdgeInsets.zero,
            iconSize: 18,
            icon: Icon(_loading ? TablerIcons.x : TablerIcons.refresh),
            onPressed: _reloadOrStop,
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  Widget _buildMoreButton(BuildContext context) {
    return Semantics(
      button: true,
      label: '更多，长按回首页',
      child: SizedBox(
        width: 48,
        height: 48,
        child: InkResponse(
          onTap: _handleMore,
          onLongPress: _exitBrowser,
          radius: 24,
          child: const Center(child: Icon(TablerIcons.dots_vertical)),
        ),
      ),
    );
  }

  void _reloadOrStop() {
    if (_loading) {
      _controller?.stopLoading();
      return;
    }
    if (_atHome) {
      unawaited(_openHome());
    } else {
      _controller?.reload();
    }
  }

  void _exitBrowser() {
    if (!mounted) return;
    // 浏览器是常驻分支：回首页只切分支，标签页/WebView 状态保留。
    AppShellNavigator.showHome();
  }

  /// 浏览器分支退到后台：暂停 WebView 定时器/媒体，但保留页面状态。
  Future<void> pauseWebView() async {
    try {
      await _controller?.pauseTimers();
      await _controller?.pause();
    } catch (_) {
      // WebView 正在销毁/重建时忽略。
    }
  }

  /// 浏览器分支回到前台：恢复 WebView。
  Future<void> resumeWebView() async {
    try {
      await _controller?.resume();
      await _controller?.resumeTimers();
    } catch (_) {
      // WebView 正在销毁/重建时忽略。
    }
  }

  Widget _buildFindBar(ColorScheme scheme, TextTheme textTheme) {
    return Material(
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 2,
        ),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _findController,
                focusNode: _findFocus,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onChanged: (_) => _findHasQuery = false,
                onSubmitted: (_) => _find(forward: true),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '页内查找',
                  border: InputBorder.none,
                  prefixIcon: Icon(TablerIcons.search, size: 18),
                ),
                style: textTheme.bodyMedium,
              ),
            ),
            IconButton(
              tooltip: '上一个',
              icon: const Icon(TablerIcons.chevron_up),
              onPressed: () => _find(forward: false),
            ),
            IconButton(
              tooltip: '下一个',
              icon: const Icon(TablerIcons.chevron_down),
              onPressed: () => _find(forward: true),
            ),
            IconButton(
              tooltip: '关闭',
              icon: const Icon(TablerIcons.x),
              onPressed: _closeFind,
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部工具栏中间的标签页按钮（方框数字，和 Chrome 一致）。
class _TabsButton extends StatelessWidget {
  const _TabsButton({
    required this.count,
    required this.onPressed,
    required this.onLongPress,
  });

  final int count;
  final VoidCallback onPressed;

  /// 长按回到主页（主页按钮已从导航头移除）。
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Tooltip(
      message: '标签页',
      child: InkWell(
        onTap: onPressed,
        onLongPress: onLongPress,
        borderRadius: AppRadius.allSM,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: scheme.outline, width: 1.4),
                borderRadius: BorderRadius.circular(7),
              ),
              child: Text(
                '$count',
                style: textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 地址栏覆盖层。
///
/// 只有这里依赖键盘 inset（`MediaQuery.viewInsets`）。把它从浏览器页的
/// build 里拆出来，键盘动画期间就只会重建这一小块，不会带着
/// InAppWebView / 底部操作区一起重建。
///
/// 位置动画全部走 `Transform`（合成层平移）：地址栏本体包在
/// `RepaintBoundary` 里，键盘弹出的每一帧只做一次矩阵更新，
/// 不重建、不重新布局、不重绘地址栏。
class _AddressBarOverlay extends StatelessWidget {
  const _AddressBarOverlay({
    required this.initialText,
    required this.onSubmit,
    required this.searchEngine,
    required this.onSearchEngineChanged,
    this.suggestionLoader,
  });

  final String initialText;
  final ValueChanged<String> onSubmit;
  final WebSearchEngine searchEngine;
  final Future<void> Function(WebSearchEngine) onSearchEngineChanged;
  final WebSuggestionLoader? suggestionLoader;

  @override
  Widget build(BuildContext context) {
    // 键盘高度和底部安全区（导航条）。
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;

    // 地址栏内部底部留白与底部操作区保持一致（都是底部安全区），这样两条
    // 栏的总高度相同：4 + 48 + 安全区。
    // 键盘弹出时整体向上平移，让输入行落在键盘上方 4dp，
    // bar 的背景底边则藏到键盘后面。
    //
    // 这里「不再」给键盘位移加隐式动画：系统已经把键盘 inset 逐帧推上来，
    // 再叠一层 180ms 缓动会让地址栏整体落后键盘 100px 左右，
    // 表现为输入框先被键盘盖住、再追上来。直接跟 inset 才能和键盘同步。
    final barBottomInset = safeBottom;
    final contentPad =
        barBottomInset > AppSpacing.xs ? barBottomInset : AppSpacing.xs;
    final lift = keyboardInset + AppSpacing.xs - contentPad;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Transform.translate(
        offset: Offset(0, lift > 0 ? -lift : 0),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          // 保持不透明，地址栏一出现就直接盖住底部操作区，
          // 避免滑入过程中还透出后面的标题胶囊。
          builder: (context, value, child) => Transform.translate(
            offset: Offset(0, (1 - value) * 28),
            child: child,
          ),
          child: RepaintBoundary(
            child: WebAddressBar(
              initialText: initialText,
              onSubmit: onSubmit,
              searchEngine: searchEngine,
              onSearchEngineChanged: onSearchEngineChanged,
              suggestionLoader: suggestionLoader,
              bottomInset: barBottomInset,
            ),
          ),
        ),
      ),
    );
  }
}
