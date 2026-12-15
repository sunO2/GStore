import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_nav_history.dart';
import 'package:gstore/core/webview/browser_session_store.dart';

BrowserSessionHistoryEntry _e(String url, [String title = '']) =>
    BrowserSessionHistoryEntry(url: url, title: title);

BrowserNavStep _record(
  List<BrowserSessionHistoryEntry> history,
  int index,
  String url, {
  String title = '',
  bool loading = false,
  bool entryInLoad = false,
  int maxEntries = BrowserSessionTab.maxHistory,
}) {
  return applyHistoryNavigation(
    history: history,
    index: index,
    url: url,
    title: title,
    loading: loading,
    entryInLoad: entryInLoad,
    maxEntries: maxEntries,
  );
}

void main() {
  group('sameHistoryUrl', () {
    test('忽略末尾斜杠和空的 #', () {
      expect(sameHistoryUrl('https://a.com', 'https://a.com/'), isTrue);
      expect(sameHistoryUrl('https://a.com/p#', 'https://a.com/p'), isTrue);
      expect(sameHistoryUrl('https://a.com/p', 'https://a.com/q'), isFalse);
    });

    test('hash 路由算两条记录', () {
      expect(
        sameHistoryUrl('https://a.com/p#x', 'https://a.com/p'),
        isFalse,
      );
      expect(
        sameHistoryUrl('https://a.com/p#/a', 'https://a.com/p#/b'),
        isFalse,
      );
      // 但它们是同一个页面。
      expect(
        sameHistoryDocument('https://a.com/p#/a', 'https://a.com/p#/b'),
        isTrue,
      );
      expect(
        sameHistoryDocument('https://a.com/p', 'https://a.com/q'),
        isFalse,
      );
    });
  });

  group('applyHistoryNavigation', () {
    test('新导航追加并指向新记录', () {
      final step = _record([_e('https://a.com')], 0, 'https://b.com');
      expect(
          step.history.map((e) => e.url), ['https://a.com', 'https://b.com']);
      expect(step.index, 1);
    });

    test('同页只更新标题，不新增', () {
      final step = _record(
        [_e('https://a.com', 'A')],
        0,
        'https://a.com/',
        title: '新标题',
      );
      expect(step.history, hasLength(1));
      expect(step.history.first.title, '新标题');
      expect(step.index, 0);
    });

    test('后退/前进命中相邻记录时只移动指针', () {
      final history = [
        _e('https://a.com'),
        _e('https://b.com'),
        _e('https://c.com'),
      ];
      final back = _record(history, 2, 'https://b.com');
      expect(back.index, 1);
      expect(back.history, hasLength(3));

      final forward = _record(history, 1, 'https://c.com');
      expect(forward.index, 2);
      expect(forward.history, hasLength(3));
    });

    test('重定向链在同一次加载里合并成一条', () {
      final first = _record(
        [_e('https://a.com')],
        0,
        'https://t.dev/',
        loading: true,
      );
      expect(
          first.history.map((e) => e.url), ['https://a.com', 'https://t.dev/']);
      expect(first.entryInLoad, isTrue);

      final redirected = _record(
        first.history,
        first.index,
        'https://t.dev/en/',
        loading: true,
        entryInLoad: first.entryInLoad,
      );
      expect(redirected.history.map((e) => e.url), [
        'https://a.com',
        'https://t.dev/en/',
      ]);
      expect(redirected.index, 1);
    });

    test('新导航会截断前进记录', () {
      final history = [
        _e('https://a.com'),
        _e('https://b.com'),
        _e('https://c.com'),
      ];
      final step = _record(history, 1, 'https://d.com');
      expect(step.history.map((e) => e.url), [
        'https://a.com',
        'https://b.com',
        'https://d.com',
      ]);
      expect(step.index, 2);
    });

    test('超过上限时丢最旧的，索引跟着平移', () {
      final history = [for (var i = 0; i < 5; i++) _e('https://p$i.com')];
      final step = _record(
        history,
        4,
        'https://new.com',
        maxEntries: 5,
      );
      expect(step.history, hasLength(5));
      expect(step.history.first.url, 'https://p1.com');
      expect(step.history.last.url, 'https://new.com');
      expect(step.index, 4);
    });
  });

  group('alignRestoredHistory', () {
    test('当前地址在记录里时沿用索引', () {
      final aligned = alignRestoredHistory(
        restored: [_e('https://a.com'), _e('https://b.com')],
        index: 1,
        currentUrl: 'https://b.com/',
        title: 'B',
      );
      expect(aligned.index, 1);
      expect(aligned.history, hasLength(2));
    });

    test('当前地址不在记录里时补一条并指向它', () {
      final aligned = alignRestoredHistory(
        restored: [_e('https://a.com')],
        index: 0,
        currentUrl: 'https://c.com',
        title: 'C',
      );
      expect(aligned.history.map((e) => e.url),
          ['https://a.com', 'https://c.com']);
      expect(aligned.index, 1);
    });

    test('没有记录但有当前地址时建一条', () {
      final aligned = alignRestoredHistory(
        restored: const [],
        index: 0,
        currentUrl: 'https://a.com',
        title: 'A',
      );
      expect(aligned.history, hasLength(1));
      expect(aligned.index, 0);
    });

    test('主页（没有地址）不建记录', () {
      final aligned = alignRestoredHistory(
        restored: const [],
        index: 3,
        currentUrl: null,
        title: '主页',
      );
      expect(aligned.history, isEmpty);
      expect(aligned.index, 0);
    });
  });

  group('nativeHistorySteps', () {
    const urls = [
      'https://a.com/',
      'https://a.com/redirect', // 原生栈里的中间页（记录里已合并掉）
      'https://a.com/x',
      'https://b.com/',
    ];

    test('相邻页直接 -1 / +1', () {
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 2,
          delta: -1,
          targetUrl: 'https://a.com/redirect',
        ),
        -1,
      );
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 1,
          delta: 1,
          targetUrl: 'https://a.com/x',
        ),
        1,
      );
    });

    test('跳过重定向页：目标在两步之外', () {
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 2,
          delta: -1,
          targetUrl: 'https://a.com',
        ),
        -2,
      );
    });

    test('末尾斜杠不影响匹配，但 hash 路由要精确匹配', () {
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 1,
          delta: 1,
          targetUrl: 'https://a.com/x/',
        ),
        1,
      );
      expect(
        nativeHistorySteps(
          urls: const [
            'https://a.com/p#/a',
            'https://a.com/p#/b',
          ],
          currentIndex: 1,
          delta: -1,
          targetUrl: 'https://a.com/p#/a',
        ),
        -1,
      );
    });

    test('找不到 / 越界 / 超过跳过上限返回 null', () {
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 3,
          delta: -1,
          targetUrl: 'https://nope.com',
        ),
        isNull,
      );
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 0,
          delta: -1,
          targetUrl: 'https://a.com',
        ),
        isNull,
      );
      expect(
        nativeHistorySteps(
          urls: urls,
          currentIndex: 3,
          delta: -1,
          targetUrl: 'https://a.com',
          maxSkip: 2,
        ),
        isNull,
      );
    });
  });

  group('isInPageHistoryStep', () {
    test('同文档的 hash 路由算页内路由', () {
      const urls = [
        'https://a.com/istore/#/application',
        'https://a.com/istore/#/aboutApplication',
      ];
      expect(
        isInPageHistoryStep(
          urls: urls,
          currentIndex: 1,
          delta: -1,
          currentUrl: 'https://a.com/istore/#/aboutApplication',
        ),
        isTrue,
      );
      expect(
        isInPageHistoryStep(
          urls: urls,
          currentIndex: 0,
          delta: 1,
          currentUrl: 'https://a.com/istore/#/application',
        ),
        isTrue,
      );
    });

    test('真正的换页不算页内路由', () {
      const urls = ['https://a.com/list', 'https://a.com/detail'];
      expect(
        isInPageHistoryStep(
          urls: urls,
          currentIndex: 1,
          delta: -1,
          currentUrl: 'https://a.com/detail',
        ),
        isFalse,
      );
      expect(
        isInPageHistoryStep(
          urls: urls,
          currentIndex: 0,
          delta: -1,
          currentUrl: 'https://a.com/list',
        ),
        isFalse,
      );
    });
  });

  group('SPA 路由：push / replace', () {
    test('pushState：history.length +1 时新增一条', () {
      final step = applyHistoryNavigation(
        history: [_e('https://a.com/app'), _e('https://a.com/app/1')],
        index: 1,
        url: 'https://a.com/app/2',
        title: 'T2',
        loading: false,
        entryInLoad: false,
        lengthDelta: 1,
      );
      expect(step.history.map((e) => e.url),
          ['https://a.com/app', 'https://a.com/app/1', 'https://a.com/app/2']);
      expect(step.index, 2);
    });

    test('replaceState：length 不变时改写当前一条', () {
      final step = applyHistoryNavigation(
        history: [_e('https://a.com/app'), _e('https://a.com/app/1')],
        index: 1,
        url: 'https://a.com/app/1?from=push',
        title: 'T1',
        loading: false,
        entryInLoad: false,
        lengthDelta: 0,
      );
      expect(step.history, hasLength(2));
      expect(step.history.last.url, 'https://a.com/app/1?from=push');
      expect(step.index, 1);
    });

    test('hash 路由 push：不忽略 hash，会新增一条', () {
      final step = applyHistoryNavigation(
        history: [_e('https://a.com/istore/#/list')],
        index: 0,
        url: 'https://a.com/istore/#/detail',
        title: 'Detail',
        loading: false,
        entryInLoad: false,
        lengthDelta: 1,
      );
      expect(step.history, hasLength(2));
      expect(step.history.last.url, 'https://a.com/istore/#/detail');
      expect(step.index, 1);
    });

    test('hash 路由 replace：只改写当前一条', () {
      final step = applyHistoryNavigation(
        history: [_e('https://a.com/istore/#/list')],
        index: 0,
        url: 'https://a.com/istore/#/list?tab=1',
        title: 'List',
        loading: false,
        entryInLoad: false,
        lengthDelta: 0,
      );
      expect(step.history, hasLength(1));
      expect(step.history.single.url, 'https://a.com/istore/#/list?tab=1');
    });

    test('长度未知时保持旧行为（追加）', () {
      final step = applyHistoryNavigation(
        history: [_e('https://a.com/app')],
        index: 0,
        url: 'https://a.com/app/2',
        title: 'T2',
        loading: false,
        entryInLoad: false,
      );
      expect(step.history, hasLength(2));
    });
  });

  group('BrowserTabHistoryController', () {
    test('restore 对齐当前地址，recordNavigation 维护指针与标题', () {
      final controller = BrowserTabHistoryController();
      controller.restore(
        restored: [_e('https://a.com', 'A')],
        index: 0,
        currentUrl: 'https://b.com',
        title: 'B',
      );
      expect(controller.history.map((e) => e.url), [
        'https://a.com',
        'https://b.com',
      ]);
      expect(controller.index, 1);

      final changed = controller.recordNavigation(
        url: 'https://b.com/2',
        title: 'B2',
        loading: false,
      );
      expect(changed, isTrue);
      expect(controller.history.last.url, 'https://b.com/2');
      expect(controller.index, 2);

      expect(controller.updateCurrentTitle('B2 new'), isTrue);
      expect(controller.updateCurrentTitle('B2 new'), isFalse);
      expect(controller.updateCurrentTitle('   '), isFalse);
      expect(controller.history.last.title, 'B2 new');
    });

    test('重定向链在同一轮加载内合并，clearEntryInLoad 后重新追加', () {
      final controller = BrowserTabHistoryController();
      controller.restore(
        restored: [_e('https://a.com')],
        index: 0,
        currentUrl: 'https://a.com',
        title: 'A',
      );

      controller.recordNavigation(
        url: 'https://t.dev/start',
        title: 'T',
        loading: true,
      );
      controller.recordNavigation(
        url: 'https://t.dev/end',
        title: 'T',
        loading: true,
      );
      expect(controller.history.map((e) => e.url), [
        'https://a.com',
        'https://t.dev/end',
      ]);

      controller.clearEntryInLoad();
      controller.recordNavigation(
        url: 'https://t.dev/next',
        title: 'N',
        loading: false,
      );
      expect(controller.history.map((e) => e.url), [
        'https://a.com',
        'https://t.dev/end',
        'https://t.dev/next',
      ]);
      expect(controller.index, 2);
    });

    test('原生 history.length 变化量区分 push / replace', () {
      final controller = BrowserTabHistoryController();
      controller.restore(
        restored: [_e('https://a.com')],
        index: 0,
        currentUrl: 'https://a.com',
        title: 'A',
      );
      expect(controller.updateNativeHistoryLength(3), isNull);
      expect(controller.updateNativeHistoryLength(4), 1);
      expect(controller.updateNativeHistoryLength(2), isNull);
      expect(controller.updateNativeHistoryLength(null), isNull);
      expect(controller.updateNativeHistoryLength(5), 3);

      final step = controller.recordNavigation(
        url: 'https://a.com/replaced',
        title: 'A',
        loading: false,
        lengthDelta: 0,
      );
      expect(step, isTrue);
      expect(controller.history, hasLength(1));
      expect(controller.history.single.url, 'https://a.com/replaced');
    });

    test('jumpTo 忽略越界目标', () {
      final controller = BrowserTabHistoryController();
      controller.restore(
        restored: [_e('https://a.com'), _e('https://b.com')],
        index: 0,
        currentUrl: 'https://a.com',
        title: 'A',
      );
      controller.jumpTo(1);
      expect(controller.index, 1);
      controller.jumpTo(5);
      expect(controller.index, 1);
      controller.jumpTo(-1);
      expect(controller.index, 1);
    });
  });
}
