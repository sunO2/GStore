// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'app_borders.dart';
import 'app_colors.dart';
import 'app_radius.dart';
import 'app_spacing.dart';

// ========== AppCard ==========
/// Unified card component with consistent styling
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.backgroundColor,
    this.elevation,
    this.borderRadius,
    this.onTap,
    this.onLongPress,
    this.border,
    this.shadowColor,
    this.splashColor,
    this.highlightColor,
    this.hoverColor,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final Color? backgroundColor;
  final double? elevation;
  final BorderRadius? borderRadius;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BoxBorder? border;
  final Color? shadowColor;

  /// 点击/长按时的水波纹与高亮颜色（默认跟随主题；传透明可关闭按压反馈）。
  final Color? splashColor;
  final Color? highlightColor;
  final Color? hoverColor;

  @override
  Widget build(BuildContext context) {
    // 从主题中获取卡片样式
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cardTheme = theme.cardTheme;

    // 确定形状：优先使用自定义边框，然后是自定义圆角，最后是主题形状
    OutlinedBorder? effectiveShape;
    if (border != null) {
      // 如果指定了边框，创建新的形状
      effectiveShape = RoundedRectangleBorder(
        borderRadius: borderRadius ?? AppRadius.allLG,
        side: border is BorderSide
            ? border as BorderSide
            : AppBorders.sideOf(context),
      );
    } else if (borderRadius != null) {
      // 如果只指定了圆角，保持主题的边框样式
      if (cardTheme.shape is RoundedRectangleBorder) {
        final themeShape = cardTheme.shape as RoundedRectangleBorder;
        effectiveShape = RoundedRectangleBorder(
          borderRadius: borderRadius!,
          side: themeShape.side,
        );
      } else {
        effectiveShape = RoundedRectangleBorder(borderRadius: borderRadius!);
      }
    } else if (cardTheme.shape is OutlinedBorder) {
      // 如果主题形状是 OutlinedBorder，使用它
      effectiveShape = cardTheme.shape as OutlinedBorder;
    } else {
      // 否则使用默认形状
      effectiveShape = null;
    }

    // 使用主题中的 Card widget，它会自动应用主题设置
    final card = Card(
      margin: margin,
      elevation: elevation ?? cardTheme.elevation ?? 0,
      color: backgroundColor ?? cardTheme.color ?? scheme.surfaceCard,
      shape: effectiveShape,
      shadowColor: shadowColor,
      clipBehavior: cardTheme.clipBehavior ?? Clip.antiAlias,
      child: Padding(padding: padding ?? AppSpacing.cardPadding, child: child),
    );

    if (onTap != null || onLongPress != null) {
      return InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        splashColor: splashColor,
        highlightColor: highlightColor,
        hoverColor: hoverColor,
        child: card,
      );
    }

    return card;
  }
}
