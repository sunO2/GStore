import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

void main() {
  group('AppFontCatalog', () {
    test('system 默认字体与未知 id 回落', () {
      expect(AppFontCatalog.systemFontId, 'system');
      expect(AppFontCatalog.options.first.id, AppFontCatalog.systemFontId);
      expect(AppFontCatalog.options.first.family, isNull);
      expect(AppFontCatalog.options.first.downloadable, isFalse);
      expect(AppFontCatalog.options.first.licenseName, '系统字体');
      expect(AppFontCatalog.options.first.url, isNull);
      expect(AppFontCatalog.options.first.sha256, isNull);
      expect(AppFontCatalog.byId(null).id, 'system');
      expect(AppFontCatalog.byId('').id, 'system');
      expect(AppFontCatalog.byId('not_a_font').id, 'system');
      expect(AppFontCatalog.familyFor('system'), isNull);
      expect(AppFontCatalog.familyFor('not_a_font'), isNull);
    });

    test('包含 system + 4 个在线开源西文字体且 id/family 唯一', () {
      expect(AppFontCatalog.options.map((o) => o.id).toList(), <String>[
        'system',
        'ubuntu',
        'jetbrains_mono',
        'roboto',
        'inter',
      ]);
      final ids = AppFontCatalog.options.map((o) => o.id).toSet();
      final families = AppFontCatalog.options
          .map((o) => o.family)
          .whereType<String>()
          .toSet();
      expect(ids.length, AppFontCatalog.options.length);
      expect(families.length, 4);
      expect(
        families,
        containsAll(<String>['Ubuntu', 'JetBrainsMono', 'Roboto', 'Inter']),
      );
    });

    test('字体预览文案与说明非空', () {
      for (final option in AppFontCatalog.options) {
        expect(option.previewText.trim(), isNotEmpty);
        expect(option.displayName.trim(), isNotEmpty);
        expect(option.description.trim(), isNotEmpty);
      }
    });

    test('可下载字体具备中文说明、许可证、固定 HTTPS URL、大小与 SHA-256', () {
      final shaPattern = RegExp(r'^[0-9a-f]{64}$');
      final expectedSizes = <String, int>{
        'ubuntu': 351884,
        'jetbrains_mono': 187208,
        'roboto': 488584,
        'inter': 876576,
      };
      final downloadable = AppFontCatalog.options
          .where((o) => o.downloadable)
          .toList();
      expect(downloadable.length, 4);

      for (final option in downloadable) {
        expect(option.family, isNotNull);
        expect(option.url, isNotNull);
        expect(option.fileName, isNotNull);
        expect(option.fileName, endsWith('.ttf'));
        expect(option.sizeBytes, expectedSizes[option.id]);
        expect(option.sha256, matches(shaPattern));
        expect(option.licenseName, isNotEmpty);
        expect(option.licenseUrl, isNotNull);
        expect(option.licenseUrl, startsWith('https://'));
        if (option.id == 'ubuntu') {
          expect(option.licenseName, 'Ubuntu Font Licence 1.0');
          expect(option.licenseUrl, endsWith('/LICENCE.txt'));
        } else {
          expect(option.licenseName, 'SIL OFL 1.1');
          expect(option.licenseUrl, endsWith('/OFL.txt'));
        }
        expect(option.description, isNotEmpty);
        expect(AppFontCatalog.byId(option.id).id, option.id);
        expect(AppFontCatalog.familyFor(option.id), option.family);

        final uri = Uri.parse(option.url!);
        expect(uri.scheme, 'https');
        expect(uri.host, 'raw.githubusercontent.com');
        expect(uri.path, startsWith('/google/fonts/main/'));
      }
    });

    test('四个在线字体的 URL / size / SHA-256 与校验值一致', () {
      final ubuntu = AppFontCatalog.byId('ubuntu');
      expect(
        ubuntu.url,
        'https://raw.githubusercontent.com/google/fonts/main/ufl/ubuntu/Ubuntu-Regular.ttf',
      );
      expect(
        ubuntu.sha256,
        '3128df86a31805618436d0ae5651ba4285d0c9de0a39057d025f64ee33bceb64',
      );

      final jetBrains = AppFontCatalog.byId('jetbrains_mono');
      expect(
        jetBrains.url,
        'https://raw.githubusercontent.com/google/fonts/main/ofl/jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf',
      );
      expect(
        jetBrains.sha256,
        '48715a42ec242c21e9f02692891e147d022299a52e48d5e413e1a942193ffeda',
      );

      final roboto = AppFontCatalog.byId('roboto');
      expect(
        roboto.url,
        'https://raw.githubusercontent.com/google/fonts/main/ofl/roboto/Roboto%5Bwdth%2Cwght%5D.ttf',
      );
      expect(
        roboto.sha256,
        'd7598e12c5dbef095ff8272cfc55da0250bd07fbdecbac8a530b9b277872a134',
      );

      final inter = AppFontCatalog.byId('inter');
      expect(
        inter.url,
        'https://raw.githubusercontent.com/google/fonts/main/ofl/inter/Inter%5Bopsz%2Cwght%5D.ttf',
      );
      expect(
        inter.sha256,
        '29160a80ff49ddcab2c97711247e08b1fab27a484a329ce8b813d820dc559031',
      );
    });
  });

  group('ThemeDataBuilder 字体与输入框边框', () {
    OutlineInputBorder borderOf(InputBorder? border) =>
        border! as OutlineInputBorder;

    test('系统默认字体不覆盖 fontFamily（保留平台默认字体）', () {
      final light = ThemeDataBuilder.buildLightTheme(null);
      final dark = ThemeDataBuilder.buildDarkTheme(null);
      final defaultLight = ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
      );
      final defaultDark = ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
      );
      expect(
        light.textTheme.bodyMedium?.fontFamily,
        defaultLight.textTheme.bodyMedium?.fontFamily,
      );
      expect(
        light.textTheme.titleLarge?.fontFamily,
        defaultLight.textTheme.titleLarge?.fontFamily,
      );
      expect(
        dark.textTheme.bodyMedium?.fontFamily,
        defaultDark.textTheme.bodyMedium?.fontFamily,
      );
      expect(
        dark.textTheme.titleLarge?.fontFamily,
        defaultDark.textTheme.titleLarge?.fontFamily,
      );
      expect(light.textTheme.bodyMedium?.fontFamily, isNot('Ubuntu'));
      expect(dark.textTheme.bodyMedium?.fontFamily, isNot('Ubuntu'));
    });

    test('下载字体在 light/dark 均应用 fontFamily；未知 id 回落系统', () {
      const config = AppThemeConfig(fontId: 'ubuntu');
      final light = ThemeDataBuilder.buildLightTheme(null, config: config);
      final dark = ThemeDataBuilder.buildDarkTheme(null, config: config);
      for (final theme in <ThemeData>[light, dark]) {
        expect(theme.textTheme.bodyMedium?.fontFamily, 'Ubuntu');
        expect(theme.textTheme.titleLarge?.fontFamily, 'Ubuntu');
        expect(theme.textTheme.displayLarge?.fontFamily, 'Ubuntu');
        expect(theme.textTheme.labelSmall?.fontFamily, 'Ubuntu');
      }

      const unknown = AppThemeConfig(fontId: 'not_a_font');
      final systemLight = ThemeDataBuilder.buildLightTheme(null);
      final systemDark = ThemeDataBuilder.buildDarkTheme(null);
      expect(
        ThemeDataBuilder.buildLightTheme(
          null,
          config: unknown,
        ).textTheme.bodyMedium?.fontFamily,
        systemLight.textTheme.bodyMedium?.fontFamily,
      );
      expect(
        ThemeDataBuilder.buildDarkTheme(
          null,
          config: unknown,
        ).textTheme.bodyMedium?.fontFamily,
        systemDark.textTheme.bodyMedium?.fontFamily,
      );
    });

    test('light inputDecorationTheme 使用 inputBorderLight / primary / error / disabled', () {
      final theme = ThemeDataBuilder.buildLightTheme(null);
      final scheme = theme.colorScheme;
      final input = theme.inputDecorationTheme;

      final border = borderOf(input.border);
      final enabled = borderOf(input.enabledBorder);
      final focused = borderOf(input.focusedBorder);
      final error = borderOf(input.errorBorder);
      final focusedError = borderOf(input.focusedErrorBorder);
      final disabled = borderOf(input.disabledBorder);

      expect(border.borderSide.color, AppColors.inputBorderLight);
      expect(enabled.borderSide.color, AppColors.inputBorderLight);
      expect(border.borderSide.width, closeTo(0.5, 0.001));
      expect(enabled.borderSide.width, closeTo(0.5, 0.001));
      expect(focused.borderSide.color, scheme.primary);
      expect(focused.borderSide.width, closeTo(1.0, 0.001));
      expect(error.borderSide.color, scheme.error);
      expect(error.borderSide.width, closeTo(0.5, 0.001));
      expect(focusedError.borderSide.color, scheme.error);
      expect(
        disabled.borderSide.color,
        AppColors.inputBorderLight.withValues(alpha: 0.5),
      );
      expect(disabled.borderSide.width, closeTo(0.5, 0.001));
      expect(input.filled, isTrue);
      expect(input.fillColor, scheme.surfaceContainerHighest);
    });

    test('dark inputDecorationTheme 使用 inputBorderDark / primary / error / disabled', () {
      final theme = ThemeDataBuilder.buildDarkTheme(null);
      final scheme = theme.colorScheme;
      final input = theme.inputDecorationTheme;

      final border = borderOf(input.border);
      final enabled = borderOf(input.enabledBorder);
      final focused = borderOf(input.focusedBorder);
      final error = borderOf(input.errorBorder);
      final disabled = borderOf(input.disabledBorder);

      expect(border.borderSide.color, AppColors.inputBorderDark);
      expect(enabled.borderSide.color, AppColors.inputBorderDark);
      expect(focused.borderSide.color, scheme.primary);
      expect(error.borderSide.color, scheme.error);
      expect(
        disabled.borderSide.color,
        AppColors.inputBorderDark.withValues(alpha: 0.5),
      );
      expect(input.filled, isTrue);
      expect(input.fillColor, scheme.surfaceContainerHighest);
    });

    test('borderStyle=none 时全部输入框边框为 BorderSide.none，radiusScale 生效', () {
      const noneConfig = AppThemeConfig(borderStyle: AppBorderStyle.none);
      final theme = ThemeDataBuilder.buildDarkTheme(null, config: noneConfig);
      final input = theme.inputDecorationTheme;
      for (final sideBorder in <InputBorder?>[
        input.border,
        input.enabledBorder,
        input.focusedBorder,
        input.errorBorder,
        input.focusedErrorBorder,
        input.disabledBorder,
      ]) {
        expect(borderOf(sideBorder).borderSide.style, BorderStyle.none);
      }

      const rounded = AppThemeConfig(radiusStyle: AppRadiusStyle.circular);
      final roundedTheme = ThemeDataBuilder.buildLightTheme(
        null,
        config: rounded,
      );
      final radius = borderOf(roundedTheme.inputDecorationTheme.border)
          .borderRadius
          .resolve(TextDirection.ltr)
          .topLeft;
      // Paperlight：输入框圆角角色为 radiusInput(md=14)，circular 档放大 1.75 倍。
      expect(radius.x, closeTo(AppRadius.radiusInput * 1.75, 0.001));
    });
  });
}
