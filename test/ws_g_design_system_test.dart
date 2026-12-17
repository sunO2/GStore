import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/page/detail/widgets.dart';

/// WS-G 设计系统整改回归测试：
/// - AppButton 使用 Theme.colorScheme 令牌（不再固定 AppColors）
/// - StatTag 语义枚举 + 组件层主题色映射
/// - AppDialogs context 版本 + 无全局 key 时 debugPrint 记录
/// - 指定页面裸弹层/硬编码颜色清理的源码守卫
class _StatTagInfo implements IDetailInfo {
  _StatTagInfo(this._tags);

  final List<StatTag> _tags;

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
  String get name => '测试应用';
  @override
  bool get isValid => true;
  @override
  String get channelId => 'github';
  @override
  ChannelType get channelType => ChannelType.github;
  @override
  String? get version => '1.0.0';
  @override
  String? get developer => null;
  @override
  String? get projectUrl => null;
  @override
  List<DownloadInfo> get downloads => const [];
  @override
  List<DetailSection> get sections => const [];
  @override
  Map<String, dynamic> get extra => const {};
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
  List<StatTag> buildStatTags() => _tags;
}

ThemeData _themeWith(ColorScheme scheme) => ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
    );

void main() {
  group('U1.1 AppButton 使用 ColorScheme 令牌', () {
    testWidgets('primary/danger/secondary 颜色来自主题而非固定 AppColors',
        (tester) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.purple,
        brightness: Brightness.light,
      );
      expect(scheme.primary, isNot(AppColors.primary));

      await tester.pumpWidget(
        MaterialApp(
          theme: _themeWith(scheme),
          home: Scaffold(
            body: Column(
              children: [
                AppButton(
                  key: const Key('primary'),
                  text: '主要',
                  onPressed: () {},
                ),
                AppButton(
                  key: const Key('danger'),
                  text: '危险',
                  style: AppButtonStyle.danger,
                  onPressed: () {},
                ),
                AppButton(
                  key: const Key('secondary'),
                  text: '次要',
                  style: AppButtonStyle.secondary,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );

      final primary = tester.widget<ElevatedButton>(
        find.descendant(
          of: find.byKey(const Key('primary')),
          matching: find.byType(ElevatedButton),
        ),
      );
      expect(
        primary.style?.backgroundColor?.resolve(<WidgetState>{}),
        scheme.primary,
      );
      expect(
        primary.style?.foregroundColor?.resolve(<WidgetState>{}),
        scheme.onPrimary,
      );

      final danger = tester.widget<ElevatedButton>(
        find.descendant(
          of: find.byKey(const Key('danger')),
          matching: find.byType(ElevatedButton),
        ),
      );
      expect(
        danger.style?.backgroundColor?.resolve(<WidgetState>{}),
        scheme.error,
      );
      expect(
        danger.style?.foregroundColor?.resolve(<WidgetState>{}),
        scheme.onError,
      );

      final secondary = tester.widget<OutlinedButton>(
        find.descendant(
          of: find.byKey(const Key('secondary')),
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(
        secondary.style?.foregroundColor?.resolve(<WidgetState>{}),
        scheme.primary,
      );
      expect(
        secondary.style?.side?.resolve(<WidgetState>{})?.color,
        scheme.primary,
      );
    });

    testWidgets('禁用态与 loading 前景色跟随主题', (tester) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: Brightness.dark,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: _themeWith(scheme),
          home: Scaffold(
            body: Column(
              children: [
                AppButton(
                  key: const Key('disabled'),
                  text: '禁用',
                  onPressed: () {},
                  isDisabled: true,
                ),
                AppButton(
                  key: const Key('loading'),
                  text: '加载',
                  onPressed: () {},
                  isLoading: true,
                ),
              ],
            ),
          ),
        ),
      );

      final disabled = tester.widget<ElevatedButton>(
        find.descendant(
          of: find.byKey(const Key('disabled')),
          matching: find.byType(ElevatedButton),
        ),
      );
      expect(
        disabled.style?.backgroundColor?.resolve(<WidgetState>{
          WidgetState.disabled,
        }),
        scheme.onSurface.withValues(alpha: 0.12),
      );
      expect(
        disabled.style?.foregroundColor?.resolve(<WidgetState>{
          WidgetState.disabled,
        }),
        scheme.onSurface.withValues(alpha: 0.38),
      );

      final loading = tester.widget<AppLoading>(
        find.descendant(
          of: find.byKey(const Key('loading')),
          matching: find.byType(AppLoading),
        ),
      );
      expect(loading.color, scheme.onPrimary);
    });
  });

  group('U1.1 StatTag 语义枚举与组件主题映射', () {
    test('工厂方法设置语义 kind，并保持文本格式兼容', () {
      expect(StatTag.stars(1234).kind, StatTagKind.stars);
      expect(StatTag.stars(1234).text, '1.2k');
      expect(StatTag.watchers(20).kind, StatTagKind.watchers);
      expect(StatTag.forks(56).kind, StatTagKind.forks);
      expect(StatTag.downloads(10000).kind, StatTagKind.downloads);
      expect(StatTag.downloads(10000).text, '1.0万');
      expect(StatTag.rating(4.8, 10).kind, StatTagKind.rating);
      expect(StatTag.rating(4.8, 10).text, '4.8 (10)');
      expect(StatTag.favorites(20000).kind, StatTagKind.favorites);
    });

    testWidgets('StatTag chip 颜色由当前主题 ColorScheme 映射', (tester) async {
      var scheme = ColorScheme.fromSeed(seedColor: Colors.orange);
      final info = _StatTagInfo([
        StatTag.stars(1234),
        StatTag.favorites(20000),
      ]);

      Future<void> pumpChip() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: _themeWith(scheme),
            home: Scaffold(
              body: SingleChildScrollView(
                child: AppInfoSection(info: info),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpChip();
      expect(
        tester.widget<Icon>(find.byIcon(TablerIcons.star_filled)).color,
        scheme.tertiary,
      );
      expect(
        tester.widget<Text>(find.text('1.2k')).style?.color,
        scheme.tertiary,
      );
      expect(
        tester.widget<Icon>(find.byIcon(TablerIcons.heart)).color,
        scheme.error,
      );

      // 切换主题后颜色随 ColorScheme 变化（证明未固定颜色字面量）
      final oldTertiary = scheme.tertiary;
      scheme = ColorScheme.fromSeed(
        seedColor: Colors.green,
        brightness: Brightness.dark,
      );
      expect(scheme.tertiary, isNot(oldTertiary));
      await pumpChip();
      expect(
        tester.widget<Icon>(find.byIcon(TablerIcons.star_filled)).color,
        scheme.tertiary,
      );
      expect(
        tester.widget<Text>(find.text('1.2k')).style?.color,
        scheme.tertiary,
      );
    });
  });

  group('U1.2 AppDialogs context 版本与安全回退', () {
    testWidgets('showConfirmSheet(context: ...) 不依赖全局 key 并可返回结果',
        (tester) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  result = await AppDialogs.showConfirmSheet(
                    context: context,
                    title: '确认操作',
                    message: '确定继续吗？',
                    confirmText: '确定',
                    cancelText: '取消',
                  );
                },
                child: const Text('打开确认'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开确认'));
      await tester.pumpAndSettle();
      expect(find.text('确认操作'), findsOneWidget);
      expect(find.text('确定继续吗？'), findsOneWidget);

      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
      expect(find.text('确认操作'), findsNothing);
    });

    testWidgets('showSuccess(context: ...) 不依赖全局 ScaffoldMessengerKey',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => AppDialogs.showSuccess(
                  '上下文成功提示',
                  context: context,
                ),
                child: const Text('提示'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('提示'));
      await tester.pump();
      expect(find.text('上下文成功提示'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('全局 key 未挂载时通过 debugPrint 记录，不静默吞掉关键提示', (tester) async {
      final logs = <String>[];
      final original = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = original);

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox())),
      );

      AppDialogs.showSuccess('关键提示不能静默消失');
      await tester.pump();

      expect(
        logs.any((message) =>
            message.contains('ScaffoldMessenger 不可用') &&
            message.contains('关键提示不能静默消失')),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('showFullscreenPreview 统一入口展示并可关闭', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  AppDialogs.showFullscreenPreview<void>(
                    context: context,
                    builder: (dialogContext) => Dialog(
                      child: GestureDetector(
                        onTap: () => Navigator.of(dialogContext).pop(),
                        child: const Text('预览内容'),
                      ),
                    ),
                  );
                },
                child: const Text('全屏预览'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('全屏预览'));
      await tester.pumpAndSettle();
      expect(find.text('预览内容'), findsOneWidget);

      await tester.tap(find.text('预览内容'));
      await tester.pumpAndSettle();
      expect(find.text('预览内容'), findsNothing);
    });
  });

  group('WS-G 指定页面清理守卫（源码）', () {
    String read(String path) => File(path).readAsStringSync();

    test(
        'detail/widgets.dart（含 readme_view.dart）不再裸 showDialog / CircularProgressIndicator / Colors.*',
        () {
      final widgetsSource = read('lib/page/detail/widgets.dart');
      final readmeSource = read('lib/page/detail/readme_view.dart');
      for (final source in <String>[widgetsSource, readmeSource]) {
        expect(RegExp(r'\bshowDialog\s*\(').hasMatch(source), isFalse);
        expect(source.contains('CircularProgressIndicator'), isFalse);
        expect(RegExp(r'(?<!App)Colors\.').hasMatch(source), isFalse);
      }
      expect(readmeSource.contains('showFullscreenPreview'), isTrue);
      expect(
        widgetsSource.contains('AppLoading') ||
            readmeSource.contains('AppLoading'),
        isTrue,
      );
    });

    test('agent/view.dart 会话列表走统一 AppSheet，且无 AppColors/Colors 硬编码', () {
      final source = read('lib/page/agent/view.dart');
      expect(source.contains('showModalBottomSheet'), isFalse);
      expect(source.contains('AppSheet.showCustom'), isTrue);
      expect(RegExp(r'AppColors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Color\(0x').hasMatch(source), isFalse);
    });

    test('log_viewer/view.dart 无硬编码颜色与裸 showDialog', () {
      final source = read('lib/page/log_viewer/view.dart');
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Color\(0x').hasMatch(source), isFalse);
      expect(RegExp(r'\bshowDialog\s*\(').hasMatch(source), isFalse);
      expect(source.contains('showConfirmSheet('), isTrue);
    });

    test('app_snapshot/compare.dart 差异色使用主题令牌', () {
      final source = read('lib/page/app_snapshot/compare.dart');
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Color\(0x').hasMatch(source), isFalse);
    });

    test('update/view.dart 无硬编码颜色/固定 AppColors', () {
      final source = read('lib/page/update/view.dart');
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Color\(0x').hasMatch(source), isFalse);
      expect(RegExp(r'AppColors\.').hasMatch(source), isFalse);
    });

    test('compent/app_widget.dart 使用 AppLoading 且无硬编码颜色', () {
      final source = read('lib/compent/app_widget.dart');
      expect(source.contains('CupertinoActivityIndicator'), isFalse);
      expect(source.contains('CircularProgressIndicator'), isFalse);
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
    });

    test('StatTag.dart 模型层不含颜色字段与颜色字面量', () {
      final source = read('lib/core/model/StatTag.dart');
      expect(RegExp(r'Colors\.').hasMatch(source), isFalse);
      expect(RegExp(r'Color\(0x').hasMatch(source), isFalse);
      expect(source.contains('backgroundColor'), isFalse);
      expect(source.contains('borderColor'), isFalse);
      expect(source.contains('textColor'), isFalse);
    });

    test('app_button.dart AppButton 区段不再固定 AppColors', () {
      final source = read('lib/core/design/app_button.dart');
      final start = source.indexOf('class AppButton');
      final end = source.indexOf('enum AppButtonStyle');
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final appButtonSource = source.substring(start, end);
      expect(appButtonSource.contains('AppColors.'), isFalse);
    });
  });
}
