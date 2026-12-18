import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:gstore/page/download/view.dart';

// ---------------------------------------------------------------------------
// 测试替身：直接注入 DownloadPageState，覆盖 loading/error/batchBusy/分组重建。
// ---------------------------------------------------------------------------

class _StateTestNotifier extends DownloadManagerNotifier {
  DownloadPageState initial = const DownloadPageState();

  final List<bool> loadTasksForces = [];
  final List<DownloadFilter> filterCalls = [];
  int loadCalls = 0;
  int pauseAllCalls = 0;
  int resumeAllCalls = 0;
  int cancelQueuedCalls = 0;
  int retryFailedCalls = 0;
  int clearCompletedCalls = 0;
  int clearAllCalls = 0;

  /// loadTasks 回调：返回非 null 时写入 state（用于模拟重试/刷新成功）。
  DownloadPageState? Function(bool force)? onLoadTasks;

  void emit(DownloadPageState next) {
    state = next;
  }

  @override
  DownloadPageState build() => initial;

  @override
  Future<void> load() async {
    loadCalls++;
  }

  @override
  Future<void> loadTasks({bool force = false}) async {
    loadTasksForces.add(force);
    final next = onLoadTasks?.call(force);
    if (next != null) state = next;
  }

  @override
  void setFilter(DownloadFilter filter) {
    filterCalls.add(filter);
  }

  @override
  Future<void> pauseAll() async {
    pauseAllCalls++;
  }

  @override
  Future<void> resumeAll() async {
    resumeAllCalls++;
  }

  @override
  Future<void> cancelAllQueued() async {
    cancelQueuedCalls++;
  }

  @override
  Future<void> retryAllFailed() async {
    retryFailedCalls++;
  }

  @override
  Future<void> clearCompleted({bool deleteFile = true}) async {
    clearCompletedCalls++;
  }

  @override
  Future<void> clearAll() async {
    clearAllCalls++;
  }
}

DownloadTask _item(
  DownloadStatusEnum status, {
  required String appId,
  required int id,
  String appName = '测试应用',
  String version = '1.0.0',
  required String fileName,
  String? filePath,
  int total = 1000,
  int received = 500,
  int speedBps = 0,
  int? etaSec,
}) {
  return DownloadTask(
    id: id,
    appId: appId,
    appName: appName,
    version: version,
    fileName: fileName,
    url: 'https://example.com/$fileName',
    filePath: filePath ?? '/data/media/0/Download/$fileName',
    total: total,
    received: received,
    status: status,
    speedBps: speedBps,
    etaSec: etaSec,
    error: null,
    segments: null,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );
}

void _useTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Future<void> _pumpPage(
  WidgetTester tester,
  _StateTestNotifier notifier, {
  TextScaler? textScaler,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [downloadManagerProvider.overrideWith(() => notifier)],
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        builder: textScaler == null
            ? null
            : (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: textScaler,
                  ),
                  child: child ?? const SizedBox.shrink(),
                ),
        home: const DownloadManager(),
      ),
    ),
  );
  await tester.pump();
}

DownloadPageState _loadedState(
  List<List<DownloadTask>> groups, {
  DownloadFilter filter = DownloadFilter.all,
}) {
  return DownloadPageState(
    filter: filter,
    groups: groups,
    latestGroups: groups,
    hasLoaded: true,
  );
}

void main() {
  tearDown(() {
    DownloadGroupCard.onGroupBuildForTest = null;
  });

  testWidgets('首次加载显示 loading 骨架，不显示空态', (tester) async {
    final notifier = _StateTestNotifier()
      ..initial = const DownloadPageState(
        hasLoaded: false,
        isLoading: true,
      );

    await _pumpPage(tester, notifier);

    expect(find.byKey(const Key('download_loading_skeleton')), findsOneWidget);
    expect(find.byKey(const Key('download_error_state')), findsNothing);
    expect(find.text('暂无下载记录'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次加载失败显示错误态，重试调用 loadTasks(force: true) 并恢复列表',
      (tester) async {
    final recoveredTask = _item(
      DownloadStatusEnum.completed,
      id: 1,
      appId: 'com.example.recover',
      appName: '恢复应用',
      fileName: 'recover.apk',
    );
    final notifier = _StateTestNotifier()
      ..initial = const DownloadPageState(
        hasLoaded: false,
        errorMessage: '磁盘读取失败',
      )
      ..onLoadTasks = (force) => _loadedState([
            [recoveredTask],
          ]);

    await _pumpPage(tester, notifier);

    expect(find.byKey(const Key('download_error_state')), findsOneWidget);
    expect(find.text('加载下载任务失败'), findsOneWidget);
    expect(find.text('磁盘读取失败'), findsOneWidget);
    expect(find.byKey(const Key('download_retry_button')), findsOneWidget);

    await tester.tap(find.byKey(const Key('download_retry_button')));
    await tester.pump();

    expect(notifier.loadTasksForces, [true]);
    expect(find.byKey(const Key('download_error_state')), findsNothing);
    expect(find.text('恢复应用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已加载后刷新不闪烁 loading；RefreshIndicator 调用 loadTasks(force: true)',
      (tester) async {
    _useTallView(tester);
    final task = _item(
      DownloadStatusEnum.downloading,
      id: 1,
      appId: 'com.example.refresh',
      appName: '刷新应用',
      fileName: 'refresh.apk',
      speedBps: 1024,
    );
    final notifier = _StateTestNotifier()
      ..initial = DownloadPageState(
        groups: [
          [task],
        ],
        latestGroups: [
          [task],
        ],
        hasLoaded: true,
        isLoading: true,
      );

    await _pumpPage(tester, notifier);

    // 已加载后即使处于刷新 loading，也保留旧列表且不显示首屏骨架。
    expect(find.byKey(const Key('download_loading_skeleton')), findsNothing);
    expect(find.text('刷新应用'), findsOneWidget);

    final refreshFinder = find.byType(RefreshIndicator);
    expect(refreshFinder, findsOneWidget);
    final scrollView = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    expect(scrollView.physics, isA<AlwaysScrollableScrollPhysics>());

    final refresh = tester.widget<RefreshIndicator>(refreshFinder);
    await refresh.onRefresh();
    await tester.pump();

    expect(notifier.loadTasksForces, [true]);
    expect(find.text('刷新应用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batchBusy 时菜单项禁用且英雄卡操作被 guard', (tester) async {
    _useTallView(tester);
    final downloading = _item(
      DownloadStatusEnum.downloading,
      id: 1,
      appId: 'com.example.busy',
      appName: '忙碌应用',
      fileName: 'busy.apk',
      speedBps: 1024,
    );
    final queued = _item(
      DownloadStatusEnum.queued,
      id: 2,
      appId: 'com.example.queued',
      appName: '排队应用',
      fileName: 'queued.apk',
    );
    final failed = _item(
      DownloadStatusEnum.failed,
      id: 3,
      appId: 'com.example.failed',
      appName: '失败应用',
      fileName: 'failed.apk',
    );
    final groups = [
      [downloading],
      [queued],
      [failed],
    ];
    final busyState = DownloadPageState(
      groups: groups,
      latestGroups: groups,
      hasLoaded: true,
      batchBusy: true,
    );
    final notifier = _StateTestNotifier()..initial = busyState;

    await _pumpPage(tester, notifier);

    // 英雄卡按钮回调内部 guard：busy 时不触发 pauseAll。
    await tester.tap(find.byTooltip('暂停全部'));
    await tester.pump();
    expect(notifier.pauseAllCalls, 0);

    // 打开更多菜单：所有菜单项 disabled。
    await tester.tap(find.byKey(const Key('download_more_menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    const expectedLabels = [
      '暂停全部',
      '取消排队',
      '重试失败',
      '清理已完成',
      '清空全部',
    ];
    for (final label in expectedLabels) {
      final itemFinder = find.ancestor(
        of: find.text(label),
        matching: find.byType(PopupMenuItem<String>),
      );
      expect(itemFinder, findsOneWidget, reason: '菜单项 $label 应存在');
      expect(
        tester.widget<PopupMenuItem<String>>(itemFinder).enabled,
        isFalse,
        reason: 'batchBusy 时菜单项 $label 应禁用',
      );
    }

    // 关闭菜单后恢复 busy=false，英雄卡操作恢复可用。
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    notifier.emit(
      DownloadPageState(
        groups: groups,
        latestGroups: groups,
        hasLoaded: true,
        batchBusy: false,
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('暂停全部'));
    await tester.pump();
    expect(notifier.pauseAllCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选标签显示「进行中」并使用 effectiveFilterCounts；重复选当前筛选项不动作',
      (tester) async {
    _useTallView(tester);
    final groups = [
      [
        _item(DownloadStatusEnum.downloading,
            id: 1, appId: 'com.example.a', fileName: 'a.apk'),
      ],
      [
        _item(DownloadStatusEnum.paused,
            id: 2, appId: 'com.example.b', fileName: 'b.apk'),
      ],
      [
        _item(DownloadStatusEnum.completed,
            id: 3, appId: 'com.example.c', fileName: 'c.apk'),
      ],
      [
        _item(DownloadStatusEnum.failed,
            id: 4, appId: 'com.example.d', fileName: 'd.apk'),
      ],
    ];
    final notifier = _StateTestNotifier()..initial = _loadedState(groups);

    await _pumpPage(tester, notifier);

    expect(find.widgetWithText(FilterChip, '进行中'), findsOneWidget);
    expect(find.widgetWithText(FilterChip, '下载中'), findsNothing);

    Finder countInChip(String filterName, String count) => find.descendant(
          of: find.byKey(ValueKey('download_filter_$filterName')),
          matching: find.text(count),
        );

    expect(countInChip('all', '4'), findsOneWidget);
    // 进行中包含 downloading + paused
    expect(countInChip('downloading', '2'), findsOneWidget);
    expect(countInChip('completed', '1'), findsOneWidget);
    expect(countInChip('failed', '1'), findsOneWidget);

    // 点击当前筛选（全部）不应调用 setFilter。
    await tester.tap(find.byKey(const ValueKey('download_filter_all')));
    await tester.pump();
    expect(notifier.filterCalls, isEmpty);

    // 点击其它筛选正常调用。
    await tester.tap(find.byKey(const ValueKey('download_filter_failed')));
    await tester.pump();
    expect(notifier.filterCalls, [DownloadFilter.failed]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空 appId 任务不合并；组头标题回退文件名且空版本不拼多余分隔符',
      (tester) async {
    _useTallView(tester);
    final alpha = _item(
      DownloadStatusEnum.completed,
      id: 1,
      appId: '',
      appName: '',
      version: '',
      fileName: 'alpha.apk',
    );
    final beta = _item(
      DownloadStatusEnum.completed,
      id: 2,
      appId: '',
      appName: '',
      version: '',
      fileName: 'beta.apk',
    );
    final keyAlpha = downloadGroupKey(alpha);
    final keyBeta = downloadGroupKey(beta);
    expect(keyAlpha, isNot(equals(keyBeta)));

    final notifier = _StateTestNotifier()
      ..initial = _loadedState([
        [alpha],
        [beta],
      ]);

    await _pumpPage(tester, notifier);

    expect(find.byType(DownloadGroupCard), findsNWidgets(2));
    expect(find.byKey(ValueKey(keyAlpha)), findsOneWidget);
    expect(find.byKey(ValueKey(keyBeta)), findsOneWidget);
    // 标题回退文件名
    expect(find.text('alpha.apk'), findsOneWidget);
    expect(find.text('beta.apk'), findsOneWidget);
    // 空版本不出现 ` · 共 N 个文件` 之外的多余分隔
    expect(find.textContaining(' · 共'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分组卡片稳定 key、多文件组展开/收起，仅多文件组使用 AnimatedSize',
      (tester) async {
    _useTallView(tester);
    final single = _item(
      DownloadStatusEnum.downloading,
      id: 1,
      appId: 'com.example.single',
      appName: '单文件应用',
      fileName: 'single.apk',
    );
    final multiItems = [
      _item(DownloadStatusEnum.downloading,
          id: 10,
          appId: 'com.example.multi',
          appName: '多文件应用',
          fileName: 'm1.apk',
          total: 1000,
          received: 500,
          speedBps: 1048576),
      _item(DownloadStatusEnum.paused,
          id: 11,
          appId: 'com.example.multi',
          appName: '多文件应用',
          fileName: 'm2.apk'),
      _item(DownloadStatusEnum.paused,
          id: 12,
          appId: 'com.example.multi',
          appName: '多文件应用',
          fileName: 'm3.apk',
          received: 0),
    ];
    final singleKey = downloadGroupKey(single);
    final multiKey = downloadGroupKey(multiItems.first);

    final notifier = _StateTestNotifier()
      ..initial = _loadedState([
        [single],
        multiItems,
      ]);

    await _pumpPage(tester, notifier);

    final singleCard = find.byKey(ValueKey(singleKey));
    final multiCard = find.byKey(ValueKey(multiKey));
    expect(singleCard, findsOneWidget);
    expect(multiCard, findsOneWidget);
    expect(
      find.descendant(of: singleCard, matching: find.byType(AnimatedSize)),
      findsNothing,
    );
    expect(
      find.descendant(of: multiCard, matching: find.byType(AnimatedSize)),
      findsOneWidget,
    );

    // 多文件组默认收起，点击组头展开显示文件行。
    expect(find.text('m1.apk'), findsNothing);
    await tester.tap(find.text('1.0.0 · 共 3 个文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('m1.apk'), findsOneWidget);
    expect(find.text('m2.apk'), findsOneWidget);
    expect(find.text('m3.apk'), findsOneWidget);

    // 再点收起。
    await tester.tap(find.text('1.0.0 · 共 3 个文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('m1.apk'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多文件组等待态文案更精确：全暂停/全取消/混合', (tester) async {
    _useTallView(tester);
    List<DownloadTask> makeGroup(String appId, List<DownloadStatusEnum> states,
        String appName) {
      return [
        for (var i = 0; i < states.length; i++)
          _item(
            states[i],
            id: appId.hashCode + i,
            appId: appId,
            appName: appName,
            fileName: '$appId-$i.apk',
          ),
      ];
    }

    final pausedGroup = makeGroup(
      'com.example.paused',
      [DownloadStatusEnum.paused, DownloadStatusEnum.paused],
      '全暂停组',
    );
    final cancelledGroup = makeGroup(
      'com.example.cancelled',
      [DownloadStatusEnum.cancelled, DownloadStatusEnum.cancelled],
      '全取消组',
    );
    final mixedGroup = makeGroup(
      'com.example.mixed',
      [DownloadStatusEnum.paused, DownloadStatusEnum.cancelled],
      '混合等待组',
    );

    final notifier = _StateTestNotifier()
      ..initial = _loadedState([
        pausedGroup,
        cancelledGroup,
        mixedGroup,
      ]);

    await _pumpPage(tester, notifier);

    expect(
      find.descendant(
        of: find.byKey(ValueKey(downloadGroupKey(pausedGroup.first))),
        matching: find.text('已暂停'),
      ),
      findsNWidgets(2),
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey(downloadGroupKey(cancelledGroup.first))),
        matching: find.text('已取消'),
      ),
      findsNWidgets(2),
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey(downloadGroupKey(mixedGroup.first))),
        matching: find.text('等待中'),
      ),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('任务进度变化只重建所属分组卡片，不重建其它组与外壳', (tester) async {
    _useTallView(tester);
    final taskA = _item(
      DownloadStatusEnum.downloading,
      id: 1,
      appId: 'com.example.groupA',
      appName: '组A',
      fileName: 'a.apk',
      received: 100,
      total: 1000,
      speedBps: 100,
    );
    final taskB = _item(
      DownloadStatusEnum.downloading,
      id: 2,
      appId: 'com.example.groupB',
      appName: '组B',
      fileName: 'b.apk',
      received: 100,
      total: 1000,
      speedBps: 200,
    );
    final keyA = downloadGroupKey(taskA);
    final keyB = downloadGroupKey(taskB);
    final listA = [taskA];
    final listB = [taskB];
    final groups = [listA, listB];
    final orderedKeys = [keyA, keyB];
    final filterCounts = computeFilterCounts(groups);
    final summaryA = summarizeGroup(listA, const {});
    final summaryB = summarizeGroup(listB, const {});
    final overview = summarizeOverview(groups);

    final notifier = _StateTestNotifier()
      ..initial = DownloadPageState(
        groups: groups,
        latestGroups: groups,
        missingFileIds: const {},
        appInfoCache: const {},
        hasLoaded: true,
        orderedGroupKeys: orderedKeys,
        groupsByKey: {keyA: listA, keyB: listB},
        overviewCache: overview,
        filterCountsCache: filterCounts,
        groupSummariesCache: {keyA: summaryA, keyB: summaryB},
      );

    final builds = <String, int>{};
    DownloadGroupCard.onGroupBuildForTest = (key) {
      builds[key] = (builds[key] ?? 0) + 1;
    };

    await _pumpPage(tester, notifier);
    expect(find.text('组A'), findsOneWidget);
    expect(find.text('组B'), findsOneWidget);
    builds.clear();

    // 仅更新组 A 的任务进度；组 B 列表/摘要、分组顺序、筛选计数保持同引用。
    final taskA2 = _item(
      DownloadStatusEnum.downloading,
      id: 1,
      appId: 'com.example.groupA',
      appName: '组A',
      fileName: 'a.apk',
      received: 500,
      total: 1000,
      speedBps: 300,
    );
    final listA2 = [taskA2];
    final summaryA2 = summarizeGroup(listA2, const {});
    final groups2 = [listA2, listB];
    notifier.emit(
      DownloadPageState(
        groups: groups2,
        latestGroups: groups2,
        missingFileIds: notifier.state.missingFileIds,
        appInfoCache: notifier.state.appInfoCache,
        hasLoaded: true,
        orderedGroupKeys: orderedKeys, // 同一 List 引用
        groupsByKey: {keyA: listA2, keyB: listB},
        overviewCache: summarizeOverview(groups2),
        filterCountsCache: filterCounts, // 同一 Map 引用
        groupSummariesCache: {keyA: summaryA2, keyB: summaryB},
      ),
    );
    await tester.pump();

    expect(builds[keyA] ?? 0, greaterThan(0),
        reason: '变化的组 A 卡片应重建');
    expect(builds[keyB] ?? 0, 0,
        reason: '未变化的组 B 卡片不应重建（也说明整页外壳未重建）');
    expect(find.text('组A'), findsOneWidget);
    expect(find.text('组B'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets('${width.toInt()}dp 窄屏 + 2x 大字体：英雄卡/筛选/分组不溢出',
        (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final downloading = _item(
        DownloadStatusEnum.downloading,
        id: 1,
        appId: 'com.example.large',
        appName: '很长的应用名称用于窄屏大字体测试',
        fileName: 'very-long-file-name-for-narrow-large-font.apk',
        speedBps: 1024 * 1024,
        etaSec: 60,
      );
      final multi = [
        _item(DownloadStatusEnum.paused,
            id: 10,
            appId: 'com.example.multilarge',
            appName: '多文件窄屏测试',
            fileName: 'one.apk'),
        _item(DownloadStatusEnum.cancelled,
            id: 11,
            appId: 'com.example.multilarge',
            appName: '多文件窄屏测试',
            fileName: 'two.apk'),
      ];
      final failedGroup = [
        _item(DownloadStatusEnum.completed,
            id: 20,
            appId: 'com.example.failedlarge',
            appName: '失败重试窄屏测试',
            fileName: 'ok.apk'),
        _item(DownloadStatusEnum.failed,
            id: 21,
            appId: 'com.example.failedlarge',
            appName: '失败重试窄屏测试',
            fileName: 'bad.apk'),
      ];
      final notifier = _StateTestNotifier()
        ..initial = _loadedState([
          [downloading],
          multi,
          failedGroup,
        ]);

      await _pumpPage(
        tester,
        notifier,
        textScaler: const TextScaler.linear(2.0),
      );

      expect(find.text('实时吞吐'), findsOneWidget);
      // 横向筛选列表按需构建，窄屏大字体下可见 chip 会少于 4 个。
      expect(find.byType(FilterChip), findsWidgets);
      expect(find.text('很长的应用名称用于窄屏大字体测试'), findsOneWidget);
      expect(find.text('多文件窄屏测试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
