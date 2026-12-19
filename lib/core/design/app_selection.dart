// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'app_motion.dart';

/// 选择态（单选/多选）统一视觉令牌。
///
/// GStore 的列表选择态不使用对勾（✅）、圆角边框或圆角填充块，而是通过：
/// - 整行铺满的 `primaryContainer` 低透明度矩形背景高亮
/// - 选中行左侧 3px 主色指示条
/// 来表达选中；同时调用方应配合 `Semantics(selected: true)`。
class AppSelectionStyle {
  const AppSelectionStyle._();

  /// 左侧选中指示条宽度。
  static const double indicatorWidth = 3;

  /// 选中背景高亮透明度（基于 primaryContainer）。
  static const double backgroundAlpha = 0.32;

  /// 特殊卡片/宫格可复用的选中边框透明度（基于 primary）；
  /// 普通列表行的选中态不使用边框。
  static const double borderAlpha = 0.48;

  /// 状态切换动画时长。
  static const Duration animationDuration = AppMotion.fast;

  /// 选中背景色；未选中返回透明。
  static Color backgroundColor(BuildContext context, {required bool selected}) {
    if (!selected) return Colors.transparent;
    return Theme.of(
      context,
    ).colorScheme.primaryContainer.withValues(alpha: backgroundAlpha);
  }

  /// 选中前景色；未选中使用 [fallback] 或 `onSurface`。
  static Color foregroundColor(
    BuildContext context, {
    required bool selected,
    Color? fallback,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return selected ? scheme.primary : (fallback ?? scheme.onSurface);
  }

  /// 选中容器装饰（仅整行矩形背景填充，无圆角/边框）。
  static BoxDecoration decoration(
    BuildContext context, {
    required bool selected,
  }) {
    return BoxDecoration(color: backgroundColor(context, selected: selected));
  }

  /// 为整行内容套上统一选中态（矩形背景填满 + 左侧 3px 指示条）。
  ///
  /// 不裁剪圆角、不绘制边框，保证 ListTile 的点击/焦点高亮也铺满整行。
  /// [child] 可继续使用 `ListTile` / 自定义 `Row` / `InkWell`；内部点击反馈
  /// 由 [child] 自身负责。
  static Widget wrapRow({
    required BuildContext context,
    required bool selected,
    required Widget child,
    bool showIndicator = true,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: animationDuration,
      decoration: decoration(context, selected: selected),
      clipBehavior: Clip.none,
      child: Stack(
        children: [
          child,
          if (selected && showIndicator)
            PositionedDirectional(
              start: 0,
              top: 0,
              bottom: 0,
              child: Container(width: indicatorWidth, color: scheme.primary),
            ),
        ],
      ),
    );
  }
}
