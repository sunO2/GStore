import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_radius.dart';

/// 主题边框助手：从当前主题 CardTheme.shape.side 读取边框宽度/透明度，
/// 保证手绘边框响应主题"边框风格"（borderStyle: 无边框/轻细/标准/粗犷）配置。
class AppBorders {
  AppBorders._();

  /// 主题侧边（含 borderWidth/borderOpacity 的 BorderSide），颜色可覆盖。
  ///
  /// 宽度/透明度取自 `Theme.of(context).cardTheme.shape.side`（由主题
  /// borderStyle 的 borderWidth/borderOpacity 构建）；cardTheme.shape 不是
  /// [RoundedRectangleBorder] 时回退到 outlineVariant + 1.0。
  /// 保留主题 side 的 style：无边框档（BorderStyle.none）时返回 none style，
  /// 调用方据此渲染真无边框（而非 BorderSide(width:0) 的 hairline）。
  static BorderSide sideOf(BuildContext context, {Color? color}) {
    final scheme = Theme.of(context).colorScheme;
    final shape = Theme.of(context).cardTheme.shape;
    final themeSide = shape is RoundedRectangleBorder ? shape.side : null;
    return BorderSide(
      color: color ?? (themeSide?.color ?? scheme.outlineVariant),
      width: themeSide?.width ?? 1.0,
      style: themeSide?.style ?? BorderStyle.solid,
    );
  }

  /// 四边统一边框（宽度/透明度随主题 borderStyle），颜色可覆盖。
  /// 无边框档（style none）时 Border.all 不绘制（真无边框）。
  static Border all(BuildContext context, {Color? color}) {
    final side = sideOf(context, color: color);
    return Border.all(color: side.color, width: side.width, style: side.style);
  }

  /// 输入框默认边框色：按当前主题亮度返回 [AppColors.inputBorderLight] /
  /// [AppColors.inputBorderDark]。
  ///
  /// 仅用于输入框/表单控件，不应用于卡片/容器边框（卡片仍用 [sideOf]/[all]）。
  static Color inputBorderColor(BuildContext context) {
    return Theme.of(context).brightness == Brightness.dark
        ? AppColors.inputBorderDark
        : AppColors.inputBorderLight;
  }

  /// 输入框主题令牌边框：颜色默认取 [inputBorderColor]，宽度/无边框档
  /// 遵循主题 borderStyle（同 [sideOf]，`BorderStyle.none` 时返回
  /// [BorderSide.none]）；圆角默认继承全局 `inputDecorationTheme.border`
  /// 的圆角，回退到 `AppRadius.radiusInput(md=14)`，也可通过参数覆盖。
  ///
  /// 仅在组件/页面需要显式自定义输入框边框时使用；普通输入框应直接依赖
  /// 全局 `InputDecorationTheme`，避免再次硬编码默认黑色边框。
  static OutlineInputBorder inputBorder(
    BuildContext context, {
    BorderRadiusGeometry? borderRadius,
    Color? color,
    double? width,
  }) {
    final theme = Theme.of(context);
    final shape = theme.cardTheme.shape;
    final themeSide = shape is RoundedRectangleBorder ? shape.side : null;
    final themeBorder = theme.inputDecorationTheme.border;
    final defaultRadius = themeBorder is OutlineInputBorder
        ? themeBorder.borderRadius
        : null;
    final resolvedRadius =
        (borderRadius ??
                defaultRadius ??
                BorderRadius.circular(AppRadius.radiusInput))
            .resolve(Directionality.maybeOf(context));
    final isNone = themeSide?.style == BorderStyle.none;
    final resolvedWidth =
        width ??
        (themeSide != null && themeSide.width > 0 ? themeSide.width : 1.0);
    return OutlineInputBorder(
      borderRadius: resolvedRadius,
      borderSide: isNone
          ? BorderSide.none
          : BorderSide(
              color: color ?? inputBorderColor(context),
              width: resolvedWidth,
            ),
    );
  }
}
