import 'dart:ui' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_site_color_coordinator.dart';
import 'package:gstore/core/webview/browser_tab_state.dart';
import 'package:gstore/core/webview/web_site_color_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebSiteColorStore.instance.debugReset();
  });

  test('换站时优先套用该域名缓存色', () async {
    const cached = Color(0xFF1E88E5);
    await WebSiteColorStore.instance.put('example.com', cached);
    final tab = BrowserTabState(id: 1);
    final coordinator = BrowserSiteColorCoordinator();

    coordinator.syncCache(tab, 'https://www.example.com/page', atHome: false);
    expect(tab.host, 'example.com');
    expect(tab.siteColor, cached);
    expect(tab.siteColorFromProbe, isFalse);
  });

  test('没有缓存时清掉上一站颜色', () {
    final tab = BrowserTabState(id: 1);
    tab.setSiteColor(const Color(0xFFDE698C), url: 'https://a.com/1');
    final coordinator = BrowserSiteColorCoordinator();

    coordinator.syncCache(tab, 'https://b.com/2', atHome: false);
    expect(tab.host, 'b.com');
    expect(tab.siteColor, isNull);
  });

  test('主页同步会清掉网页站点色并把 host 归到主页 origin', () {
    final tab = BrowserTabState(id: 1);
    tab.setSiteColor(const Color(0xFFDE698C), url: 'https://a.com/1');
    final coordinator = BrowserSiteColorCoordinator();

    coordinator.syncCache(tab, 'https://gstore.home', atHome: true);
    expect(tab.siteColor, isNull);
    expect(tab.host, 'gstore.home');
  });
}
