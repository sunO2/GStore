import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/page/proxy/proxy_connections_facade.dart';
import 'package:gstore/page/proxy/proxy_connections_page.dart';
import 'package:gstore/page/proxy/proxy_diagnostics_facade.dart';
import 'package:gstore/page/proxy/proxy_diagnostics_page.dart';
import 'package:gstore/page/proxy/proxy_nodes_facade.dart';
import 'package:gstore/page/proxy/proxy_nodes_page.dart';
import 'package:gstore/page/proxy/proxy_stats_facade.dart';
import 'package:gstore/page/proxy/proxy_stats_page.dart';

Widget _host(Widget child) => MaterialApp(home: child);

class _ConnFake implements ProxyConnectionsFacade, ProxyConnectionsDetailFacade {
  @override
  Future<ConnPage> connList(ConnListRequest request) async => const ConnPage(
        connections: <ConnInfo>[
          ConnInfo(
            id: 'c1',
            src: '10.10.0.2:40000',
            dst: '1.2.3.4:443',
            domain: 'example.com',
            outbound: 'DIRECT',
          ),
        ],
        count: 1,
        returned: 1,
        total: 1,
      );
  @override
  Future<ConnDetailResult> connDetail(String id) async => const ConnDetailResult(
        connection: ConnInfo(
          id: 'c1',
          src: '10.10.0.2:40000',
          dst: '1.2.3.4:443',
          domain: 'example.com',
          outbound: 'DIRECT',
        ),
        notes: <String>['Matched rule #1 MATCH → DIRECT'],
        ipInfo: ProxyIpInfo(country: 'US', asn: 13335, org: 'Cloudflare'),
      );
  @override
  Future<ConnCloseResult> connClose(String id) async =>
      ConnCloseResult(ok: true, id: id, closed: true, alreadyClosed: false);
  @override
  Future<ConnCloseAllResult> connCloseAll() async =>
      const ConnCloseAllResult(ok: true, closed: 0);
}

class _DiagFake implements ProxyDiagnosticsFacade, ProxyLogbookFacade {
  @override
  Future<ClashApiStatus> clashApiStart({int port = 0}) async =>
      const ClashApiStatus(enabled: true, bound: true);
  @override
  Future<ClashApiStopResult> clashApiStop() async =>
      const ClashApiStopResult(enabled: false, wasRunning: false);
  @override
  Future<ClashApiStatus> clashApiStatus() async =>
      const ClashApiStatus(enabled: false, bound: false);
  @override
  Future<LogPage> logGet(LogGetRequest request) async => const LogPage();
  @override
  Future<LogSetLevelResult> logSetLevel(String level) async =>
      LogSetLevelResult(ok: true, level: ProxyLogLevel.info);
  @override
  Future<OkResult> logClear() async => const OkResult(ok: true);
  @override
  Future<RulesSnapshot> rulesGet() async => const RulesSnapshot();
  @override
  Future<RulesSnapshot> rulesReload(RulesReloadRequest request) async =>
      const RulesSnapshot();
  @override
  Future<GeneratedConfig> configGenerate(GenerateRequest request) async =>
      const GeneratedConfig(config: '');
  @override
  Future<GeneratedConfig> configApply(GenerateRequest request) async =>
      const GeneratedConfig(config: '');
  @override
  Future<LogbookPage> logbookGet([
    LogbookGetRequest request = const LogbookGetRequest(),
  ]) async =>
      const LogbookPage(
        enabled: true,
        rev: 3,
        entries: <LogbookEntry>[
          LogbookEntry(
            id: 1,
            kind: 'engine.start',
            level: 'info',
            message: 'Engine started',
          ),
        ],
      );
  @override
  Future<OkResult> logbookClear() async => const OkResult(ok: true);
}

class _StatsFake implements ProxyStatsFacade, ProxyLedgerFacade {
  @override
  Future<DomainPage> statsDomainGet(StatsDomainGetRequest request) async =>
      const DomainPage();
  @override
  Future<TrafficSnapshot> statsTrafficGet(StatsTrafficGetRequest request) async =>
      const TrafficSnapshot();
  @override
  Future<StatsResetResult> statsDomainReset() async =>
      const StatsResetResult(ok: true, cleared: 0);
  @override
  Future<LedgerReport> statsLedgerGet(StatsLedgerGetRequest request) async =>
      const LedgerReport(
        enabled: true,
        from: '2026-01-01',
        to: '2026-01-02',
        upload: 10,
        download: 20,
        requests: 1,
        rows: <LedgerRow>[
          LedgerRow(name: 'ledger.example', upload: 10, download: 20, requests: 1),
        ],
      );
  @override
  Future<OkResult> statsLedgerClear() async => const OkResult(ok: true);
}

class _NodesFake implements ProxyNodesFacade, ProxyNodeProbeFacade {
  @override
  Stream<ProxyEvent> get events => const Stream<ProxyEvent>.empty();
  @override
  Future<StoredProfile> profileGet(String id) async => const StoredProfile(
        id: 'p1',
        profile: ImportedProfile(name: 'p', format: 'clash'),
      );
  @override
  Future<NodeSelectResult> nodeSelect(String group, String node) async =>
      NodeSelectResult(ok: true, group: group, node: node, active: node);
  @override
  Future<DelayTestResult> nodeDelayTest(NodeDelayTestRequest request) async =>
      const DelayTestResult();
  @override
  Future<NodeListResult> nodeList() async => const NodeListResult();
  @override
  Future<void> reconcileEngine(String profileId) async {}
  @override
  Future<NodeProbeResult> nodeProbe(NodeProbeRequest request) async =>
      NodeProbeResult(
        node: request.node,
        kind: request.kind,
        ok: true,
        result: const <String, dynamic>{'status': 204},
      );
}

void main() {
  testWidgets('conn.detail opens connection detail sheet', (tester) async {
    await tester.pumpWidget(_host(ProxyConnectionsPage(
      facade: _ConnFake(),
      initialLive: false,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('conn_row_c1')));
    await tester.pumpAndSettle();
    expect(find.text('连接详情'), findsOneWidget);
    expect(find.textContaining('Matched rule'), findsOneWidget);
    expect(find.textContaining('Cloudflare'), findsOneWidget);
  });

  testWidgets('diagnostics shows persistent logbook section', (tester) async {
    await tester.pumpWidget(_host(ProxyDiagnosticsPage(facade: _DiagFake())));
    await tester.pumpAndSettle();
    expect(find.text('事件日志（持久）'), findsOneWidget);
    expect(find.text('Engine started'), findsOneWidget);
  });

  testWidgets('stats shows persistent ledger section', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(ProxyStatsPage(facade: _StatsFake())));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
    await tester.pumpAndSettle();
    expect(find.text('持久流量账本（62 天）'), findsOneWidget);
    expect(find.text('ledger.example'), findsOneWidget);
  });

  testWidgets('node detail runs node.probe', (tester) async {
    await tester.pumpWidget(_host(ProxyNodesPage(
      facade: _NodesFake(),
      hasProxyGroups: false,
      nodes: const <ProxyNode>[
        ProxyNode(name: 'N1', type: 'ss', server: '1.2.3.4', port: 443),
      ],
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('N1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proxy_nodes_node_detail')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proxy_nodes_probe_http-get')));
    await tester.pumpAndSettle();
    expect(find.textContaining('http-get 成功'), findsOneWidget);
  });
}
