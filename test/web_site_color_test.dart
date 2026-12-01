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
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final hi = la > lb ? la : lb;
      final lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    test('任何底色选出的前景都至少 4.5:1', () {
      final colors = [
        const Color(0xFFFFFFFF),
        const Color(0xFF000000),
        const Color(0xFFDE698C), // bilibili
        const Color(0xFFF37938), // 平安 istore
        const Color(0xFFFB7299),
        const Color(0xFF1E88E5),
        const Color(0xFF0D1117),
        const Color(0xFF7F7F7F),
        const Color(0xFF18321F),
        Color(0xFF000000 | (0x2B << 16) | (0x9C << 8) | 0x3C),
      ];
      for (final bar in colors) {
        final fg = siteBarForeground(bar);
        expect(
          contrast(bar, fg),
          greaterThanOrEqualTo(kSiteBarMinContrast),
          reason: '底色 ${bar.toARGB32().toRadixString(16)} 的前景对比度不足',
        );
      }
    });

    test('深色底白字，浅色/亮色底黑字', () {
      // 深色：白字。
      expect(
          siteBarForeground(const Color(0xFF0D1117)), const Color(0xFFFFFFFF));
      expect(
          siteBarForeground(const Color(0xFF02203D)), const Color(0xFFFFFFFF));
      // 粉/橙这类「看着亮但亮度不高」：白字只有 3:1，用黑字。
      expect(
          siteBarForeground(const Color(0xFFDE698C)), const Color(0xFF000000));
      expect(
          siteBarForeground(const Color(0xFFF37938)), const Color(0xFF000000));
    });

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

  group('siteBarColor（方案 C：饱和中间调压暗 + 白字）', () {
    test('浅色、中性色、已经很暗的颜色都原样使用', () {
      const white = Color(0xFFFFFFFF);
      const dark = Color(0xFF0D1117);
      const gray = Color(0xFF808080);
      const pale = Color(0xFFE3F2FD);
      for (final color in [white, dark, gray, pale]) {
        expect(siteBarColor(color), color);
      }
      // 浅色/灰色底 -> 黑字，暗底 -> 白字。
      expect(siteBarForeground(pale), const Color(0xFF000000));
      expect(siteBarForeground(gray), const Color(0xFF000000));
      expect(siteBarForeground(dark), const Color(0xFFFFFFFF));
    });

    test('饱和中间调压暗到白字可用，色相保留', () {
      const pink = Color(0xFFDE698C); // bilibili
      const orange = Color(0xFFF37938); // 平安 istore
      for (final color in [pink, orange]) {
        final bar = siteBarColor(color);
        expect(bar, isNot(color));
        expect(
          bar.computeLuminance(),
          lessThanOrEqualTo(kSiteBarWhiteLuminanceLimit + 0.001),
        );
        expect(siteBarForeground(bar), const Color(0xFFFFFFFF));
        expect(
          siteColorContrast(bar, const Color(0xFFFFFFFF)),
          greaterThanOrEqualTo(kSiteBarMinContrast),
        );
        // 色相基本不变（只压亮度，不换色）。
        expect(
          HSLColor.fromColor(bar).hue,
          closeTo(HSLColor.fromColor(color).hue, 2),
        );
      }
    });

    test('压暗幅度不过分（保留品牌感）', () {
      final bar = siteBarColor(const Color(0xFFDE698C));
      final hsl = HSLColor.fromColor(bar);
      expect(hsl.lightness, greaterThan(0.3));
      expect(hsl.lightness, lessThan(0.6));
    });
  });

  group('siteBarCapsuleColor', () {
    test('胶囊和前景色至少 4.5:1', () {
      final cases = [
        (const Color(0xFFFFFFFF), const Color(0xFF000000)),
        (const Color(0xFF0D1117), const Color(0xFFFFFFFF)),
        (siteBarColor(const Color(0xFFDE698C)), const Color(0xFFFFFFFF)),
      ];
      for (final (bar, fg) in cases) {
        final capsule = siteBarCapsuleColor(bar, fg);
        expect(capsule, isNot(bar));
        expect(
          siteColorContrast(capsule, fg),
          greaterThanOrEqualTo(kSiteBarMinContrast),
        );
      }
    });

    test('浅底变暗、暗底变亮', () {
      final whiteCapsule = siteBarCapsuleColor(
        const Color(0xFFFFFFFF),
        const Color(0xFF000000),
      );
      expect(whiteCapsule.computeLuminance(), lessThan(1.0));

      final darkCapsule = siteBarCapsuleColor(
        const Color(0xFF0D1117),
        const Color(0xFFFFFFFF),
      );
      expect(
        darkCapsule.computeLuminance(),
        greaterThan(const Color(0xFF0D1117).computeLuminance()),
      );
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
