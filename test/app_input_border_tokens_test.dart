import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

/// 输入框边框令牌 + 全仓默认黑边清理回归测试。
///
/// 覆盖：
/// - AppColors.inputBorderLight / inputBorderDark 精确色值；
/// - AppBorders.inputBorderColor 按主题亮度返回对应 token；
/// - AppBorders.inputBorder 遵循主题 borderStyle（none → BorderSide.none）、
///   主题圆角/宽度与显式覆盖参数；
/// - AppTextField / AppEditableField 使用输入框令牌而非默认黑色边框；
/// - 静态扫描 lib/core + lib/page，确保所有 OutlineInputBorder 构造均显式
///   borderSide（不再出现缺省黑边 / 覆盖全局主题的默认黑边）。
Future<BuildContext> _pumpContext(WidgetTester tester, ThemeData theme) async {
  late BuildContext captured;
  await tester.pumpWidget(
    Theme(
      data: theme,
      child: Builder(
        builder: (context) {
          captured = context;
          return const SizedBox();
        },
      ),
    ),
  );
  return captured;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppColors 输入框边框令牌', () {
    test('浅色/深色 token 色值严格匹配契约', () {
      expect(AppColors.inputBorderLight, const Color(0xFFCBD2DA));
      expect(AppColors.inputBorderDark, const Color(0xFF4A525D));
      expect(AppColors.inputBorderLight, isNot(AppColors.inputBorderDark));
    });
  });

  group('AppBorders.inputBorderColor / inputBorder', () {
    testWidgets('按主题 brightness 返回浅色/深色 token', (tester) async {
      final lightContext = await _pumpContext(
        tester,
        ThemeData(brightness: Brightness.light),
      );
      expect(
        AppBorders.inputBorderColor(lightContext),
        AppColors.inputBorderLight,
      );

      final darkContext = await _pumpContext(
        tester,
        ThemeData(brightness: Brightness.dark),
      );
      expect(
        AppBorders.inputBorderColor(darkContext),
        AppColors.inputBorderDark,
      );
    });

    testWidgets('默认使用 token 颜色，宽度遵循主题 borderStyle，支持参数覆盖', (tester) async {
      final context = await _pumpContext(
        tester,
        ThemeData(
          brightness: Brightness.light,
          cardTheme: const CardThemeData(
            shape: RoundedRectangleBorder(
              side: BorderSide(width: 1.5, color: Color(0xFF123456)),
            ),
          ),
          inputDecorationTheme: InputDecorationTheme(
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(9)),
          ),
        ),
      );

      final defaultBorder = AppBorders.inputBorder(context);
      expect(defaultBorder.borderSide.color, AppColors.inputBorderLight);
      expect(defaultBorder.borderSide.width, 1.5);
      expect(defaultBorder.borderRadius, BorderRadius.circular(9));

      final overrideBorder = AppBorders.inputBorder(
        context,
        borderRadius: AppRadius.allSM,
        color: const Color(0xFF654321),
        width: 2,
      );
      expect(overrideBorder.borderRadius, AppRadius.allSM);
      expect(overrideBorder.borderSide.color, const Color(0xFF654321));
      expect(overrideBorder.borderSide.width, 2);
    });

    testWidgets('深色主题默认使用 inputBorderDark', (tester) async {
      final context = await _pumpContext(
        tester,
        ThemeData(brightness: Brightness.dark),
      );
      final border = AppBorders.inputBorder(context);
      expect(border.borderSide.color, AppColors.inputBorderDark);
      expect(border.borderSide.width, 1.0);
    });

    testWidgets('borderStyle=none 时返回 BorderSide.none（浅色/深色）', (tester) async {
      final lightContext = await _pumpContext(
        tester,
        ThemeDataBuilder.buildLightTheme(
          null,
          config: const AppThemeConfig(borderStyle: AppBorderStyle.none),
        ),
      );
      expect(AppBorders.inputBorder(lightContext).borderSide, BorderSide.none);

      final darkContext = await _pumpContext(
        tester,
        ThemeDataBuilder.buildDarkTheme(
          null,
          config: const AppThemeConfig(borderStyle: AppBorderStyle.none),
        ),
      );
      expect(AppBorders.inputBorder(darkContext).borderSide, BorderSide.none);
    });
  });

  group('输入框组件不再使用默认黑色边框', () {
    testWidgets('AppTextField 边框使用主题 token', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppTextField(label: '名称')),
        ),
      );
      final field = tester.widget<TextField>(find.byType(TextField));
      final decoration = field.decoration!;
      final theme = Theme.of(tester.element(find.byType(AppTextField)));
      final enabledBorder = decoration.enabledBorder! as OutlineInputBorder;
      expect(enabledBorder.borderSide.color, AppColors.inputBorderLight);
      expect(enabledBorder.borderSide.color, isNot(Colors.black));
      final focusedBorder = decoration.focusedBorder! as OutlineInputBorder;
      expect(focusedBorder.borderSide.color, theme.colorScheme.primary);
      final errorBorder = decoration.errorBorder! as OutlineInputBorder;
      expect(errorBorder.borderSide.color, theme.colorScheme.error);
      final disabledBorder = decoration.disabledBorder! as OutlineInputBorder;
      expect(
        disabledBorder.borderSide.color,
        AppColors.inputBorderLight.withValues(alpha: 0.38),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'AppEditableField inline / sheet 使用输入框 token，borderless 保留无边框',
      (tester) async {
        final controller = TextEditingController(text: 'value');
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: Brightness.light),
            home: Scaffold(
              body: Column(
                children: [
                  AppEditableField(
                    controller: controller,
                    mode: AppEditableFieldMode.inline,
                    hintText: '行内',
                  ),
                  AppEditableField(
                    controller: controller,
                    mode: AppEditableFieldMode.inline,
                    borderless: true,
                    hintText: '无边框',
                  ),
                ],
              ),
            ),
          ),
        );

        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        expect(fields, hasLength(2));
        final inlineBorder =
            fields[0].decoration!.border! as OutlineInputBorder;
        expect(inlineBorder.borderSide.color, AppColors.inputBorderLight);
        expect(inlineBorder.borderSide.color, isNot(Colors.black));
        expect(fields[1].decoration!.border, InputBorder.none);

        // 切到 sheet 模式打开弹层，弹层输入框同样使用 token 边框。
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: Brightness.light),
            home: Scaffold(
              body: AppEditableField(
                controller: controller,
                mode: AppEditableFieldMode.sheet,
                hintText: '弹层',
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('request-editor-field-display')));
        await tester.pumpAndSettle();
        final sheetField = tester.widget<TextField>(
          find.byKey(const Key('request-editor-field-sheet-input')),
        );
        final sheetBorder =
            sheetField.decoration!.border! as OutlineInputBorder;
        expect(sheetBorder.borderSide.color, AppColors.inputBorderLight);
        expect(sheetBorder.borderSide.style, BorderStyle.solid);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('静态审计：全仓 OutlineInputBorder 不再缺省 borderSide', () {
    test(
      'lib/core 与 lib/page 中所有 OutlineInputBorder(...) 均显式指定 borderSide',
      () {
        const excluded = <String>{
          // 其他 agent 负责/排除文件（按计划边界跳过）
          'lib/core/theme/theme_data_builder.dart',
          'lib/core/theme/app_theme_config.dart',
          'lib/page/settings/theme_settings_page.dart',
        };
        final violations = <String>[];
        for (final root in const ['lib/core', 'lib/page']) {
          final dir = Directory(root);
          if (!dir.existsSync()) continue;
          for (final entity in dir.listSync(recursive: true)) {
            if (entity is! File || !entity.path.endsWith('.dart')) continue;
            final path = entity.path.replaceAll('\\', '/');
            if (excluded.contains(path)) continue;
            final source = entity.readAsStringSync();
            for (final match in RegExp(
              r'OutlineInputBorder\s*\(',
            ).allMatches(source)) {
              final lineStart = source.lastIndexOf('\n', match.start) + 1;
              final linePrefix = source
                  .substring(lineStart, match.start)
                  .trimLeft();
              if (linePrefix.startsWith('//')) continue;
              var i = match.end;
              var depth = 1;
              while (i < source.length && depth > 0) {
                final ch = source[i];
                if (ch == '(') depth++;
                if (ch == ')') depth--;
                i++;
              }
              final expression = source.substring(match.start, i);
              if (!expression.contains('borderSide:')) {
                final line = source
                    .substring(0, match.start)
                    .split('\n')
                    .length;
                violations.add('$path:$line');
              }
            }
          }
        }
        expect(
          violations,
          isEmpty,
          reason:
              '以下 OutlineInputBorder 缺少显式 borderSide（会渲染默认黑色边框）：'
              '${violations.join(', ')}',
        );
      },
    );
  });
}
