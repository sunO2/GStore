import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_site_color.dart';
import 'package:gstore/core/webview/web_site_color_store.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseCssColor', () {
    test('十六进制：3/4/6/8 位', () {
      expect(parseCssColor('#fff'), const Color(0xFFFFFFFF));
      expect(parseCssColor('#24292f'), const Color(0xFF24292F));
      expect(parseCssColor('#F00'), const Color(0xFFFF0000));
      expect(parseCssColor('#11223344'), const Color(0x44112233));
      expect(parseCssColor('#1234'), const Color(0x44112233));
      expect(parseCssColor('#12345'), isNull);
      expect(parseCssColor('#gggggg'), isNull);
    });

    test('rgb / rgba（逗号、空格、百分数都认）', () {
      expect(parseCssColor('rgb(255, 0, 0)'), const Color(0xFFFF0000));
      expect(parseCssColor('rgb(255 0 0)'), const Color(0xFFFF0000));
      expect(
        parseCssColor('rgba(0, 0, 0, 0.5)').toString(),
        const Color(0x80000000).toString(),
      );
      expect(
        parseCssColor('rgb(0 0 0 / 50%)').toString(),
        const Color(0x80000000).toString(),
      );
      expect(parseCssColor('rgb(100% 50% 0%)'), const Color(0xFFFF8000));
      expect(parseCssColor('rgb(255, 0)'), isNull);
    });

    test('hsl / hsla', () {
      final hsl = parseCssColor('hsl(210, 50%, 40%)');
      expect(hsl, isNotNull);
      expect(HSLColor.fromColor(hsl!).hue, closeTo(210, 0.5));
      expect(
        parseCssColor('hsla(120deg 100% 50% / 0.5)')!.a,
        closeTo(0.5, 0.01),
      );
    });

    test('透明 / 无法识别一律返回 null', () {
      expect(parseCssColor(null), isNull);
      expect(parseCssColor(''), isNull);
      expect(parseCssColor('transparent'), isNull);
      expect(parseCssColor('rgba(0, 0, 0, 0)'), isNotNull);
      expect(parseCssColor('currentcolor'), isNull);
      expect(parseCssColor('color(display-p3 1 0 0)'), isNull);
      expect(parseCssColor('var(--brand)'), isNull);
    });
  });

  group('isUsableSiteColor', () {
    test('半透明颜色不用', () {
      expect(
        isUsableSiteColor(const Color(0x4D000000), fromMeta: true),
        isFalse,
      );
    });

    test('meta 声明的颜色直接用（包括纯黑/纯白）', () {
      expect(
          isUsableSiteColor(const Color(0xFFFFFFFF), fromMeta: true), isTrue);
      expect(
          isUsableSiteColor(const Color(0xFF000000), fromMeta: true), isTrue);
    });

    test('header/body 取到的纯白、纯黑当作没有主色', () {
      expect(isUsableSiteColor(const Color(0xFFFFFFFF)), isFalse);
      expect(isUsableSiteColor(const Color(0xFF000000)), isFalse);
      // 深灰页头（GitHub 那种）可以用。
      expect(isUsableSiteColor(const Color(0xFF24292F)), isTrue);
    });
  });

  group('pickSiteColor', () {
    test('优先用 meta 声明的颜色（白色也认）', () {
      expect(
        pickSiteColor({
          'source': 'meta',
          'color': '#ffffff',
          'colors': ['#ffffff'],
        }),
        const Color(0xFFFFFFFF),
      );
    });

    test('按候选顺序跳过不可用的颜色', () {
      expect(
        pickSiteColor({
          'source': 'page',
          'colors': ['#ffffff', 'transparent', 'rgb(232, 115, 31)'],
        }),
        const Color(0xFFE8731F),
      );
    });

    test('全部不可用 / 空载荷返回 null', () {
      expect(
        pickSiteColor({
          'source': 'page',
          'colors': ['#ffffff', '#000000', 'rgba(0, 0, 0, 0.2)'],
        }),
        isNull,
      );
      expect(pickSiteColor({'source': 'page', 'colors': []}), isNull);
      expect(pickSiteColor(null), isNull);
      expect(pickSiteColor('oops'), isNull);
    });

    test('兼容只有 color 字段的旧载荷', () {
      expect(
        pickSiteColor({'source': 'meta', 'color': '#1e88e5'}),
        const Color(0xFF1E88E5),
      );
    });
  });

  group('siteBarForeground / siteBarIconBrightness', () {
    test('浅底用深色前景，深底用浅色前景', () {
      expect(
          siteBarForeground(const Color(0xFFFFFFFF)), const Color(0xFF000000));
      expect(
          siteBarForeground(const Color(0xFFE8731F)), const Color(0xFF000000));
      expect(
          siteBarForeground(const Color(0xFF0D1117)), const Color(0xFFFFFFFF));
      expect(
          siteBarForeground(const Color(0xFF0D47A1)), const Color(0xFFFFFFFF));
    });

    test('状态栏图标亮度跟着底色走', () {
      expect(siteBarIconBrightness(const Color(0xFFFFFFFF)), Brightness.dark);
      expect(siteBarIconBrightness(const Color(0xFF000000)), Brightness.light);
    });
  });

  group('WebSiteColorStore', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await WebSiteColorStore.instance.debugReset();
      await WebSiteColorStore.instance.load();
    });

    test('按域名保存并持久化', () async {
      final store = WebSiteColorStore.instance;
      await store.put('www.example.com', const Color(0xFF123456));
      expect(store.colorFor('example.com'), const Color(0xFF123456));

      await store.load(force: true);
      expect(store.colorFor('Example.COM'), const Color(0xFF123456));
      expect(store.colorFor('other.com'), isNull);
    });

    test('超过上限时丢最久没用的域名', () async {
      final store = WebSiteColorStore.instance;
      for (var i = 0; i < WebSiteColorStore.maxEntries + 3; i++) {
        await store.put('site$i.com', Color(0xFF000000 + i));
      }
      expect(store.length, WebSiteColorStore.maxEntries);
      // 多出来的 3 个最旧域名被丢掉。
      expect(store.colorFor('site0.com'), isNull);
      expect(store.colorFor('site1.com'), isNull);
      expect(store.colorFor('site2.com'), isNull);
      expect(store.colorFor('site3.com'), isNotNull);
      expect(store.colorFor('site${WebSiteColorStore.maxEntries + 2}.com'),
          isNotNull);
    });

    test('清空后为空', () async {
      final store = WebSiteColorStore.instance;
      await store.put('example.com', const Color(0xFF123456));
      await store.clear();
      expect(store.length, 0);
      await store.load(force: true);
      expect(store.colorFor('example.com'), isNull);
    });
  });

  group('WebViewSettings.siteColorEnabled', () {
    test('默认开启', () {
      expect(const WebViewSettings().siteColorEnabled, isTrue);
    });

    test('往返序列化', () {
      final next = const WebViewSettings().copyWith(siteColorEnabled: false);
      expect(WebViewSettings.fromJson(next.toJson()).siteColorEnabled, isFalse);
    });

    test('旧配置没有该字段时默认开启', () {
      final json = const WebViewSettings().toJson()..remove('siteColorEnabled');
      expect(WebViewSettings.fromJson(json).siteColorEnabled, isTrue);
    });

    test('兼容上一版的 siteColorStrength: off', () {
      final json = const WebViewSettings().toJson()
        ..remove('siteColorEnabled')
        ..['siteColorStrength'] = 'off';
      expect(WebViewSettings.fromJson(json).siteColorEnabled, isFalse);

      final json2 = const WebViewSettings().toJson()
        ..remove('siteColorEnabled')
        ..['siteColorStrength'] = 'soft';
      expect(WebViewSettings.fromJson(json2).siteColorEnabled, isTrue);
    });
  });
}
