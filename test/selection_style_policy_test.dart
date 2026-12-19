import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

void main() {
  group('选择态统一策略', () {
    test('light/dark ChipThemeData 均关闭选中对勾', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final dark = ThemeDataBuilder.buildDarkTheme(null);
      expect(light.chipTheme.showCheckmark, isFalse);
      expect(dark.chipTheme.showCheckmark, isFalse);
    });

    testWidgets('AppSegmentedButton 选中后保留原图标且不显示对勾', (tester) async {
      var changedTo = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(null),
          home: Scaffold(
            body: AppSegmentedButton<String>(
              value: 'light',
              segments: const <AppSegment<String>>[
                AppSegment(
                  value: 'system',
                  label: '系统',
                  icon: TablerIcons.brightness_auto,
                ),
                AppSegment(value: 'light', label: '浅色', icon: TablerIcons.sun),
                AppSegment(value: 'dark', label: '深色', icon: TablerIcons.moon),
              ],
              onChanged: (value) => changedTo = <String>[...changedTo, value],
            ),
          ),
        ),
      );

      // 选中项仍展示自身功能图标，而不是被对勾替换。
      expect(find.byIcon(TablerIcons.sun), findsOneWidget);
      expect(find.byIcon(TablerIcons.brightness_auto), findsOneWidget);
      expect(find.byIcon(TablerIcons.moon), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNothing);
      expect(find.byIcon(TablerIcons.check), findsNothing);

      await tester.tap(find.text('深色'));
      await tester.pump();
      expect(changedTo, <String>['dark']);
      expect(find.byIcon(TablerIcons.moon), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNothing);
    });

    test('light/dark ListTileTheme 使用直角铺满，避免焦点/悬停高亮圆角', () {
      for (final theme in <ThemeData>[
        ThemeDataBuilder.buildLightTheme(null),
        ThemeDataBuilder.buildDarkTheme(null),
      ]) {
        final shape = theme.listTileTheme.shape;
        expect(shape, isA<RoundedRectangleBorder>());
        expect((shape! as RoundedRectangleBorder).borderRadius, BorderRadius.zero);
      }
    });

    testWidgets('AppSelectionStyle 选中态使用直角主色铺满与左侧指示条，无圆角边框', (
      tester,
    ) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(null),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                captured = context;
                return AppSelectionStyle.wrapRow(
                  context: context,
                  selected: true,
                  child: const ListTile(title: Text('Ubuntu')),
                );
              },
            ),
          ),
        ),
      );

      final scheme = Theme.of(captured).colorScheme;
      final selectedDeco = AppSelectionStyle.decoration(
        captured,
        selected: true,
      );
      expect(
        selectedDeco.color,
        scheme.primaryContainer.withValues(
          alpha: AppSelectionStyle.backgroundAlpha,
        ),
      );
      expect(selectedDeco.border, isNull);
      expect(selectedDeco.borderRadius, isNull);

      final unselectedDeco = AppSelectionStyle.decoration(
        captured,
        selected: false,
      );
      expect(unselectedDeco.color, Colors.transparent);
      expect(unselectedDeco.border, isNull);
      expect(unselectedDeco.borderRadius, isNull);

      // 指示条宽度使用统一 token。
      final indicator = find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.constraints?.maxWidth == AppSelectionStyle.indicatorWidth,
      );
      expect(indicator, findsOneWidget);

      // 选中容器不裁剪圆角，保证点击/焦点高亮铺满整行。
      final wrapper = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer).first,
      );
      expect(wrapper.clipBehavior, Clip.none);
      expect((wrapper.decoration! as BoxDecoration).borderRadius, isNull);
      expect((wrapper.decoration! as BoxDecoration).border, isNull);
    });
  });
}
