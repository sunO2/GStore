/// Home app list pagination (view layer) regression tests:
///  * second page rows render after `loadMoreApps()`;
///  * footer keeps a stable fixed height across placeholder / loading / done;
///  * the grid section title reflects the newly loaded count;
///  * first-page card elements survive the append (stable keys);
///  * narrow screen + large text does not overflow the page/footer.
///
/// Transport seam mirrors `test/applist_refresh_non_blocking_test.dart`
/// (`AddedAppsFacade.backendOverride` + gated fake backend).
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/page/home/tab/applist/logic.dart';
import 'package:gstore/page/home/tab/applist/view.dart';
import 'package:gstore/page/home/tab/applist/widgets/app_card_widget.dart';

/// One fake home row. `addTime` decreases with `i`, so later pages sort after
/// the first page (`AppSortMode.recent` is descending): existing card indices
/// stay stable across a pagination append.
AggregatedAppInfo _row(int i) => AggregatedAppInfo(
      addedAppInfo: AddedAppInfo(
        id: i + 1,
        channelId: i.isEven ? 'fdroid' : 'github',
        appId: 'com.app.$i',
        addTime: 100000 - i,
      ),
      appInfo: AppSummary(
        appId: 'com.app.$i',
        name: 'com.app.$i',
        user: '',
        repositories: '',
        icon: '',
        des: '',
      ),
      channel: i.isEven ? ChannelType.fdroid : ChannelType.github,
      channelCode: i.isEven ? 'fdroid' : 'github',
    );

/// Counting `AddedAppsBackend` whose `page()` can be parked on a [Completer].
class _GatedPageBackend implements AddedAppsBackend {
  _GatedPageBackend({this.rowCount = 41});

  int rowCount;
  int pageCalls = 0;

  Completer<void>? gate;

  @override
  Future<(List<AggregatedAppInfo>, int)> page({
    required int offset,
    required int limit,
  }) async {
    pageCalls++;
    final g = gate;
    if (g != null) await g.future;
    final rows = [for (var i = 0; i < rowCount; i++) _row(i)];
    final total = rows.length;
    if (offset >= total || limit <= 0) {
      return (<AggregatedAppInfo>[], total);
    }
    final end = math.min(offset + limit, total);
    return (rows.sublist(offset, end), total);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
      'unexpected backend call: ${invocation.memberName}');
}

/// Boots an `ApplistNotifier` in its own container and loads page 0.
Future<(ApplistNotifier, ProviderContainer)> _boot(
  WidgetTester tester,
  _GatedPageBackend backend,
) async {
  AddedAppsFacade.backendOverride = backend;
  late ApplistNotifier notifier;
  late ProviderContainer container;
  await tester.runAsync(() async {
    notifier = ApplistNotifier();
    container = ProviderContainer(overrides: [
      applistProvider.overrideWith(() => notifier),
    ]);
    container.read(applistProvider);
    container.listen(applistProvider, (_, __) {});
    // Let the notifier's first-frame microtask (`_init`) run and settle.
    await pumpEventQueue();
    await notifier.loadAggregatedApps();
  });
  addTearDown(container.dispose);
  return (notifier, container);
}

Future<void> _setViewport(
  WidgetTester tester, {
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpPage(
  WidgetTester tester,
  ProviderContainer container, {
  double? textScale,
}) async {
  final Widget home = textScale == null
      ? const ApplistPage()
      : Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: const ApplistPage(),
          ),
        );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: home),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

const _footerKey = Key('applist_load_more_footer');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await ModuleManager.instance.clear();
  });

  tearDown(() async {
    AddedAppsFacade.backendOverride = null;
    await ModuleManager.instance.clear();
  });

  testWidgets(
      '追加第二页后渲染新卡片、标题数量更新、旧卡片 element 保持且 footer 高度稳定',
      (tester) async {
    // Tall viewport so both the first and second page (and the footer sliver)
    // are laid out by the lazy grid without needing to scroll.
    await _setViewport(tester, size: const Size(800, 2400));

    final backend = _GatedPageBackend(rowCount: 41);
    final (notifier, container) = await _boot(tester, backend);

    expect(notifier.state.apps, hasLength(20));
    expect(notifier.hasMore, isTrue);

    await _pumpPage(tester, container);

    // Second page is not loaded yet: title shows 20/41, footer is the
    // fixed-height "more remains" placeholder.
    expect(find.text('全部应用'), findsOneWidget);
    expect(find.text('已加载 20/41 个应用 · 添加时间排序'), findsOneWidget);
    expect(find.byKey(_footerKey), findsOneWidget);
    final placeholderHeight = tester.getSize(find.byKey(_footerKey)).height;
    expect(placeholderHeight, 56.0);
    expect(find.text('加载更多...'), findsNothing);

    // Capture the first-page card element + key before the append.
    const oldCardKey = ValueKey('applist_fdroid_com.app.0');
    final oldCardFinder = find.byKey(oldCardKey);
    expect(oldCardFinder, findsOneWidget);
    final oldCardElement = tester.element(oldCardFinder);
    final oldCardWidget = tester.widget<AppCardWidget>(oldCardFinder);

    // Park the second page request, showing the loading footer state.
    final gate = Completer<void>();
    backend.gate = gate;
    final more = notifier.loadMoreApps();
    await tester.pump();

    expect(notifier.state.isLoadingMore, isTrue);
    expect(find.text('加载更多...'), findsOneWidget);
    expect(find.byKey(_footerKey), findsOneWidget);
    expect(tester.getSize(find.byKey(_footerKey)).height, placeholderHeight,
        reason: 'loading footer must keep the same fixed height');

    // Complete page 1: 40/41 rows loaded, more still remains.
    gate.complete();
    await tester.runAsync(() async {
      await more;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(notifier.state.apps, hasLength(40));
    expect(notifier.hasMore, isTrue);
    expect(notifier.state.isLoadingMore, isFalse);

    // Second page content is rendered (new page cards have stable keys).
    expect(find.text('com.app.39'), findsOneWidget);
    expect(find.byKey(const ValueKey('applist_fdroid_com.app.20')),
        findsOneWidget);
    // First page card element is preserved across the append.
    expect(find.byKey(oldCardKey), findsOneWidget);
    expect(tester.element(find.byKey(oldCardKey)), same(oldCardElement),
        reason: 'stable card keys must preserve existing card elements');
    expect(
      identical(tester.widget<AppCardWidget>(oldCardFinder), oldCardWidget),
      isTrue,
      reason: 'pure append must reuse existing card widgets without rebuilding '
          'the whole mounted grid on the page-load frame',
    );

    // Section title reflects the appended count.
    expect(find.text('已加载 40/41 个应用 · 添加时间排序'), findsOneWidget);
    // Footer returns to the placeholder state with the same height.
    expect(find.text('加载更多...'), findsNothing);
    expect(tester.getSize(find.byKey(_footerKey)).height, placeholderHeight,
        reason: 'placeholder footer must keep the same fixed height');
  });

  testWidgets('最后一页加载完成后 footer 显示已全部加载且高度不变', (tester) async {
    await _setViewport(tester, size: const Size(800, 2400));

    final backend = _GatedPageBackend(rowCount: 40);
    final (notifier, container) = await _boot(tester, backend);
    await _pumpPage(tester, container);

    expect(find.byKey(_footerKey), findsOneWidget);
    expect(tester.getSize(find.byKey(_footerKey)).height, 56.0);
    expect(find.text('已加载 20/40 个应用 · 添加时间排序'), findsOneWidget);

    await tester.runAsync(() async {
      await notifier.loadMoreApps();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(notifier.hasMore, isFalse);
    expect(notifier.state.apps, hasLength(40));
    expect(find.text('com.app.39'), findsOneWidget);
    expect(find.text('40 个应用 · 添加时间排序'), findsOneWidget);
    expect(find.text('已全部加载 · 共 40 个应用'), findsOneWidget);
    expect(find.byKey(_footerKey), findsOneWidget);
    expect(tester.getSize(find.byKey(_footerKey)).height, 56.0,
        reason: 'done footer must keep the same fixed height');
  });

  testWidgets('窄屏大字体下页面与 footer 各状态不溢出', (tester) async {
    await _setViewport(tester, size: const Size(320, 2400));

    final backend = _GatedPageBackend(rowCount: 40);
    final (notifier, container) = await _boot(tester, backend);
    await _pumpPage(tester, container, textScale: 1.8);

    expect(tester.takeException(), isNull);
    expect(find.byKey(_footerKey), findsOneWidget);

    // Loading footer at narrow width + large text.
    final gate = Completer<void>();
    backend.gate = gate;
    final more = notifier.loadMoreApps();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('加载更多...'), findsOneWidget);

    // Done footer at narrow width + large text.
    gate.complete();
    await tester.runAsync(() async {
      await more;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.text('已全部加载 · 共 40 个应用'), findsOneWidget);
    expect(tester.getSize(find.byKey(_footerKey)).height, 56.0);
  });
}
