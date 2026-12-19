import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

RoundedRectangleBorder _cardShape(ThemeData theme) =>
    theme.cardTheme.shape! as RoundedRectangleBorder;

double _topLeftRadius(ShapeBorder shape) {
  final rounded = shape as RoundedRectangleBorder;
  return rounded.borderRadius.resolve(TextDirection.ltr).topLeft.x;
}

void main() {
  group('AppThemeConfig 默认值与缩放', () {
    test('默认 fontStyle 为 standard 且 fontScale 为 1.0', () {
      const defaults = AppThemeConfig.default_;
      expect(defaults.fontStyle, AppFontStyle.standard);
      expect(defaults.fontScale, 1.0);

      final parsed = AppThemeConfig.fromJson(<String, dynamic>{});
      expect(parsed.fontStyle, AppFontStyle.standard);
      expect(parsed.fontScale, 1.0);

      // 旧的持久化索引仍兼容。
      final persistedCompact = AppThemeConfig.fromJson(<String, dynamic>{
        'fontStyle': AppFontStyle.compact.index,
      });
      expect(persistedCompact.fontStyle, AppFontStyle.compact);
    });

    test('fontScale 映射符合规范', () {
      const expected = <AppFontStyle, double>{
        AppFontStyle.default_: 1.0,
        AppFontStyle.compact: 0.94,
        AppFontStyle.standard: 1.0,
        AppFontStyle.spacious: 1.08,
        AppFontStyle.large: 1.18,
      };
      for (final entry in expected.entries) {
        expect(
          AppThemeConfig(fontStyle: entry.key).fontScale,
          closeTo(entry.value, 0.0001),
          reason: 'fontStyle=${entry.key}',
        );
      }
    });

    test('radiusScale 映射符合规范', () {
      const expected = <AppRadiusStyle, double>{
        AppRadiusStyle.default_: 1.0,
        AppRadiusStyle.square: 0.0,
        AppRadiusStyle.slight: 0.65,
        AppRadiusStyle.standard: 1.0,
        AppRadiusStyle.rounded: 1.35,
        AppRadiusStyle.circular: 1.75,
      };
      for (final entry in expected.entries) {
        expect(
          AppThemeConfig(radiusStyle: entry.key).radiusScale,
          closeTo(entry.value, 0.0001),
          reason: 'radiusStyle=${entry.key}',
        );
      }
    });
  });

  group('AppColorPresets', () {
    test('8 个预设色且默认种子为钴蓝 #2563EB', () {
      expect(AppColorPresets.values, hasLength(8));
      expect(AppColorPresets.defaultSeed, const Color(0xFF2563EB));
      expect(
        AppColorPresets.values.map((preset) => preset.color).toSet(),
        <Color>{
          const Color(0xFF2563EB),
          const Color(0xFF0D9488),
          const Color(0xFF16A34A),
          const Color(0xFFD97706),
          const Color(0xFFDC2626),
          const Color(0xFFBE185D),
          const Color(0xFF7C3AED),
          const Color(0xFF475569),
        },
      );
      expect(
        AppColorPresets.values.every((preset) => preset.name.trim().isNotEmpty),
        isTrue,
      );
    });
  });

  group('设计令牌', () {
    test('AppSpacing.horizontalLG_verticalMD 为 16/12', () {
      expect(AppSpacing.horizontalLG_verticalMD.left, 16);
      expect(AppSpacing.horizontalLG_verticalMD.right, 16);
      expect(AppSpacing.horizontalLG_verticalMD.top, 12);
      expect(AppSpacing.horizontalLG_verticalMD.bottom, 12);
    });

    test('AppRadius 阶梯与角色', () {
      expect(AppRadius.xs, 6);
      expect(AppRadius.sm, 10);
      expect(AppRadius.md, 14);
      expect(AppRadius.lg, 18);
      expect(AppRadius.xl, 24);
      expect(AppRadius.xxl, 28);
      expect(AppRadius.circle, 999);

      expect(AppRadius.radiusButton, AppRadius.md);
      expect(AppRadius.radiusInput, AppRadius.md);
      expect(AppRadius.radiusCard, AppRadius.lg);
      expect(AppRadius.radiusDialog, AppRadius.xl);
      expect(AppRadius.radiusSheet, AppRadius.xxl);

      expect(AppRadius.allLG, BorderRadius.circular(18));
      expect(AppRadius.allCircle, BorderRadius.circular(999));
    });

    test('AppTypography.tabular 启用等宽数字', () {
      expect(AppTypography.tabularFigures, isNotEmpty);
      expect(
        AppTypography.tabularFigures.any((feature) => feature.feature == 'tnum'),
        isTrue,
      );

      const base = TextStyle(fontSize: 16);
      final tabular = AppTypography.tabular(base);
      expect(tabular.fontSize, 16);
      expect(
        tabular.fontFeatures?.any((feature) => feature.feature == 'tnum'),
        isTrue,
      );
      // 已有 tnum 时不重复追加。
      expect(AppTypography.tabular(tabular).fontFeatures?.length,
          tabular.fontFeatures?.length);
      expect(const FontFeature.tabularFigures().feature, 'tnum');
    });

    test('AppMotion 时长与曲线', () {
      expect(AppMotion.instant, const Duration(milliseconds: 100));
      expect(AppMotion.fast, const Duration(milliseconds: 160));
      expect(AppMotion.medium, const Duration(milliseconds: 240));
      expect(AppMotion.slow, const Duration(milliseconds: 360));
      expect(AppMotion.snackBar, const Duration(seconds: 2));
      expect(AppMotion.snackBarShort, const Duration(seconds: 1));
      expect(AppMotion.stagger, const Duration(milliseconds: 45));

      expect(AppMotion.standard, const Cubic(0.2, 0.0, 0.0, 1.0));
      expect(AppMotion.emphasized, const Cubic(0.05, 0.7, 0.1, 1.0));
      expect(AppMotion.exit, const Cubic(0.3, 0.0, 1.0, 1.0));
      expect(AppMotion.spring, Curves.easeOutBack);

      // 兼容别名转发到 AppMotion。
      expect(AppAnimation.fast, AppMotion.fast);
      expect(AppAnimation.medium, AppMotion.medium);
      expect(AppAnimation.slow, AppMotion.slow);
      expect(AppAnimation.curve, AppMotion.standard);
      expect(AppAnimation.spring, AppMotion.spring);
      expect(AppAnimation.stagger, AppMotion.stagger);
      expect(AppAnimations.fast, AppMotion.fast);
      expect(AppAnimations.normal, AppMotion.medium);
      expect(AppAnimations.slow, AppMotion.slow);
      expect(AppAnimations.snackBar, AppMotion.snackBar);
      expect(AppAnimations.snackBarShort, AppMotion.snackBarShort);
      expect(AppAnimations.curveDefault, AppMotion.standard);
      expect(AppAnimations.cubicDefault, AppMotion.standard);
    });

    test('AppShadows.capsuleFor 按亮度返回胶囊投影', () {
      expect(AppShadows.capsuleLight, hasLength(2));
      expect(AppShadows.capsuleLight[0].offset, const Offset(0, 8));
      expect(AppShadows.capsuleLight[0].blurRadius, 24);
      expect(AppShadows.capsuleLight[0].color, const Color.fromRGBO(0, 0, 0, 0.10));
      expect(AppShadows.capsuleLight[1].offset, const Offset(0, 1));
      expect(AppShadows.capsuleLight[1].blurRadius, 3);
      expect(AppShadows.capsuleLight[1].color, const Color.fromRGBO(0, 0, 0, 0.06));

      expect(AppShadows.capsuleDark, hasLength(1));
      expect(AppShadows.capsuleDark[0].offset, const Offset(0, 8));
      expect(AppShadows.capsuleDark[0].blurRadius, 24);
      expect(AppShadows.capsuleDark[0].color, const Color.fromRGBO(0, 0, 0, 0.40));

      expect(AppShadows.capsuleFor(Brightness.light), AppShadows.capsuleLight);
      expect(AppShadows.capsuleFor(Brightness.dark), AppShadows.capsuleDark);

      // 旧阴影令牌保留。
      expect(AppShadows.shadowSM, isNotEmpty);
      expect(AppShadows.shadowMD, isNotEmpty);
      expect(AppShadows.shadowLG, isNotEmpty);
    });
  });

  group('ThemeDataBuilder Paperlight 主题', () {
    test('默认 ColorScheme 使用 AppColorPresets.defaultSeed 且与生成器一致', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final dark = ThemeDataBuilder.buildDarkTheme(null);
      final expectedLight = ColorScheme.fromSeed(
        seedColor: AppColorPresets.defaultSeed,
        brightness: Brightness.light,
      );
      final expectedDark = ColorScheme.fromSeed(
        seedColor: AppColorPresets.defaultSeed,
        brightness: Brightness.dark,
      );

      expect(light.colorScheme.primary, expectedLight.primary);
      expect(dark.colorScheme.primary, expectedDark.primary);

      final generated = ColorSchemeGenerator.generate(
        brightness: Brightness.light,
        config: AppThemeConfig.default_,
      );
      expect(generated.primary, light.colorScheme.primary);
    });

    test('自定义种子色与 primaryColor 走统一生成逻辑', () {
      const customSeed = AppThemeConfig(
        useCustomColors: true,
        seedColor: Color(0xFF0D9488),
      );
      final seedLight = ThemeDataBuilder.buildLightTheme(null, config: customSeed);
      expect(
        seedLight.colorScheme.primary,
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF0D9488),
          brightness: Brightness.light,
        ).primary,
      );

      const customPrimary = AppThemeConfig(
        useCustomColors: true,
        primaryColor: Color(0xFFDC2626),
        secondaryColor: Color(0xFF16A34A),
        tertiaryColor: Color(0xFF7C3AED),
      );
      final primaryDark =
          ThemeDataBuilder.buildDarkTheme(null, config: customPrimary);
      expect(
        primaryDark.colorScheme.primary,
        ColorScheme.fromSeed(
          seedColor: const Color(0xFFDC2626),
          brightness: Brightness.dark,
          secondary: const Color(0xFF16A34A),
          tertiary: const Color(0xFF7C3AED),
        ).primary,
      );
    });

    test('亮暗主题表面阶梯与暖层令牌', () {
      for (final entry in <Brightness, ThemeData>{
        Brightness.light: ThemeDataBuilder.buildLightTheme(null),
        Brightness.dark: ThemeDataBuilder.buildDarkTheme(null),
      }.entries) {
        final brightness = entry.key;
        final theme = entry.value;
        final scheme = theme.colorScheme;

        expect(theme.scaffoldBackgroundColor, scheme.surfaceCanvas);
        expect(theme.appBarTheme.backgroundColor, scheme.surfaceCanvas);
        expect(theme.navigationRailTheme.backgroundColor, scheme.surfaceCanvas);
        expect(theme.cardTheme.color, scheme.surfaceCard);
        expect(theme.dialogTheme.backgroundColor, scheme.surfaceCard);
        expect(
          theme.bottomSheetTheme.backgroundColor,
          scheme.surfaceOverlay,
        );
        expect(
          theme.bottomSheetTheme.modalBackgroundColor,
          scheme.surfaceOverlay,
        );

        if (brightness == Brightness.light) {
          // Paperlight：L0 画布在动态表面色上混入冷中性纸色（FluxDown 冷纸底）。
          expect(
            scheme.surfaceCanvas,
            Color.alphaBlend(
              AppColors.paperTintLight.withValues(alpha: 0.55),
              scheme.surfaceContainerLowest,
            ),
          );
          expect(scheme.surfaceCard, scheme.surface);
          expect(scheme.surfaceRaised, scheme.surfaceContainerLow);
          expect(scheme.surfaceOverlay, scheme.surfaceContainerLow);
        } else {
          expect(
            scheme.surfaceCanvas,
            Color.alphaBlend(
              AppColors.paperTintDark.withValues(alpha: 0.45),
              scheme.surface,
            ),
          );
          expect(scheme.surfaceCard, scheme.surfaceContainerLow);
          expect(scheme.surfaceRaised, scheme.surfaceContainerHigh);
          expect(scheme.surfaceOverlay, scheme.surfaceContainerHigh);
        }
      }
    });

    test('GStoreStatusColors 扩展已注册且亮暗不同', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final dark = ThemeDataBuilder.buildDarkTheme(null);

      expect(light.extension<GStoreStatusColors>(), GStoreStatusColors.light);
      expect(dark.extension<GStoreStatusColors>(), GStoreStatusColors.dark);
      expect(light.statusColors, GStoreStatusColors.light);
      expect(dark.statusColors, GStoreStatusColors.dark);

      expect(GStoreStatusColors.light.success, const Color(0xFF1E8E5A));
      expect(GStoreStatusColors.light.successContainer, const Color(0xFFE3F5EC));
      expect(GStoreStatusColors.dark.success, const Color(0xFF6EDB9E));
      expect(GStoreStatusColors.dark.successContainer, const Color(0xFF123B29));
      expect(GStoreStatusColors.light.success, isNot(GStoreStatusColors.dark.success));
      expect(GStoreStatusColors.light.warning, const Color(0xFFB26A00));
      expect(GStoreStatusColors.light.info, const Color(0xFF2563EB));

      final copied = GStoreStatusColors.light.copyWith(
        success: const Color(0xFF123456),
      );
      expect(copied.success, const Color(0xFF123456));
      expect(copied.warning, GStoreStatusColors.light.warning);

      final mid = GStoreStatusColors.light.lerp(GStoreStatusColors.dark, 0.5);
      expect(
        mid.success,
        Color.lerp(GStoreStatusColors.light.success,
            GStoreStatusColors.dark.success, 0.5),
      );

      // 未注册扩展的 ThemeData 按亮度回退。
      expect(
        ThemeData(brightness: Brightness.dark).statusColors,
        GStoreStatusColors.dark,
      );
      expect(
        ThemeData(brightness: Brightness.light).statusColors,
        GStoreStatusColors.light,
      );
    });

    test('暗色卡片边框透明度随 borderStyle 生效（不再硬编码 0.4）', () {
      final darkLight = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(borderStyle: AppBorderStyle.light),
      );
      final darkBold = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(borderStyle: AppBorderStyle.bold),
      );
      final darkStandard = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(borderStyle: AppBorderStyle.standard),
      );
      final darkNone = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(borderStyle: AppBorderStyle.none),
      );

      final lightSide = _cardShape(darkLight).side;
      final boldSide = _cardShape(darkBold).side;
      final standardSide = _cardShape(darkStandard).side;
      final noneSide = _cardShape(darkNone).side;

      expect(lightSide.width, 0.5);
      expect(
        lightSide.color,
        darkLight.colorScheme.outlineVariant.withValues(alpha: 0.3),
      );
      expect(boldSide.width, 1.5);
      expect(
        boldSide.color,
        darkBold.colorScheme.outlineVariant.withValues(alpha: 0.7),
      );
      expect(standardSide.width, 1.0);
      expect(
        standardSide.color,
        darkStandard.colorScheme.outlineVariant.withValues(alpha: 0.6),
      );
      expect(lightSide.color, isNot(darkLight.colorScheme.outlineVariant.withValues(alpha: 0.4)));
      expect(lightSide.color, isNot(boldSide.color));
      expect(noneSide.style, BorderStyle.none);
    });

    test('navigationBarTheme.labelTextStyle 继承字体家族与 fontScale', () {
      const config = AppThemeConfig(fontId: 'inter');
      final theme = ThemeDataBuilder.buildLightTheme(null, config: config);
      final expectedFamily = AppFontCatalog.familyFor('inter');
      expect(expectedFamily, 'Inter');

      final labelStyle = theme.navigationBarTheme.labelTextStyle;
      expect(labelStyle, isNotNull);

      final selected = labelStyle!.resolve({WidgetState.selected})!;
      final unselected = labelStyle.resolve(const {})!;

      expect(
        theme.textTheme.labelSmall?.fontFamily,
        expectedFamily,
      );
      expect(selected.fontFamily, expectedFamily);
      expect(unselected.fontFamily, expectedFamily);
      expect(selected.fontFamily, theme.textTheme.labelSmall?.fontFamily);
      expect(selected.fontSize, theme.textTheme.labelSmall?.fontSize);
      expect(unselected.fontSize, theme.textTheme.labelSmall?.fontSize);
      expect(selected.color, theme.colorScheme.primary);
      expect(unselected.color, theme.colorScheme.onSurfaceVariant);

      // fontScale 通过 labelSmall 传递，不写死 fontSize。
      const largeConfig = AppThemeConfig(
        fontId: 'inter',
        fontStyle: AppFontStyle.large,
      );
      final largeTheme =
          ThemeDataBuilder.buildLightTheme(null, config: largeConfig);
      final largeLabel = largeTheme.navigationBarTheme.labelTextStyle!
          .resolve(const {})!;
      expect(largeLabel.fontSize, closeTo(11 * 1.18, 0.001));
      expect(largeLabel.fontFamily, 'Inter');
    });

    test('AppBar 标题为 headlineLarge 22/1.3 且随 fontScale 缩放', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final title = light.appBarTheme.titleTextStyle!;
      expect(title.fontSize, closeTo(22, 0.001));
      expect(title.height, closeTo(1.3, 0.001));
      expect(title.fontWeight, FontWeight.w600);
      expect(light.appBarTheme.centerTitle, isFalse);
      expect(light.appBarTheme.elevation, 0);

      final large = ThemeDataBuilder.buildLightTheme(
        null,
        config: const AppThemeConfig(fontStyle: AppFontStyle.large),
      );
      expect(
        large.appBarTheme.titleTextStyle!.fontSize,
        closeTo(22 * 1.18, 0.001),
      );
      expect(large.appBarTheme.titleTextStyle!.height, closeTo(1.3, 0.001));
    });

    test('TextTheme 符合 Paperlight 字号阶梯且颜色来自 ColorScheme', () {
      final theme = ThemeDataBuilder.buildLightTheme(
        null,
        config: const AppThemeConfig(fontStyle: AppFontStyle.large),
      );
      final t = theme.textTheme;
      final scheme = theme.colorScheme;
      const scale = 1.18;

      expect(t.displayLarge?.fontSize, closeTo(40 * scale, 0.001));
      expect(t.displayLarge?.fontWeight, FontWeight.w700);
      expect(t.displayLarge?.height, closeTo(1.2, 0.001));
      expect(t.displayLarge?.letterSpacing, closeTo(-0.5, 0.001));

      expect(t.displaySmall?.fontSize, closeTo(28 * scale, 0.001));
      expect(t.displaySmall?.letterSpacing, closeTo(-0.3, 0.001));
      expect(t.headlineLarge?.fontSize, closeTo(22 * scale, 0.001));
      expect(t.headlineLarge?.height, closeTo(1.3, 0.001));
      expect(t.headlineLarge?.letterSpacing, closeTo(-0.2, 0.001));
      expect(t.headlineMedium?.fontSize, closeTo(18 * scale, 0.001));
      expect(t.headlineMedium?.height, closeTo(1.35, 0.001));
      expect(t.headlineSmall?.fontSize, closeTo(16 * scale, 0.001));
      expect(t.headlineSmall?.height, closeTo(1.5, 0.001));
      expect(t.titleLarge?.fontSize, closeTo(16 * scale, 0.001));
      expect(t.titleLarge?.fontWeight, FontWeight.w600);
      expect(t.titleMedium?.fontSize, closeTo(15 * scale, 0.001));
      expect(t.titleSmall?.fontSize, closeTo(14 * scale, 0.001));
      expect(t.bodyLarge?.fontSize, closeTo(15 * scale, 0.001));
      expect(t.bodyLarge?.height, closeTo(1.55, 0.001));
      expect(t.bodyMedium?.fontSize, closeTo(14 * scale, 0.001));
      expect(t.bodySmall?.fontSize, closeTo(12 * scale, 0.001));
      expect(t.bodySmall?.height, closeTo(1.6, 0.001));
      expect(t.bodySmall?.letterSpacing, closeTo(0.1, 0.001));
      expect(t.labelLarge?.fontSize, closeTo(14 * scale, 0.001));
      expect(t.labelMedium?.fontSize, closeTo(12 * scale, 0.001));
      expect(t.labelSmall?.fontSize, closeTo(11 * scale, 0.001));

      expect(t.displayLarge?.color, scheme.onSurface);
      expect(t.titleLarge?.color, scheme.onSurface);
      expect(t.bodyMedium?.color, scheme.onSurfaceVariant);
      expect(t.bodySmall?.color, scheme.onSurfaceVariant);
      expect(t.labelSmall?.color, scheme.onSurfaceVariant);

      final dark = ThemeDataBuilder.buildDarkTheme(null);
      expect(dark.textTheme.bodyLarge?.color, dark.colorScheme.onSurface);
      expect(
        dark.textTheme.bodyMedium?.color,
        dark.colorScheme.onSurfaceVariant,
      );
    });

    test('inputDecorationTheme 圆角/颜色/填充符合规范', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final dark = ThemeDataBuilder.buildDarkTheme(null);

      final lightBorder =
          light.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
      expect(lightBorder.borderSide.color, AppColors.inputBorderLight);
      expect(lightBorder.borderRadius, BorderRadius.circular(AppRadius.md));
      expect(lightBorder.borderSide.width, closeTo(0.5, 0.001));
      expect(light.inputDecorationTheme.filled, isTrue);
      expect(
        light.inputDecorationTheme.fillColor,
        light.colorScheme.surfaceContainerHighest,
      );
      expect(
        (light.inputDecorationTheme.focusedBorder! as OutlineInputBorder)
            .borderSide
            .color,
        light.colorScheme.primary,
      );
      expect(
        light.inputDecorationTheme.hintStyle?.color,
        light.colorScheme.onSurfaceVariant,
      );

      final darkBorder =
          dark.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
      expect(darkBorder.borderSide.color, AppColors.inputBorderDark);
      expect(darkBorder.borderRadius, BorderRadius.circular(AppRadius.md));
    });

    test('默认圆角角色与 radiusStyle=square 零圆角', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      expect(_topLeftRadius(_cardShape(light)), 18);
      expect(
        _topLeftRadius(light.dialogTheme.shape!),
        AppRadius.radiusDialog,
      );
      expect(
        _topLeftRadius(light.bottomSheetTheme.shape!),
        AppRadius.radiusSheet,
      );
      expect(
        light.listTileTheme.contentPadding,
        AppSpacing.horizontalLG_verticalMD,
      );
      expect(light.listTileTheme.contentPadding, const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 12,
      ));

      final square = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(radiusStyle: AppRadiusStyle.square),
      );
      expect(_cardShape(square).side.style, isNot(BorderStyle.none));
      expect(_topLeftRadius(_cardShape(square)), 0);
      expect(_topLeftRadius(square.dialogTheme.shape!), 0);
      expect(_topLeftRadius(square.bottomSheetTheme.shape!), 0);
      expect(
        (square.inputDecorationTheme.enabledBorder! as OutlineInputBorder)
            .borderRadius,
        BorderRadius.zero,
      );

      // 胶囊类（Chip）始终全圆角，不受 radiusScale 影响。
      final chipShape = square.chipTheme.shape! as RoundedRectangleBorder;
      expect(chipShape.borderRadius, BorderRadius.circular(AppRadius.circle));
    });
  });
}
