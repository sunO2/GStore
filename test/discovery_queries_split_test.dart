import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/model/AppSummary.dart';
import 'package:gstore/page/home/tab/discovery/discovery_queries.dart';
import 'package:gstore/page/home/tab/discovery/state.dart';

AppSummary _app(String appId, String name, {String des = ''}) {
  return AppSummary(
    appId: appId,
    name: name,
    user: '',
    repositories: '',
    icon: '',
    des: des,
  );
}

void main() {
  group('discovery_queries 纯函数', () {
    test('关键词匹配大小写不敏感且覆盖名称与描述', () {
      final app = _app('a', 'Alpha', des: '描述');
      expect(discoveryAppMatchesKeyword(app, ''), isTrue);
      expect(discoveryAppMatchesKeyword(app, 'alp'), isTrue);
      expect(discoveryAppMatchesKeyword(app, '描述'), isTrue);
      expect(discoveryAppMatchesKeyword(app, 'missing'), isFalse);
    });

    test('显示模式三态过滤', () {
      expect(discoveryAppVisibleInMode(DisplayMode.all, false), isTrue);
      expect(discoveryAppVisibleInMode(DisplayMode.added, true), isTrue);
      expect(discoveryAppVisibleInMode(DisplayMode.added, false), isFalse);
      expect(discoveryAppVisibleInMode(DisplayMode.notAdded, false), isTrue);
      expect(discoveryAppVisibleInMode(DisplayMode.notAdded, true), isFalse);
    });

    test('buildDiscoveryDisplayApps 保持渠道与渠道内顺序并应用过滤', () {
      final apps = {
        'b': [_app('b1', 'Beta'), _app('b2', 'Other', des: 'beta tool')],
        'a': [_app('a1', 'Alpha')],
      };
      final result = buildDiscoveryDisplayApps(
        codes: ['a', 'b'],
        channelApps: apps,
        displayMode: DisplayMode.all,
        searchKeyword: 'BETA',
        isAdded: (code, appId) => false,
      );
      expect(result.map((e) => '${e.$2}:${e.$1.appId}'), ['b:b1', 'b:b2']);
    });

    test('buildDiscoveryDisplayApps 应用显示模式与已添加索引', () {
      final apps = {
        'c': [_app('added', 'Added'), _app('new', 'New')],
      };
      final result = buildDiscoveryDisplayApps(
        codes: ['c'],
        channelApps: apps,
        displayMode: DisplayMode.added,
        searchKeyword: '',
        isAdded: (code, appId) => appId == 'added',
      );
      expect(result.map((e) => e.$1.appId), ['added']);
    });

    test('buildDiscoveryFilteredApps 应用渠道/关键词/模式并省略空渠道', () {
      final apps = {
        'a': [_app('a1', 'Alpha'), _app('a2', 'Beta')],
        'b': [_app('b1', 'Gamma')],
      };
      final filtered = buildDiscoveryFilteredApps(
        channelApps: apps,
        selectedChannel: null,
        displayMode: DisplayMode.all,
        searchKeyword: 'a',
        isAdded: (code, appId) => false,
      );
      expect(filtered.keys, ['a', 'b']);
      expect(filtered['a']!.map((e) => e.appId), ['a1', 'a2']);
      expect(filtered['b']!.map((e) => e.appId), ['b1']);

      final onlyB = buildDiscoveryFilteredApps(
        channelApps: apps,
        selectedChannel: 'b',
        displayMode: DisplayMode.all,
        searchKeyword: '',
        isAdded: (code, appId) => false,
      );
      expect(onlyB.keys, ['b']);
    });

    test('scoreDiscoverySearchResult 名称/包名/描述权重保持既有顺序', () {
      final exactName = _app('com.exact', 'exact');
      final prefix = _app('com.other', 'exacthelper');
      final exactPkg = _app('exact', 'zzz');
      final pkgContains = _app('com.exact.pkg', 'zzz');
      final desContains = _app('com.desc', 'zzz', des: 'exact');
      const keyword = 'exact';
      expect(scoreDiscoverySearchResult(exactName, keyword), 140);
      expect(scoreDiscoverySearchResult(prefix, keyword), 80);
      expect(scoreDiscoverySearchResult(exactPkg, keyword), 50);
      expect(scoreDiscoverySearchResult(pkgContains, keyword), 40);
      expect(scoreDiscoverySearchResult(desContains, keyword), 20);
      expect(
        [
          desContains,
          pkgContains,
          exactPkg,
          prefix,
          exactName,
        ]..sort((a, b) =>
            scoreDiscoverySearchResult(b, keyword) -
            scoreDiscoverySearchResult(a, keyword)),
        [exactName, prefix, exactPkg, pkgContains, desContains],
      );
    });

    test('calculateDiscoveryCrossAxisCount 保持断点 600/900', () {
      expect(calculateDiscoveryCrossAxisCount(599.9), 3);
      expect(calculateDiscoveryCrossAxisCount(600), 5);
      expect(calculateDiscoveryCrossAxisCount(899.9), 5);
      expect(calculateDiscoveryCrossAxisCount(900), 7);
    });
  });
}
