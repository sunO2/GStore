// WS-F: route constants + errorBuilder + typed extra parsing contracts.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/router/route_args.dart';
import 'package:gstore/core/routers.dart';

// Compile-time proof that route constants are `static const`.
const List<String> _allRoutes = <String>[
  AppRoute.home,
  AppRoute.appDetail,
  AppRoute.search,
  AppRoute.legacySearch,
  AppRoute.categoryPage,
  AppRoute.downloadCenter,
  AppRoute.updateCenter,
  AppRoute.webView,
  AppRoute.webViewSettings,
  AppRoute.webViewUserscripts,
  AppRoute.webReader,
  AppRoute.sitePermissions,
  AppRoute.auth,
  AppRoute.fdroidRepo,
  AppRoute.logViewer,
  AppRoute.qrTool,
  AppRoute.proxy,
  AppRoute.proxyCaptureSettings,
  AppRoute.proxyCaptureCa,
  AppRoute.requestDebug,
  AppRoute.appSnapshotList,
  AppRoute.itTools,
  AppRoute.settings,
  AppRoute.about,
  AppRoute.themeSettings,
  AppRoute.backup,
  AppRoute.webdavConfig,
  AppRoute.agent,
  AppRoute.agentSettings,
  AppRoute.agentWorkspace,
  AppRoute.agentMcp,
  AppRoute.agentTraces,
  AppRoute.agentConversations,
  AppRoute.agentShadowCompare,
  AppRoute.a2uiLab,
  AppRoute.localLlm,
  AppRoute.installedApps,
  AppRoute.moduleManage,
  AppRoute.perfMonitor,
  AppRoute.perfProfiles,
  AppRoute.batteryStats,
  AppRoute.chargeCurve,
  AppRoute.cacheManage,
  AppRoute.databaseManage,
  AppRoute.licenses,
];

List<String> _goRoutePaths(RouteMatchList matches) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppRoute constants', () {
    test('search typo fixed and legacy alias retained', () {
      expect(AppRoute.search, '/GStore/search');
      expect(AppRoute.legacySearch, '/GStore/seawrch');
      expect(
        AppRoute.search.contains('seawrch'),
        isFalse,
        reason: 'canonical search route must use the corrected spelling',
      );
    });

    test('all route paths are non-empty, slash-prefixed and unique', () {
      expect(_allRoutes, everyElement(startsWith('/')));
      expect(_allRoutes.toSet(), hasLength(_allRoutes.length));
    });

    test('production router registers canonical search route', () {
      final match =
          appRouter.configuration.findMatch(Uri.parse(AppRoute.search));
      expect(_goRoutePaths(match), contains(AppRoute.search));
      expect(
        _goRoutePaths(match),
        isNot(contains(AppRoute.legacySearch)),
      );
    });

    test('legacy seawrch path redirects to canonical search path', () {
      expect(
        legacyRouteRedirect(Uri.parse(AppRoute.legacySearch)),
        AppRoute.search,
      );
      expect(
        legacyRouteRedirect(
          Uri.parse('${AppRoute.legacySearch}?q=note&page=2'),
        ),
        '${AppRoute.search}?q=note&page=2',
      );
      expect(legacyRouteRedirect(Uri.parse(AppRoute.home)), isNull);
    });
  });

  group('typed route extra helpers', () {
    test('routeExtraMap safely normalizes/ignores invalid extras', () {
      expect(routeExtraMap(null, routeName: 'test'), isEmpty);
      expect(
        routeExtraMap(
          <Object?, Object?>{'url': 'https://example.test', 1: 'ignored'},
          routeName: 'test',
        ),
        <String, Object?>{'url': 'https://example.test'},
      );
      expect(
        routeExtraMap('not-a-map', routeName: 'test'),
        isEmpty,
      );
    });

    test('routeExtraString / routeExtraInt / routeExtraAs type-check safely',
        () {
      final args = <String, Object?>{
        'url': 'https://example.test',
        'badString': 42,
        'intValue': 7,
        'numericString': '12',
        'badInt': 'abc',
        'mixedAs': 'wrong-type',
      };
      expect(routeExtraString(args, 'url', routeName: 'test'),
          'https://example.test');
      expect(routeExtraString(args, 'badString', routeName: 'test'), isNull);
      expect(routeExtraString(args, 'missing', routeName: 'test'), isNull);
      expect(routeExtraInt(args, 'intValue', routeName: 'test'), 7);
      expect(routeExtraInt(args, 'numericString', routeName: 'test'), 12);
      expect(routeExtraInt(args, 'badInt', routeName: 'test'), isNull);
      expect(routeExtraInt(args, 'url', routeName: 'test'), isNull);
      expect(routeExtraAs<int>(args['mixedAs'], routeName: 'test'), isNull);
      expect(routeExtraAs<int>(args['intValue'], routeName: 'test'), 7);
      expect(routeExtraAs<String>(null, routeName: 'test'), isNull);
    });

    test('webViewRouteArgs preserves valid values and returns safe defaults',
        () {
      final valid = webViewRouteArgs(<String, Object?>{
        'url': 'https://example.test/page',
        'title': 'Example',
      });
      expect(valid.url, 'https://example.test/page');
      expect(valid.title, 'Example');

      final invalid = webViewRouteArgs(<String, Object?>{
        'url': 123,
        'title': true,
      });
      expect(invalid.url, isNull);
      expect(invalid.title, isNull);
      expect(webViewRouteArgs(null).url, isNull);
      expect(webViewRouteArgs('bad-extra').title, isNull);
    });

    test('webReaderRouteArgs preserves valid values and returns safe defaults',
        () {
      final valid = webReaderRouteArgs(<String, Object?>{
        'text': 'hello',
        'title': 'Reader',
        'url': 'https://example.test',
        'sessionId': 9,
      });
      expect(valid.text, 'hello');
      expect(valid.title, 'Reader');
      expect(valid.url, 'https://example.test');
      expect(valid.sessionId, 9);

      final stringSession = webReaderRouteArgs(<String, Object?>{
        'text': 'hello',
        'sessionId': '17',
      });
      expect(stringSession.sessionId, 17);

      final invalid = webReaderRouteArgs(<String, Object?>{
        'text': 123,
        'title': false,
        'url': <String>[],
        'sessionId': 'not-int',
      });
      expect(invalid.text, '');
      expect(invalid.title, '');
      expect(invalid.url, '');
      expect(invalid.sessionId, 0);
      expect(webReaderRouteArgs(null).text, '');
    });
  });

  group('RouteErrorPage / errorBuilder', () {
    testWidgets('unknown location renders fallback page and returns home',
        (tester) async {
      final router = GoRouter(
        initialLocation: '/GStore/__missing__',
        errorBuilder: buildRouteErrorPage,
        routes: <RouteBase>[
          GoRoute(
            path: AppRoute.home,
            builder: (context, state) =>
                const Scaffold(body: Center(child: Text('home-page'))),
          ),
        ],
      );

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      expect(find.text('页面不存在'), findsOneWidget);
      expect(find.text('页面不存在或无法打开'), findsOneWidget);
      expect(find.text('/GStore/__missing__'), findsOneWidget);

      await tester.tap(find.text('返回首页'));
      await tester.pumpAndSettle();
      expect(find.text('home-page'), findsOneWidget);
    });
  });
}
