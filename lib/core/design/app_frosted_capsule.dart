// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';

import 'app_borders.dart';
import 'app_bottom_capsule.dart';
import 'app_shadows.dart';

/// 胶囊类悬浮层的「视觉近似磨砂」背景。
///
/// 用主题色渐变（左上高光 + 右下压暗）叠一层极淡的静态噪点模拟玻璃雾面，
/// 不采样背后内容、不使用 `BackdropFilter`。列表在胶囊下方滚动时不会触发
/// 每帧高斯模糊，在 120Hz / 高 DPI 设备上保持稳定帧率。
class AppFrostedCapsule extends StatelessWidget {
  const AppFrostedCapsule({
    super.key,
    required this.child,
    this.borderRadius = AppBottomCapsule.radius,
    this.opacity = 0.92,
    this.showBorder = true,
    this.showShadow = true,
  });

  final Widget child;

  /// 圆角；默认与底部悬浮胶囊一致。
  final double borderRadius;

  /// 底色不透明度。不做实时背景模糊后建议保持较高不透明度以保证可读性。
  final double opacity;

  /// 是否绘制主题描边（宽度随主题 borderStyle）。
  final bool showBorder;

  /// 是否绘制胶囊投影（Paperlight 仅允许底部悬浮胶囊/FAB 使用柔和投影）。
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(borderRadius);

    // 用主题色混出半透明底色 + 两层轻微明暗变化，避免硬编码颜色。
    final Color base = scheme.surface.withValues(alpha: opacity);
    final Color topTint =
        (isDark ? scheme.onSurface : scheme.surfaceContainerLowest).withValues(
          alpha: isDark ? 0.07 : 0.45,
        );
    final Color bottomTint =
        (isDark ? scheme.surfaceContainerLowest : scheme.surfaceContainerHigh)
            .withValues(alpha: isDark ? 0.30 : 0.55);
    final Color noiseColor = scheme.onSurface.withValues(
      alpha: isDark ? 0.055 : 0.03,
    );

    return Container(
      // 胶囊投影先绘制在内容之下（仅底部悬浮胶囊/FAB 允许）。
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: showShadow
            ? AppShadows.capsuleFor(Theme.of(context).brightness)
            : null,
      ),
      // 描边作为前景层绘制，避免被内部渐变/内容覆盖。
      foregroundDecoration: showBorder
          ? BoxDecoration(
              borderRadius: radius,
              border: AppBorders.all(
                context,
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
            )
          : null,
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.alphaBlend(topTint, base),
                base,
                Color.alphaBlend(bottomTint, base),
              ],
              stops: const [0.0, 0.46, 1.0],
            ),
          ),
          child: CustomPaint(
            painter: _FrostNoisePainter(color: noiseColor),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 静态噪点：一次绘制少量低透明度点，模拟雾面纹理；只随主题色重绘。
class _FrostNoisePainter extends CustomPainter {
  const _FrostNoisePainter({required this.color});

  final Color color;

  static const int _seed = 0x47535452; // "GSTR"

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final count = ((size.width * size.height) / 900).clamp(24, 96).round();
    final random = math.Random(_seed);
    final points = <Offset>[
      for (var i = 0; i < count; i++)
        Offset(
          random.nextDouble() * size.width,
          random.nextDouble() * size.height,
        ),
    ];
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    canvas.drawPoints(PointMode.points, points, paint);
  }

  @override
  bool shouldRepaint(covariant _FrostNoisePainter oldDelegate) =>
      oldDelegate.color != color;
}
