// 启动页偏好：默认首页、可持久化、冷启动 redirect 只消费一次。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/config/startup_preferences.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/routers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    StartupPreferences.debugReset();
  });

  test('默认进入首页', () async {
    await StartupPreferences.load();
    expect(StartupPreferences.openBrowser, isFalse);
    expect(StartupPreferences.takeColdStartRedirect('/'), isFalse);
  });

  test('开启后下次冷启动重定向到浏览器，且只生效一次', () async {
    await StartupPreferences.setOpenBrowser(true);
    await StartupPreferences.load();

    expect(StartupPreferences.openBrowser, isTrue);
    expect(StartupPreferences.takeColdStartRedirect('/'), isTrue);
    // 用户之后回首页不应再次被重定向。
    expect(StartupPreferences.takeColdStartRedirect('/'), isFalse);
  });

  test('显式入口可以取消本次冷启动重定向', () async {
    await StartupPreferences.setOpenBrowser(true);
    await StartupPreferences.load();
    StartupPreferences.cancelColdStartRedirect();

    expect(StartupPreferences.takeColdStartRedirect('/'), isFalse);
  });

  test('非首页首跳会消费标记，避免之后回首页误跳浏览器', () async {
    await StartupPreferences.setOpenBrowser(true);
    await StartupPreferences.load();

    expect(
      StartupPreferences.takeColdStartRedirect('/GStore/webView'),
      isFalse,
    );
    expect(StartupPreferences.takeColdStartRedirect('/'), isFalse);
  });

  test('关闭后写回 false，下次进入首页', () async {
    await StartupPreferences.setOpenBrowser(true);
    await StartupPreferences.setOpenBrowser(false);
    await StartupPreferences.load();

    expect(StartupPreferences.openBrowser, isFalse);
    expect(StartupPreferences.takeColdStartRedirect('/'), isFalse);
  });

  testWidgets('appRouter 首次 redirect 把首页转到浏览器分支', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    StartupPreferences.debugReset();
    await StartupPreferences.setOpenBrowser(true);
    await StartupPreferences.load();

    BuildContext? context;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (ctx) {
        context = ctx;
        return const SizedBox.shrink();
      }),
    ));
    final ctx = context!;

    final state = GoRouterState(
      appRouter.configuration,
      uri: Uri.parse(AppRoute.home),
      matchedLocation: AppRoute.home,
      fullPath: AppRoute.home,
      pathParameters: const <String, String>{},
      pageKey: const ValueKey<String>('startup-test'),
    );
    final first = await appRouter.configuration.topRedirect(ctx, state);
    final second = await appRouter.configuration.topRedirect(ctx, state);

    expect(first, AppRoute.webView);
    expect(second, isNull);
  });
}
