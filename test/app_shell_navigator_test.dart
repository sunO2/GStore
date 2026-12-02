// 根分支切换：goBranch 恢复两个分支的 Navigator，页面 state 不丢。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('首页/浏览器分支切换保留各自页面 state', (tester) async {
    final rootKey = GlobalKey<NavigatorState>();
    final router = GoRouter(
      navigatorKey: rootKey,
      initialLocation: '/a',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, navigationShell) {
            AppShellNavigator.attach(navigationShell);
            return navigationShell;
          },
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                path: '/a',
                builder: (_, __) => const _CounterPage(label: 'A'),
              ),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                path: '/b',
                builder: (_, __) => const _CounterPage(label: 'B'),
              ),
            ]),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    // 首页分支 A 计数 +2
    await tester.tap(find.byKey(const Key('counter-A')));
    await tester.tap(find.byKey(const Key('counter-A')));
    await tester.pump();
    expect(find.text('A: 2'), findsOneWidget);

    // 切到浏览器分支 B，计数 +3
    AppShellNavigator.showBrowser();
    await tester.pumpAndSettle();
    expect(find.text('B: 0'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('counter-B')));
    }
    await tester.pump();
    expect(find.text('B: 3'), findsOneWidget);

    // 回首页分支 A：state 保留
    AppShellNavigator.showHome();
    await tester.pumpAndSettle();
    expect(find.text('A: 2'), findsOneWidget);

    // 再回浏览器分支 B：state 保留
    AppShellNavigator.showBrowser();
    await tester.pumpAndSettle();
    expect(find.text('B: 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _CounterPage extends StatefulWidget {
  const _CounterPage({required this.label});

  final String label;

  @override
  State<_CounterPage> createState() => _CounterPageState();
}

class _CounterPageState extends State<_CounterPage> {
  int count = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${widget.label}: $count'),
            TextButton(
              key: Key('counter-${widget.label}'),
              onPressed: () => setState(() => count++),
              child: const Text('+1'),
            ),
          ],
        ),
      ),
    );
  }
}
