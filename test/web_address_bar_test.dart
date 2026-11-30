import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/qr_scan/qr_scan.dart';
import 'package:gstore/core/webview/web_suggestions.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:gstore/page/web/web_address_bar.dart';

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(
        body: Align(alignment: Alignment.bottomCenter, child: child),
      ),
    );

void main() {
  testWidgets('输入关键词后建议出现在输入框上方', (tester) async {
    final queries = <String>[];
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: '',
      onSubmit: (_) {},
      suggestionLoader: (query) async {
        queries.add(query);
        return const [
          WebSuggestion(text: 'termux apk', kind: WebSuggestionKind.search),
          WebSuggestion(text: 'termux wiki', kind: WebSuggestionKind.search),
        ];
      },
    )));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'termux');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(queries, ['termux']);
    expect(find.text('termux apk'), findsOneWidget);

    final suggestionY = tester.getTopLeft(find.text('termux apk')).dy;
    final inputY = tester.getTopLeft(find.byType(TextField)).dy;
    expect(suggestionY, lessThan(inputY), reason: '建议应显示在输入框上方');
  });

  testWidgets('点建议直接提交', (tester) async {
    String? submitted;
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: '',
      onSubmit: (value) => submitted = value,
      suggestionLoader: (_) async => const [
        WebSuggestion(text: 'termux apk', kind: WebSuggestionKind.search),
      ],
    )));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'termux');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    await tester.tap(find.text('termux apk'));
    await tester.pumpAndSettle();
    expect(submitted, 'termux apk');
  });

  testWidgets('箭头按钮提交当前输入', (tester) async {
    String? submitted;
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: 'https://termux.dev',
      onSubmit: (value) => submitted = value,
      suggestionLoader: (_) async => const <WebSuggestion>[],
    )));
    await tester.pump();

    await tester.tap(find.byTooltip('打开'));
    await tester.pumpAndSettle();
    expect(submitted, 'https://termux.dev');
  });

  testWidgets('有内容时显示清除按钮，点击清空输入', (tester) async {
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: 'https://termux.dev',
      onSubmit: (_) {},
      suggestionLoader: (_) async => const [],
    )));
    await tester.pump();

    expect(find.byTooltip('清除'), findsOneWidget);
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, isEmpty);
    expect(find.byTooltip('清除'), findsNothing);
  });

  testWidgets('网址输入不请求搜索建议', (tester) async {
    var called = false;
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: '',
      onSubmit: (_) {},
      suggestionLoader: (_) async {
        called = true;
        return const [];
      },
    )));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'termux.dev');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(called, isFalse);
  });

  testWidgets('扫码结果填入输入框，但不自动打开', (tester) async {
    var submitted = false;
    QrScanPage.debugScanResult = () async => 'https://example.com/scan';
    addTearDown(() => QrScanPage.debugScanResult = null);

    await tester.pumpWidget(_host(WebAddressBar(
      initialText: '',
      onSubmit: (_) => submitted = true,
      suggestionLoader: (_) async => const [],
    )));
    await tester.pump();

    await tester.tap(find.byTooltip('扫码填入'));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'https://example.com/scan');
    expect(submitted, isFalse);
  });

  testWidgets('点地球图标切换搜索引擎', (tester) async {
    WebSearchEngine? picked;
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: '',
      onSubmit: (_) {},
      searchEngine: WebSearchEngine.bing,
      onSearchEngineChanged: (engine) async => picked = engine,
      suggestionLoader: (_) async => const [],
    )));
    await tester.pump();

    await tester.tap(find.byTooltip('选择搜索引擎'));
    await tester.pumpAndSettle();

    expect(find.text('默认搜索引擎'), findsOneWidget);
    await tester.tap(find.text('百度'));
    await tester.pumpAndSettle();

    expect(picked, WebSearchEngine.baidu);
  });

  testWidgets('外层输入组件保留边框，内部文本框无边框', (tester) async {
    await tester.pumpWidget(_host(WebAddressBar(
      initialText: 'https://termux.dev',
      onSubmit: (_) {},
      suggestionLoader: (_) async => const [],
    )));
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.decoration?.border, InputBorder.none);
    expect(field.decoration?.enabledBorder, InputBorder.none);
    expect(field.decoration?.focusedBorder, InputBorder.none);
    expect(field.decoration?.disabledBorder, InputBorder.none);

    final shell = tester.widget<Container>(
      find.byKey(const Key('web-address-input-shell')),
    );
    final decoration = shell.decoration! as BoxDecoration;
    expect(decoration.border, isNotNull);
    expect(decoration.borderRadius, BorderRadius.circular(12));
  });

  testWidgets('地址栏显示当前搜索引擎 logo', (tester) async {
    Future<void> pumpEngine(WebSearchEngine engine) async {
      await tester.pumpWidget(_host(WebAddressBar(
        initialText: '',
        onSubmit: (_) {},
        searchEngine: engine,
        suggestionLoader: (_) async => const [],
      )));
      await tester.pump();
    }

    await pumpEngine(WebSearchEngine.bing);
    expect(find.byIcon(TablerIcons.brand_bing), findsOneWidget);

    await pumpEngine(WebSearchEngine.baidu);
    expect(find.byIcon(TablerIcons.brand_baidu), findsOneWidget);

    await pumpEngine(WebSearchEngine.google);
    expect(find.byIcon(TablerIcons.brand_google), findsOneWidget);

    await pumpEngine(WebSearchEngine.duckduckgo);
    expect(find.text('D'), findsOneWidget);

    await pumpEngine(WebSearchEngine.custom);
    expect(find.byIcon(TablerIcons.world), findsOneWidget);
  });
}
