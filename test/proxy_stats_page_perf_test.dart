// 统计页性能 / 可见性 widget tests。
//
// 全部密闭式：仅注入可控假 `ProxyStatsFacade`，不触碰 FFI / 原生模块。
// 覆盖：
// * 实时轮询在路由覆盖 / 后台时暂停，恢复后补一次并续上定时器；
// * 慢响应不重叠（in-flight guard）且过期响应不覆盖新数据；
// * 排序本地即时生效、不出现整页 loading；
// * dispose 清理定时器与在途请求，无 Timer 泄漏。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/page/proxy/proxy_stats_facade.dart';
import 'package:gstore/page/proxy/proxy_stats_page.dart';

Widget _host(
  Widget child, {
  GlobalKey<NavigatorState>? navigatorKey,
}) =>
    MaterialApp(
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: child,
    );

void _useLargeViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 4000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class _ControllableStatsFacade implements ProxyStatsFacade {
  _ControllableStatsFacade({required this.domains});

  List<DomainStat> domains;
  TrafficSnapshot traffic = const TrafficSnapshot();
  int trafficCalls = 0;
  int domainCalls = 0;
  StatsDomainGetRequest? lastDomainRequest;

  Future<TrafficSnapshot> Function(StatsTrafficGetRequest request)?
      trafficHandler;
  Future<DomainPage> Function(StatsDomainGetRequest request)? domainHandler;

  @override
  Future<TrafficSnapshot> statsTrafficGet(StatsTrafficGetRequest request) {
    trafficCalls++;
    final handler = trafficHandler;
    if (handler != null) return handler(request);
    return Future<TrafficSnapshot>.value(traffic);
  }

  @override
  Future<DomainPage> statsDomainGet(StatsDomainGetRequest request) {
    domainCalls++;
    lastDomainRequest = request;
    final handler = domainHandler;
    if (handler != null) return handler(request);
    return Future<DomainPage>.value(_page(request));
  }

  DomainPage _page(StatsDomainGetRequest request) => DomainPage(
        domains: domains,
        count: domains.length,
        returned: domains.length,
        sort: request.sort ?? 'bytes',
        rangeMs: request.rangeMs ?? 0,
      );

  @override
  Future<StatsResetResult> statsDomainReset() async {
    final cleared = domains.length;
    domains = const <DomainStat>[];
    return StatsResetResult(ok: true, cleared: cleared);
  }
}

const List<DomainStat> _fixture = [
  DomainStat(
    domain: 'b.example',
    connections: 2,
    uploadBytes: 200,
    downloadBytes: 5000,
    lastSeenMs: 1700000000000,
    rule: 'DOMAIN-SUFFIX',
    rulePayload: 'b.example',
    outbound: 'proxy',
  ),
  DomainStat(
    domain: 'a.example',
    connections: 10,
    uploadBytes: 100,
    downloadBytes: 1000,
    lastSeenMs: 1690000000000,
    rule: 'MATCH',
    outbound: 'DIRECT',
  ),
];

const List<DomainStat> _freshFixture = [
  DomainStat(domain: 'fresh.example', connections: 1, downloadBytes: 10),
];

const List<DomainStat> _staleFixture = [
  DomainStat(domain: 'stale.example', connections: 1, downloadBytes: 20),
];

DomainPage _pageFor(
  List<DomainStat> domains, {
  int rangeMs = 0,
  String sort = 'bytes',
}) =>
    DomainPage(
      domains: domains,
      count: domains.length,
      returned: domains.length,
      sort: sort,
      rangeMs: rangeMs,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('实时轮询：路由覆盖与后台暂停，恢复后补一次并续上定时器', (tester) async {
    _useLargeViewport(tester);
    final navigatorKey = GlobalKey<NavigatorState>();
    final facade = _ControllableStatsFacade(
      domains: List<DomainStat>.of(_fixture),
    );
    await tester.pumpWidget(
      _host(
        ProxyStatsPage(facade: facade),
        navigatorKey: navigatorKey,
      ),
    );
    await tester.pumpAndSettle();
    expect(facade.trafficCalls, 1);
    expect(facade.domainCalls, 1);

    await tester.tap(find.byKey(const Key('stats_live_toggle')));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);

    // 被下钻 / 新路由覆盖：暂停轮询。
    unawaited(
      navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('cover')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);

    // 返回：立即补一次并恢复定时器。
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(facade.trafficCalls, 3);
    expect(facade.domainCalls, 3);

    // 进入后台：同样暂停。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(facade.trafficCalls, 3);
    expect(facade.domainCalls, 3);

    // 回到前台：补一次并续上 2s 周期。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(facade.trafficCalls, 4);
    expect(facade.domainCalls, 4);

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 5);
    expect(facade.domainCalls, 5);

    await tester.tap(find.byKey(const Key('stats_live_toggle')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('实时轮询：慢响应不重叠（in-flight guard）', (tester) async {
    _useLargeViewport(tester);
    final facade = _ControllableStatsFacade(
      domains: List<DomainStat>.of(_fixture),
    );
    await tester.pumpWidget(_host(ProxyStatsPage(facade: facade)));
    await tester.pumpAndSettle();

    final trafficCompleter = Completer<TrafficSnapshot>();
    final domainCompleter = Completer<DomainPage>();
    facade.trafficHandler = (_) => trafficCompleter.future;
    facade.domainHandler = (_) => domainCompleter.future;

    await tester.tap(find.byKey(const Key('stats_live_toggle')));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);

    // 在途期间后续 tick 全部跳过，不产生并发请求。
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);

    trafficCompleter.complete(facade.traffic);
    domainCompleter.complete(_pageFor(facade.domains));
    await tester.pump();
    await tester.pump();

    // 完成后下一 tick 正常触发。
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 3);
    expect(facade.domainCalls, 3);

    await tester.tap(find.byKey(const Key('stats_live_toggle')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('慢请求的过期响应不覆盖更新的时间范围数据', (tester) async {
    _useLargeViewport(tester);
    final facade = _ControllableStatsFacade(
      domains: List<DomainStat>.of(_fixture),
    );
    await tester.pumpWidget(_host(ProxyStatsPage(facade: facade)));
    await tester.pumpAndSettle();

    final slowTraffic = Completer<TrafficSnapshot>();
    final slowDomain = Completer<DomainPage>();
    var useSlow = true;
    facade.trafficHandler = (_) => useSlow
        ? slowTraffic.future
        : Future<TrafficSnapshot>.value(
            const TrafficSnapshot(uploadBytes: 4096),
          );
    facade.domainHandler = (request) {
      if (request.rangeMs == 5 * 60 * 1000) return slowDomain.future;
      return Future<DomainPage>.value(
        _pageFor(
          List<DomainStat>.of(_freshFixture),
          rangeMs: request.rangeMs ?? 0,
          sort: request.sort ?? 'bytes',
        ),
      );
    };

    // 旧时间范围请求慢返回。
    await tester.tap(find.byKey(const Key('stats_range_300000')));
    await tester.pump();
    expect(facade.lastDomainRequest?.rangeMs, 5 * 60 * 1000);
    // 刷新期间保留旧数据骨架。
    expect(
      find.byKey(const ValueKey('stat_row_b.example')),
      findsOneWidget,
    );

    // 新时间范围请求更快返回。
    useSlow = false;
    await tester.tap(find.byKey(const Key('stats_range_3600000')));
    await tester.pump();
    await tester.pump();
    expect(find.text('fresh.example'), findsOneWidget);
    expect(find.text('4.00 KB'), findsOneWidget);

    // 旧的慢响应随后到达：必须被丢弃，不覆盖新数据。
    slowTraffic.complete(const TrafficSnapshot(uploadBytes: 111));
    slowDomain.complete(
      _pageFor(
        List<DomainStat>.of(_staleFixture),
        rangeMs: 5 * 60 * 1000,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('fresh.example'), findsOneWidget);
    expect(find.text('stale.example'), findsNothing);
    expect(find.text('111 B'), findsNothing);
    expect(find.text('4.00 KB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('排序本地即时生效且不触发整页 loading', (tester) async {
    _useLargeViewport(tester);
    final facade = _ControllableStatsFacade(
      domains: List<DomainStat>.of(_fixture),
    );
    await tester.pumpWidget(_host(ProxyStatsPage(facade: facade)));
    await tester.pumpAndSettle();

    // 初始按流量降序：b(5200) 在 a(1100) 之上。
    final ybBefore = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_b.example')))
        .dy;
    final yaBefore = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_a.example')))
        .dy;
    expect(ybBefore, lessThan(yaBefore));

    final delayedTraffic = Completer<TrafficSnapshot>();
    final delayedDomain = Completer<DomainPage>();
    facade.trafficHandler = (_) => delayedTraffic.future;
    facade.domainHandler = (_) => delayedDomain.future;

    await tester.tap(find.byKey(const Key('stats_sort_connections')));
    await tester.pump();

    // 服务端静默刷新已发起，但页面不出现整页 loading，旧内容/控件仍在。
    expect(facade.lastDomainRequest?.sort, 'connections');
    expect(find.byType(AppLoading), findsNothing);
    expect(find.text('流量总览'), findsOneWidget);

    // 本地即时排序：连接数降序 a(10) 在 b(2) 之上。
    final yaAfter = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_a.example')))
        .dy;
    final ybAfter = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_b.example')))
        .dy;
    expect(yaAfter, lessThan(ybAfter));

    delayedTraffic.complete(facade.traffic);
    delayedDomain.complete(
      _pageFor(
        List<DomainStat>.of(_fixture),
        sort: 'connections',
      ),
    );
    await tester.pumpAndSettle();
    final yaSettled = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_a.example')))
        .dy;
    final ybSettled = tester
        .getTopLeft(find.byKey(const ValueKey('stat_row_b.example')))
        .dy;
    expect(yaSettled, lessThan(ybSettled));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dispose 清理实时定时器与在途 pending，无 Timer 泄漏', (tester) async {
    _useLargeViewport(tester);
    final facade = _ControllableStatsFacade(
      domains: List<DomainStat>.of(_fixture),
    );
    await tester.pumpWidget(_host(ProxyStatsPage(facade: facade)));
    await tester.pumpAndSettle();

    final trafficCompleter = Completer<TrafficSnapshot>();
    final domainCompleter = Completer<DomainPage>();
    facade.trafficHandler = (_) => trafficCompleter.future;
    facade.domainHandler = (_) => domainCompleter.future;

    await tester.tap(find.byKey(const Key('stats_live_toggle')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    // dispose 后才完成的 pending 不应抛错，也不应再触发请求。
    trafficCompleter.complete(facade.traffic);
    domainCompleter.complete(_pageFor(facade.domains));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(facade.trafficCalls, 2);
    expect(facade.domainCalls, 2);
    expect(tester.takeException(), isNull);
  });
}
