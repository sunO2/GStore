import 'dart:convert';

import 'package:http/http.dart' as http;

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
