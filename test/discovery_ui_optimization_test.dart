import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/model/AppSummary.dart';
import 'package:gstore/page/home/tab/discovery/add_app_search_sheet.dart';
import 'package:gstore/page/home/tab/discovery/logic.dart';
import 'package:gstore/page/home/tab/discovery/search_channel.dart';
import 'package:gstore/page/home/tab/discovery/state.dart';
import 'package:gstore/page/home/tab/discovery/view.dart';
import 'package:gstore/page/home/tab/discovery/widgets/discovery_app_card.dart';
import 'package:gstore/page/home/tab/discovery/widgets/discovery_channel_nav.dart';

AppSummary _app(String id, String name) => AppSummary(
  appId: id,
  name: name,
  user: '',
  repositories: '',
  icon: '',
  des: '',
);

class _SeededDiscoveryNotifier extends DiscoveryNotifier {
  _SeededDiscoveryNotifier(this.seeded);

  DiscoveryState seeded;

  @override
  DiscoveryState build() => seeded;

  void emit(DiscoveryState next) => state = next;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DiscoveryPage UI 优化', () {
    testWidgets('窄屏使用横向渠道条，宽屏使用侧栏', (tester) async {
      final state = DiscoveryState(
        channelApps: {
          'github': [_app('com.a', 'Alpha App')],
        },
      );

      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWith(
              () => _SeededDiscoveryNotifier(state),
            ),
          ],
          child: const MaterialApp(home: DiscoveryPage()),
        ),
      );
      await tester.pump();
      expect(find.byType(DiscoveryChannelChips), findsOneWidget);
      expect(find.byType(DiscoverySidebar), findsNothing);
      expect(find.text('Alpha App'), findsOneWidget);

      tester.view.physicalSize = const Size(1000, 900);
      await tester.pump();
      expect(find.byType(DiscoverySidebar), findsOneWidget);
      expect(find.byType(DiscoveryChannelChips), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('搜索输入防抖后过滤应用列表', (tester) async {
      final state = DiscoveryState(
        channelApps: {
          'github': [
            _app('com.alpha', 'Alpha App'),
            _app('com.beta', 'Beta App'),
          ],
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWith(
              () => _SeededDiscoveryNotifier(state),
            ),
          ],
          child: const MaterialApp(home: DiscoveryPage()),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'alpha');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Alpha App'), findsOneWidget);
      expect(find.text('Beta App'), findsOneWidget, reason: '防抖期间不应重建过滤结果');

      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(find.text('Alpha App'), findsOneWidget);
      expect(find.text('Beta App'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pending 应用卡片显示处理中并禁用点击', (tester) async {
      final state = DiscoveryState(
        channelApps: {
          'github': [_app('com.a', 'Alpha App')],
        },
        pendingApps: const {'github:com.a'},
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            discoveryProvider.overrideWith(
              () => _SeededDiscoveryNotifier(state),
            ),
          ],
          child: const MaterialApp(home: DiscoveryPage()),
        ),
      );
      await tester.pump();
      expect(find.text('Alpha App'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Alpha App，正在处理',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('单卡状态变化只重建受影响卡片，其他卡片复用缓存 widget', (tester) async {
      final initial = DiscoveryState(
        channelApps: {
          'github': [_app('com.a', 'Alpha App'), _app('com.b', 'Beta App')],
        },
      );
      final notifier = _SeededDiscoveryNotifier(initial);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [discoveryProvider.overrideWith(() => notifier)],
          child: const MaterialApp(home: DiscoveryPage()),
        ),
      );
      await tester.pump();

      final alphaFinder = find.byKey(
        const ValueKey<String>('discovery\u0000github\u0000com.a'),
      );
      final betaFinder = find.byKey(
        const ValueKey<String>('discovery\u0000github\u0000com.b'),
      );
      expect(alphaFinder, findsOneWidget);
      expect(betaFinder, findsOneWidget);
      final alphaWidget = tester.widget<DiscoveryAppCard>(alphaFinder);
      final alphaElement = tester.element(alphaFinder);

      // 仅 Beta 进入 pending：Alpha 的卡片 widget 实例与 Element 都应保持复用。
      notifier.emit(initial.copyWith(pendingApps: const {'github:com.b'}));
      await tester.pump();

      expect(
        identical(tester.widget<DiscoveryAppCard>(alphaFinder), alphaWidget),
        isTrue,
        reason: '未变化卡片不应重建',
      );
      expect(tester.element(alphaFinder), same(alphaElement));
      expect(
        tester.widget<DiscoveryAppCard>(betaFinder).isPending,
        isTrue,
        reason: '仅受影响卡片更新为 pending 状态',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('DiscoveryAddAppSearchSheet 优化', () {
    Widget host(DiscoveryAddAppSearchSheet sheet) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(body: SizedBox(height: 560, child: sheet)),
    );

    testWidgets('并行搜索并展示结果，无布局异常', (tester) async {
      final channels = const [
        SearchChannelOption(code: 'fdroid', name: 'F-Droid'),
        SearchChannelOption(code: 'github', name: 'GitHub'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          child: host(
            DiscoveryAddAppSearchSheet(
              channels: channels,
              initialSelectedCodes: const ['fdroid', 'github'],
              onSearch: (code, keyword) async => [
                _app('com.$code', '$code $keyword'),
              ],
              onSaveToChannel: (code, app) async => const SearchSaved(),
              onSelectionChanged: (_) async {},
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'probe');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('fdroid probe'), findsOneWidget);
      expect(find.text('github probe'), findsOneWidget);
      expect(find.text('共 2 个结果'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('过期搜索响应不会覆盖较新的搜索结果', (tester) async {
      final oldCompleter = Completer<List<AppSummary>>();
      final channels = const [
        SearchChannelOption(code: 'fdroid', name: 'F-Droid'),
      ];
      await tester.pumpWidget(
        ProviderScope(
          child: host(
            DiscoveryAddAppSearchSheet(
              channels: channels,
              initialSelectedCodes: const ['fdroid'],
              onSearch: (code, keyword) {
                if (keyword == 'old') return oldCompleter.future;
                return Future.value([_app('com.new', 'New App')]);
              },
              onSaveToChannel: (code, app) async => const SearchSaved(),
              onSelectionChanged: (_) async {},
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'old');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'new');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('New App'), findsOneWidget);

      oldCompleter.complete([_app('com.old', 'Old App')]);
      await tester.pump();
      expect(find.text('New App'), findsOneWidget);
      expect(find.text('Old App'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
