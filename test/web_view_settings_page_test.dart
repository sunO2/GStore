import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:gstore/page/web/web_view_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebViewSettingsStore.instance.debugReset();
  });

  testWidgets('展示搜索/显示/内容/隐私分区', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    expect(find.text('浏览器设置'), findsOneWidget);
    for (final title in ['搜索', '显示']) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.text('默认搜索引擎'), findsOneWidget);
    expect(find.text('夜间模式'), findsOneWidget);
    expect(find.text('主页来源'), findsOneWidget);

    // 下面的分区在首屏之外，逐个滚动到可见再断言（分区高度会随可选行变化）。
    for (final title in ['内容', '隐私与数据', '其他', '清除浏览数据']) {
      await tester.scrollUntilVisible(
        find.text(title),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(title), findsOneWidget, reason: title);
    }
  });

  testWidgets('切换夜间模式立即持久化', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(SwitchListTile, '夜间模式'));
    await tester.pumpAndSettle();

    expect(WebViewSettingsStore.instance.settings.nightMode, isTrue);
  });

  testWidgets('切换默认搜索引擎', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('默认搜索引擎'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('百度'));
    await tester.pumpAndSettle();

    expect(
      WebViewSettingsStore.instance.settings.searchEngine,
      WebSearchEngine.baidu,
    );
    expect(find.text('百度'), findsOneWidget);
  });

  testWidgets('字体大小滑杆改变缩放值', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);
    // 新增「主页」分区把滑杆推到首屏之外，先滚到可见再拖。
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.drag(slider, const Offset(120, 0));
    await tester.pumpAndSettle();

    expect(WebViewSettingsStore.instance.settings.textZoom, greaterThan(100));
  });

  testWidgets('网站主题色开关立即持久化', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    final toggle = find.widgetWithText(SwitchListTile, '网站主题色');
    await tester.scrollUntilVisible(
      toggle,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(WebViewSettingsStore.instance.settings.siteColorEnabled, isFalse);
  });

  testWidgets('切换内置 UA 并持久化', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    final entry = find.text('当前 UA');
    await tester.scrollUntilVisible(
      entry,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('Android · Pixel 10'), findsOneWidget);
    expect(find.text('iOS 18 · Pro Max'), findsOneWidget);
    expect(find.text('HarmonyOS'), findsOneWidget);

    await tester.tap(find.text('iOS 18 · Pro Max'));
    await tester.pumpAndSettle();

    final saved = WebViewSettingsStore.instance.settings;
    expect(saved.userAgent, contains('iPhone OS 18_0'));
    expect(saved.userAgentLabel, 'iOS 18 · Pro Max');
    expect(saved.desktopMode, isFalse);
  });

  testWidgets('添加自定义 UA 后立即选中', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: WebViewSettingsPage()),
    );
    await tester.pumpAndSettle();

    final entry = find.text('当前 UA');
    await tester.scrollUntilVisible(
      entry,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();

    final addCustom = find.text('添加自定义 UA');
    await tester.ensureVisible(addCustom);
    await tester.pumpAndSettle();
    await tester.tap(addCustom);
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, '测试 UA');
    await tester.enterText(fields.last, 'Mozilla/5.0 CustomTest');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    final saved = WebViewSettingsStore.instance.settings;
    expect(saved.userAgent, 'Mozilla/5.0 CustomTest');
    expect(saved.customUserAgents.single.name, '测试 UA');
    expect(saved.userAgentLabel, '测试 UA');
  });
}
