// 根导航分支：首页与浏览器必须落在两个不同的 StatefulShellBranch。
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/routers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<String> goRoutePaths(RouteMatchList matches) {
    final paths = <String>[];
    void visit(RouteMatchBase match) {
      final route = match.route;
      if (route is GoRoute) paths.add(route.path);
      if (match is ShellRouteMatch) {
        for (final child in match.matches) {
          visit(child);
        }
      }
    }

    for (final match in matches.matches) {
      visit(match);
    }
    return paths;
  }

  test('首页与浏览器分别匹配到两个 Shell 分支', () {
    final home = appRouter.configuration.findMatch(Uri.parse(AppRoute.home));
    final web = appRouter.configuration.findMatch(Uri.parse(AppRoute.webView));

    expect(goRoutePaths(home), contains(AppRoute.home));
    expect(goRoutePaths(web), contains(AppRoute.webView));
    expect(home.matches.any((m) => m.route is StatefulShellRoute), isTrue);
    expect(web.matches.any((m) => m.route is StatefulShellRoute), isTrue);
    expect(home.uri.path, AppRoute.home);
    expect(web.uri.path, AppRoute.webView);
  });

  test('二级页面仍匹配根路由，不落进浏览器分支', () {
    final settings =
        appRouter.configuration.findMatch(Uri.parse(AppRoute.settings));
    expect(goRoutePaths(settings), contains(AppRoute.settings));
    // 根路由由 shell 之上的 root navigator 承载。
    expect(settings.matches.any((m) => m.route is StatefulShellRoute), isFalse);
  });
}
