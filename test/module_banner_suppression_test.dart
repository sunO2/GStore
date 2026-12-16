import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/compent/module_install_banner.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/module_progress_ownership.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ownership = ModuleProgressOwnership.instance;

  setUp(ownership.debugReset);
  tearDown(ownership.debugReset);

  Widget harness(Stream<List<ModuleBootstrapState>> stream) {
    return ProviderScope(
      overrides: <Override>[
        moduleBootstrapStatesProvider.overrideWith((ref) => stream),
      ],
      child: const MaterialApp(
        home: ModuleInstallBanner(child: SizedBox.expand()),
      ),
    );
  }

  testWidgets('前台接管中的模块不会在顶部横幅重复出现，结束后恢复', (tester) async {
    final active = ModuleBootstrapState(
      module: 'proxy',
      phase: ModuleBootstrapPhase.downloading,
      progress: 0.3,
    );

    ownership.begin('proxy');
    await tester.pumpWidget(
      harness(Stream.value(<ModuleBootstrapState>[active])),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('网络代理'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    ownership.end('proxy');
    await tester.pump();
    await tester.pump();

    expect(find.text('网络代理'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
