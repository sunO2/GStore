import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:go_router/go_router.dart';

import 'package:gstore/core/config/startup_preferences.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/request_debug/request_debug.dart';
import 'package:gstore/page/page.dart';
import 'package:gstore/page/app_snapshot/apps_list.dart';
import 'package:gstore/page/proxy/proxy_capture_bridge.dart';

import '../routers.dart';
import 'module_route_guard.dart';
import 'route_args.dart';

/// 返回首页时重置键盘焦点（原 main.dart 的 HomeFocusResetObserver，随路由迁移）
///
/// Flutter 路由 pop 存在焦点恢复机制：pop 回首页时会把焦点恢复到
/// 推入二级页前持有焦点的首页 TextField（搜索框/AI 输入栏），导致键盘自动弹出。
/// 此 observer 在 pop 回首页（previousRoute 为 home）后统一 unfocus。
class HomeFocusResetObserver extends NavigatorObserver {
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (previousRoute?.settings.name == AppRoute.home) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        FocusManager.instance.primaryFocus?.unfocus();
      });
    }
  }
}

/// 全局导航 key 定义见 lib/core/navigation/nav_key.dart（appNavigatorKey）。

/// 首页分支的 Navigator（StatefulShellRoute 保活）。
final GlobalKey<NavigatorState> homeNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'home-branch',
);

/// 浏览器分支的 Navigator（切回首页时不 pop，WebView 状态保留）。
final GlobalKey<NavigatorState> webNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'web-branch',
);

/// 旧搜索路径（历史拼写 `/GStore/seawrch`）→ 规范路径重定向目标。
///
/// 返回 `null` 表示无需重定向；保留 query 参数，兼容旧深链/书签。
String? legacyRouteRedirect(Uri uri) {
  if (uri.path != AppRoute.legacySearch) return null;
  return AppRoute.search + (uri.hasQuery ? '?${uri.query}' : '');
}

/// 读取当前 GoRouter 路由的 extra（原 Get.arguments）。
///
/// 容错版本：测试/非 GoRouter 环境（直接 pump 页面）无路由 scope 时返回 null，
/// 与 GetX 时代"无参数时 Get.arguments == null"语义一致。
Object? goRouterExtraOf(BuildContext context) {
  try {
    return GoRouterState.of(context).extra;
  } catch (_) {
    return null;
  }
}

/// 读取并强类型解析当前路由 extra；缺失/类型不符返回 `null` 并记录日志。
T? goRouterExtraAs<T>(BuildContext context, {String routeName = 'current'}) {
  final extra = goRouterExtraOf(context);
  if (extra == null) return null;
  if (extra is T) return extra as T;
  debugPrint('[Router] $routeName: extra 期望 $T，实际 ${extra.runtimeType}，已忽略');
  return null;
}

/// 浏览器路由参数（安全强类型解析；缺失/非法值返回安全默认）。
({String? url, String? title}) webViewRouteArgs(Object? extra) {
  final args = routeExtraMap(extra, routeName: AppRoute.webView);
  return (
    url: routeExtraString(args, 'url', routeName: AppRoute.webView),
    title: routeExtraString(args, 'title', routeName: AppRoute.webView),
  );
}

/// 阅读模式路由参数（安全强类型解析；缺失/非法值返回安全空值）。
({String text, String title, String url, int sessionId}) webReaderRouteArgs(
  Object? extra,
) {
  final args = routeExtraMap(extra, routeName: AppRoute.webReader);
  return (
    text: routeExtraString(args, 'text', routeName: AppRoute.webReader) ?? '',
    title: routeExtraString(args, 'title', routeName: AppRoute.webReader) ?? '',
    url: routeExtraString(args, 'url', routeName: AppRoute.webReader) ?? '',
    sessionId:
        routeExtraInt(args, 'sessionId', routeName: AppRoute.webReader) ?? 0,
  );
}

/// 解析「请求调试」路由 extra 目标分区 + 改写规则预填（plan todo 7）。
///
/// 抓包详情「创建改写规则」经 `appRouter.go(..., extra: CaptureRulePrefill)`
/// 传入预填；此时落到「改写规则」分区并把预填透传给页面。无 extra（普通入口）
/// 或非预填 extra → 记录并返回 `null`，由页面取默认分区（行为不变）。
({RequestDebugSection? section, CaptureRulePrefill? rulePrefill})
requestDebugRouteArgs(Object? extra) {
  final prefill = routeExtraAs<CaptureRulePrefill>(
    extra,
    routeName: AppRoute.requestDebug,
  );
  if (prefill != null) {
    return (section: RequestDebugSection.rules, rulePrefill: prefill);
  }
  return (section: null, rulePrefill: null);
}

/// 未知路由 / 路由构建失败的兜底页。
///
/// 仅使用当前主题令牌，不依赖其它页面/业务状态，避免错误页自身再次抛错。
class RouteErrorPage extends StatelessWidget {
  const RouteErrorPage({super.key, this.location});

  /// 未匹配的 location（仅用于展示/排查，不含业务参数值）。
  final String? location;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final location = this.location;
    return Scaffold(
      appBar: AppBar(title: const Text('页面不存在')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: scheme.error),
              const SizedBox(height: 16),
              Text(
                '页面不存在或无法打开',
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (location != null && location.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  location,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => context.go(AppRoute.home),
                child: const Text('返回首页'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// GoRouter `errorBuilder` 兜底构造器。
Widget buildRouteErrorPage(BuildContext context, GoRouterState state) {
  final location = state.uri.toString();
  debugPrint('[Router] 未匹配或无法构建的路由: $location');
  return RouteErrorPage(location: location);
}

/// 构造「请求调试」页：读取 `state.extra` 并透传抓包改写规则预填。
///
/// [facade] 仅供测试注入；生产走页面默认装配。
Widget buildRequestDebugRoute(
  GoRouterState state, {
  RequestDebugFacade? facade,
}) {
  final args = requestDebugRouteArgs(state.extra);
  return RequestDebugPage(
    facade: facade,
    initialSection: args.section,
    rulePrefill: args.rulePrefill,
  );
}

/// 根 Shell：首页 / 浏览器两个分支常驻，切换只改 IndexedStack index。
///
/// 系统返回优先交给当前分支的 Navigator（浏览器内先处理地址栏/网页历史，
/// 首页 AI tab 先回来源 tab）；分支处理不了时，浏览器回首页分支，首页退出 App。
class _RootShell extends StatelessWidget {
  const _RootShell({required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  Future<void> _handleSystemBack() async {
    final key = navigationShell.currentIndex == 1
        ? webNavigatorKey
        : homeNavigatorKey;
    final navigator = key.currentState;
    if (navigator != null && await navigator.maybePop()) return;
    if (navigationShell.currentIndex == 1) {
      AppShellNavigator.showHome();
      return;
    }
    await SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    // 供页面/服务在无 shell context 时切分支（保留两个分支的 Navigator 状态）。
    AppShellNavigator.attach(navigationShell);
    AppShellNavigator.updateVisibility(navigationShell.currentIndex);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        unawaited(_handleSystemBack());
      },
      child: navigationShell,
    );
  }
}

/// 全局 GoRouter 实例（logic/service/通知/深链无 context 导航统一入口）。
final GoRouter appRouter = GoRouter(
  navigatorKey: appNavigatorKey,
  initialLocation: AppRoute.home,
  observers: [HomeFocusResetObserver()],
  // 冷启动时 Android 会把「用 GStore 打开链接」的 VIEW intent 当成 Flutter
  // 深链初始路由；http(s) 不是应用内路由，先落回首页，再由
  // BrowserIntents 把内置浏览器压上去，避免出现 Page Not Found。
  redirect: (context, state) {
    final location = state.uri.toString();
    // 冷启动只消费一次：即使设置了浏览器启动，之后用户回首页也不再重定向。
    final openBrowser = StartupPreferences.takeColdStartRedirect(
      state.uri.path,
    );
    if (location.startsWith('http://') || location.startsWith('https://')) {
      return AppRoute.home;
    }
    if (openBrowser) return AppRoute.webView;
    // 旧错误拼写 `/GStore/seawrch` 兼容重定向到规范路径 `/GStore/search`。
    final legacyTarget = legacyRouteRedirect(state.uri);
    if (legacyTarget != null) return legacyTarget;
    // 插件路由中间件：目标页所需原生模块未就绪时跳到准备中转页。
    return moduleRouteRedirect(state);
  },
  // 未知路由 / 路由构建失败兜底页，避免直接落到默认英文 Error 页。
  errorBuilder: buildRouteErrorPage,
  routes: [
    GoRoute(
      path: AppRoute.modulePrepare,
      builder: (context, state) =>
          ModulePreparePage(token: state.uri.queryParameters['token'] ?? ''),
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) =>
          _RootShell(navigationShell: navigationShell),
      branches: [
        // 首页分支：应用列表 / 发现 / AI / 我的。
        StatefulShellBranch(
          navigatorKey: homeNavigatorKey,
          routes: [
            GoRoute(
              path: AppRoute.home,
              builder: (context, state) => const HomePage(),
            ),
          ],
        ),
        // 浏览器分支：常驻保活，回首页只切 index，不销毁 WebView。
        StatefulShellBranch(
          navigatorKey: webNavigatorKey,
          routes: [
            GoRoute(
              path: AppRoute.webView,
              // 浏览页里有原生 WebView（platform view），整页滑入/滑出会把
              // platform view 每帧搬运一次，退出时明显掉帧。浏览器本身也是
              // 「瞬间切页」的观感，这里直接不做转场。
              pageBuilder: (context, state) {
                final args = webViewRouteArgs(state.extra);
                return CustomTransitionPage<void>(
                  key: state.pageKey,
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                  transitionsBuilder: (_, __, ___, child) => child,
                  child: WebPage(url: args.url, title: args.title),
                );
              },
            ),
          ],
        ),
      ],
    ),
    GoRoute(
      path: AppRoute.appDetail,
      builder: (context, state) => const DetailPage(),
    ),
    GoRoute(
      path: AppRoute.categoryPage,
      builder: (context, state) => const SearchPage(),
    ),
    GoRoute(
      path: AppRoute.search,
      builder: (context, state) => const SearchPage(),
    ),
    GoRoute(
      path: AppRoute.downloadCenter,
      builder: (context, state) => const DownloadManager(),
    ),
    GoRoute(
      path: AppRoute.updateCenter,
      builder: (context, state) => const UpdateManager(),
    ),
    GoRoute(
      path: AppRoute.webViewSettings,
      builder: (context, state) => const WebViewSettingsPage(),
    ),
    GoRoute(
      path: AppRoute.webViewUserscripts,
      builder: (context, state) => const WebUserScriptsPage(),
    ),
    GoRoute(
      path: AppRoute.sitePermissions,
      builder: (context, state) => const SitePermissionsPage(),
    ),
    GoRoute(
      path: AppRoute.webReader,
      builder: (context, state) {
        final args = webReaderRouteArgs(state.extra);
        return WebReaderPage(
          text: args.text,
          title: args.title,
          url: args.url,
          sessionId: args.sessionId,
        );
      },
    ),
    GoRoute(path: AppRoute.auth, builder: (context, state) => const AuthPage()),
    GoRoute(
      path: AppRoute.fdroidRepo,
      builder: (context, state) => FdroidRepoPage(),
    ),
    GoRoute(
      path: AppRoute.logViewer,
      builder: (context, state) => const LogViewerPage(),
    ),
    GoRoute(
      path: AppRoute.qrTool,
      builder: (context, state) => const QrToolPage(),
    ),
    GoRoute(
      path: AppRoute.proxy,
      builder: (context, state) => const ProxyHomePage(),
    ),
    GoRoute(
      path: AppRoute.proxyCaptureSettings,
      builder: (context, state) => const ProxyCaptureSettingsPage(),
    ),
    GoRoute(
      path: AppRoute.proxyCaptureCa,
      builder: (context, state) => const ProxyCaptureCaPage(),
    ),
    GoRoute(
      path: AppRoute.requestDebug,
      builder: (context, state) => buildRequestDebugRoute(state),
    ),
    GoRoute(
      path: AppRoute.appSnapshotList,
      builder: (context, state) => const AppSnapshotAppsPage(),
    ),
    GoRoute(
      path: AppRoute.itTools,
      builder: (context, state) => const ItToolsPage(),
    ),
    GoRoute(
      path: AppRoute.settings,
      builder: (context, state) => const SettingsPage(),
    ),
    GoRoute(
      path: AppRoute.about,
      builder: (context, state) => const AboutPage(),
    ),
    GoRoute(
      path: AppRoute.themeSettings,
      builder: (context, state) => const ThemeSettingsPage(),
    ),
    GoRoute(
      path: AppRoute.backup,
      builder: (context, state) => const BackupPage(),
    ),
    GoRoute(
      path: AppRoute.webdavConfig,
      builder: (context, state) => const WebDavConfigPage(),
    ),
    GoRoute(
      path: AppRoute.agent,
      builder: (context, state) => const AgentPage(),
    ),
    GoRoute(
      path: AppRoute.localLlm,
      builder: (context, state) => const LocalLlmPage(),
    ),
    GoRoute(
      path: AppRoute.agentSettings,
      builder: (context, state) => const AgentSettingsPage(),
    ),
    GoRoute(
      path: AppRoute.agentWorkspace,
      builder: (context, state) => const AgentWorkspacePage(),
    ),
    GoRoute(
      path: AppRoute.agentMcp,
      builder: (context, state) => const McpServersPage(),
    ),
    GoRoute(
      path: AppRoute.agentTraces,
      builder: (context, state) => const AgentTracesPage(),
    ),
    GoRoute(
      path: AppRoute.agentConversations,
      builder: (context, state) => const AgentConversationsPage(),
    ),
    GoRoute(
      path: AppRoute.agentShadowCompare,
      builder: (context, state) => const GenkitShadowComparePage(),
    ),
    GoRoute(
      path: AppRoute.a2uiLab,
      builder: (context, state) => const A2uiLabPage(),
    ),
    GoRoute(
      path: AppRoute.installedApps,
      builder: (context, state) => const InstalledAppsPage(),
    ),
    GoRoute(
      path: AppRoute.moduleManage,
      builder: (context, state) => const ModuleManagePage(),
    ),
    GoRoute(
      path: AppRoute.perfMonitor,
      builder: (context, state) => const PerfMonitorPage(),
    ),
    GoRoute(
      path: AppRoute.perfProfiles,
      builder: (context, state) => const PerfProfilesPage(),
    ),
    GoRoute(
      path: AppRoute.batteryStats,
      builder: (context, state) => const BatteryStatsPage(),
    ),
    GoRoute(
      path: AppRoute.chargeCurve,
      builder: (context, state) => const ChargeCurvePage(),
    ),
    GoRoute(
      path: AppRoute.cacheManage,
      builder: (context, state) => const CacheManagePage(),
    ),
    GoRoute(
      path: AppRoute.databaseManage,
      builder: (context, state) => const DatabaseManagePage(),
    ),
    GoRoute(
      path: AppRoute.licenses,
      builder: (context, state) => const LicensesPage(),
    ),
  ],
);
