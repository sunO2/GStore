/// 集合分区懒加载回归测试。
///
/// 校验普通浏览态使用扁平化懒加载列表（屏幕外 / 折叠 / 被搜索隐藏的子树不构建），
/// 同时保留展开折叠与既有测试 Key。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/request_debug/debug_cookie_jar.dart';
import 'package:gstore/core/request_debug/debug_models.dart';
import 'package:gstore/core/request_debug/debug_response.dart';
import 'package:gstore/core/request_debug/debug_sender.dart';
import 'package:gstore/core/request_debug/request_debug_facade.dart';
import 'package:gstore/core/request_debug/request_debug_store.dart';
import 'package:gstore/page/request_debug/collection_section.dart';

class _FakeSender implements DebugSender {
  @override
  final DebugCookieJar cookieJar = DebugCookieJar();

  @override
  Future<DebugResponse> send({
    required String method,
    required String url,
    List<DebugHeader> headers = const <DebugHeader>[],
    List<DebugQueryParam> query = const <DebugQueryParam>[],
    String body = '',
    List<int>? bodyBytes,
    bool followRedirects = true,
    Duration? timeout,
    bool useCookies = true,
    bool skipTlsVerify = false,
    DebugHttpDnsConfig? httpDns,
    DebugCancellationToken? cancelToken,
  }) async =>
      const DebugResponse(statusCode: 200);

  @override
  void close() {}
}

class _RecordingFacade extends DefaultRequestDebugFacade {
  _RecordingFacade({required super.store, required super.sender});

  @override
  Future<void> load() async {}

  @override
  Future<bool> save() async => true;
}

RequestDebugStore _memoryStore() =>
    RequestDebugStore(directoryProvider: () async => Directory.systemTemp);

_RecordingFacade _facade() =>
    _RecordingFacade(store: _memoryStore(), sender: _FakeSender());

Widget _host(Widget child) => MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: Scaffold(body: child),
    );

DebugRequest _request(String id, {String name = '', String url = ''}) =>
    DebugRequest(id: id, name: name, url: url);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('普通浏览态集合树懒加载：屏幕外请求不构建', (tester) async {
    final facade = _facade();
    final collection = facade.store.addCollection(id: 'c1', name: '大集合');
    for (var i = 0; i < 200; i++) {
      facade.store.addRequest(
        collection.id,
        _request('r$i', name: '请求 $i', url: 'https://api.example/$i'),
      );
    }

    await tester.pumpWidget(
      _host(RequestDebugCollectionSection(facade: facade)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('request-debug-collection-c1')), findsOneWidget);
    expect(find.byKey(const Key('request-debug-request-r0')), findsOneWidget);
    expect(
      find.byKey(const Key('request-debug-request-r199')),
      findsNothing,
      reason: '屏幕外请求不应被提前构建',
    );
    var built = 0;
    for (var i = 0; i < 200; i++) {
      if (find.byKey(Key('request-debug-request-r$i')).evaluate().isNotEmpty) {
        built++;
      }
    }
    expect(built, lessThan(200));
    expect(tester.takeException(), isNull);
  });

  testWidgets('折叠隐藏子树不构建，展开后恢复', (tester) async {
    final facade = _facade();
    final root = facade.store.addCollection(id: 'root', name: '根');
    final child =
        facade.store.addCollection(id: 'child', name: '子', parentId: root.id);
    facade.store.addRequest(
      child.id,
      _request('rchild', name: '子请求', url: 'https://api.example/child'),
    );

    await tester.pumpWidget(
      _host(RequestDebugCollectionSection(facade: facade)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('request-debug-collection-child')),
        findsOneWidget);
    expect(find.byKey(const Key('request-debug-request-rchild')),
        findsOneWidget);

    await tester.tap(find.byKey(const Key('request-debug-collection-root')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('request-debug-collection-child')), findsNothing);
    expect(find.byKey(const Key('request-debug-request-rchild')), findsNothing);

    await tester.tap(find.byKey(const Key('request-debug-collection-root')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('request-debug-collection-child')),
        findsOneWidget);
    expect(find.byKey(const Key('request-debug-request-rchild')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索命中只构建匹配节点', (tester) async {
    final facade = _facade();
    final c1 = facade.store.addCollection(id: 'c1', name: 'Alpha');
    facade.store.addRequest(
      c1.id,
      _request('r1', name: 'List users', url: 'https://example.com/users'),
    );
    final c2 = facade.store.addCollection(id: 'c2', name: 'Beta');
    facade.store.addRequest(
      c2.id,
      _request('r2', name: 'Health', url: 'https://example.com/health'),
    );

    await tester.pumpWidget(
      _host(RequestDebugCollectionSection(facade: facade)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('request-debug-collection-search')),
      'health',
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('request-debug-request-r2')), findsOneWidget);
    expect(find.byKey(const Key('request-debug-request-r1')), findsNothing);
    expect(find.byKey(const Key('request-debug-collection-c1')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
