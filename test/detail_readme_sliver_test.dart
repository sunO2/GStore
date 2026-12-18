import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/aggregate_service_adapter.dart';
import 'package:gstore/core/channel/ChannelManager.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/page/detail/logic.dart';
import 'package:gstore/page/detail/readme_blocks.dart';
import 'package:gstore/page/detail/readme_preparation_cache.dart';
import 'package:gstore/page/detail/view.dart';
import 'package:gstore/page/detail/widgets.dart';

/// 详情页 README 接入块级 sliver 渲染的回归测试。
///
/// 覆盖：
/// 1. 独立 `ReadmeSliverSection` 可放进 `CustomScrollView.slivers`，渲染标题/正文；
/// 2. loading 占位 → 正文切换；
/// 3. 长 README 仅构建首屏少量 chunk，滚动后增量构建；
/// 4. 详情页中 README 仍固定在 downloads 之后。
class _FakeReadmeDetail implements IDetailInfo {
  @override
  List<AppLabel> get labels => const [];
  List<DetailSection> sectionsValue = const [];
  List<DownloadInfo> downloadsValue = const [];
  Map<String, dynamic> extraValue = const {};
  String? readmeValue;
  List<ScreenshotInfo>? screenshotsValue;

  @override
  String get packageName => 'com.example.app';
  @override
  String get appName => '测试应用';
  @override
  String get icon => '';
  @override
  String get description => '';
  @override
  String get appId => 'owner/repo';
  @override
  String get name => appName;
  @override
  bool get isValid => packageName.isNotEmpty && appName.isNotEmpty;
  @override
  String get channelId => 'github';
  @override
  ChannelType get channelType => ChannelType.github;
  @override
  String? get version => '1.0.0';
  @override
  String? get developer => 'owner';
  @override
  String? get projectUrl => 'https://github.com/owner/repo';
  @override
  List<DownloadInfo> get downloads => downloadsValue;
  @override
  List<DetailSection> get sections => sectionsValue;
  @override
  Map<String, dynamic> get extra => extraValue;
  @override
  String? get readme => readmeValue;
  @override
  List<ScreenshotInfo>? get screenshots => screenshotsValue;
  @override
  String? get changelog => null;
  @override
  List<String>? get permissions => null;
  @override
  StatisticsInfo? get statistics => null;
  @override
  List<StatTag> buildStatTags() => const [];
}

/// 生成多块 Markdown，保持总长度低于短文本同步阈值（16KB），避免测试依赖
/// isolate 调度；按块数上限切分后仍会得到多个 chunk（足以验证懒构建）。
String _longMarkdown({int sections = 100}) {
  final buffer = StringBuffer();
  for (var i = 0; i < sections; i++) {
    buffer.writeln('## 小节 $i');
    buffer.writeln();
    buffer.writeln('这是第 $i 段用于验证块级懒构建的正文内容，包含足够多的字符。');
    buffer.writeln();
  }
  return buffer.toString();
}

Widget _sliverHost(Widget sliver, {ScrollController? controller}) {
  return MaterialApp(
    home: Scaffold(
      body: CustomScrollView(
        controller: controller,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            sliver: sliver,
          ),
        ],
      ),
    ),
  );
}

Future<void> _pumpDetailPage(
  WidgetTester tester,
  _FakeReadmeDetail detail,
) async {
  // 放大视口，确保下载区块与 README 区块同时完成布局，便于比较纵向顺序。
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final logic = DetailLogic();
  addTearDown(logic.shutdown);
  logic.state.detailInfo = detail;

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        detailStateProvider.overrideWith((ref) => logic.state),
      ],
      child: const MaterialApp(home: DetailPage()),
    ),
  );
  // 页面 start（post-frame microtask）会置 '缺少参数' → 清掉使正文渲染。
  logic.state.errorMessage = '';
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() {
    ModuleManager.instance.bind<ChannelManager>(ChannelManager.instance);
    ModuleManager.instance
        .bind<IAggregateService>(AggregateServiceAdapter());
    resetReadmeDebugCounters();
    ReadmePreparationCache.instance.clearForTest();
  });

  testWidgets('ReadmeSliverSection 作为 sliver 渲染标题与正文，loading 切换正文',
      (tester) async {
    final detail = _FakeReadmeDetail()..readmeValue = 'README_LOADED_TOKEN';

    var loading = true;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                    ),
                    sliver: ReadmeSliverSection(
                      info: detail,
                      loading: loading,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    // loading 占位：保留卡片标题 + loading 指示，不渲染正文。
    expect(find.text('详细介绍'), findsOneWidget);
    expect(find.byType(AppLoading), findsOneWidget);
    expect(find.textContaining('README_LOADED_TOKEN'), findsNothing);

    loading = false;
    setHostState(() {});
    await tester.pump();
    await tester.pump();

    expect(find.text('详细介绍'), findsOneWidget);
    expect(find.textContaining('README_LOADED_TOKEN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长 README 仅构建首屏少量 chunk，滚动后增量构建', (tester) async {
    final raw = _longMarkdown();
    final expectedChunks = splitReadmeMarkdown(raw);
    expect(expectedChunks.length, greaterThanOrEqualTo(4),
        reason: '测试素材应切分为多个 chunk 以验证块级懒构建');

    final detail = _FakeReadmeDetail()..readmeValue = raw;
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _sliverHost(
        ReadmeSliverSection(info: detail),
        controller: controller,
      ),
    );
    await tester.pump();
    await tester.pump();

    // 首屏只构建少量 chunk，而不是一次构建全部。
    final initialBuilds = debugReadmeChunkBuildCount;
    expect(initialBuilds, greaterThan(0));
    expect(initialBuilds, lessThan(expectedChunks.length),
        reason: '首屏不应一次性构建全部 README chunk');
    expect(find.byType(ReadmeChunkView), findsWidgets);

    // 滚动后新 chunk 进入视口并增量构建（累计构建计数增加）。
    for (var offset = 400.0;
        offset <= 6000 && debugReadmeChunkBuildCount == initialBuilds;
        offset += 400) {
      controller.jumpTo(offset);
      await tester.pump();
    }

    expect(debugReadmeChunkBuildCount, greaterThan(initialBuilds),
        reason: '滚动后应增量构建新的 README chunk');
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页中 README 仍位于 downloads 之后且使用 ReadmeSliverSection',
      (tester) async {
    final detail = _FakeReadmeDetail()
      ..sectionsValue = const [DetailSection.developer, DetailSection.readme]
      ..extraValue = const {'developer': 'owner'}
      ..downloadsValue = [
        DownloadInfo(
          url: 'https://example.com/a.apk',
          name: 'a.apk',
          version: '1.2.0',
        ),
      ]
      ..readmeValue = '# 说明\nREADME_ORDER_TOKEN';

    await _pumpDetailPage(tester, detail);
    await tester.pump();

    expect(find.byType(DeveloperSection), findsOneWidget);
    expect(find.byType(DownloadsSection), findsOneWidget);
    expect(find.byType(ReadmeSliverSection), findsOneWidget);
    expect(find.textContaining('README_ORDER_TOKEN'), findsOneWidget);

    final developerY = tester.getTopLeft(find.byType(DeveloperSection)).dy;
    final downloadsY = tester.getTopLeft(find.byType(DownloadsSection)).dy;
    final readmeY = tester.getTopLeft(find.text('详细介绍')).dy;
    expect(developerY, lessThan(downloadsY));
    expect(downloadsY, lessThan(readmeY));
    expect(tester.takeException(), isNull);
  });
}
