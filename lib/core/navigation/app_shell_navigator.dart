/// 首页 / 浏览器双根分支切换器。
///
/// 浏览器分支通过 `StatefulShellRoute.indexedStack` 常驻；页面切换分支时
/// 优先用 `goBranch` 恢复该分支上次的 RouteMatchList，避免 `go('/webView')`
/// 重新匹配导致 WebPage/WebView 被重建。
library;

import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';

import 'package:gstore/core/routers.dart';

class AppShellNavigator {
  AppShellNavigator._();

  static StatefulNavigationShell? _shell;
  static GoRouter? Function()? _routerProvider;

  /// 浏览器分支是否在前台；WebPage 据此暂停/恢复后台 WebView。
  static final ValueNotifier<bool> browserVisible = ValueNotifier<bool>(false);

  /// 由 `appRouter` 所在库注入，避免 navigation 层反向依赖整个路由表。
  static void attachRouter(GoRouter? Function() provider) {
    _routerProvider = provider;
  }

  static void attach(StatefulNavigationShell shell) {
    _shell = shell;
  }

  static void updateVisibility(int index) {
    final visible = index == 1;
    if (browserVisible.value != visible) {
      browserVisible.value = visible;
    }
  }

  static void showHome() {
    final shell = _shell;
    if (shell != null) {
      shell.goBranch(0);
    } else {
      _routerProvider?.call()?.go(AppRoute.home);
    }
  }

  static void showBrowser() {
    final shell = _shell;
    if (shell != null) {
      shell.goBranch(1);
    } else {
      _routerProvider?.call()?.go(AppRoute.webView);
    }
  }
}
