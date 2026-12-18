import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gstore/core/aggregate/aggregate_service_adapter.dart';
import 'package:gstore/core/channel/ChannelManager.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/image/app_image_loader.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/AppDetailRequest.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/page/detail/logic.dart';
import 'package:gstore/page/detail/view.dart';
import 'package:gstore/page/detail/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 详情页区块顺序 widget 测试（问题1：下载列表跳位）。
///
/// 验证 _buildSections 的固定顺序语义：基础区块 → downloads → readme。
/// - detail.sections 先到 readme（如 ETag 304 近瞬时完成）、downloads 后到 →
///   渲染时下载区块仍固定位于 README 之前（不再随 sections 到达顺序跳动）
/// - downloadsLoading 期间（downloads 尚未注入 sections）→ 下载骨架仍固定位于
///   README 之前（加载中/加载后位置一致）
///
/// 直接预注册 DetailLogic 并注入构造的 detail（绕过 loadDetail 的时序竞争，
/// 精准构造"sections 含 readme 不含 downloads"场景）。
class _FakeSectionOrderDetail implements IDetailInfo {
  @override
  List<AppLabel> get labels => const [];
  List<DetailSection> sectionsValue = const [];
  List<DownloadInfo> downloadsValue = const [];
  Map<String, dynamic> extraValue = const {};
  String? readmeValue;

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

/// 1×1 RGBA 透明 PNG（可被 Flutter 解码）。
final Uint8List kPngBytes = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, //
  0x54, 0x78, 0x9C, 0x62, 0x00, 0x01, 0x00, 0x00, //
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, //
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
  0x42, 0x60, 0x82,
]);

void main() {
  setUp(() {
    // DetailLogic 经 ModuleManager 注册表取用（channel/aggregate 服务）
    ModuleManager.instance.bind<ChannelManager>(ChannelManager.instance);
    ModuleManager.instance
        .bind<IAggregateService>(AggregateServiceAdapter());
    // README 图片走 AppImageLoader，注入 MockClient 返回 1×1 PNG 避免真实网络
    AppImageLoader.instance.debugClient = MockClient((request) async {
      return http.Response.bytes(
        kPngBytes,
        200,
        headers: const {'content-type': 'image/png'},
      );
    });
    AppImageLoader.instance.clearCache();
  });

  /// 预注册 DetailLogic 并 pump 详情页（onReady 空参数会把 errorMessage 置
  /// '缺少参数'，pump 后清掉保证正文渲染）。
  Future<DetailLogic> pumpDetailPage(
    WidgetTester tester,
    _FakeSectionOrderDetail detail,
  ) async {
    final logic = DetailLogic();
    logic.state.detailInfo = detail;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // 页面经 detailStateProvider 取状态：注入测试 logic 同款状态，
          // 使 DetailPage 渲染的 detailInfo 与测试注入的同一实例。
          detailStateProvider.overrideWith((ref) => logic.state),
        ],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: const DetailPage(),
        ),
      ),
    );
    // 页面 start（post-frame microtask）已把 errorMessage 置 '缺少参数' → 清掉，正文生效
    logic.state.errorMessage = '';
    await tester.pump();
    return logic;
  }

  testWidgets('sections 先到 readme、downloads 非空 → 下载区块固定位于 README 之上',
      (tester) async {
    final detail = _FakeSectionOrderDetail()
      ..sectionsValue = const [DetailSection.readme]
      ..downloadsValue = [
        DownloadInfo(
          url: 'https://example.com/a.apk',
          name: 'a.apk',
          version: '1.2.0',
          size: 12345,
        ),
      ]
      ..readmeValue = '# 说明\nREADME 正文';

    await pumpDetailPage(tester, detail);

    // 两个区块都已渲染（非 loading 分支）
    expect(find.byType(DownloadsSection), findsOneWidget);
    expect(find.byType(ReadmeSliverSection), findsOneWidget);

    final downloadsDy = tester.getTopLeft(find.byType(DownloadsSection)).dy;
    // ReadmeSliverSection 自身是 sliver 组合节点，比较其标题文本的屏幕位置
    final readmeDy = tester.getTopLeft(find.text('详细介绍')).dy;
    expect(downloadsDy, lessThan(readmeDy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('downloadsLoading=true（downloads 空）→ 下载骨架仍位于 README 之上',
      (tester) async {
    final detail = _FakeSectionOrderDetail()
      ..sectionsValue = const [DetailSection.readme]
      ..readmeValue = '# 说明\nREADME 正文';

    final logic = await pumpDetailPage(tester, detail);
    // 加载中态：downloads 尚未注入 sections、列表仍空 → 骨架占位
    logic.state.downloadsLoading = true;
    await tester.pump();

    // 下载骨架（loading 分支）仍在渲染
    expect(find.byType(DownloadsSection), findsOneWidget);
    expect(find.byType(ReadmeSliverSection), findsOneWidget);

    final downloadsDy = tester.getTopLeft(find.byType(DownloadsSection)).dy;
    final readmeDy = tester.getTopLeft(find.text('详细介绍')).dy;
    expect(downloadsDy, lessThan(readmeDy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('基础区块（developer）→ downloads → readme 顺序保持', (tester) async {
    final detail = _FakeSectionOrderDetail()
      ..sectionsValue = const [
        DetailSection.developer,
        DetailSection.readme,
      ]
      ..extraValue = const {'developer': 'owner'}
      ..downloadsValue = [
        DownloadInfo(
          url: 'https://example.com/a.apk',
          name: 'a.apk',
          version: '1.2.0',
        ),
      ]
      ..readmeValue = '# 说明\nREADME 正文';

    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpDetailPage(tester, detail);

    final developerDy = tester.getTopLeft(find.byType(DeveloperSection)).dy;
    final downloadsDy = tester.getTopLeft(find.byType(DownloadsSection)).dy;
    final readmeDy = tester.getTopLeft(find.text('详细介绍')).dy;
    expect(developerDy, lessThan(downloadsDy));
    expect(downloadsDy, lessThan(readmeDy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入动画未结束时已到达的详情延后渲染，转场结束后再构建正文',
      (tester) async {
    final detail = _FakeSectionOrderDetail()
      ..sectionsValue = const [
        DetailSection.developer,
        DetailSection.readme,
      ]
      ..downloadsValue = [
        DownloadInfo(
          url: 'https://example.com/a.apk',
          name: 'a.apk',
          version: '1.2.0',
        ),
      ]
      ..readmeValue = '# 说明\nREADME 正文';

    final logic = DetailLogic();
    addTearDown(logic.shutdown);
    logic.state
      ..detailInfo = detail
      ..request = const AppDetailRequest(
        appId: 'owner/repo',
        name: '请求名',
        description: '请求描述',
        channel: ChannelType.github,
      );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [detailStateProvider.overrideWith((ref) => logic.state)],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  PageRouteBuilder<void>(
                    transitionDuration: const Duration(milliseconds: 300),
                    pageBuilder: (_, __, ___) => const DetailPage(),
                    transitionsBuilder: (_, animation, __, child) =>
                        SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(1, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                ),
                child: const Text('进入详情'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('进入详情'));
    await tester.pump();
    // 页面 start 的无路由参数错误清掉，保留已就绪的 detailInfo。
    logic.state.errorMessage = '';
    await tester.pump(const Duration(milliseconds: 60));

    expect(find.byType(AppInfoSection), findsNothing,
        reason: '路由转场未完成时不得渲染数据依赖的正文区块');
    expect(find.byType(AppInfoSectionPlaceholder), findsOneWidget,
        reason: '转场中应以应用信息占位骨架填充，数据到达后再原地替换');
    expect(find.byType(DownloadsSection), findsNothing,
        reason: '下载区块必须等转场结束后再构建');
    expect(find.text('详细介绍'), findsNothing,
        reason: 'README 区块必须等转场结束后再构建');
    expect(find.text('请求名'), findsWidgets,
        reason: '转场中 Header/AppBar 只展示路由请求快照');
    expect(find.text('请求描述'), findsOneWidget,
        reason: '转场中 Header 应渲染路由请求里的基础描述，而不是空白或骨架');
    expect(find.text('测试应用'), findsNothing,
        reason: '转场中不得用已到达的详情数据改写 Header');
    expect(find.text('测试描述'), findsNothing,
        reason: '转场中 Header 不得提前渲染接口详情里的描述');

    await tester.pump(const Duration(milliseconds: 280));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(find.byType(AppInfoSection), findsOneWidget);
    expect(find.byType(AppInfoSectionPlaceholder), findsNothing,
        reason: '数据到达后占位骨架应被真实应用信息区替换');
    expect(find.byType(DownloadsSection), findsOneWidget);
    expect(find.text('详细介绍'), findsOneWidget);
    expect(find.text('测试应用'), findsWidgets,
        reason: '转场结束后 Header/AppBar 切换为真实详情数据');
    expect(find.text('请求名'), findsNothing);
    expect(find.textContaining('请求描述'), findsOneWidget,
        reason: '详情描述为空时保留 request 描述，Header 不得变空白');
    expect(find.byType(AnimatedSize), findsWidgets,
        reason: 'Header 高度变化应通过 AnimatedSize 平滑过渡');
    final appInfoOpacity = find.ancestor(
      of: find.byType(AppInfoSection),
      matching: find.byType(Opacity),
    );
    expect(appInfoOpacity, findsOneWidget,
        reason: '应用信息区域应在转场结束后淡入，而不是直接闪现');
    expect(
      tester.widget<Opacity>(appInfoOpacity).opacity,
      inExclusiveRange(0.0, 1.0),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.ancestor(
        of: find.byType(AppInfoSection),
        matching: find.byType(Opacity),
      ),
      findsNothing,
      reason: '淡入完成后移除 Opacity 合成层',
    );
    expect(tester.takeException(), isNull);
  });
}
