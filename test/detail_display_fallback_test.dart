import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/detail/logic.dart';
import 'package:gstore/page/detail/view.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/AppDetailRequest.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/page/detail/state.dart';
import 'package:gstore/page/detail/widgets.dart';

class _MutableDetail implements IDetailInfo {
  String nameValue = '测试应用';
  String iconValue = '';
  String descriptionValue = '';
  String packageNameValue = '';
  String channelIdValue = '';
  String? versionValue;
  String? developerValue;
  String? projectUrlValue;
  List<AppLabel> labelsValue = const [];
  Map<String, dynamic> extraValue = const {};

  @override
  List<AppLabel> get labels => labelsValue;
  @override
  String get packageName => packageNameValue;
  @override
  String get appName => nameValue;
  @override
  String get name => nameValue;
  @override
  String get icon => iconValue;
  @override
  String get description => descriptionValue;
  @override
  String get appId => 'owner/repo';
  @override
  String get channelId => channelIdValue;
  @override
  ChannelType get channelType => ChannelType.github;
  @override
  String? get version => versionValue;
  @override
  String? get developer => developerValue;
  @override
  String? get projectUrl => projectUrlValue;
  @override
  List<DownloadInfo> get downloads => const [];
  @override
  List<DetailSection> get sections => const [];
  @override
  Map<String, dynamic> get extra => extraValue;
  @override
  bool get isValid => packageName.isNotEmpty && appName.isNotEmpty;
  @override
  String? get readme => null;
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

void main() {
  const request = AppDetailRequest(
    appId: 'owner/repo',
    name: '请求名称',
    packageName: 'com.request.pkg',
    icon: 'https://example.com/request.png',
    description: '请求描述',
    channel: ChannelType.github,
  );

  test('detail 字段为空时回退 request；非空详情缺失时保留上一次非空值', () {
    final state = DetailState()..request = request;

    state.detailInfo = _MutableDetail()
      ..nameValue = ''
      ..iconValue = ''
      ..descriptionValue = '   '
      ..packageNameValue = ''
      ..channelIdValue = '';

    expect(state.displayName, '请求名称');
    expect(state.displayIcon, 'https://example.com/request.png');
    expect(state.displayDescription, '请求描述');
    expect(state.displayPackageName, 'com.request.pkg');
    expect(state.displayChannelId, 'github');

    state.detailInfo = _MutableDetail()
      ..nameValue = '接口名称'
      ..iconValue = 'https://example.com/detail.png'
      ..descriptionValue = '接口描述'
      ..versionValue = '1.2.3';
    expect(state.displayName, '接口名称');
    expect(state.displayDescription, '接口描述');
    expect(state.displayVersion, '1.2.3');

    // 刷新/切换版本返回空字段：不得把已显示内容清空。
    state.detailInfo = _MutableDetail()
      ..nameValue = ''
      ..iconValue = ''
      ..descriptionValue = ''
      ..versionValue = '';
    expect(state.displayName, '接口名称');
    expect(state.displayIcon, 'https://example.com/detail.png');
    expect(state.displayDescription, '接口描述');
    expect(state.displayVersion, '1.2.3');

    state.detailInfo = _MutableDetail()..descriptionValue = '新描述';
    expect(state.displayDescription, '新描述');
  });

  testWidgets('description 为 packageName/appId 时视为缺失，不显示包名、不覆盖旧描述',
      (tester) async {
    final state = DetailState()..request = request;
    state.detailInfo = _MutableDetail()..descriptionValue = '接口描述';
    expect(state.displayDescription, '接口描述');

    state.detailInfo = _MutableDetail()
      ..packageNameValue = 'com.foo.app'
      ..descriptionValue = 'com.foo.app';
    expect(state.displayDescription, '接口描述');
    expect(state.resolveDetail(state.detailInfo!).description, '接口描述');

    final fresh = DetailState()..request = request;
    fresh.detailInfo = _MutableDetail()
      ..packageNameValue = 'com.foo.app'
      ..descriptionValue = 'com.foo.app';
    expect(fresh.displayDescription, '请求描述');
    expect(fresh.resolveDetail(fresh.detailInfo!).description, '请求描述');
  });

  testWidgets('resolveDetail 合并 extra 并保留旧值：空字符串/空集合不覆盖',
      (tester) async {
    final state = DetailState();
    state.detailInfo = _MutableDetail()
      ..versionValue = '1.0.0'
      ..labelsValue = const [
        AppLabel(key: 'license', label: '许可证', value: 'MIT'),
      ]
      ..extraValue = const {
        'developer': 'Old Dev',
        'projectUrl': 'https://github.com/old/app',
        'changelog': '旧更新日志',
        'license': 'MIT',
        'categories': ['工具'],
      };
    expect(state.resolveDetail(state.detailInfo!).developer, 'Old Dev');
    expect(state.resolveDetail(state.detailInfo!).projectUrl,
        'https://github.com/old/app');

    // 刷新返回缺失字段：空字符串 / 空列表 / 空 map 不得清空旧数据。
    state.detailInfo = _MutableDetail()
      ..extraValue = const {
        'developer': '',
        'projectUrl': '   ',
        'changelog': '',
        'license': '',
        'categories': <String>[],
      };
    final resolved = state.resolveDetail(state.detailInfo!);
    expect(resolved.developer, 'Old Dev');
    expect(resolved.projectUrl, 'https://github.com/old/app');
    expect(resolved.version, '1.0.0');
    expect(resolved.extra['developer'], 'Old Dev');
    expect(resolved.extra['projectUrl'], 'https://github.com/old/app');
    expect(resolved.extra['changelog'], '旧更新日志');
    expect(resolved.extra['license'], 'MIT');
    expect(resolved.extra['categories'], ['工具']);
    expect(resolved.labels, isNotEmpty);
  });

  testWidgets('Header 描述与 README 同源（vivo 场景）仍显示，不被去重隐藏',
      (tester) async {
    final logic = DetailLogic();
    addTearDown(logic.shutdown);
    logic.state
      ..request = request
      ..detailInfo = (_MutableDetail()
        ..packageNameValue = 'com.vivo.app'
        ..descriptionValue = '应用简介'
        ..extraValue = const {'readme': '应用简介 详细内容'});

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          detailStateProvider.overrideWith((ref) => logic.state),
        ],
        child: const MaterialApp(home: DetailPage()),
      ),
    );
    logic.state.errorMessage = '';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 详情描述与 README 同源：去重拒绝该描述，Header 保留首次 request 描述。
    expect(logic.state.displayDescription, '请求描述');
    expect(find.textContaining('请求描述'), findsOneWidget,
        reason: 'Header 应保留首次 request 描述，而不是变空白或重复 README');
    expect(find.textContaining('应用简介'), findsWidgets,
        reason: 'README 仍正常展示完整内容');
    expect(tester.takeException(), isNull);
  });

  testWidgets('描述去重规则：重复不进入 Header，非重复新描述可更新 Header',
      (tester) async {
    final noInitial = DetailState();
    noInitial.detailInfo = _MutableDetail()
      ..descriptionValue = '应用简介'
      ..extraValue = const {'readme': '应用简介 详细内容'};
    expect(noInitial.displayDescription, isEmpty,
        reason: '没有首次描述时，与 README 同源的描述也不应塞入 Header');

    final state = DetailState()..request = request;
    state.detailInfo = _MutableDetail()
      ..descriptionValue = '全新的独立描述'
      ..extraValue = const {'readme': '不相关的 README 正文'};
    expect(state.displayDescription, '全新的独立描述',
        reason: '非重复的新描述应正常更新 Header');
  });

  testWidgets('AppInfoSection 用 fallback 补齐缺失字段并过滤空 label/空标签',
      (tester) async {
    final info = _MutableDetail()
      ..labelsValue = const [
        AppLabel(key: 'empty', label: '空标签', value: '   '),
      ]
      ..extraValue = const {
        'infoTags': [
          {'label': '空值标签', 'value': '  '},
          {'label': '有效标签', 'value': '有效值'},
        ],
      };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AppInfoSection(
              info: info,
              fallback: const DetailInfoFallback(
                packageName: 'com.fallback.pkg',
                version: '2.0.0',
                developer: 'Fallback Dev',
                channelId: 'github',
                projectUrl: 'https://github.com/example/app',
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('com.fallback.pkg'), findsOneWidget);
    expect(find.text('2.0.0'), findsOneWidget);
    expect(find.text('Fallback Dev'), findsOneWidget);
    expect(find.text('github'), findsOneWidget);
    expect(find.text('有效标签 有效值'), findsOneWidget);
    expect(find.text('空标签'), findsNothing);
    expect(find.textContaining('空值标签'), findsNothing);

    // fallback 项目主页进入展开区，点击展开可见。
    expect(find.text('https://github.com/example/app'), findsNothing);
    await tester.tap(find.byIcon(TablerIcons.chevron_down));
    await tester.pumpAndSettle();
    expect(find.text('https://github.com/example/app'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppInfoSection 超出 4 行/4 标签时收起，展开后显示全部',
      (tester) async {
    final info = _MutableDetail()
      ..labelsValue = const [
        AppLabel(key: 'l1', label: '字段1', value: 'V1'),
        AppLabel(key: 'l2', label: '字段2', value: 'V2'),
        AppLabel(key: 'l3', label: '字段3', value: 'V3'),
        AppLabel(key: 'l4', label: '字段4', value: 'V4'),
        AppLabel(key: 'l5', label: '字段5', value: 'V5'),
      ]
      ..extraValue = {
        'infoTags': [
          for (var i = 1; i <= 5; i++) {'label': 'T$i', 'value': 'V$i'},
        ],
      };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: AppInfoSection(info: info)),
        ),
      ),
    );

    expect(find.text('字段4'), findsOneWidget);
    expect(find.text('字段5'), findsNothing);
    expect(find.text('T4 V4'), findsOneWidget);
    expect(find.text('T5 V5'), findsNothing);
    expect(find.byIcon(TablerIcons.chevron_down), findsOneWidget);

    await tester.tap(find.byIcon(TablerIcons.chevron_down));
    await tester.pumpAndSettle();
    expect(find.text('字段5'), findsOneWidget);
    expect(find.text('T5 V5'), findsOneWidget);
    expect(find.byIcon(TablerIcons.chevron_up), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
