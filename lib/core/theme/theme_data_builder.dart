import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_page_transitions.dart';
import 'package:gstore/core/theme/app_theme_config.dart';

/// Builder for creating app themes with design tokens
///
/// 设计规范已完全集成到主题系统中
/// 使用时通过 Theme.of(context) 获取，无需硬编码
///
/// 示例：
/// ```dart
/// // 文字样式 - 自动适配亮暗主题
/// Text('标题', style: Theme.of(context).textTheme.titleLarge)
/// Text('正文', style: Theme.of(context).textTheme.bodyMedium)
///
/// // 颜色 - 自动适配亮暗主题
/// Container(color: Theme.of(context).colorScheme.primary)
/// Text('主要文字', style: TextStyle(color: Theme.of(context).colorScheme.onSurface))
/// ```
class ThemeDataBuilder {
  ThemeDataBuilder._();

  // ========== 文字主题构建 ==========

  /// 构建完整的 TextTheme（Paperlight 字号阶梯）。
  ///
  /// 只负责字号/字重/行高/字距（字号乘以 `fontScale`），颜色统一取自
  /// [ColorScheme]（onSurface / onSurfaceVariant）。
  static TextTheme _buildTextTheme(
    ColorScheme colorScheme,
    double fontScale,
  ) {
    final textPrimary = colorScheme.onSurface;
    final textSecondary = colorScheme.onSurfaceVariant;

    TextStyle style({
      required double size,
      required FontWeight weight,
      required double height,
      double letterSpacing = 0,
      Color? color,
    }) {
      return TextStyle(
        fontSize: size * fontScale,
        fontWeight: weight,
        height: height,
        letterSpacing: letterSpacing,
        color: color ?? textPrimary,
      );
    }

    return TextTheme(
      // ========== Display 系列 ==========
      displayLarge: style(
        size: 40,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: -0.5,
      ),
      displayMedium: style(
        size: 32,
        weight: FontWeight.w700,
        height: 1.2,
      ),
      displaySmall: style(
        size: 28,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: -0.3,
      ),

      // ========== Headline 系列 ==========
      headlineLarge: style(
        size: 22,
        weight: FontWeight.w600,
        height: 1.3,
        letterSpacing: -0.2,
      ),
      headlineMedium: style(
        size: 18,
        weight: FontWeight.w600,
        height: 1.35,
      ),
      headlineSmall: style(
        size: 16,
        weight: FontWeight.w500,
        height: 1.5,
      ),

      // ========== Title 系列 ==========
      titleLarge: style(
        size: 16,
        weight: FontWeight.w600,
        height: 1.4,
      ),
      titleMedium: style(
        size: 15,
        weight: FontWeight.w500,
        height: 1.4,
      ),
      titleSmall: style(
        size: 14,
        weight: FontWeight.w600,
        height: 1.4,
      ),

      // ========== Body 系列 ==========
      bodyLarge: style(
        size: 15,
        weight: FontWeight.w400,
        height: 1.55,
      ),
      bodyMedium: style(
        size: 14,
        weight: FontWeight.w400,
        height: 1.55,
        color: textSecondary,
      ),
      bodySmall: style(
        size: 12,
        weight: FontWeight.w400,
        height: 1.6,
        letterSpacing: 0.1,
        color: textSecondary,
      ),

      // ========== Label 系列 ==========
      labelLarge: style(
        size: 14,
        weight: FontWeight.w500,
        height: 1.3,
        letterSpacing: 0.1,
      ),
      labelMedium: style(
        size: 12,
        weight: FontWeight.w500,
        height: 1.3,
        letterSpacing: 0.2,
        color: textSecondary,
      ),
      labelSmall: style(
        size: 11,
        weight: FontWeight.w500,
        height: 1.3,
        letterSpacing: 0.4,
        color: textSecondary,
      ),
    );
  }

  // ========== 颜色辅助方法 ==========

  /// 根据缩放系数获取圆角值（0 档返回 0，确保直角风格生效）
  static double _getRadiusValue(double baseRadius, double scale) {
    if (scale == 0) return 0;
    if (scale == 1) return baseRadius;
    return baseRadius * scale;
  }

  /// 构建全局输入框装饰主题：边框颜色统一走设计令牌/语义色。
  static InputDecorationTheme _buildInputDecorationTheme({
    required ColorScheme colorScheme,
    required TextTheme textTheme,
    required double radiusScale,
    required double borderWidth,
    required bool borderNone,
    required Color enabledBorderColor,
  }) {
    final radius = BorderRadius.circular(
      _getRadiusValue(AppRadius.radiusInput, radiusScale),
    );
    BorderSide side(Color color, double width) => borderNone
        ? BorderSide.none
        : BorderSide(color: color, width: width);
    OutlineInputBorder border(BorderSide borderSide) => OutlineInputBorder(
          borderRadius: radius,
          borderSide: borderSide,
        );

    return InputDecorationTheme(
      contentPadding: AppSpacing.allMD,
      border: border(side(enabledBorderColor, borderWidth)),
      enabledBorder: border(side(enabledBorderColor, borderWidth)),
      focusedBorder: border(side(colorScheme.primary, borderWidth * 2)),
      errorBorder: border(side(colorScheme.error, borderWidth)),
      focusedErrorBorder: border(
        side(colorScheme.error, borderWidth * 2),
      ),
      disabledBorder: border(
        side(enabledBorderColor.withValues(alpha: 0.5), borderWidth),
      ),
      filled: true,
      fillColor: colorScheme.surfaceContainerHighest,
      hintStyle: textTheme.bodyMedium?.copyWith(
        color: colorScheme.onSurfaceVariant,
      ),
    );
  }

  // ========== 完整主题构建 ==========

  /// 统一的亮/暗主题构建实现（消除亮暗漂移）。
  static ThemeData _buildTheme({
    required Brightness brightness,
    ColorScheme? dynamicColorScheme,
    AppThemeConfig? config,
  }) {
    config ??= AppThemeConfig.default_;
    final isDark = brightness == Brightness.dark;

    final colorScheme = ColorSchemeGenerator.generate(
      brightness: brightness,
      config: config,
      dynamicColorScheme: dynamicColorScheme,
    );

    final fontScale = config.fontScale;
    final radiusScale = config.radiusScale;
    final borderWidth = config.borderWidth;
    final borderOpacity = config.borderOpacity;
    // 无边框档：BorderSide(width:0) 会渲染 hairline 细线，需用 BorderSide.none 真无边框
    final borderNone = config.borderStyle == AppBorderStyle.none;

    final fontFamily = AppFontCatalog.familyFor(config.fontId);
    final textTheme = _buildTextTheme(
      colorScheme,
      fontScale,
    ).apply(fontFamily: fontFamily);

    final surfaceCanvas = colorScheme.surfaceCanvas;
    final borderColor =
        colorScheme.outlineVariant.withValues(alpha: borderOpacity);

    return ThemeData(
      colorScheme: colorScheme,
      useMaterial3: true,
      brightness: brightness,
      fontFamily: fontFamily,
      textTheme: textTheme, // 完整的文字主题
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: SlidePageTransitionsBuilder(),
        },
      ),
      extensions: <ThemeExtension<dynamic>>[
        isDark ? GStoreStatusColors.dark : GStoreStatusColors.light,
      ],

      // 页面底 = L0 Canvas（亮=surfaceContainerLowest，暗=surface）
      scaffoldBackgroundColor: surfaceCanvas,

      // App bar theme - 扁平化，底色与页面一致
      appBarTheme: AppBarTheme(
        centerTitle: false, // 标题左对齐
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: surfaceCanvas,
        foregroundColor: colorScheme.onSurface,
        titleTextStyle: textTheme.headlineLarge,
        systemOverlayStyle: isDark
            ? const SystemUiOverlayStyle(
                statusBarBrightness: Brightness.dark,
                statusBarIconBrightness: Brightness.light,
              )
            : const SystemUiOverlayStyle(
                statusBarBrightness: Brightness.light,
                statusBarIconBrightness: Brightness.dark,
              ),
      ),

      // Card theme - 扁平化，L1 卡片底色 + 统一发丝描边
      cardTheme: CardThemeData(
        elevation: 0,
        color: colorScheme.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            _getRadiusValue(AppRadius.radiusCard, radiusScale),
          ),
          side: borderNone
              ? BorderSide.none
              : BorderSide(
                  color: borderColor,
                  width: borderWidth,
                ),
        ),
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.all(0),
      ),

      // Navigation bar theme
      navigationBarTheme: NavigationBarThemeData(
        // 磨砂胶囊底色：亮色 surface@82%，暗色 surfaceContainerHighest@90%
        backgroundColor: isDark
            ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.90)
            : colorScheme.surface.withValues(alpha: 0.82),
        elevation: 0,
        height: 80,
        indicatorColor: colorScheme.primaryContainer,
        // 统一所有 tab 图标颜色（含自定义字体图标）
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          final base = textTheme.labelSmall ?? const TextStyle();
          return base.copyWith(
            color: selected
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant,
          );
        }),
      ),

      // Navigation rail theme (for larger screens)
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surfaceCanvas,
        elevation: 0,
      ),

      // Elevated button theme - 扁平化
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: AppSpacing.onlyHorizontalMD,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              _getRadiusValue(AppRadius.radiusButton, radiusScale),
            ),
          ),
          textStyle: textTheme.labelLarge,
          foregroundColor: colorScheme.onPrimary,
          backgroundColor: colorScheme.primary,
        ),
      ),

      // Outlined button theme
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: AppSpacing.onlyHorizontalMD,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              _getRadiusValue(AppRadius.radiusButton, radiusScale),
            ),
          ),
          textStyle: textTheme.labelLarge,
          foregroundColor: colorScheme.primary,
          side: borderNone
              ? BorderSide.none
              : BorderSide(
                  color: colorScheme.outline,
                  width: borderWidth,
                ),
        ),
      ),

      // Segmented button theme - 分段选择器保留最小边框（无边框档 0.5 细线，分段可识别）
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.all<BorderSide>(
            BorderSide(
              color: borderNone
                  ? colorScheme.outlineVariant
                  : colorScheme.outline,
              width: borderWidth < 0.5 ? 0.5 : borderWidth,
            ),
          ),
        ),
      ),

      // Text button theme
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: AppSpacing.onlyHorizontalMD,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              _getRadiusValue(AppRadius.radiusButton, radiusScale),
            ),
          ),
          textStyle: textTheme.labelLarge,
          foregroundColor: colorScheme.primary,
        ),
      ),

      // Input decoration theme
      inputDecorationTheme: _buildInputDecorationTheme(
        colorScheme: colorScheme,
        textTheme: textTheme,
        radiusScale: radiusScale,
        borderWidth: borderWidth,
        borderNone: borderNone,
        enabledBorderColor: isDark
            ? AppColors.inputBorderDark
            : AppColors.inputBorderLight,
      ),

      // Dialog theme - 暖层令牌
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            _getRadiusValue(AppRadius.radiusDialog, radiusScale),
          ),
        ),
        elevation: 0,
        backgroundColor: colorScheme.surfaceCard,
        titleTextStyle: textTheme.headlineSmall,
        contentTextStyle: textTheme.bodyMedium,
      ),

      // Bottom sheet theme - 暖层令牌，顶部圆角 = sheet(28) * radiusScale
      bottomSheetTheme: BottomSheetThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(
              _getRadiusValue(AppRadius.radiusSheet, radiusScale),
            ),
          ),
        ),
        elevation: 0,
        backgroundColor: colorScheme.surfaceOverlay,
        modalBackgroundColor: colorScheme.surfaceOverlay,
        clipBehavior: Clip.antiAlias,
      ),

      // Divider theme
      dividerTheme: DividerThemeData(
        thickness: borderWidth,
        space: 1,
        color: borderColor,
      ),

      // ListTile theme - 扁平化
      listTileTheme: ListTileThemeData(
        contentPadding: AppSpacing.horizontalLG_verticalMD,
        // 列表行点击/焦点高亮直接铺满整行矩形区域，不使用圆角裁剪。
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
        titleTextStyle: textTheme.titleMedium,
        subtitleTextStyle: textTheme.bodySmall,
      ),

      // Chip theme - 胶囊圆角（full 始终 999）
      chipTheme: ChipThemeData(
        labelStyle: textTheme.labelMedium,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.allCircle,
          side: BorderSide.none,
        ),
        elevation: 0,
        backgroundColor: colorScheme.surfaceContainerHighest,
        selectedColor: colorScheme.primaryContainer,
        // 选中态用背景高亮表达，不追加默认对勾。
        showCheckmark: false,
      ),

      // Snack bar theme - 扁平化
      snackBarTheme: SnackBarThemeData(
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: colorScheme.onSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            _getRadiusValue(AppRadius.lg, radiusScale),
          ),
        ),
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        backgroundColor: colorScheme.surfaceContainerHigh,
      ),

      // Floating action button theme - 扁平化
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        elevation: 0,
        highlightElevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            _getRadiusValue(AppRadius.lg, radiusScale),
          ),
        ),
      ),

      // Switch theme - 扁平化
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return colorScheme.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primaryContainer;
          }
          return colorScheme.surfaceContainerHighest;
        }),
      ),

      // Checkbox theme - 扁平化
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return Colors.transparent;
        }),
        checkColor: WidgetStateProperty.all(colorScheme.onPrimary),
        side: BorderSide(
          color: colorScheme.outline,
          width: borderWidth,
        ),
      ),

      // Radio theme - 扁平化
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return Colors.transparent;
        }),
      ),
    );
  }

  /// Build light theme using unified color scheme generation.
  static ThemeData buildLightTheme(
    ColorScheme? dynamicColorScheme, {
    AppThemeConfig? config,
  }) {
    return _buildTheme(
      brightness: Brightness.light,
      dynamicColorScheme: dynamicColorScheme,
      config: config,
    );
  }

  /// Build dark theme using unified color scheme generation.
  static ThemeData buildDarkTheme(
    ColorScheme? dynamicColorScheme, {
    AppThemeConfig? config,
  }) {
    return _buildTheme(
      brightness: Brightness.dark,
      dynamicColorScheme: dynamicColorScheme,
      config: config,
    );
  }
}
