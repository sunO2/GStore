import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/page/detail/readme_blocks.dart';
import 'package:gstore/page/detail/readme_preparation_cache.dart';
import 'package:gstore/page/detail/readme_view.dart';
import 'package:gstore/page/detail/widgets.dart';

/// 详情页长文 Markdown 性能回归测试。
///
/// 不依赖 wall-clock 时间阈值，而是通过：
/// - 首屏 [ReadmeChunkView] 数量远小于总 chunk 数（块级懒构建）；
/// - 滚动后出现新的 chunk 且 [debugReadmeChunkBuildCount] 增长（增量构建）；
/// - raw 不变时 parent rebuild 不增加预处理调用次数（缓存复用）；
/// - 短 README 同步快路径首帧可见、无 loading 占位、默认非 SelectableText。
void main() {
  setUp(() {
    ReadmePreparationCache.instance.clearForTest();
    resetReadmeDebugCounters();
  });

  tearDown(() {
    ReadmePreparationCache.instance.clearForTest();
    resetReadmeDebugCounters();
  });

  testWidgets('长文 README 首屏仅构建少量 chunk，滚动后增量构建', (tester) async {
    final longReadme = _buildLongReadme();
    expect(
      longReadme.length,
      greaterThan(ReadmePreparationCache.shortReadmeSyncThreshold),
    );
    expect(longReadme.length, greaterThan(80 * 1024));

    final totalChunks = prepareReadmeDocument(longReadme).chunks.length;
    expect(totalChunks, greaterThan(20));

    final info = _FakeDetailInfo(longReadme);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _ReadmeSliverHost(
            info: info,
            scrollController: scrollController,
          ),
        ),
      ),
    );

    // 长文走 compute isolate 预处理：轮询真实异步 + 刷新帧直到首屏 chunk 出现。
    await _pumpUntilChunksVisible(tester);
    // 让可能的 AppLoading 占位帧彻底退出（不使用 pumpAndSettle，避免无限动画）。
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(AppLoading), findsNothing);

    final initialChunkWidgets =
        find.byType(ReadmeChunkView).evaluate().length;
    final initialBuildCount = debugReadmeChunkBuildCount;
    final initialChunkTexts = _visibleChunkTexts();

    expect(initialChunkWidgets, greaterThan(0));
    expect(initialChunkWidgets, lessThan(totalChunks));
    expect(initialChunkWidgets, lessThanOrEqualTo(12),
        reason: '600 高视口下首屏只应构建少量 chunk，而不是全部 $totalChunks 个');
    expect(initialBuildCount, greaterThan(0));
    expect(initialBuildCount, lessThan(totalChunks));
    expect(find.textContaining('段落 0：'), findsOneWidget);

    // 滚动到中段：SliverList 只应在需要时构建新的 chunk。
    expect(scrollController.hasClients, isTrue);
    final maxScrollExtent = scrollController.position.maxScrollExtent;
    expect(maxScrollExtent, greaterThan(0));

    scrollController.jumpTo(maxScrollExtent * 0.5);
    await tester.pump();
    await tester.pump();

    final afterChunkTexts = _visibleChunkTexts();
    final newlyBuiltChunks = afterChunkTexts.difference(initialChunkTexts);
    expect(newlyBuiltChunks, isNotEmpty,
        reason: '滚动到长文中段后应出现新的 ReadmeChunkView 内容');
    expect(debugReadmeChunkBuildCount, greaterThan(initialBuildCount));
    expect(tester.takeException(), isNull);
  });

  testWidgets('长文 README 在 raw 不变的 parent rebuild 下不重复 prepare', (tester) async {
    final longReadme = _buildLongReadme(paragraphs: 700);
    expect(
      longReadme.length,
      greaterThan(ReadmePreparationCache.shortReadmeSyncThreshold),
    );

    final info = _FakeDetailInfo(longReadme);
    final hostKey = GlobalKey<_ReadmeSliverHostState>();
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _ReadmeSliverHost(
            key: hostKey,
            info: info,
            scrollController: scrollController,
          ),
        ),
      ),
    );

    await _pumpUntilChunksVisible(tester);
    await tester.pump(const Duration(milliseconds: 100));

    final prepareCountAfterLoad =
        ReadmePreparationCache.instance.debugPrepareCallCount;
    expect(prepareCountAfterLoad, 1,
        reason: '同一 raw 长文应只触发一次预处理（单飞/缓存）');
    final chunksBeforeRebuild = _visibleChunkTexts();
    final rebuildsBefore = hostKey.currentState!.debugRebuildCount;

    // 模拟下载进度等 parent rebuild：raw 不变，连续 setState 数帧。
    for (var i = 0; i < 3; i++) {
      hostKey.currentState!.triggerRebuild();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(hostKey.currentState!.debugRebuildCount, rebuildsBefore + 3);
    expect(
      ReadmePreparationCache.instance.debugPrepareCallCount,
      prepareCountAfterLoad,
      reason: 'raw 不变的 parent rebuild 不应重新触发 README 预处理',
    );
    expect(_visibleChunkTexts(), chunksBeforeRebuild);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短 README 同步快路径首帧直接渲染，无 loading 占位且默认非 SelectableText',
      (tester) async {
    const shortReadme = '# 短标题\n\n这是短文本内容，用于验证同步快路径直接渲染且不出现占位闪烁。';
    expect(shortReadme.length, lessThan(1024));

    final info = _FakeDetailInfo(shortReadme);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: _ReadmeSliverHost(
            info: info,
            scrollController: scrollController,
          ),
        ),
      ),
    );

    // 短文本不走 isolate / 占位：首次 pump 即应看到真实 chunk 内容。
    expect(find.byType(AppLoading), findsNothing);
    expect(find.byType(ReadmeChunkView), findsWidgets);
    expect(find.text('短标题'), findsOneWidget);
    expect(find.textContaining('短文本内容'), findsOneWidget);
    // 默认关闭可选中：不产生 MarkdownBody 的逐段 SelectableText。
    expect(find.byType(SelectableText), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

/// 合成超长 README：数百~上千个唯一段落 + 标题/列表/小代码块，
/// 总长度远超短文本快路径阈值（> 80KB），确保走异步 prepare + 分块懒构建。
String _buildLongReadme({int paragraphs = 1500}) {
  final buffer = StringBuffer('# 超长 README 性能回归测试\n\n');

  for (var i = 0; i < paragraphs; i++) {
    if (i > 0 && i % 100 == 0) {
      buffer.writeln('## 章节 ${i ~/ 100}\n');
    }
    if (i > 0 && i % 75 == 0) {
      buffer.writeln('- 列表项 A$i：用于验证列表块不会被错误切分的示例条目\n'
          '- 列表项 B$i：继续补充一些说明文字以增加块大小\n');
    }
    buffer.writeln(
      '段落 $i：这是第 $i 个唯一段落，用于验证长文 README 的分块懒构建、'
      '滚动增量渲染、默认不可选中与预处理缓存复用行为，确保性能回归稳定。',
    );
    buffer.writeln();
    if (i > 0 && i % 400 == 0) {
      buffer.writeln('```dart\nfinal value$i = $i;\n```\n');
    }
  }

  return buffer.toString();
}

/// 轮询真实异步（等待 compute isolate 返回）并刷新帧，直到 README chunk 出现。
Future<void> _pumpUntilChunksVisible(WidgetTester tester) async {
  for (var i = 0; i < 250; i++) {
    if (find.byType(ReadmeChunkView).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('长文 README 在超时前未渲染出 ReadmeChunkView（compute isolate 未返回？）');
}

/// 当前树内所有 [ReadmeChunkView] 的原文集合，用于判断滚动/重建后的内容变化。
Set<String> _visibleChunkTexts() {
  return find
      .byType(ReadmeChunkView)
      .evaluate()
      .map((element) => (element.widget as ReadmeChunkView).text)
      .toSet();
}

/// 承载 [ReadmeSliverSection] 的 host：可触发 parent rebuild（raw 不变）。
class _ReadmeSliverHost extends StatefulWidget {
  const _ReadmeSliverHost({
    super.key,
    required this.info,
    required this.scrollController,
  });

  final IDetailInfo info;
  final ScrollController scrollController;

  @override
  State<_ReadmeSliverHost> createState() => _ReadmeSliverHostState();
}

class _ReadmeSliverHostState extends State<_ReadmeSliverHost> {
  int debugRebuildCount = 0;

  void triggerRebuild() {
    setState(() {
      debugRebuildCount++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      controller: widget.scrollController,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: ReadmeSliverSection(info: widget.info),
        ),
      ],
    );
  }
}

/// 最小假 [IDetailInfo]：仅提供 README 渲染所需字段（无截图/下载/额外标签）。
class _FakeDetailInfo implements IDetailInfo {
  _FakeDetailInfo(this.readmeValue);

  final String? readmeValue;

  @override
  List<AppLabel> get labels => const [];
  @override
  String get packageName => 'com.example.app';
  @override
  String get appName => '测试应用';
  @override
  String get icon => '';
  @override
  String get description => '';
  @override
  String get appId => 'com.example.app';
  @override
  String get name => appName;
  @override
  bool get isValid => packageName.isNotEmpty && appName.isNotEmpty;
  @override
  String get channelId => 'vivo';
  @override
  ChannelType get channelType => ChannelType.vivo;
  @override
  String? get version => '1.0.0';
  @override
  String? get developer => null;
  @override
  String? get projectUrl => null;
  @override
  List<DownloadInfo> get downloads => const [];
  @override
  List<DetailSection> get sections => const [DetailSection.readme];
  @override
  Map<String, dynamic> get extra => {
        if (readmeValue != null) 'readme': readmeValue,
      };
  @override
  String? get readme => readmeValue;
  @override
  List<ScreenshotInfo>? get screenshots => null;
  @override
  String? get changelog => null;
  @override
  List<String>? get permissions => null;
  @override
  StatisticsInfo? get statistics => null;
  @override
  List<StatTag> buildStatTags() => const [];
}
