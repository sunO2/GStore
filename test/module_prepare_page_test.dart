import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/router/module_route_guard.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/ModuleManager.dart' show RustModuleInstance;
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:gstore/core/rust/module_progress_ownership.dart';
import 'package:gstore/core/routers.dart';
import 'package:gstore/page/module_prepare/view.dart';
import 'package:mockito/mockito.dart';

class _FakeModuleHandle extends Mock implements ModuleHandle {}

class _FakeRustModuleInstance extends Mock implements RustModuleInstance {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bootstrap = ModuleBootstrap.instance;

  setUp(() {
    bootstrap.debugReset();
    ModuleRouteHandoff.instance.debugReset();
    ModuleProgressOwnership.instance.debugReset();
  });

  tearDown(() {
    bootstrap.debugReset();
    ModuleRouteHandoff.instance.debugReset();
    ModuleProgressOwnership.instance.debugReset();
  });

  Widget hostFor(String location, {required GoRouter router}) {
    return MaterialApp.router(
      routerConfig: router,
      theme: ThemeData(useMaterial3: true),
    );
  }

  GoRouter buildRouter() => GoRouter(
    initialLocation: '/start',
    routes: <RouteBase>[
      GoRoute(
        path: '/start',
        builder: (context, state) => const Scaffold(body: Text('start-page')),
      ),
      GoRoute(
        path: AppRoute.modulePrepare,
        builder: (context, state) =>
            ModulePreparePage(token: state.uri.queryParameters['token'] ?? ''),
      ),
      GoRoute(
        path: '/target',
        builder: (context, state) {
          final extra = GoRouterState.of(context).extra;
          return Scaffold(
            body: Text(
              'target-page:${state.uri.queryParameters['x']}:$extra',
              key: const Key('target-page'),
            ),
          );
        },
      ),
    ],
  );

  testWidgets('未就绪时显示中转页进度，完成后进入目标页并恢复 extra', (tester) async {
    final ensureCompleter = Completer<bool>();
    bootstrap.debugConfigure(
      ensureOverride:
          (
            String module, {
            required bool allowDownload,
            ModuleProgressCallback? onProgress,
          }) async {
            onProgress?.call(0.25, sizeBytes: 1024 * 1024);
            return ensureCompleter.future;
          },
      loadOverride: (String module) async => _FakeModuleHandle(),
      factoryOverride: (ModuleHandle handle) async => _FakeRustModuleInstance(),
      delayOverride: (Duration duration) async {},
    );

    final token = ModuleRouteHandoff.instance.put(
      targetLocation: '/target?x=1',
      extra: <String, Object?>{'from': 'guard'},
      modules: const <String>['proxy'],
    );
    final router = buildRouter();
    await tester.pumpWidget(hostFor('/start', router: router));

    // 模拟经路由守卫拦截：push 到中转页。
    router.push(
      Uri(
        path: AppRoute.modulePrepare,
        queryParameters: <String, String>{'token': token},
      ).toString(),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('module_prepare_page')), findsOneWidget);
    expect(find.text('网络代理'), findsOneWidget);
    expect(ModuleProgressOwnership.instance.isSuppressed('proxy'), isTrue);

    // 下载进度应反映在页面进度条上。
    await tester.pump();
    final progressBar = tester.widget<LinearProgressIndicator>(
      find.byKey(const Key('module_progress_proxy')),
    );
    expect(progressBar.value, closeTo(0.25, 0.001));

    ensureCompleter.complete(true);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('target-page')), findsOneWidget);
    expect(
      find.text("target-page:1:{from: guard}"),
      findsOneWidget,
      reason: '目标 query 与 extra 应原样恢复',
    );
    expect(ModuleProgressOwnership.instance.isSuppressed('proxy'), isFalse);
  });

  testWidgets('token 失效时展示兜底页，不崩溃', (tester) async {
    final router = buildRouter();
    await tester.pumpWidget(hostFor('/start', router: router));
    router.push(
      Uri(
        path: AppRoute.modulePrepare,
        queryParameters: const <String, String>{'token': 'missing'},
      ).toString(),
    );
    await tester.pumpAndSettle();

    expect(find.text('准备任务已失效'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
