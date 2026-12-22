// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore_for_file: deprecated_member_use
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_colors.dart';

import 'package:gstore/core/theme/app_theme_config.dart';

/// Paperlight 纸纹主题参数（随 ThemeData 提供给纸纹图层与页面转场）。
///
/// 强度倍率由主题设置页「纸张纹理」调节，0 = 关闭颗粒、1 = 标准、2 = 最强。
@immutable
class PaperTextureThemeData extends ThemeExtension<PaperTextureThemeData> {
  const PaperTextureThemeData({
    this.intensity = AppThemeConfig.paperTextureIntensityDefault,
  });

  final double intensity;

  double get clampedIntensity =>
      AppThemeConfig.normalizePaperTextureIntensity(intensity);

  @override
  PaperTextureThemeData copyWith({double? intensity}) =>
      PaperTextureThemeData(intensity: intensity ?? this.intensity);

  @override
  PaperTextureThemeData lerp(
    covariant ThemeExtension<PaperTextureThemeData>? other,
    double t,
  ) {
    if (other is! PaperTextureThemeData) return this;
    return PaperTextureThemeData(
      intensity:
          ui.lerpDouble(clampedIntensity, other.clampedIntensity, t) ??
          clampedIntensity,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PaperTextureThemeData && other.intensity == intensity;

  @override
  int get hashCode => intensity.hashCode;
}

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
    const <double>[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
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
    // 瓦片保存归一化噪声（最大 0.9）；实际强度由 PaperGrainPainter 的
    // Paint alpha 调制，这样调节强度无需重新生成/缓存瓦片。
    final buckets = <List<double>>[];
    for (var y = 0; y < tileSize; y++) {
      for (var x = 0; x < tileSize; x++) {
        // 两个均匀分布取平均 → 近似高斯（均值 0.5）。
        final noise = (random.nextDouble() + random.nextDouble()) * 0.5;
        final alpha = (noise * 0.9 * 255).round().clamp(0, 255);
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
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 180.0, 180.0));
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

/// 纸纹绘制器：平铺颗粒瓦片 + 明暗对应混合模式 + 可调强度。
class PaperGrainPainter extends CustomPainter {
  const PaperGrainPainter({
    required this.brightness,
    this.intensity = AppThemeConfig.paperTextureIntensityDefault,
  });

  final Brightness brightness;

  /// 强度倍率（0~2）；瓦片为归一化噪声，绘制时用 Paint alpha 调制。
  final double intensity;

  bool get isDark => brightness == Brightness.dark;

  double get clampedIntensity =>
      AppThemeConfig.normalizePaperTextureIntensity(intensity);

  /// 实际叠加到瓦片上的 alpha（基准强度 × 倍率）。
  double get effectiveStrength {
    final base = isDark
        ? PaperGrainTile.darkStrength
        : PaperGrainTile.lightStrength;
    return (base * clampedIntensity).clamp(0.0, 1.0).toDouble();
  }

  /// 浅色 Multiply（黑噪点压暗），深色 SoftLight（白噪点提亮）。
  BlendMode get blendMode => isDark ? BlendMode.softLight : BlendMode.multiply;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final alpha = effectiveStrength;
    if (alpha <= 0) return;
    final paint = Paint()
      ..shader = PaperGrainTile.shader(dark: isDark)
      ..blendMode = blendMode
      // shader 存在时仅 alpha 参与调制；颜色与瓦片同色以兼容各后端。
      ..color = (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF000000))
          .withValues(alpha: alpha);
    canvas.drawRect(Offset.zero & size, paint);
  }

  @override
  bool shouldRepaint(covariant PaperGrainPainter oldDelegate) =>
      oldDelegate.brightness != brightness ||
      oldDelegate.intensity != intensity;
}

/// 纸纹叠层：`IgnorePointer + RepaintBoundary`，静态层，不拦截触摸、不随内容重绘。
///
/// [intensity] 为空时读取 [PaperTextureThemeData]（由 ThemeDataBuilder 写入
/// 当前 AppThemeConfig.paperTextureIntensity）；设置页实时预览可显式传入草稿值。
class PaperGrainOverlay extends StatelessWidget {
  const PaperGrainOverlay({super.key, this.intensity});

  final double? intensity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final effectiveIntensity =
        intensity ??
        theme.extension<PaperTextureThemeData>()?.clampedIntensity ??
        AppThemeConfig.paperTextureIntensityDefault;
    return IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox.expand(
          child: CustomPaint(
            painter: PaperGrainPainter(
              brightness: brightness,
              intensity: effectiveIntensity,
            ),
            // 静态全屏纹理层：显式提示合成器缓存，避免滚动时每帧重放
            // ImageShader + BlendMode 的全屏绘制。
            isComplex: true,
            willChange: false,
          ),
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
  const PaperPageSurface({
    super.key,
    required this.child,
    this.showBackground = true,
  });

  final Widget child;

  /// 是否需要绘制独立的不透明纸面背景。
  ///
  /// 路由转场进行中必须为 true（新页滑入时不能透出旧页）；转场完成后的
  /// 常态路由由根层 [PaperBackdrop] 统一提供纸面，置 false 可避免叠加第二层
  /// 全屏不透明底 + 颗粒纹理，减少滚动时的合成/光栅开销。
  final bool showBackground;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final intensity =
        theme.extension<PaperTextureThemeData>()?.clampedIntensity ??
        AppThemeConfig.paperTextureIntensityDefault;
    // 单个 CustomPaint 取代 Stack + RepaintBoundary + ColoredBox +
    // PaperGrainOverlay：常态 painter 为 null（直接画 child，无额外节点），
    // 仅路由转场进行中才绘制一层不透明纸面，避免额外全屏层常驻。
    return CustomPaint(
      key: const ValueKey('paper_page_surface_paint'),
      painter: showBackground
          ? _PaperPageSurfacePainter(
              canvasColor: scheme.surfaceCanvas,
              grain: PaperGrainPainter(
                brightness: theme.brightness,
                intensity: intensity,
              ),
            )
          : null,
      child: child,
    );
  }
}

class _PaperPageSurfacePainter extends CustomPainter {
  const _PaperPageSurfacePainter({
    required this.canvasColor,
    required this.grain,
  });

  final Color canvasColor;
  final PaperGrainPainter grain;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = canvasColor);
    grain.paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _PaperPageSurfacePainter oldDelegate) {
    return oldDelegate.canvasColor != canvasColor ||
        oldDelegate.grain.brightness != grain.brightness ||
        oldDelegate.grain.intensity != grain.intensity;
  }
}

/// 全应用纸纹承载层（放在 `MaterialApp.builder` 的 `RepaintBoundary` 捕获边界内）：
///
/// - [AppPaperTexture.off]：直接返回 [child]；
/// - [AppPaperTexture.canvas]：纸纹在内容之下（FluxDown 风格）。根层绘制纸基色 +
///   颗粒，同时给子树注入透明 Scaffold/AppBar 主题，让页面画布透出纸纹；
/// - [AppPaperTexture.overlay]：纸纹在所有内容之上极淡叠加（卡片/弹层也带纸感）。
class PaperBackdrop extends StatelessWidget {
  const PaperBackdrop({super.key, required this.mode, required this.child});

  final AppPaperTexture mode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (mode == AppPaperTexture.off) return child;

    if (mode == AppPaperTexture.overlay) {
      return Stack(
        fit: StackFit.expand,
        children: [child, const PaperGrainOverlay()],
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
