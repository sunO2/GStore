// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'package:gstore/core/theme/app_theme_config.dart';

/// Paperlight 纸纹实现（参考 FluxDown Android `FluxGrain` / `FluxCanvas` 思路）：
///
/// - 180×180 ARGB 确定性高斯噪声瓦片（固定种子），浅色黑噪点 / 深色白噪点；
/// - 浅色 `Multiply` 约 3% 强度，深色 `SoftLight` 约 3.5% 强度；
/// - 1 纹素 = 1dp，`ImageShader` 平铺，整进程按明暗各缓存一次，绝不逐帧计算噪声。
class PaperGrainTile {
  PaperGrainTile._();

  /// 瓦片边长（逻辑像素，1 纹素 = 1dp，对齐 FluxDown 的 180px 瓦片）。
  static const int tileSize = 180;

  /// 固定随机种子，保证每次启动纹理一致。
  static const int seed = 0x5EED;

  /// 浅色颗粒最大不透明度（Multiply 黑噪点）。
  static const double lightStrength = 0.03;

  /// 深色颗粒最大不透明度（SoftLight 白噪点）。
  static const double darkStrength = 0.035;

  static final List<ui.Image?> _tiles = <ui.Image?>[null, null];
  static final List<ui.ImageShader?> _shaders = <ui.ImageShader?>[null, null];
  static final Float64List _identityMatrix = Float64List.fromList(
    const <double>[
      1, 0, 0, 0,
      0, 1, 0, 0,
      0, 0, 1, 0,
      0, 0, 0, 1,
    ],
  );

  /// 获取（并缓存）指定明暗的颗粒图片。
  static ui.Image tile({required bool dark}) {
    final index = dark ? 0 : 1;
    final cached = _tiles[index];
    if (cached != null) return cached;
    final image = _generate(dark: dark);
    _tiles[index] = image;
    return image;
  }

  /// 获取（并缓存）指定明暗的平铺 `ImageShader`。
  static ui.ImageShader shader({required bool dark}) {
    final index = dark ? 0 : 1;
    final cached = _shaders[index];
    if (cached != null) return cached;
    final created = ui.ImageShader(
      tile(dark: dark),
      ui.TileMode.repeated,
      ui.TileMode.repeated,
      _identityMatrix,
    );
    _shaders[index] = created;
    return created;
  }

  /// 生成 180×180 颗粒图：每像素 alpha = 近似高斯噪声 × 0.9 × 强度。
  ///
  /// 通过 `Picture.toImageSync` 同步栅格化：按 alpha 量化分桶后用
  /// `drawRawPoints` 一次性写入，避免逐像素 drawRect；只在首次切到该明暗时执行。
  static ui.Image _generate({required bool dark}) {
    final random = math.Random(seed);
    final strength = dark ? darkStrength : lightStrength;
    // alpha 字节范围很小（约 0..8），按整数字节分桶即可精确还原。
    final buckets = <List<double>>[];
    for (var y = 0; y < tileSize; y++) {
      for (var x = 0; x < tileSize; x++) {
        // 两个均匀分布取平均 → 近似高斯（均值 0.5）。
        final noise = (random.nextDouble() + random.nextDouble()) * 0.5;
        final alpha = (noise * 0.9 * strength * 255).round().clamp(0, 255);
        if (alpha == 0) continue;
        while (buckets.length <= alpha) {
          buckets.add(<double>[]);
        }
        buckets[alpha]
          ..add(x + 0.5)
          ..add(y + 0.5);
      }
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      const Rect.fromLTWH(0, 0, 180.0, 180.0),
    );
    final rgb = dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
    for (var alpha = 1; alpha < buckets.length; alpha++) {
      final points = buckets[alpha];
      if (points.isEmpty) continue;
      final paint = Paint()
        ..color = rgb.withAlpha(alpha)
        ..isAntiAlias = false
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.square;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.fromList(points),
        paint,
      );
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(tileSize, tileSize);
    picture.dispose();
    return image;
  }

  /// 测试用：是否已缓存该明暗瓦片。
  @visibleForTesting
  static bool debugHasTile({required bool dark}) =>
      _tiles[dark ? 0 : 1] != null;

  /// 测试用：释放缓存（重新测试生成逻辑时调用）。
  @visibleForTesting
  static void resetForTest() {
    for (final image in _tiles) {
      image?.dispose();
    }
    _tiles[0] = null;
    _tiles[1] = null;
    _shaders[0] = null;
    _shaders[1] = null;
  }
}

/// 纸纹绘制器：平铺颗粒瓦片 + 明暗对应混合模式。
class PaperGrainPainter extends CustomPainter {
  const PaperGrainPainter({required this.brightness});

  final Brightness brightness;

  bool get isDark => brightness == Brightness.dark;

  /// 浅色 Multiply（黑噪点压暗），深色 SoftLight（白噪点提亮）。
  BlendMode get blendMode =>
      isDark ? BlendMode.softLight : BlendMode.multiply;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()
      ..shader = PaperGrainTile.shader(dark: isDark)
      ..blendMode = blendMode;
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant PaperGrainPainter oldDelegate) =>
      oldDelegate.brightness != brightness;
}

/// 纸纹叠层：`IgnorePointer + RepaintBoundary`，静态层，不拦截触摸、不随内容重绘。
class PaperGrainOverlay extends StatelessWidget {
  const PaperGrainOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox.expand(
          child: CustomPaint(painter: PaperGrainPainter(brightness: brightness)),
        ),
      ),
    );
  }
}

/// 单个路由的纸面底层：供 `canvas` 模式路由转场使用。
///
/// `canvas` 模式下页面 Scaffold 透明以透出根层纸纹；但路由转场时新页面若
/// 完全透明，会看到下面正在离场的旧页面。给每个路由子页包一层不透明纸面
/// （纸基色 + 颗粒），既保留纸纹，又保证转场期间新页是不透明的。
class PaperPageSurface extends StatelessWidget {
  const PaperPageSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: ColoredBox(
            color: scheme.surfaceCanvas,
            child: const PaperGrainOverlay(),
          ),
        ),
        child,
      ],
    );
  }
}

/// 全应用纸纹承载层（放在 `MaterialApp.builder` 的 `RepaintBoundary` 捕获边界内）：
///
/// - [AppPaperTexture.off]：直接返回 [child]；
/// - [AppPaperTexture.canvas]：纸纹在内容之下（FluxDown 风格）。根层绘制纸基色 +
///   颗粒，同时给子树注入透明 Scaffold/AppBar 主题，让页面画布透出纸纹；
/// - [AppPaperTexture.overlay]：纸纹在所有内容之上极淡叠加（卡片/弹层也带纸感）。
class PaperBackdrop extends StatelessWidget {
  const PaperBackdrop({
    super.key,
    required this.mode,
    required this.child,
  });

  final AppPaperTexture mode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (mode == AppPaperTexture.off) return child;

    if (mode == AppPaperTexture.overlay) {
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          const PaperGrainOverlay(),
        ],
      );
    }

    final baseTheme = Theme.of(context);
    final scheme = baseTheme.colorScheme;
    final transparentTheme = baseTheme.copyWith(
      scaffoldBackgroundColor: Colors.transparent,
      appBarTheme: baseTheme.appBarTheme.copyWith(
        backgroundColor: Colors.transparent,
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: ColoredBox(
            color: scheme.surfaceCanvas,
            child: const PaperGrainOverlay(),
          ),
        ),
        Theme(data: transparentTheme, child: child),
      ],
    );
  }
}
