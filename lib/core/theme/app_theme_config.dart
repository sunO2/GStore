import 'package:flutter/material.dart';

import 'package:gstore/core/theme/app_font_catalog.dart';

/// 单个主题预设色。
class AppColorPreset {
  final String name;
  final Color color;

  const AppColorPreset(this.name, this.color);
}

/// 主题预设色板（Paperlight 8 色）。
class AppColorPresets {
  AppColorPresets._();

  /// 默认种子色：钴蓝。
  static const Color defaultSeed = Color(0xFF2563EB);

  static const List<AppColorPreset> values = <AppColorPreset>[
    AppColorPreset('钴蓝', Color(0xFF2563EB)),
    AppColorPreset('青绿', Color(0xFF0D9488)),
    AppColorPreset('翠绿', Color(0xFF16A34A)),
    AppColorPreset('琥珀', Color(0xFFD97706)),
    AppColorPreset('朱红', Color(0xFFDC2626)),
    AppColorPreset('玫紫', Color(0xFFBE185D)),
    AppColorPreset('靛紫', Color(0xFF7C3AED)),
    AppColorPreset('石墨', Color(0xFF475569)),
  ];
}

/// 主题模式枚举
enum AppThemeMode {
  /// 跟随系统
  system,

  /// 浅色模式
  light,

  /// 深色模式
  dark;

  String get displayName {
    switch (this) {
      case AppThemeMode.system:
        return '跟随系统';
      case AppThemeMode.light:
        return '浅色模式';
      case AppThemeMode.dark:
        return '深色模式';
    }
  }

  ThemeMode toThemeMode() {
    switch (this) {
      case AppThemeMode.system:
        return ThemeMode.system;
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
        return ThemeMode.dark;
    }
  }

  static AppThemeMode fromThemeMode(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return AppThemeMode.system;
      case ThemeMode.light:
        return AppThemeMode.light;
      case ThemeMode.dark:
        return AppThemeMode.dark;
    }
  }
}

/// 自定义主题配置
///
/// 支持自定义主题颜色、字体风格、圆角等
/// 所有配置项都有默认值，null 表示使用动态色或设计令牌
class AppThemeConfig {
  /// 是否使用自定义颜色（false = 使用壁纸动态色）
  final bool useCustomColors;

  /// 自定义主色种子颜色
  final Color? seedColor;

  /// 自定义主色（直接设置，不生成调色板）
  final Color? primaryColor;

  /// 自定义次要色
  final Color? secondaryColor;

  /// 自定义第三色
  final Color? tertiaryColor;

  /// 字体风格
  final AppFontStyle fontStyle;

  /// 字体家族 id（默认 'system' 使用系统字体；下载字体见 AppFontCatalog）
  final String fontId;

  /// 圆角风格
  final AppRadiusStyle radiusStyle;

  /// 边框风格
  final AppBorderStyle borderStyle;

  /// 纸张纹理模式（Paperlight：冷纸底 + 静态高斯噪声颗粒）
  final AppPaperTexture paperTexture;

  /// 纸张纹理强度倍率：0 = 无颗粒，1 = 标准，2 = 最强（调节范围 0~2）。
  final double paperTextureIntensity;

  /// 纸张纹理强度范围与默认值。
  static const double paperTextureIntensityMin = 0.0;
  static const double paperTextureIntensityMax = 2.0;
  static const double paperTextureIntensityDefault = 1.0;

  /// 规范化纸张纹理强度（NaN/Infinity 回落默认值，越界夹到范围）。
  static double normalizePaperTextureIntensity(Object? raw) {
    final value = raw is num ? raw.toDouble() : null;
    if (value == null || !value.isFinite) {
      return paperTextureIntensityDefault;
    }
    return value
        .clamp(paperTextureIntensityMin, paperTextureIntensityMax)
        .toDouble();
  }

  const AppThemeConfig({
    this.useCustomColors = false,
    this.seedColor,
    this.primaryColor,
    this.secondaryColor,
    this.tertiaryColor,
    this.fontStyle = AppFontStyle.standard,
    this.fontId = AppFontCatalog.systemFontId,
    this.radiusStyle = AppRadiusStyle.default_,
    this.borderStyle = AppBorderStyle.light,
    this.paperTexture = AppPaperTexture.canvas,
    this.paperTextureIntensity = paperTextureIntensityDefault,
  });

  /// 默认配置（使用动态色）
  static const AppThemeConfig default_ = AppThemeConfig();

  /// 从 JSON 创建
  factory AppThemeConfig.fromJson(Map<String, dynamic> json) {
    return AppThemeConfig(
      useCustomColors: json['useCustomColors'] ?? false,
      seedColor: json['seedColor'] != null
          ? Color(int.parse(json['seedColor'], radix: 16))
          : null,
      primaryColor: json['primaryColor'] != null
          ? Color(int.parse(json['primaryColor'], radix: 16))
          : null,
      secondaryColor: json['secondaryColor'] != null
          ? Color(int.parse(json['secondaryColor'], radix: 16))
          : null,
      tertiaryColor: json['tertiaryColor'] != null
          ? Color(int.parse(json['tertiaryColor'], radix: 16))
          : null,
      fontStyle:
          AppFontStyle.values[json['fontStyle'] ?? AppFontStyle.standard.index],
      fontId: AppFontCatalog.byId(
        json['fontId'] is String ? json['fontId'] as String : null,
      ).id,
      radiusStyle: AppRadiusStyle.values[json['radiusStyle'] ?? 0],
      borderStyle: AppBorderStyle
          .values[json['borderStyle'] ?? AppBorderStyle.light.index],
      paperTexture: AppPaperTexture
          .values[json['paperTexture'] ?? AppPaperTexture.canvas.index],
      paperTextureIntensity: normalizePaperTextureIntensity(
        json['paperTextureIntensity'],
      ),
    );
  }

  /// 转换为 JSON
  Map<String, dynamic> toJson() {
    return {
      'useCustomColors': useCustomColors,
      'seedColor': seedColor?.toARGB32().toRadixString(16).padLeft(8, '0'),
      'primaryColor': primaryColor
          ?.toARGB32()
          .toRadixString(16)
          .padLeft(8, '0'),
      'secondaryColor': secondaryColor
          ?.toARGB32()
          .toRadixString(16)
          .padLeft(8, '0'),
      'tertiaryColor': tertiaryColor
          ?.toARGB32()
          .toRadixString(16)
          .padLeft(8, '0'),
      'fontStyle': fontStyle.index,
      'fontId': fontId,
      'radiusStyle': radiusStyle.index,
      'borderStyle': borderStyle.index,
      'paperTexture': paperTexture.index,
      'paperTextureIntensity': paperTextureIntensity,
    };
  }

  /// 复制并修改部分属性
  AppThemeConfig copyWith({
    bool? useCustomColors,
    Color? seedColor,
    Color? primaryColor,
    Color? secondaryColor,
    Color? tertiaryColor,
    AppFontStyle? fontStyle,
    String? fontId,
    AppRadiusStyle? radiusStyle,
    AppBorderStyle? borderStyle,
    AppPaperTexture? paperTexture,
    double? paperTextureIntensity,
  }) {
    return AppThemeConfig(
      useCustomColors: useCustomColors ?? this.useCustomColors,
      seedColor: seedColor ?? this.seedColor,
      primaryColor: primaryColor ?? this.primaryColor,
      secondaryColor: secondaryColor ?? this.secondaryColor,
      tertiaryColor: tertiaryColor ?? this.tertiaryColor,
      fontStyle: fontStyle ?? this.fontStyle,
      fontId: fontId ?? this.fontId,
      radiusStyle: radiusStyle ?? this.radiusStyle,
      borderStyle: borderStyle ?? this.borderStyle,
      paperTexture: paperTexture ?? this.paperTexture,
      paperTextureIntensity:
          paperTextureIntensity ?? this.paperTextureIntensity,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppThemeConfig &&
        other.useCustomColors == useCustomColors &&
        other.seedColor == seedColor &&
        other.primaryColor == primaryColor &&
        other.secondaryColor == secondaryColor &&
        other.tertiaryColor == tertiaryColor &&
        other.fontStyle == fontStyle &&
        other.fontId == fontId &&
        other.radiusStyle == radiusStyle &&
        other.borderStyle == borderStyle &&
        other.paperTexture == paperTexture &&
        other.paperTextureIntensity == paperTextureIntensity;
  }

  @override
  int get hashCode {
    return Object.hash(
      useCustomColors,
      seedColor,
      primaryColor,
      secondaryColor,
      tertiaryColor,
      fontStyle,
      fontId,
      radiusStyle,
      borderStyle,
      paperTexture,
      paperTextureIntensity,
    );
  }
}

/// 字体风格枚举
enum AppFontStyle {
  /// 默认（设计令牌）
  default_,

  /// 紧凑（小字号，紧凑行高）
  compact,

  /// 标准（默认）
  standard,

  /// 宽松（大字号，宽松行高）
  spacious,

  /// 大号（无障碍）
  large,
}

/// 圆角风格枚举
enum AppRadiusStyle {
  /// 默认（设计令牌）
  default_,

  /// 方形（无圆角）
  square,

  /// 轻微圆角（小圆角）
  slight,

  /// 标准（默认）
  standard,

  /// 圆润（大圆角）
  rounded,

  /// 圆形（最大圆角）
  circular,
}

/// 纸张纹理模式（Paperlight 轻纸背景）
enum AppPaperTexture {
  /// 关闭
  off,

  /// 仅画布纸纹：冷纸底 + 颗粒在页面内容之下（FluxDown 风格，文字最锐利）
  canvas,

  /// 全局极淡叠加：颗粒覆盖全界面（卡片与弹层也带一点纸感）
  overlay;

  String get displayName {
    switch (this) {
      case AppPaperTexture.off:
        return '关闭';
      case AppPaperTexture.canvas:
        return '画布纸纹';
      case AppPaperTexture.overlay:
        return '全局叠加';
    }
  }
}

/// 边框风格枚举
enum AppBorderStyle {
  /// 默认（设计令牌）
  default_,

  /// 无边框
  none,

  /// 轻细（细边框，低透明度）
  light,

  /// 标准（默认）
  standard,

  /// 粗犷（粗边框，高透明度）
  bold,
}

/// 主题配置扩展
extension AppThemeConfigExtension on AppThemeConfig {
  /// 获取缩放系数
  double get fontScale {
    switch (fontStyle) {
      case AppFontStyle.default_:
      case AppFontStyle.standard:
        return 1.0;
      case AppFontStyle.compact:
        return 0.94;
      case AppFontStyle.spacious:
        return 1.08;
      case AppFontStyle.large:
        return 1.18;
    }
  }

  /// 获取圆角缩放系数
  double get radiusScale {
    switch (radiusStyle) {
      case AppRadiusStyle.default_:
      case AppRadiusStyle.standard:
        return 1.0;
      case AppRadiusStyle.square:
        return 0.0;
      case AppRadiusStyle.slight:
        return 0.65;
      case AppRadiusStyle.rounded:
        return 1.35;
      case AppRadiusStyle.circular:
        return 1.75;
    }
  }

  /// 获取边框宽度
  double get borderWidth {
    switch (borderStyle) {
      case AppBorderStyle.default_:
      case AppBorderStyle.standard:
        return 1.0;
      case AppBorderStyle.none:
        return 0.0;
      case AppBorderStyle.light:
        return 0.5;
      case AppBorderStyle.bold:
        return 1.5;
    }
  }

  /// 获取边框透明度
  double get borderOpacity {
    switch (borderStyle) {
      case AppBorderStyle.default_:
      case AppBorderStyle.standard:
        return 0.6;
      case AppBorderStyle.none:
        return 0.0;
      case AppBorderStyle.light:
        return 0.3;
      case AppBorderStyle.bold:
        return 0.7;
    }
  }
}

/// ColorScheme 生成器（全应用统一入口）。
///
/// [ThemeDataBuilder] 与主题设置预览均通过本方法生成 ColorScheme，确保
/// 默认种子、自定义色与动态色优先级完全一致。
class ColorSchemeGenerator {
  ColorSchemeGenerator._();

  /// 生成 ColorScheme。
  ///
  /// 优先级：
  /// - `useCustomColors && primaryColor != null`：以 primaryColor 为种子，
  ///   并覆盖 secondary/tertiary；
  /// - `useCustomColors && seedColor != null`：以 seedColor 为种子；
  /// - 否则优先使用动态色 [dynamicColorScheme]，无动态色时回退到
  ///   [AppColorPresets.defaultSeed]（钴蓝）。
  static ColorScheme generate({
    required Brightness brightness,
    required AppThemeConfig config,
    ColorScheme? dynamicColorScheme,
  }) {
    if (config.useCustomColors) {
      if (config.primaryColor != null) {
        return ColorScheme.fromSeed(
          seedColor: config.primaryColor!,
          brightness: brightness,
          secondary: config.secondaryColor,
          tertiary: config.tertiaryColor,
        );
      }

      if (config.seedColor != null) {
        return ColorScheme.fromSeed(
          seedColor: config.seedColor!,
          brightness: brightness,
        );
      }
    }

    return dynamicColorScheme ??
        ColorScheme.fromSeed(
          seedColor: AppColorPresets.defaultSeed,
          brightness: brightness,
        );
  }
}
