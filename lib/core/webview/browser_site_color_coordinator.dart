/// 站点主色协调器：缓存套用、取色节流/重试、过期结果丢弃与页面归属校验。
///
/// 从 `BrowserTabPageState` 抽出，保留原有行为：
/// * 换站先用域名缓存上色，同站子页面保留当前颜色；
/// * 同一域名 1.5s 内不重复跑取色脚本，SPA 首次未命中会补探测两次；
/// * 取色请求带序号，切页/销毁后丢弃过期结果；
/// * 只接受与目标 host 匹配的页面返回的 payload。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'browser_tab_state.dart';
import 'web_home.dart';
import 'web_site_color.dart';
import 'web_site_color_store.dart';

class BrowserSiteColorCoordinator {
  String _probeHost = '';
  DateTime? _probeAt;
  int _requestId = 0;

  /// 让当前所有进行中的取色回调失效（销毁页面时调用）。
  void invalidate() {
    _requestId++;
  }

  /// 跳到另一个站点时立刻换成缓存的站点色（没缓存就先回到主题色），
  /// 避免短时间显示上一个站点的颜色。
  void syncCache(
    BrowserTabState tab,
    String url, {
    required bool atHome,
  }) {
    if (atHome) {
      tab.setSiteColor(null, url: url);
      tab.applyLocationColor(kWebHomeOrigin, null);
      return;
    }
    final host = siteHostOf(url);
    final cached =
        host.isEmpty ? null : WebSiteColorStore.instance.colorFor(host);
    tab.applyLocationColor(url, cached);
  }

  /// 取站点主色并上色：`meta theme-color` → 页面顶部实际颜色 → header/nav → body。
  ///
  /// 只在页面加载完 / SPA 换了地址时跑一次 JS，同一域名 1.5s 内不重复取；
  /// 第一次没取到时（SPA 顶栏可能比 load 事件晚一帧）会隔 700ms 再补两次。
  Future<bool> refresh(
    InAppWebViewController controller, {
    required String? url,
    required String currentUrl,
    required bool atHome,
    required bool enabled,
    required BrowserTabState tab,
    required bool Function() isMounted,
    bool allowRetry = true,
    bool force = false,
  }) async {
    if (!enabled) return false;
    if (atHome) return false;
    final host = siteHostOf(url ?? currentUrl);
    if (host.isEmpty) return false;
    final now = DateTime.now();
    final last = _probeAt;
    if (!force &&
        last != null &&
        host == _probeHost &&
        now.difference(last) < const Duration(milliseconds: 1500)) {
      return tab.siteColor != null;
    }
    _probeAt = now;
    _probeHost = host;
    final id = ++_requestId;
    final pageUrl = url ?? currentUrl;
    if (await _probe(
      controller,
      host,
      id,
      pageUrl,
      tab: tab,
      isMounted: isMounted,
    )) {
      return true;
    }
    // 期间又开始了新的取色/跳转：交给后来者处理，不要清色。
    if (!isMounted() || id != _requestId) return true;
    // SPA 的首屏常常比 onLoadStop 晚：多补两次再下结论。
    if (allowRetry) {
      for (final delay in const [
        Duration(milliseconds: 700),
        Duration(milliseconds: 1500),
      ]) {
        await Future<void>.delayed(delay);
        if (!isMounted() || id != _requestId) return true;
        if (await _probe(
          controller,
          host,
          id,
          pageUrl,
          tab: tab,
          isMounted: isMounted,
        )) {
          return true;
        }
        if (!isMounted() || id != _requestId) return true;
      }
    }
    if (tab.host != host) return false;
    // 这个页面没有主色：只清「上一页留下的」颜色，缓存按域名共享，
    // 不要因为一次探测失败就把整站的颜色删掉（慢 SPA 会误伤）。
    tab.clearSiteColorIfStale(pageUrl);
    return false;
  }

  /// 跑一次取色脚本，命中可用颜色时返回 true。
  Future<bool> _probe(
    InAppWebViewController controller,
    String host,
    int id,
    String url, {
    required BrowserTabState tab,
    required bool Function() isMounted,
  }) async {
    final raw = await controller.evaluateJavascript(
      source: siteColorProbeScript,
    );
    if (!isMounted() || id != _requestId) return false;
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
    if (!isMounted() || tab.host != host) return false;
    tab.setSiteColor(picked, url: url);
    return true;
  }
}
