import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_browser_store.dart';
import 'package:gstore/core/webview/web_search_history_store.dart';
import 'package:gstore/core/webview/web_suggestions.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

WebPageEntry _entry(String url, String title, {int time = 0}) => WebPageEntry(
      url: url,
      title: title,
      time: time,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebSearchHistoryStore', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await WebSearchHistoryStore.instance.debugReset();
    });

    test('记录后按最新在前，重复词只留一份', () async {
      final store = WebSearchHistoryStore.instance;
      await store.record('termux');
      await store.record('flutter');
      await store.record('termux');
      expect(store.entries, ['termux', 'flutter']);

      await store.load(force: true);
      expect(store.entries, ['termux', 'flutter']);
    });

    test('超过上限时丢最旧的', () async {
      final store = WebSearchHistoryStore.instance;
      for (var i = 0; i < WebSearchHistoryStore.maxEntries + 5; i++) {
        await store.record('q$i');
      }
      expect(store.entries, hasLength(WebSearchHistoryStore.maxEntries));
      expect(store.entries.first, 'q${WebSearchHistoryStore.maxEntries + 4}');
      expect(store.entries.contains('q0'), isFalse);
    });

    test('清空后为空', () async {
      final store = WebSearchHistoryStore.instance;
      await store.record('termux');
      await store.clear();
      expect(store.entries, isEmpty);
      await store.load(force: true);
      expect(store.entries, isEmpty);
    });
  });

  group('searchLocalSuggestions', () {
    final history = [
      _entry('https://termux.dev/en/', 'Termux | The main termux site',
          time: 30),
      _entry('https://github.com/termux/termux-app', 'Termux on GitHub',
          time: 20),
      _entry('https://flutter.dev', 'Flutter', time: 10),
    ];
    final bookmarks = [
      _entry('https://termux.dev/wiki', 'Termux Wiki', time: 5),
    ];

    test('按来源返回对应类型', () {
      final items = searchLocalSuggestions(
        query: 'termux',
        sources: kAllWebSearchSources,
        searchHistory: const ['termux 安装'],
        history: history,
        bookmarks: bookmarks,
      );
      expect(items, isNotEmpty);
      expect(items.first.kind, WebSuggestionKind.searchHistory);
      expect(
        items.any((s) => s.kind == WebSuggestionKind.bookmark),
        isTrue,
      );
      expect(items.any((s) => s.kind == WebSuggestionKind.history), isTrue);
      // 历史/书签条目带可直接打开的地址
      final urlItem = items.firstWhere(
        (s) => s.kind == WebSuggestionKind.bookmark,
      );
      expect(urlItem.url, 'https://termux.dev/wiki');
    });

    test('关掉的来源不参与检索', () {
      final items = searchLocalSuggestions(
        query: 'termux',
        sources: const {WebSearchSource.searchHistory},
        searchHistory: const ['termux 安装'],
        history: history,
        bookmarks: bookmarks,
      );
      expect(items.map((s) => s.kind), [WebSuggestionKind.searchHistory]);

      expect(
        searchLocalSuggestions(
          query: 'termux',
          sources: const {},
          history: history,
        ),
        isEmpty,
      );
    });

    test('常用站点按访问次数聚合', () {
      final items = searchLocalSuggestions(
        query: 'termux',
        sources: const {WebSearchSource.topSites},
        history: [
          ...history,
          _entry('https://termux.dev/en/', 'Termux', time: 40),
        ],
      );
      expect(items.map((s) => s.text), contains('termux.dev'));
      final site = items.firstWhere((s) => s.kind == WebSuggestionKind.topSite);
      expect(site.url, 'https://termux.dev');
    });

    test('前缀命中的排在前面，数量受限', () {
      final items = searchLocalSuggestions(
        query: 'flu',
        sources: const {WebSearchSource.history},
        history: history,
        perSource: 1,
        limit: 1,
      );
      expect(items, hasLength(1));
      expect(items.single.text, 'Flutter');
    });
  });

  group('WebViewSettings.searchSources', () {
    test('默认全开并可按需关闭', () {
      const settings = WebViewSettings();
      expect(settings.searchSources, kAllWebSearchSources);

      final next = settings.copyWith(
        searchSources: const {WebSearchSource.bookmarks},
      );
      expect(
        WebViewSettings.fromJson(next.toJson()).searchSources,
        {WebSearchSource.bookmarks},
      );
    });

    test('旧配置没有该字段时默认全开', () {
      final json = const WebViewSettings().toJson()..remove('searchSources');
      expect(
          WebViewSettings.fromJson(json).searchSources, kAllWebSearchSources);
    });

    test('显式空数组表示全都不检索', () {
      final json = const WebViewSettings().toJson()
        ..['searchSources'] = <String>[];
      expect(WebViewSettings.fromJson(json).searchSources, isEmpty);
    });
  });
}
