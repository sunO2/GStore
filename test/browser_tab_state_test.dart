import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:gstore/core/webview/browser_tab_state.dart';
import 'package:gstore/core/webview/web_site_color.dart';

BrowserSessionHistoryEntry _entry(String url, [String title = '']) =>
    BrowserSessionHistoryEntry(url: url, title: title);

void main() {
  group('BrowserTabState 基本字段', () {
    test('地址/标题变化才通知', () {
      final tab = BrowserTabState(id: 1, url: 'https://a.com', title: 'A');
      var notified = 0;
      tab.addListener(() => notified++);

      tab.setLocation(url: 'https://a.com', title: 'A');
      expect(notified, 0);

      tab.setLocation(url: 'https://b.com', title: 'B');
      expect(notified, 1);
      expect(tab.url, 'https://b.com');
      expect(tab.title, 'B');

      // 主页：url 为 null。
      tab.setLocation(url: null, title: '主页');
      expect(tab.url, isNull);
      expect(notified, 2);
    });

    test('历史与前进/后退标记', () {
      final tab = BrowserTabState(
        id: 1,
        history: [_entry('https://a.com'), _entry('https://a.com/2')],
        historyIndex: 1,
      );
      expect(tab.canGoBack, isTrue);
      expect(tab.canGoForward, isFalse);

      tab.setHistory([_entry('https://a.com')], 0);
      expect(tab.canGoBack, isFalse);
      expect(tab.history, hasLength(1));
    });
  });

  group('站点色跟随标签页', () {
    test('换站时套用缓存色，同站子页面保留当前颜色', () {
      final tab = BrowserTabState(id: 1, url: 'https://a.com/1');
      tab.applyLocationColor('https://a.com/1', const Color(0xFF1E88E5));
      expect(tab.siteColor, const Color(0xFF1E88E5));
      expect(tab.host, 'a.com');

      // 同站子页面：保留已取到的颜色，不被缓存覆盖。
      tab.applyLocationColor('https://a.com/2', const Color(0xFFFF0000));
      expect(tab.siteColor, const Color(0xFF1E88E5));

      // 换站：用新站缓存（没有缓存则回到主题色）。
      tab.applyLocationColor('https://b.com', const Color(0xFF123456));
      expect(tab.siteColor, const Color(0xFF123456));
      expect(tab.host, 'b.com');

      tab.applyLocationColor('https://c.com', null);
      expect(tab.siteColor, isNull);
    });

    test('中间页不沿用上一页的颜色（hash/query 除外）', () {
      final tab = BrowserTabState(id: 1);
      const pink = Color(0xFFDE698C);
      tab.applyLocationColor('https://a.com/detail', pink);

      // SPA hash 路由 / query 变化：同一文档，保留。
      tab.clearSiteColorIfStale('https://a.com/detail#/tab2');
      expect(tab.siteColor, pink);
      tab.clearSiteColorIfStale('https://a.com/detail/?from=1');
      expect(tab.siteColor, pink);

      // 真正的另一个页面：清掉。
      tab.clearSiteColorIfStale('https://a.com/other');
      expect(tab.siteColor, isNull);
    });

    test('barColor 直接给出可用的底栏底色', () {
      final tab = BrowserTabState(id: 1);
      expect(tab.barColor, isNull);

      // 深色原样。
      tab.setSiteColor(const Color(0xFF0D1117), url: 'https://github.com');
      expect(tab.barColor, const Color(0xFF0D1117));

      // 饱和中间调压暗（和底栏渲染保持一致）。
      tab.setSiteColor(const Color(0xFFDE698C), url: 'https://bilibili.com');
      expect(tab.barColor, siteBarColor(const Color(0xFFDE698C)));
      expect(
        siteColorContrast(tab.barColor!, const Color(0xFFFFFFFF)),
        greaterThanOrEqualTo(kSiteBarMinContrast),
      );

      // 浅色原样。
      tab.setSiteColor(const Color(0xFFFFFFFF), url: 'https://white.com');
      expect(tab.barColor, const Color(0xFFFFFFFF));
    });
  });

  test('区分「现取的颜色」和「缓存套上的颜色」', () {
    final tab = BrowserTabState(id: 1);
    tab.applyLocationColor('https://a.com/1', const Color(0xFF1E88E5));
    expect(tab.siteColorFromProbe, isFalse);

    tab.setSiteColor(const Color(0xFF1E88E5), url: 'https://a.com/1');
    expect(tab.siteColorFromProbe, isTrue);

    tab.applyLocationColor('https://a.com/2', const Color(0xFF1E88E5));
    expect(tab.siteColorFromProbe, isTrue, reason: '同站子页面保留现取的颜色');

    tab.clearSiteColor();
    expect(tab.siteColor, isNull);
    expect(tab.siteColorFromProbe, isFalse);
  });

  group('取色结果归属校验', () {
    test('href 域名和期望一致才接受', () {
      expect(
        siteColorPayloadMatchesHost(
          {'href': 'https://cn.bing.com/search?q=a', 'color': '#fff'},
          'cn.bing.com',
        ),
        isTrue,
      );
      // 导航竞态：脚本还跑在上一个页面上。
      expect(
        siteColorPayloadMatchesHost(
          {'href': 'https://m.bilibili.com/', 'color': '#de698c'},
          'cn.bing.com',
        ),
        isFalse,
      );
      expect(siteColorPayloadMatchesHost({'href': ''}, 'a.com'), isFalse);
      expect(siteColorPayloadMatchesHost(null, 'a.com'), isFalse);
      expect(siteColorPayloadMatchesHost('oops', 'a.com'), isFalse);
    });
  });

  group('host / 文档判定', () {
    test('siteHostOf 去掉 www 并小写', () {
      expect(siteHostOf('https://WWW.Example.com/a'), 'example.com');
      expect(siteHostOf('https://m.bilibili.com'), 'm.bilibili.com');
      expect(siteHostOf(''), '');
      expect(siteHostOf('not a url'), '');
    });

    test('isSameSiteDocument 忽略 hash/query/末尾斜杠', () {
      expect(
        isSameSiteDocument('https://a.com/x/', 'https://a.com/x#top'),
        isTrue,
      );
      expect(
        isSameSiteDocument('https://a.com/x?a=1', 'https://a.com/x?b=2'),
        isTrue,
      );
      expect(
        isSameSiteDocument('https://a.com/x', 'https://a.com/y'),
        isFalse,
      );
      expect(
        isSameSiteDocument('https://a.com/x', 'https://b.com/x'),
        isFalse,
      );
    });
  });
}
