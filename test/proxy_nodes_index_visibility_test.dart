import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/page/proxy/proxy_nodes_facade.dart';
import 'package:gstore/page/proxy/proxy_nodes_page.dart';

class _FakeNodesFacade implements ProxyNodesFacade {
  final StreamController<ProxyEvent> controller =
      StreamController<ProxyEvent>.broadcast(sync: true);

  final List<List<String>> selects = <List<String>>[];
  Object? selectError;
  Completer<NodeSelectResult>? selectCompleter;

  @override
  Stream<ProxyEvent> get events => controller.stream;

  @override
  Future<StoredProfile> profileGet(String id) async => StoredProfile(
        id: id,
        profile: const ImportedProfile(name: '订阅', format: 'clash'),
      );

  @override
  Future<NodeSelectResult> nodeSelect(String group, String node) async {
    selects.add(<String>[group, node]);
    final error = selectError;
    if (error != null) throw error;
    final completer = selectCompleter;
    if (completer != null) return completer.future;
    return NodeSelectResult(ok: true, group: group, node: node, active: node);
  }

  @override
  Future<DelayTestResult> nodeDelayTest(NodeDelayTestRequest request) async =>
      const DelayTestResult();

  @override
  Future<NodeListResult> nodeList() async => const NodeListResult();

  @override
  Future<void> reconcileEngine(String profileId) async {}
}

const ProxyNode _xProxy = ProxyNode(
  name: 'X',
  type: 'ss',
  server: '10.0.0.1',
  port: 443,
  groups: <String>['PROXY'],
);

const ProxyNode _xAuto = ProxyNode(
  name: 'X',
  type: 'vmess',
  server: '10.0.0.2',
  port: 8443,
  groups: <String>['AUTO'],
);

const List<ProxyGroup> _dupGroups = <ProxyGroup>[
  ProxyGroup(name: 'PROXY', type: 'select', members: <String>['X']),
  ProxyGroup(name: 'AUTO', type: 'url-test', members: <String>['X']),
];

const ProxyNode _hk = ProxyNode(
  name: '香港 01',
  type: 'ss',
  server: '1.1.1.1',
  port: 443,
);

const ProxyNode _jp = ProxyNode(
  name: '日本 02',
  type: 'vmess',
  server: '2.2.2.2',
  port: 443,
);

const List<ProxyGroup> _groups = <ProxyGroup>[
  ProxyGroup(
    name: 'PROXY',
    type: 'select',
    members: <String>['香港 01', '日本 02'],
  ),
];

Widget _wrap(Widget child, {double textScale = 1.0}) => MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: child,
    );

void _useTallViewport(WidgetTester tester, {double width = 1000}) {
  tester.view.physicalSize = Size(width, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('节点索引：同名节点按分组归属解析，不串组', (WidgetTester tester) async {
    _useTallViewport(tester);
    final facade = _FakeNodesFacade();
    await tester.pumpWidget(_wrap(ProxyNodesPage(
      nodes: const <ProxyNode>[_xProxy, _xAuto],
      groups: _dupGroups,
      facade: facade,
    )));

    await tester.tap(find.byKey(const Key('proxy_nodes_group_PROXY')));
    await tester.pumpAndSettle();
    expect(find.textContaining('10.0.0.1'), findsWidgets);
    expect(find.textContaining('10.0.0.2'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('proxy_nodes_group_AUTO')));
    await tester.pumpAndSettle();
    expect(find.textContaining('10.0.0.2'), findsWidgets);
    expect(find.textContaining('10.0.0.1'), findsNothing);
    expect(tester.takeException(), isNull);

    await facade.controller.close();
  });

  testWidgets('选择防连点：在途选择重复点击只调用一次，完成后可再次选择',
      (WidgetTester tester) async {
    _useTallViewport(tester);
    final facade = _FakeNodesFacade()..selectCompleter = Completer<NodeSelectResult>();
    await tester.pumpWidget(_wrap(ProxyNodesPage(
      nodes: const <ProxyNode>[_hk, _jp],
      groups: _groups,
      hasProxyGroups: false,
      facade: facade,
    )));

    // 打开节点弹层并连点两次「选择」。
    await tester.tap(find.byKey(const Key('proxy_nodes_member_PROXY_香港 01')));
    await tester.pumpAndSettle();
    final Finder select = find.byKey(const Key('proxy_nodes_node_select'));
    await tester.tap(select);
    await tester.tap(select);
    await tester.pump();

    expect(facade.selects, <List<String>>[
      <String>['PROXY', '香港 01'],
    ]);

    // 完成在途选择 → 弹层关闭，pending 释放。
    facade.selectCompleter!.complete(
      const NodeSelectResult(ok: true, group: 'PROXY', node: '香港 01', active: '香港 01'),
    );
    await tester.pumpAndSettle();
    expect(facade.selects, hasLength(1));

    // 再次打开并选择同一节点：说明 pending 已释放。
    facade.selectCompleter = null;
    await tester.tap(find.byKey(const Key('proxy_nodes_member_PROXY_香港 01')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proxy_nodes_node_select')));
    await tester.pumpAndSettle();
    expect(facade.selects, hasLength(2));
    expect(tester.takeException(), isNull);

    await facade.controller.close();
  });

  testWidgets('选择防连点：失败后释放 pending，可重试成功', (WidgetTester tester) async {
    _useTallViewport(tester);
    final facade = _FakeNodesFacade()
      ..selectError = const ProxyModuleException(
        code: 'PROXY_NODE_NOT_FOUND',
        message: '分组不存在',
      );
    await tester.pumpWidget(_wrap(ProxyNodesPage(
      nodes: const <ProxyNode>[_hk],
      groups: _groups,
      hasProxyGroups: false,
      facade: facade,
    )));

    await tester.tap(find.byKey(const Key('proxy_nodes_member_PROXY_香港 01')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proxy_nodes_node_select')));
    await tester.pumpAndSettle();
    expect(facade.selects, hasLength(1));
    expect(find.text('该分组未在当前引擎生效，请重试或重新连接'), findsOneWidget);

    facade.selectError = null;
    await tester.tap(find.byKey(const Key('proxy_nodes_member_PROXY_香港 01')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('proxy_nodes_node_select')));
    await tester.pumpAndSettle();
    expect(facade.selects, hasLength(2));
    expect(tester.takeException(), isNull);

    await facade.controller.close();
  });

  testWidgets('可见性：后台 / 被覆盖时延迟事件只缓存，恢复后一次性刷新',
      (WidgetTester tester) async {
    _useTallViewport(tester);
    final facade = _FakeNodesFacade();
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(_wrap(ProxyNodesPage(
      nodes: const <ProxyNode>[_hk],
      groups: _groups,
      hasProxyGroups: false,
      facade: facade,
    )));

    // 后台：事件更新本地 map，但不 setState / 不重建。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    facade.controller.add(const ProxyNodeDelayEvent(
      group: 'PROXY',
      node: '香港 01',
      delayMs: 77,
    ));
    await tester.pump();
    expect(find.text('77 ms'), findsNothing);

    // 恢复前台：补一次刷新。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('77 ms'), findsOneWidget);

    // 被新路由覆盖：同样暂停事件刷新，返回后补一次。
    final NavigatorState nav = tester.state(find.byType(Navigator));
    unawaited(nav.push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('detail')),
    )));
    await tester.pumpAndSettle();
    facade.controller.add(const ProxyNodeDelayEvent(
      group: 'PROXY',
      node: '香港 01',
      delayMs: 188,
    ));
    await tester.pump();
    expect(find.text('188 ms'), findsNothing);

    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('188 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await facade.controller.close();
  });

  testWidgets('大字号 / 长名称：主宫格与弹层列表 / 宫格均不溢出', (WidgetTester tester) async {
    _useTallViewport(tester, width: 420);
    final facade = _FakeNodesFacade();
    const String longName = '非常非常非常非常非常非常长的节点名称用于验证不溢出 01';
    const String longGroup = '一个很长很长的分组名称';
    await tester.pumpWidget(_wrap(
      ProxyNodesPage(
        nodes: const <ProxyNode>[
          ProxyNode(name: longName, type: 'ss', server: '1.1.1.1', port: 443),
        ],
        groups: const <ProxyGroup>[
          ProxyGroup(name: longGroup, type: 'select', members: <String>[longName]),
        ],
        facade: facade,
      ),
      textScale: 1.6,
    ));
    expect(find.byKey(const Key('proxy_nodes_group_$longGroup')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('proxy_nodes_group_$longGroup')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('proxy_nodes_sheet_view_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('proxy_nodes_sheet_grid')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await facade.controller.close();
  });
}
