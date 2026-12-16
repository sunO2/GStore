import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/proxy/proxy_page_visibility.dart';

class _ProbePage extends StatefulWidget {
  const _ProbePage({super.key, required this.log});

  final List<bool> log;

  @override
  State<_ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends State<_ProbePage>
    with ProxyPageVisibilityMixin<_ProbePage> {
  @override
  void onPageVisibilityChanged(bool visible) {
    widget.log.add(visible);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('push_detail'),
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('detail')),
              ),
            );
          },
          child: const Text('push'),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('路由覆盖/回到前台时触发可见性回调', (tester) async {
    final log = <bool>[];
    await tester.pumpWidget(MaterialApp(home: _ProbePage(log: log)));
    expect(log, isEmpty);

    await tester.tap(find.byKey(const Key('push_detail')));
    await tester.pumpAndSettle();
    expect(log, <bool>[false]);

    // 覆盖期间前后台切换不重复触发（已不可见）。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(log, <bool>[false]);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(log, <bool>[false]);

    // 返回上一页恢复可见。
    Navigator.of(tester.element(find.text('detail'))).pop();
    await tester.pumpAndSettle();
    expect(log, <bool>[false, true]);

    // 前台 → 后台 → 前台。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(log, <bool>[false, true, false]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(log, <bool>[false, true, false, true]);
  });
}
