// ignore_for_file: deprecated_member_use
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_spacing.dart';

// ========== AppLoading ==========

/// 统一的莫比乌斯环 Loading 组件
///
/// 提供两种尺寸：
/// - [AppLoadingSize.small]: 组件内 loading（小尺寸，如按钮内）
/// - [AppLoadingSize.medium]: 页面内 loading（中等尺寸，如列表加载）
/// - [AppLoadingSize.large]: 全屏 loading（大尺寸，如页面加载）
///
/// 示例：
/// ```dart
/// // 组件内 loading
/// AppLoading(size: AppLoadingSize.small)
///
/// // 页面 loading
/// AppLoading(size: AppLoadingSize.medium)
///
/// // 全屏 loading
/// AppLoading(size: AppLoadingSize.large)
/// ```
class AppLoading extends StatefulWidget {
  const AppLoading({
    super.key,
    this.size = AppLoadingSize.medium,
    this.color,
    this.lightweight = false,
  });

  /// Loading 尺寸
  final AppLoadingSize size;

  /// Loading 颜色（默认使用主题色）
  final Color? color;

  /// 轻量绘制：跳过全圆渐变/呼吸色相/光晕模糊，仅保留两段旋转弧线。
  /// 用于列表 footer 等短时、频繁出现的加载指示，降低每帧光栅开销。
  final bool lightweight;

  @override
  State<AppLoading> createState() => _AppLoadingState();
}

class _AppLoadingState extends State<AppLoading>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  double _completedCycles = 0.0; // 已完成的循环次数
  double _lastValue = 0.0; // 上一次的值

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3000), // 3秒一圈
    );

    _controller.addListener(() {
      final currentValue = _controller.value;
      // value 递减 = 完成一圈：立即累加（无需 setState——
      // AnimatedBuilder 已监听 _controller，同帧重建读到新值，
      // progress 严格连续，消除弧起点回跳/水平位置亮线）
      if (currentValue < _lastValue) {
        _completedCycles += 1.0;
      }
      _lastValue = currentValue;
    });

    _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = _getSize();
    final strokeWidth = _getStrokeWidth();
    final defaultColor = Theme.of(context).colorScheme.primary;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        // 使用累积的总进度 = 已完成的循环数 + 当前周期值
        final progress = _completedCycles + _controller.value;
        return SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            size: Size(size, size),
            painter: _ElegantRingPainter(
              color: widget.color ?? defaultColor,
              strokeWidth: strokeWidth,
              progress: progress,
              lightweight: widget.lightweight,
            ),
          ),
        );
      },
    );
  }

  double _getSize() {
    switch (widget.size) {
      case AppLoadingSize.small:
        return 24;
      case AppLoadingSize.medium:
        return 48;
      case AppLoadingSize.large:
        return 64;
    }
  }

  double _getStrokeWidth() {
    switch (widget.size) {
      case AppLoadingSize.small:
        return 2;
      case AppLoadingSize.medium:
        return 3;
      case AppLoadingSize.large:
        return 4;
    }
  }
}

/// Loading 尺寸枚举
enum AppLoadingSize { small, medium, large }

/// 优雅的圆环旋转绘制器
///
/// 绘制多段弧线以不同速度旋转，类似 iOS 风格的加载动画
/// 支持动态呼吸颜色效果
class _ElegantRingPainter extends CustomPainter {
  _ElegantRingPainter({
    required this.color,
    required this.strokeWidth,
    required this.progress,
    this.lightweight = false,
  });

  final Color color;
  final double strokeWidth;
  final double progress;
  final bool lightweight;

  /// 计算呼吸颜色
  ///
  /// 基于进度值在主色和辅助色之间平滑过渡
  Color _computeBreathingColor(double baseProgress, double alpha) {
    // 使用多个正弦波叠加创建更自然的呼吸效果
    final breathe1 = math.sin(baseProgress * math.pi * 2); // 主呼吸周期
    final breathe2 = math.sin(
      baseProgress * math.pi * 3 + math.pi / 4,
    ); // 次呼吸周期
    final breathe3 = math.sin(baseProgress * math.pi * 5 + math.pi / 2); // 快速变化

    // 混合呼吸值，创造随机感
    final breathe = (breathe1 * 0.5 + breathe2 * 0.3 + breathe3 * 0.2);

    // 色相偏移（创造彩虹般的渐变）- 增加范围让效果更明显
    final hueShift = breathe * 50; // ±50度的色相偏移

    // 亮度变化 - 增加范围
    final brightnessShift = breathe * 0.2; // ±20%的亮度变化

    // 饱和度变化 - 增加色彩鲜艳度
    final saturationShift = breathe * 0.15; // ±15%的饱和度变化

    // 将 HSL 转换回 Color
    final hsl = HSLColor.fromColor(color);
    final newHsl = hsl
        .withHue((hsl.hue + hueShift) % 360) // 使用模运算确保在0-360范围内循环
        .withLightness((hsl.lightness + brightnessShift).clamp(0.2, 0.9))
        .withSaturation((hsl.saturation + saturationShift).clamp(0.3, 1.0));

    return newHsl.withAlpha(alpha).toColor();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - strokeWidth) / 2;

    // 主旋转弧线（较长，旋转速度正常）
    final mainArcAngle = progress * 2 * math.pi;
    final mainArcStart = mainArcAngle;
    const mainArcSweep = math.pi * 1.5; // 270度

    final mainRect = Rect.fromCircle(center: center, radius: radius);

    if (lightweight) {
      final mainPaint = Paint()
        ..color = color
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(mainRect, mainArcStart, mainArcSweep, false, mainPaint);
      final secondaryRect = Rect.fromCircle(
        center: center,
        radius: radius * 0.72,
      );
      final secondaryPaint = Paint()
        ..color = color.withAlpha(110)
        ..strokeWidth = strokeWidth * 0.7
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        secondaryRect,
        -mainArcAngle * 1.5,
        math.pi * 0.8,
        false,
        secondaryPaint,
      );
      return;
    }

    // 呼吸基色
    final breatheColor = _computeBreathingColor(progress, 1.0);
    final glowColor = breatheColor.withAlpha(90);

    // 光晕：弧线下的柔和辉光（模糊层）
    // 固定全圆无缝色环：startAngle 固定 0、endAngle 固定 2π，首尾同色无缝衔接，
    // 避免 clamp 在"弧尾跨画布 0°"时 t 突变到最亮色造成 3 点钟横向割裂线
    final glowPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi,
        colors: [
          glowColor,
          glowColor.withAlpha(20),
          glowColor.withAlpha(0),
          glowColor,
        ],
        stops: const [0.0, 0.4, 0.8, 1.0],
      ).createShader(mainRect)
      ..strokeWidth = strokeWidth * 2.4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, strokeWidth);

    canvas.drawArc(mainRect, mainArcStart, mainArcSweep, false, glowPaint);

    // 主弧线：固定全圆无缝色环（亮→暗→亮），弧扫过固定色环实现流光拖尾，
    // 无 clamp 边界跳变（第一圈 startAngle<2π 时的 3 点钟割裂线已消除）
    final mainPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi,
        colors: [
          breatheColor,
          breatheColor.withAlpha(200),
          breatheColor.withAlpha(20),
          breatheColor,
        ],
        stops: const [0.0, 0.3, 0.7, 1.0], // 亮→暗→亮 无缝环
      ).createShader(mainRect)
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(mainRect, mainArcStart, mainArcSweep, false, mainPaint);

    // 次要弧线（较短，反向旋转）
    final secondaryAngle = -mainArcAngle * 1.5;
    final secondaryStart = secondaryAngle;
    const secondarySweep = math.pi * 0.8; // 144度
    final secondaryRadius = radius * 0.75;

    // 使用连续的弧度值计算颜色，避免跳跃
    final continuousSecondaryCycle = secondaryAngle.abs() / (2 * math.pi);
    final secondaryColor = _computeBreathingColor(
      continuousSecondaryCycle,
      0.7,
    );

    final secondaryRect = Rect.fromCircle(
      center: center,
      radius: secondaryRadius,
    );
    final secondaryPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi, // 固定全圆无缝色环，避免 clamp 跳变（弧扫过固定色环）
        colors: [secondaryColor, secondaryColor.withAlpha(40), secondaryColor],
        stops: const [0.0, 0.5, 1.0], // 亮→暗→亮 无缝环
      ).createShader(secondaryRect)
      ..strokeWidth = strokeWidth * 0.75
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      secondaryRect,
      secondaryStart,
      secondarySweep,
      false,
      secondaryPaint,
    );

    // 小弧线（最小，正向旋转）
    final smallAngle = mainArcAngle * 2.0;
    final smallStart = smallAngle;
    const smallSweep = math.pi * 0.5; // 90度
    final smallRadius = radius * 0.5;

    // 使用连续的弧度值计算颜色，避免跳跃
    final continuousSmallCycle = smallAngle.abs() / (2 * math.pi);
    final smallColor = _computeBreathingColor(continuousSmallCycle, 0.4);

    final smallRect = Rect.fromCircle(center: center, radius: smallRadius);
    final smallPaint = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: 2 * math.pi, // 固定全圆无缝色环，避免 clamp 跳变（弧扫过固定色环）
        colors: [smallColor, smallColor.withAlpha(30), smallColor],
        stops: const [0.0, 0.5, 1.0], // 亮→暗→亮 无缝环
      ).createShader(smallRect)
      ..strokeWidth = strokeWidth * 0.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(smallRect, smallStart, smallSweep, false, smallPaint);

    // 中心点（装饰，带呼吸效果）
    // 使用 mainArcAngle 而不是 progress 来保持呼吸效果的连续性
    // 将弧度归一化到一个连续的周期，避免循环时的跳跃
    final continuousCycle =
        mainArcAngle / (2 * math.pi); // 连续的周期值（0, 1, 2, 3...）
    final dotBreathe =
        (math.sin(continuousCycle * math.pi * 2) + 1) / 2; // 0-1，连续无跳跃
    final dotAlpha = 0.25 + 0.45 * dotBreathe; // 0.25-0.7
    final dotPaint = Paint()
      ..color = _computeBreathingColor(continuousCycle % 1.0, dotAlpha)
      ..style = PaintingStyle.fill;

    canvas.drawCircle(center, strokeWidth * 0.8, dotPaint);

    // 中心点外圈光晕（脉冲扩散）
    final pulseRadius = strokeWidth * 0.8 + (dotBreathe * strokeWidth * 1.6);
    final pulsePaint = Paint()
      ..color = _computeBreathingColor(continuousCycle % 1.0, 0.25)
      ..style = PaintingStyle.fill;

    canvas.drawCircle(center, pulseRadius, pulsePaint);
  }

  @override
  bool shouldRepaint(_ElegantRingPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.progress != progress ||
        oldDelegate.lightweight != lightweight;
  }
}

// ========== LoadingState (Updated) ==========

/// Unified loading state component（使用新的 AppLoading）
class LoadingState extends StatelessWidget {
  const LoadingState({super.key, this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const AppLoading(size: AppLoadingSize.large),
          if (message != null) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              message!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
