// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore_for_file: deprecated_member_use
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_colors.dart';

import 'package:gstore/core/theme/app_theme_config.dart';

// 颗粒瓦片与预合成纸面瓦片由独立模块统一生成/缓存；这里重新导出，
// 保证外部仅 import 'paper_background.dart' 仍可访问 PaperGrainTile 等 API。
export 'paper_grain_texture.dart';
import 'paper_grain_texture.dart';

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

/// 纸纹绘制器：用预烘焙的透明 alpha 颗粒瓦片以 `srcOver` 叠加。
///
/// 旧实现使用 `ImageShader + BlendMode.multiply/softLight` 全屏绘制，每帧
/// 需要整屏混合，滚动时容易产生 Raster 尖峰。现在改为
/// [PaperGrainTile.paintOverlay]：瓦片本身已是透明 alpha 颗粒，直接以
/// `BlendMode.srcOver` 平铺，不再做全屏混合模式运算。
class PaperGrainPainter extends CustomPainter {
  const PaperGrainPainter({
    required this.brightness,
    this.intensity = AppThemeConfig.paperTextureIntensityDefault,
  });

  final Brightness brightness;

  /// 强度倍率（0~2）；瓦片保存归一化噪声，绘制时用 Paint alpha 调制。
  final double intensity;

  bool get isDark => brightness == Brightness.dark;

  double get clampedIntensity =>
      AppThemeConfig.normalizePaperTextureIntensity(intensity);

  /// 实际以 `srcOver` 叠加到画面上的 alpha（由 [PaperGrainTile.overlayAlpha] 计算）。
  double get effectiveStrength =>
      PaperGrainTile.overlayAlpha(brightness: brightness, intensity: intensity);

  /// 兼容旧调用者/测试：现在叠层统一使用 `srcOver`，不再做全屏混合。
  BlendMode get blendMode => BlendMode.srcOver;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    PaperGrainTile.paintOverlay(
      canvas,
      size,
      brightness: brightness,
      intensity: intensity,
    );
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
            // 透明颗粒瓦片的平铺绘制。
            isComplex: true,
            willChange: false,
          ),
        ),
      ),
    );
  }
}

/// `canvas` 模式根层纸面绘制器：一次性绘制预合成的不透明纸面瓦片。
///
/// [PaperCanvasTile.shader] 把纸基色与颗粒预合成后按明暗/颜色/强度缓存，
/// 这里只需单次不透明纹理绘制，不再叠加 `BlendMode.multiply/softLight`。
class PaperCanvasPainter extends CustomPainter {
  const PaperCanvasPainter({
    required this.canvasColor,
    required this.brightness,
    this.intensity = AppThemeConfig.paperTextureIntensityDefault,
  });

  final Color canvasColor;
  final Brightness brightness;

  /// 强度倍率（0~2）。
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    PaperCanvasTile.draw(
      canvas,
      size,
      canvasColor: canvasColor,
      brightness: brightness,
      intensity: intensity,
    );
  }

  @override
  bool shouldRepaint(covariant PaperCanvasPainter oldDelegate) =>
      oldDelegate.canvasColor != canvasColor ||
      oldDelegate.brightness != brightness ||
      AppThemeConfig.normalizePaperTextureIntensity(oldDelegate.intensity) !=
          AppThemeConfig.normalizePaperTextureIntensity(intensity);
}

/// 单个路由的纸面底层：供 `canvas` 模式路由转场使用。
///
/// `canvas` 模式下页面 Scaffold 透明以透出根层纸纹；但路由转场时新页面若
/// 完全透明，会看到下面正在离场的旧页面。给每个路由子页包一层不透明纸面
/// （纸基色 + 颗粒预合成瓦片），既保留纸纹，又保证转场期间新页是不透明的。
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
  /// 全屏不透明纸面，减少滚动时的合成/光栅开销。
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
    // 仅路由转场进行中才绘制一层预合成不透明纸面，避免额外全屏层常驻。
    return CustomPaint(
      key: const ValueKey('paper_page_surface_paint'),
      painter: showBackground
          ? _PaperPageSurfacePainter(
              canvasColor: scheme.surfaceCanvas,
              brightness: theme.brightness,
              intensity: intensity,
            )
          : null,
      child: child,
    );
  }
}

class _PaperPageSurfacePainter extends CustomPainter {
  const _PaperPageSurfacePainter({
    required this.canvasColor,
    required this.brightness,
    required this.intensity,
  });

  final Color canvasColor;
  final Brightness brightness;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    PaperCanvasTile.draw(
      canvas,
      size,
      canvasColor: canvasColor,
      brightness: brightness,
      intensity: intensity,
    );
  }

  @override
  bool shouldRepaint(covariant _PaperPageSurfacePainter oldDelegate) {
    return oldDelegate.canvasColor != canvasColor ||
        oldDelegate.brightness != brightness ||
        AppThemeConfig.normalizePaperTextureIntensity(oldDelegate.intensity) !=
            AppThemeConfig.normalizePaperTextureIntensity(intensity);
  }
}

/// 全应用纸纹承载层（放在 `MaterialApp.builder` 的 `RepaintBoundary` 捕获边界内）：
///
/// - [AppPaperTexture.off]：直接返回 [child]；
/// - [AppPaperTexture.canvas]：纸纹在内容之下（FluxDown 风格）。根层用一次
///   [PaperCanvasPainter] 绘制预合成的不透明纸面瓦片（纸基色 + 颗粒，单次
///   不透明纹理绘制，无 blend mode），同时给子树注入透明 Scaffold/AppBar 主题，
///   让页面画布透出纸纹；
/// - [AppPaperTexture.overlay]：纸纹在所有内容之上极淡叠加（卡片/弹层也带
///   纸感）。前景层使用预烘焙透明 alpha 瓦片 + `srcOver` 平铺，不再做全屏
///   `multiply/softLight` 混合。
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
    final intensity =
        baseTheme.extension<PaperTextureThemeData>()?.clampedIntensity ??
        AppThemeConfig.paperTextureIntensityDefault;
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
          child: CustomPaint(
            painter: PaperCanvasPainter(
              canvasColor: scheme.surfaceCanvas,
              brightness: baseTheme.brightness,
              intensity: intensity,
            ),
            child: const SizedBox.expand(),
          ),
        ),
        Theme(data: transparentTheme, child: child),
      ],
    );
  }
}
