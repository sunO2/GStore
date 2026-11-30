import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_suggestions.dart';
import 'package:gstore/core/webview/web_view_settings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('解析必应搜索建议', () async {
    final client = MockClient((request) async {
      expect(request.url.host, 'api.bing.com');
      expect(request.url.queryParameters['q'], 'termux');
      return http.Response(
        jsonEncode({
          'AS': {
            'Query': 'termux',
            'Results': [
              {
                'Suggests': [
                  {'Txt': 'termux'},
                  {'Txt': 'termux apk'},
                  {'Txt': 'termux'},
                ],
              },
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    expect(
      await fetchBingSuggestions('termux', httpClient: client),
      ['termux', 'termux apk'],
    );
  });

  test('非 200 或异常时返回空列表', () async {
    final failing = MockClient((_) async => http.Response('', 500));
    expect(await fetchBingSuggestions('x', httpClient: failing), isEmpty);

    final throwing = MockClient((_) async => throw Exception('network'));
    expect(await fetchBingSuggestions('x', httpClient: throwing), isEmpty);
  });

  test('空输入不发起请求', () async {
    var called = false;
    final client = MockClient((_) async {
      called = true;
      return http.Response('{}', 200);
    });
    expect(await fetchBingSuggestions('   ', httpClient: client), isEmpty);
    expect(called, isFalse);
  });

  test('百度/Google/DuckDuckGo 建议按引擎解析', () async {
    final baidu = MockClient((request) async {
      expect(request.url.host, 'suggestion.baidu.com');
      expect(request.url.queryParameters['ie'], 'utf-8');
      return http.Response.bytes(
        utf8.encode('cb({"q":"termux","s":["termux","termux 安卓"]});'),
        200,
        headers: {'content-type': 'text/javascript; charset=utf-8'},
      );
    });
    expect(
      await fetchSearchSuggestions(
        'termux',
        engine: WebSearchEngine.baidu,
        httpClient: baidu,
      ),
      ['termux', 'termux 安卓'],
    );

    final google = MockClient((request) async {
      expect(request.url.host, 'suggestqueries.google.com');
      return http.Response(
        jsonEncode([
          'termux',
          ['termux', 'termux apk'],
        ]),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    expect(
      await fetchSearchSuggestions(
        'termux',
        engine: WebSearchEngine.google,
        httpClient: google,
      ),
      ['termux', 'termux apk'],
    );

    final ddg = MockClient((request) async {
      expect(request.url.host, 'duckduckgo.com');
      return http.Response(
        jsonEncode([
          {'phrase': 'termux'},
          {'phrase': 'termux apk'},
          {'phrase': 'termux'},
        ]),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    expect(
      await fetchSearchSuggestions(
        'termux',
        engine: WebSearchEngine.duckduckgo,
        httpClient: ddg,
      ),
      ['termux', 'termux apk'],
    );
  });

  test('DuckDuckGo 无结果时回退必应', () async {
    final client = MockClient((request) async {
      if (request.url.host == 'duckduckgo.com') {
        return http.Response('[]', 200);
      }
      if (request.url.host == 'api.bing.com') {
        return http.Response(
          jsonEncode({
            'AS': {
              'Results': [
                {
                  'Suggests': [
                    {'Txt': 'termux bing'},
                  ],
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('', 404);
    });

    expect(
      await fetchSearchSuggestions(
        'termux',
        engine: WebSearchEngine.duckduckgo,
        httpClient: client,
      ),
      ['termux bing'],
    );
  });
}
