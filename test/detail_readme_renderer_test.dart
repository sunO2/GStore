import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/page/detail/readme_blocks.dart';
import 'package:gstore/page/detail/readme_preparation_cache.dart';
import 'package:gstore/page/detail/readme_view.dart';
import 'package:re_editor/re_editor.dart';

/// README 渲染器（box + sliver）回归测试：
/// - 短文本同步快路径首帧直接渲染，无 loading 闪烁；
/// - 长文本 chunk 懒构建 + raw 不变 rebuild 不重复 prepare；
/// - 默认非 SelectableText、选择切换、复制全文；
/// - 超大代码块延迟展开，小代码块保持 CodeEditor；
/// - sliver 卡片结构、loading/空内容切换。
class _FakeDetailInfo implements IDetailInfo {
  String? readmeValue;
  List<ScreenshotInfo>? screenshotsValue;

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

Widget _app(Widget home) {
  return MaterialApp(
    navigatorKey: appNavigatorKey,
    scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
    home: home,
  );
}

Widget _sliverScroll(Widget sliver, {ScrollController? controller}) {
  return CustomScrollView(
    controller: controller,
    slivers: [
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        sliver: sliver,
      ),
    ],
  );
}

/// 合成 >16KB 多段 Markdown，确保走异步 prepare + 多 chunk。
String _buildLongReadme({int paragraphs = 900}) {
  final buffer = StringBuffer('# 长文标题\n\n');
  for (var i = 0; i < paragraphs; i++) {
    buffer.writeln(
      '段落 $i：这是第 $i 个唯一段落，用于验证长文 README 的分块懒构建、'
      '滚动增量渲染与预处理缓存复用行为，确保性能回归稳定。',
    );
    buffer.writeln();
  }
  return buffer.toString();
}

Future<void> _pumpUntilChunksVisible(WidgetTester tester) async {
  for (var i = 0; i < 250; i++) {
    if (find.byType(ReadmeChunkView).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  fail('长文 README 在超时前未渲染出 ReadmeChunkView');
}

class _RebuildHost extends StatefulWidget {
  const _RebuildHost({super.key, required this.info, required this.controller});

  final IDetailInfo info;
  final ScrollController controller;

  @override
  State<_RebuildHost> createState() => _RebuildHostState();
}

class _RebuildHostState extends State<_RebuildHost> {
  int rebuildCount = 0;

  void triggerRebuild() {
    setState(() => rebuildCount++);
  }

  @override
  Widget build(BuildContext context) {
    return _sliverScroll(
      ReadmeSliverSection(info: widget.info),
      controller: widget.controller,
    );
  }
}

void main() {
  setUp(() {
    ReadmePreparationCache.instance.clearForTest();
    resetReadmeDebugCounters();
  });

  tearDown(() {
    ReadmePreparationCache.instance.clearForTest();
    resetReadmeDebugCounters();
  });

  testWidgets('短文本同步快路径：首帧直接渲染，无 loading 闪烁且默认非 SelectableText', (
    tester,
  ) async {
    final info = _FakeDetailInfo()..readmeValue = '# 短标题\n\n短文本正文内容。';

    await tester.pumpWidget(
      _app(Scaffold(body: _sliverScroll(ReadmeSliverSection(info: info)))),
    );

    // 首帧（未额外 pump）即渲染正文，无 AppLoading 占位闪烁。
    expect(find.byType(AppLoading), findsNothing);
    expect(find.byType(ReadmeChunkView), findsWidgets);
    expect(find.text('短标题'), findsOneWidget);
    expect(find.textContaining('短文本正文内容'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长文本按 chunk 懒构建；raw 不变 rebuild 不重复 prepare 且滚动增量构建', (
    tester,
  ) async {
    final raw = _buildLongReadme();
    expect(
      raw.length,
      greaterThan(ReadmePreparationCache.shortReadmeSyncThreshold),
    );
    final totalChunks = prepareReadmeDocument(raw).chunks.length;
    expect(totalChunks, greaterThan(5));

    final info = _FakeDetailInfo()..readmeValue = raw;
    final hostKey = GlobalKey<_RebuildHostState>();
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: _RebuildHost(key: hostKey, info: info, controller: controller),
        ),
      ),
    );
    await _pumpUntilChunksVisible(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(AppLoading), findsNothing);
    final initialWidgets = find.byType(ReadmeChunkView).evaluate().length;
    final initialBuildCount = debugReadmeChunkBuildCount;
    expect(initialWidgets, greaterThan(0));
    expect(initialWidgets, lessThan(totalChunks));
    expect(initialBuildCount, lessThan(totalChunks));

    final prepareCount = ReadmePreparationCache.instance.debugPrepareCallCount;
    expect(prepareCount, 1);

    // raw 不变的 parent rebuild：复用 prepared 与 styleSheet，不重新 prepare。
    for (var i = 0; i < 3; i++) {
      hostKey.currentState!.triggerRebuild();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(hostKey.currentState!.rebuildCount, 3);
    expect(ReadmePreparationCache.instance.debugPrepareCallCount, prepareCount);

    // 滚动到中段：新的 chunk 按需构建。
    final maxScrollExtent = controller.position.maxScrollExtent;
    expect(maxScrollExtent, greaterThan(0));
    controller.jumpTo(maxScrollExtent * 0.5);
    await tester.pump();
    await tester.pump();
    expect(debugReadmeChunkBuildCount, greaterThan(initialBuildCount));
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认不可选中；点击「选择文本」切换后出现 SelectableText，可退出', (tester) async {
    final info = _FakeDetailInfo()..readmeValue = '# 标题一\n\n第一段正文。\n\n第二段正文。';

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(child: ReadmeSection(info: info)),
        ),
      ),
    );

    expect(find.byType(AppLoading), findsNothing);
    expect(find.textContaining('第一段正文'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);

    await tester.tap(find.byTooltip('选择文本'));
    await tester.pump();
    expect(find.byType(SelectableText), findsWidgets);
    expect(find.byTooltip('退出文本选择'), findsOneWidget);

    await tester.tap(find.byTooltip('退出文本选择'));
    await tester.pump();
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byTooltip('选择文本'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('复制全文：写入 Clipboard（converted 文本）并提示已复制全文', (tester) async {
    const raw = '# 标题\n\n复制全文正文。';
    final info = _FakeDetailInfo()..readmeValue = raw;

    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(child: ReadmeSection(info: info)),
        ),
      ),
    );

    await tester.tap(find.byTooltip('复制全文'));
    await tester.pump();
    await tester.pump();

    final setData = calls.where((c) => c.method == 'Clipboard.setData');
    expect(setData, isNotEmpty);
    expect((setData.last.arguments as Map)['text'], raw);
    expect(find.textContaining('已复制全文'), findsWidgets);
    expect(tester.takeException(), isNull);

    // 推进 Snackbar 定时器，避免测试收尾残留 Timer。
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('超大代码块先渲染轻量预览，点击「展开代码」后才创建 CodeEditor', (tester) async {
    final code = List.generate(401, (i) => 'line$i').join('\n');
    final raw = '# 大代码\n\n```dart\n$code\n```';
    expect(
      code.split('\n').length,
      greaterThan(kReadmeLargeCodeBlockLineThreshold),
    );
    final info = _FakeDetailInfo()..readmeValue = raw;

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(child: ReadmeSection(info: info)),
        ),
      ),
    );

    expect(find.byType(CodeEditor), findsNothing);
    expect(find.byType(AppMarkdownCodeBlock), findsNothing);
    expect(find.text('展开代码（401 行）'), findsOneWidget);
    expect(find.textContaining('line0'), findsOneWidget);

    await tester.tap(find.text('展开代码（401 行）'));
    await tester.pump();

    expect(find.byType(CodeEditor), findsOneWidget);
    expect(find.byType(AppMarkdownCodeBlock), findsOneWidget);
    expect(find.text('展开代码（401 行）'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小代码块保持 AppMarkdownCodeBlock（CodeEditor + 复制）', (tester) async {
    final info = _FakeDetailInfo()
      ..readmeValue = '# 小代码\n\n```dart\nfinal x = 1;\n```';

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(child: ReadmeSection(info: info)),
        ),
      ),
    );

    expect(find.byType(CodeEditor), findsOneWidget);
    expect(find.byType(AppMarkdownCodeBlock), findsOneWidget);
    expect(find.text('复制'), findsOneWidget);
    expect(find.textContaining('展开代码'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sliver 卡片：连续装饰容器 + loading 占位切换 + 空内容不渲染', (tester) async {
    final detail = _FakeDetailInfo()..readmeValue = 'SLIVER_LOADED_TOKEN';
    var loading = true;
    late StateSetter setHostState;

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return _sliverScroll(
                ReadmeSliverSection(info: detail, loading: loading),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('详细介绍'), findsOneWidget);
    expect(find.byType(AppLoading), findsOneWidget);
    expect(find.textContaining('SLIVER_LOADED_TOKEN'), findsNothing);

    loading = false;
    setHostState(() {});
    await tester.pump();

    expect(find.text('详细介绍'), findsOneWidget);
    expect(find.textContaining('SLIVER_LOADED_TOKEN'), findsOneWidget);
    expect(find.byType(ReadmeChunkView), findsOneWidget);
    final decorated = tester.widget<DecoratedSliver>(
      find.byType(DecoratedSliver),
    );
    final decoration = decorated.decoration as BoxDecoration;
    expect(decoration.borderRadius, AppRadius.allLG);
    expect(decoration.border, isNotNull);
    expect(decoration.color, isNotNull);
    expect(tester.takeException(), isNull);

    // sliver 形态下选择文本切换同样生效（默认非 SelectableText）。
    expect(find.byType(SelectableText), findsNothing);
    await tester.tap(find.byTooltip('选择文本'));
    await tester.pump();
    expect(find.byType(SelectableText), findsWidgets);
    await tester.tap(find.byTooltip('退出文本选择'));
    await tester.pump();
    expect(find.byType(SelectableText), findsNothing);

    // 空内容（无正文无截图）→ 整块不渲染。
    final empty = _FakeDetailInfo();
    await tester.pumpWidget(
      _app(Scaffold(body: _sliverScroll(ReadmeSliverSection(info: empty)))),
    );
    expect(find.text('详细介绍'), findsNothing);
    expect(find.byType(DecoratedSliver), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
