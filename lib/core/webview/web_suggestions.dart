import 'dart:convert';

import 'package:http/http.dart' as http;

import 'web_browser_store.dart';
import 'web_view_settings.dart';

/// 必应搜索建议。
///
/// 使用 `api.bing.com/qsonhs.aspx?type=cb&q=` —— 返回标准 JSON
/// （`AS.Results[].Suggests[].Txt`），不需要页面脚本或 JSONP。
/// 失败（网络/解析/超时）一律返回空列表，输入框继续可正常使用。
/// 按当前默认搜索引擎取搜索建议；失败时返回空列表（DDG 回退必应）。
Future<List<String>> fetchSearchSuggestions(
  String query, {
  required WebSearchEngine engine,
  http.Client? httpClient,
  Duration timeout = const Duration(seconds: 3),
  int limit = 8,
}) {
  switch (engine) {
    case WebSearchEngine.bing:
    case WebSearchEngine.custom:
      return fetchBingSuggestions(
        query,
        httpClient: httpClient,
        timeout: timeout,
        limit: limit,
      );
    case WebSearchEngine.baidu:
      return _fetchBaiduSuggestions(
        query,
        httpClient: httpClient,
        timeout: timeout,
        limit: limit,
      );
    case WebSearchEngine.google:
      return _fetchGoogleSuggestions(
        query,
        httpClient: httpClient,
        timeout: timeout,
        limit: limit,
      );
    case WebSearchEngine.duckduckgo:
      return _fetchDuckDuckGoSuggestions(
        query,
        httpClient: httpClient,
        timeout: timeout,
        limit: limit,
      ).then((items) {
        if (items.isNotEmpty) return items;
        return fetchBingSuggestions(
          query,
          httpClient: httpClient,
          timeout: timeout,
          limit: limit,
        );
      });
  }
}

Future<List<String>> fetchBingSuggestions(
  String query, {
  http.Client? httpClient,
  Duration timeout = const Duration(seconds: 3),
  int limit = 8,
}) async {
  final text = query.trim();
  if (text.isEmpty) return const [];

  final client = httpClient ?? http.Client();
  final ownClient = httpClient == null;
  try {
    final uri = Uri.https('api.bing.com', '/qsonhs.aspx', {
      'type': 'cb',
      'q': text,
    });
    final response = await client.get(uri,
        headers: const {'Accept': 'application/json'}).timeout(timeout);
    if (response.statusCode != 200) return const [];
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) return const [];
    final asNode = decoded['AS'];
    final results = asNode is Map ? asNode['Results'] : null;
    if (results is! List) return const [];

    final out = <String>[];
    for (final result in results) {
      if (result is! Map) continue;
      final suggests = result['Suggests'];
      if (suggests is! List) continue;
      for (final item in suggests) {
        if (item is! Map) continue;
        final text = item['Txt']?.toString().trim() ?? '';
        if (text.isEmpty || out.contains(text)) continue;
        out.add(text);
        if (out.length >= limit) return out;
      }
    }
    return out;
  } catch (_) {
    return const [];
  } finally {
    if (ownClient) client.close();
  }
}

Future<List<String>> _fetchBaiduSuggestions(
  String query, {
  http.Client? httpClient,
  required Duration timeout,
  required int limit,
}) async {
  final text = query.trim();
  if (text.isEmpty) return const [];
  final client = httpClient ?? http.Client();
  final ownClient = httpClient == null;
  try {
    final uri = Uri.https('suggestion.baidu.com', '/su', {
      'wd': text,
      'ie': 'utf-8',
      'cb': 'cb',
    });
    final response = await client.get(uri).timeout(timeout);
    if (response.statusCode != 200) return const [];
    var body = utf8.decode(response.bodyBytes).trim();
    final start = body.indexOf('(');
    final end = body.lastIndexOf(')');
    if (start >= 0 && end > start) {
      body = body.substring(start + 1, end);
    }
    final decoded = jsonDecode(body);
    final list = decoded is Map ? decoded['s'] : null;
    if (list is! List) return const [];
    return _dedupe(list, limit);
  } catch (_) {
    return const [];
  } finally {
    if (ownClient) client.close();
  }
}

Future<List<String>> _fetchGoogleSuggestions(
  String query, {
  http.Client? httpClient,
  required Duration timeout,
  required int limit,
}) async {
  final text = query.trim();
  if (text.isEmpty) return const [];
  final client = httpClient ?? http.Client();
  final ownClient = httpClient == null;
  try {
    final uri = Uri.https('suggestqueries.google.com', '/complete/search', {
      'client': 'firefox',
      'q': text,
    });
    final response = await client.get(uri).timeout(timeout);
    if (response.statusCode != 200) return const [];
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final list = decoded is List && decoded.length > 1 ? decoded[1] : null;
    if (list is! List) return const [];
    return _dedupe(list, limit);
  } catch (_) {
    return const [];
  } finally {
    if (ownClient) client.close();
  }
}

Future<List<String>> _fetchDuckDuckGoSuggestions(
  String query, {
  http.Client? httpClient,
  required Duration timeout,
  required int limit,
}) async {
  final text = query.trim();
  if (text.isEmpty) return const [];
  final client = httpClient ?? http.Client();
  final ownClient = httpClient == null;
  try {
    final uri = Uri.https('duckduckgo.com', '/ac/', {'q': text});
    final response = await client.get(uri).timeout(timeout);
    if (response.statusCode != 200) return const [];
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! List) return const [];
    final out = <String>[];
    for (final item in decoded) {
      final phrase = item is Map ? item['phrase']?.toString().trim() ?? '' : '';
      if (phrase.isEmpty || out.contains(phrase)) continue;
      out.add(phrase);
      if (out.length >= limit) break;
    }
    return out;
  } catch (_) {
    return const [];
  } finally {
    if (ownClient) client.close();
  }
}

List<String> _dedupe(List<dynamic> raw, int limit) {
  final out = <String>[];
  for (final item in raw) {
    final text = item?.toString().trim() ?? '';
    if (text.isEmpty || out.contains(text)) continue;
    out.add(text);
    if (out.length >= limit) break;
  }
  return out;
}

/// 一条地址栏联想结果。
enum WebSuggestionKind { search, searchHistory, history, bookmark, topSite }

class WebSuggestion {
  const WebSuggestion({
    required this.text,
    required this.kind,
    this.url,
    this.subtitle = '',
  });

  /// 主文案：搜索词，或历史/书签的标题。
  final String text;

  /// 直接打开的地址；为空表示「拿去搜索」。
  final String? url;

  /// 次要文案（历史/书签的域名或 URL）。
  final String subtitle;

  final WebSuggestionKind kind;

  WebSuggestion copyWith({String? subtitle}) => WebSuggestion(
        text: text,
        kind: kind,
        url: url,
        subtitle: subtitle ?? this.subtitle,
      );
}

/// 从本地数据（搜索记录 / 书签 / 历史 / 常用站点）里检索联想。
///
/// 规则很轻：大小写不敏感的子串匹配，前缀命中的排前面；每个来源最多
/// [perSource] 条，总数不超过 [limit]。
List<WebSuggestion> searchLocalSuggestions({
  required String query,
  required Set<WebSearchSource> sources,
  List<String> searchHistory = const [],
  List<WebPageEntry> history = const [],
  List<WebPageEntry> bookmarks = const [],
  int perSource = 3,
  int limit = 8,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty || sources.isEmpty) return const [];

  final out = <WebSuggestion>[];
  final seen = <String>{};

  void add(String key, WebSuggestion suggestion) {
    if (out.length >= limit) return;
    if (!seen.add(key.toLowerCase())) return;
    out.add(suggestion);
  }

  int rank(String text, String url) {
    final t = text.toLowerCase();
    if (t.startsWith(q)) return 0;
    if (url.toLowerCase().startsWith(q)) return 0;
    return 1;
  }

  List<_Ranked> collect(
    Iterable<WebPageEntry> entries,
    WebSuggestionKind kind,
  ) {
    final list = <_Ranked>[];
    for (final entry in entries) {
      final haystack = '${entry.title} ${entry.url}'.toLowerCase();
      if (!haystack.contains(q)) continue;
      list.add(
        _Ranked(
          rank(entry.title, entry.url),
          WebSuggestion(
            text: entry.title.isEmpty ? entry.host : entry.title,
            kind: kind,
            url: entry.url,
            subtitle: entry.host,
          ),
        ),
      );
    }
    list.sort((a, b) => a.rank.compareTo(b.rank));
    return list;
  }

  // 1) 搜索记录（最贴近用户刚输入的内容）
  if (sources.contains(WebSearchSource.searchHistory)) {
    final matched = <_Ranked>[
      for (final text in searchHistory)
        if (text.toLowerCase().contains(q))
          _Ranked(
            text.toLowerCase().startsWith(q) ? 0 : 1,
            WebSuggestion(text: text, kind: WebSuggestionKind.searchHistory),
          ),
    ]..sort((a, b) => a.rank.compareTo(b.rank));
    for (var i = 0; i < matched.length && i < perSource; i++) {
      add('q:${matched[i].suggestion.text}', matched[i].suggestion);
    }
  }

  // 2) 书签 → 3) 历史
  if (sources.contains(WebSearchSource.bookmarks)) {
    final matched = collect(bookmarks, WebSuggestionKind.bookmark);
    for (var i = 0; i < matched.length && i < perSource; i++) {
      final s = matched[i].suggestion;
      add('u:${s.url}', s);
    }
  }
  if (sources.contains(WebSearchSource.history)) {
    final matched = collect(history, WebSuggestionKind.history);
    for (var i = 0; i < matched.length && i < perSource; i++) {
      final s = matched[i].suggestion;
      add('u:${s.url}', s);
    }
  }

  // 4) 常用站点（按历史里的访问次数聚合域名）
  if (sources.contains(WebSearchSource.topSites)) {
    for (final site in _topSites(history)) {
      if (out.length >= limit) break;
      if (!site.text.toLowerCase().contains(q)) continue;
      add('s:${site.text}', site);
    }
  }

  return out;
}

class _Ranked {
  const _Ranked(this.rank, this.suggestion);

  final int rank;
  final WebSuggestion suggestion;
}

/// 按访问次数聚合出常用站点（最多 8 个）。
List<WebSuggestion> _topSites(List<WebPageEntry> history, {int max = 8}) {
  final counts = <String, int>{};
  for (final entry in history) {
    final host = entry.host;
    if (host.isEmpty) continue;
    counts[host] = (counts[host] ?? 0) + 1;
  }
  final hosts = counts.keys.toList()
    ..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));
  return [
    for (final host in hosts.take(max))
      WebSuggestion(
        text: host,
        kind: WebSuggestionKind.topSite,
        url: 'https://$host',
        subtitle: '常用站点',
      ),
  ];
}

/// 地址栏联想：本地（搜索记录/书签/历史/常用站点）+ 搜索引擎联想。
///
/// 本地结果已满 8 条时不再发起远程请求；远程结果按 URL/文本去重。
Future<List<WebSuggestion>> loadWebAddressSuggestions({
  required String query,
  required Set<WebSearchSource> sources,
  required WebSearchEngine engine,
  List<String> searchHistory = const [],
  List<WebPageEntry> history = const [],
  List<WebPageEntry> bookmarks = const [],
  Future<List<String>> Function(
    String query, {
    required WebSearchEngine engine,
  })? remoteFetcher,
}) async {
  final local = searchLocalSuggestions(
    query: query,
    sources: sources,
    searchHistory: searchHistory,
    history: history,
    bookmarks: bookmarks,
  );
  if (local.length >= 8) return local;
  final remote = remoteFetcher != null
      ? await remoteFetcher(query, engine: engine)
      : await fetchSearchSuggestions(query, engine: engine);
  final out = <WebSuggestion>[...local];
  final seen = {
    for (final item in out) (item.url ?? item.text).toLowerCase(),
  };
  for (final text in remote) {
    if (out.length >= 8) break;
    if (!seen.add(text.toLowerCase())) continue;
    out.add(WebSuggestion(text: text, kind: WebSuggestionKind.search));
  }
  return out;
}
