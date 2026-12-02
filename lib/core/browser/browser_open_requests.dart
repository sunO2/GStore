/// 浏览器打开请求（跨路由/分支传递 URL）。
///
/// 浏览器分支是常驻的：切到 `/webView` 时 `WebPage` 已经存在，`GoRouter` 的
/// `extra` 不会重新执行 `initState`。外部链接/AI 链接因此先把请求放到这里，
/// 再由已挂载的 `WebPage` 消费并新建标签页。
library;

import 'package:flutter/foundation.dart';

/// 一次「用内置浏览器打开」的请求。
@immutable
class BrowserOpenRequest {
  const BrowserOpenRequest({required this.url, this.title});

  final String url;
  final String? title;

  @override
  String toString() => 'BrowserOpenRequest($url)';
}

class BrowserOpenRequests {
  BrowserOpenRequests._();

  static final ValueNotifier<BrowserOpenRequest?> _pending =
      ValueNotifier<BrowserOpenRequest?>(null);

  /// 是否有待处理请求（测试/诊断用）。
  static BrowserOpenRequest? get pending => _pending.value;

  /// 放入一个打开请求；浏览器分支消费后清空。
  static void push(BrowserOpenRequest request) {
    _pending.value = request;
  }

  /// 取出并清空请求。
  static BrowserOpenRequest? consume() {
    final value = _pending.value;
    if (value != null) _pending.value = null;
    return value;
  }

  static void addListener(VoidCallback listener) =>
      _pending.addListener(listener);

  static void removeListener(VoidCallback listener) =>
      _pending.removeListener(listener);

  @visibleForTesting
  static void clear() => _pending.value = null;
}
