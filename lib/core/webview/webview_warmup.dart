import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 预热 Android WebView 引擎。
///
/// 首屏稳定后创建一个不可见的 `HeadlessInAppWebView`（只加载 about:blank），
/// 把 WebView provider / Chromium 引擎的初始化开销提前。真正的浏览器 WebView
/// 创建后立即释放预热实例，避免长期占用内存；如果用户一直没打开浏览器，
/// 也会在 [keepAlive] 后自动释放。
class WebViewWarmup {
  WebViewWarmup._();

  static final WebViewWarmup instance = WebViewWarmup._();

  static const Duration _startDelay = Duration(milliseconds: 1200);
  static const Duration _keepAlive = Duration(seconds: 60);

  Timer? _startTimer;
  Timer? _disposeTimer;
  HeadlessInAppWebView? _view;
  bool _started = false;

  /// 每次 release/warmUp 递增，避免“预热还没跑完就被 release”的竞态。
  int _generation = 0;

  /// 首帧后调用；延迟启动，避开首屏装配和列表加载。
  void schedule() {
    if (_started || _startTimer != null) return;
    _startTimer = Timer(_startDelay, () {
      _startTimer = null;
      unawaited(warmUp());
    });
  }

  Future<void> warmUp() async {
    if (_started) return;
    _started = true;
    final generation = ++_generation;
    debugPrint('WebViewWarmup: start');
    final view = HeadlessInAppWebView(
      initialSize: const Size(1, 1),
      initialUrlRequest: URLRequest(url: WebUri('about:blank')),
      initialSettings: InAppWebViewSettings(
        // 只初始化引擎，不跑页面脚本/网络。
        javaScriptEnabled: false,
        cacheEnabled: true,
        mediaPlaybackRequiresUserGesture: true,
      ),
    );
    try {
      await view.run();
      if (generation != _generation) {
        try {
          await view.dispose();
        } catch (_) {}
        return;
      }
      _view = view;
      debugPrint('WebViewWarmup: ready');
      _disposeTimer = Timer(_keepAlive, () => unawaited(release()));
    } catch (error) {
      debugPrint('WebViewWarmup: 预热失败 - $error');
      _started = false;
      try {
        await view.dispose();
      } catch (_) {}
    }
  }

  /// 真正的浏览器 WebView 已经创建，或应用不再需要预热时调用。
  Future<void> release() async {
    _generation++;
    _startTimer?.cancel();
    _startTimer = null;
    _disposeTimer?.cancel();
    _disposeTimer = null;
    final view = _view;
    _view = null;
    _started = false;
    if (view != null) {
      debugPrint('WebViewWarmup: release');
      try {
        await view.dispose();
      } catch (_) {}
    }
  }
}
