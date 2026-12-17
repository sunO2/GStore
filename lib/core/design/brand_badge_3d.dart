import 'dart:async';
// ignore_for_file: deprecated_member_use
// Flutter 3.50 的 material_ui import 全仓迁移另行排期，新文件与既有页面保持一致。

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'package:gstore/core/design/app_radius.dart';

/// 使用 Fragment Shader 渲染的 3D 徽章。
///
/// 正面为外凸曲面并贴图展示对应图标，背面为整面内凹的空面；徽章绕 Y 轴
/// 自动旋转（转完一圈后短暂停留），点击可额外旋转一周。
///
/// 纹理支持资源、字节、[ui.Image]、[ImageProvider] 或 [IconData]，
/// 可通过 [size]、[autoRotate]、[rotationDuration]、[rotationPhase]、
/// [tapToSpin] 等参数按场景定制，适合少量重点卡片而非长列表。
class BrandBadge3D extends StatefulWidget {
  const BrandBadge3D({
    super.key,
    this.semanticLabel,
    this.textureAsset,
    this.textureBytes,
    this.textureImage,
    this.textureProvider,
    this.textureIcon,
    this.textureIconColor,
    this.fallbackChild,
    this.size = 44,
    this.autoRotate = true,
    this.rotationDuration = const Duration(milliseconds: 8000),
    this.rotationPhase = 0,
    this.tapToSpin = true,
    this.tapSpinDuration = const Duration(milliseconds: 1400),
    this.spinOnAppear = false,
    this.onTap,
    this.padding = 0,
  });

  /// 无障碍语义标签。
  final String? semanticLabel;

  /// 正面纹理来源，五选一：资源路径、字节、[ui.Image]、[ImageProvider] 或 [IconData]。
  final String? textureAsset;
  final Uint8List? textureBytes;
  final ui.Image? textureImage;
  final ImageProvider? textureProvider;
  final IconData? textureIcon;

  /// [textureIcon] 的颜色，缺省使用主题 `primary`。
  final Color? textureIconColor;

  /// Shader 尚未就绪或设备不支持时的降级显示内容。
  final Widget? fallbackChild;

  /// 徽章边长。
  final double size;

  /// 是否自动旋转。
  final bool autoRotate;

  /// 自动旋转一整轮（旋转 + 停顿）的周期。
  final Duration rotationDuration;

  /// 相位偏移（0~1），让多个徽章错开旋转。
  final double rotationPhase;

  /// 点击是否额外旋转一周。
  final bool tapToSpin;

  /// 点击额外旋转一周的时长。
  final Duration tapSpinDuration;

  /// 首次渲染完成后是否自动旋转一周（例如详情页入场）。
  final bool spinOnAppear;

  /// 点击回调（在触发点击旋转的同时调用）。
  final VoidCallback? onTap;

  /// 纹理内容在徽章正面内收缩的安全边距（逻辑像素）。
  final double padding;

  static Future<ui.FragmentProgram>? _programFuture;

  static Future<ui.FragmentProgram> _loadProgram() {
    return _programFuture ??=
        ui.FragmentProgram.fromAsset('shaders/badge_3d.frag');
  }

  @override
  State<BrandBadge3D> createState() => _BrandBadge3DState();
}

class _BrandBadge3DState extends State<BrandBadge3D>
    with TickerProviderStateMixin {
  late final AnimationController _autoController;
  late final AnimationController _tapAngle = AnimationController.unbounded(
    vsync: this,
  );

  ui.FragmentShader? _shader;
  ui.Image? _texture;
  bool _ownsTexture = false;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;
  bool _initialized = false;
  bool _entrancePlayed = false;

  @override
  void initState() {
    super.initState();
    _autoController = AnimationController(
      vsync: this,
      duration: widget.rotationDuration,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (!_initialized) {
      _initialized = true;
      unawaited(_initialize());
    }
    _syncAutoRotation();
  }

  @override
  void didUpdateWidget(covariant BrandBadge3D oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rotationDuration != widget.rotationDuration) {
      _autoController.duration = widget.rotationDuration;
    }
    if (oldWidget.autoRotate != widget.autoRotate ||
        oldWidget.rotationDuration != widget.rotationDuration) {
      _syncAutoRotation();
    }
    if (oldWidget.textureAsset != widget.textureAsset ||
        oldWidget.textureBytes != widget.textureBytes ||
        oldWidget.textureImage != widget.textureImage ||
        oldWidget.textureProvider != widget.textureProvider ||
        oldWidget.textureIcon != widget.textureIcon ||
        oldWidget.textureIconColor != widget.textureIconColor) {
      unawaited(_reloadTexture());
    }
  }

  void _syncAutoRotation() {
    if (widget.autoRotate && !_reduceMotion && _tickerEnabled) {
      if (!_autoController.isAnimating) {
        _autoController.repeat();
      }
    } else {
      _autoController.stop();
      _autoController.value = 0;
    }
  }

  Future<void> _reloadTexture() async {
    await _disposeTexture();
    if (mounted) {
      await _initialize();
    }
  }

  Future<void> _disposeTexture() async {
    final ui.Image? texture = _texture;
    _texture = null;
    if (texture != null && _ownsTexture) {
      texture.dispose();
    }
    _ownsTexture = false;
    if (mounted) setState(() {});
  }

  Future<void> _initialize() async {
    ui.FragmentShader? shader;
    ui.Image? image;
    bool ownsImage = false;
    try {
      final ui.FragmentProgram program = await BrandBadge3D._loadProgram();
      shader = program.fragmentShader();
      if (!mounted) {
        shader.dispose();
        return;
      }
      final _LoadedTexture loaded = await _resolveTexture();
      image = loaded.image;
      ownsImage = loaded.owned;
      if (!mounted) {
        shader.dispose();
        if (ownsImage) image.dispose();
        return;
      }
      final ui.Image? oldTexture = _texture;
      final bool oldOwned = _ownsTexture;
      setState(() {
        _shader?.dispose();
        _shader = shader;
        _texture = image;
        _ownsTexture = ownsImage;
      });
      if (oldTexture != null && oldOwned) {
        oldTexture.dispose();
      }
      if (widget.spinOnAppear && !_reduceMotion && !_entrancePlayed) {
        _entrancePlayed = true;
        unawaited(
          _tapAngle.animateTo(
            _tapAngle.value + math.pi * 2,
            duration: widget.tapSpinDuration,
            curve: Curves.easeInOutCubic,
          ),
        );
      }
    } catch (error) {
      debugPrint('BrandBadge3D: Shader 初始化失败，使用降级图标: $error');
      shader?.dispose();
      if (image != null && ownsImage) {
        image.dispose();
      }
    }
  }

  Future<_LoadedTexture> _resolveTexture() async {
    final ui.Image? providedImage = widget.textureImage;
    if (providedImage != null) {
      return _LoadedTexture(await _normalizeTexture(providedImage), owned: true);
    }
    final Uint8List? bytes = widget.textureBytes;
    if (bytes != null) {
      final ui.Image decoded = await _decodeBytes(bytes);
      try {
        return _LoadedTexture(await _normalizeTexture(decoded), owned: true);
      } finally {
        decoded.dispose();
      }
    }
    final String? asset = widget.textureAsset;
    if (asset != null) {
      final ByteData data = await rootBundle.load(asset);
      final Uint8List assetBytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final ui.Image decoded = await _decodeBytes(assetBytes);
      try {
        return _LoadedTexture(await _normalizeTexture(decoded), owned: true);
      } finally {
        decoded.dispose();
      }
    }
    final ImageProvider? provider = widget.textureProvider;
    if (provider != null) {
      final ui.Image image = await _resolveProvider(provider);
      try {
        return _LoadedTexture(await _normalizeTexture(image), owned: true);
      } finally {
        image.dispose();
      }
    }
    final IconData? icon = widget.textureIcon;
    if (icon != null) {
      final Color color =
          widget.textureIconColor ?? Theme.of(context).colorScheme.primary;
      return _LoadedTexture(await _renderIcon(icon, color), owned: true);
    }
    throw StateError('BrandBadge3D 需要提供一种纹理来源');
  }

  Future<ui.Image> _decodeBytes(Uint8List bytes) async {
    final ui.Codec codec = await ui.instantiateImageCodec(bytes);
    try {
      final ui.FrameInfo frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  Future<ui.Image> _resolveProvider(ImageProvider provider) {
    final Completer<ui.Image> completer = Completer<ui.Image>();
    final ImageStream stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        if (!completer.isCompleted) {
          completer.complete(info.image.clone());
        }
        stream.removeListener(listener);
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  Future<ui.Image> _normalizeTexture(ui.Image source) async {
    const int dimension = 256;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    final Rect dst = Offset.zero & const Size.square(256.0);
    final Rect src = Offset.zero &
        Size(source.width.toDouble(), source.height.toDouble());
    final double safeInset = widget.padding * dimension / widget.size;
    final Rect insetDst = dst.deflate(safeInset);
    final FittedSizes fitted = applyBoxFit(BoxFit.contain, src.size, insetDst.size);
    final Rect srcRect = Alignment.center.inscribe(fitted.source, src);
    final Rect dstRect = Alignment.center.inscribe(fitted.destination, insetDst);
    final Paint paint = Paint()..filterQuality = FilterQuality.medium;
    canvas.drawImageRect(source, srcRect, dstRect, paint);
    final ui.Picture picture = recorder.endRecording();
    try {
      return await picture.toImage(dimension, dimension);
    } finally {
      picture.dispose();
    }
  }

  Future<ui.Image> _renderIcon(IconData icon, Color color) async {
    const int dimension = 256;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    final TextPainter painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: dimension * 0.68,
          height: 1,
          color: color,
        ),
      ),
    )..layout();
    painter.paint(
      canvas,
      Offset(
        (dimension - painter.width) / 2,
        (dimension - painter.height) / 2,
      ),
    );
    final ui.Picture picture = recorder.endRecording();
    try {
      return await picture.toImage(dimension, dimension);
    } finally {
      picture.dispose();
      painter.dispose();
    }
  }

  @override
  void dispose() {
    _autoController.dispose();
    _tapAngle.dispose();
    _shader?.dispose();
    final ui.Image? texture = _texture;
    if (texture != null && _ownsTexture) {
      texture.dispose();
    }
    super.dispose();
  }

  double _angleFor(double value) {
    final double local = (value + widget.rotationPhase) % 1.0;
    // 前 45% 的周期完成 360° 旋转，其余时间静止。
    if (local >= 0.45) return math.pi * 2;
    return Curves.easeInOutCubic.transform(local / 0.45) * math.pi * 2;
  }

  void _handleTap() {
    if (widget.tapToSpin && !_reduceMotion) {
      unawaited(
        _tapAngle.animateTo(
          _tapAngle.value + math.pi * 2,
          duration: widget.tapSpinDuration,
          curve: Curves.easeInOutCubic,
        ),
      );
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final Widget content;
    final ui.FragmentShader? shader = _shader;
    final ui.Image? texture = _texture;

    if (shader == null || texture == null) {
      content = _buildFallback(context);
    } else {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      final bool isDark = scheme.brightness == Brightness.dark;
      final Color base = isDark
          ? Color.lerp(scheme.surfaceContainerHighest, scheme.onSurface, 0.06)!
          : scheme.surfaceContainerHighest;
      final Color darkColor = isDark
          ? scheme.surfaceContainerLowest
          : Color.lerp(base, scheme.outlineVariant, 0.65)!;
      final Color lightColor = isDark
          ? Color.lerp(scheme.onSurface, scheme.surface, 0.25)!
          : scheme.surfaceContainerLowest;

      content = AnimatedBuilder(
        animation: Listenable.merge([_autoController, _tapAngle]),
        builder: (BuildContext context, Widget? child) {
          final double angle = _reduceMotion
              ? 0
              : (widget.autoRotate
                      ? _angleFor(_autoController.value)
                      : math.pi * 2) +
                  _tapAngle.value;
          return SizedBox(
            width: widget.size,
            height: widget.size,
            child: CustomPaint(
              painter: _BrandBadgePainter(
                shader: shader,
                texture: texture,
                angle: angle,
                baseColor: base,
                darkColor: darkColor,
                lightColor: lightColor,
              ),
            ),
          );
        },
      );
    }

    final bool interactive = widget.tapToSpin || widget.onTap != null;
    Widget result = SizedBox(
      width: widget.size,
      height: widget.size,
      child: content,
    );
    if (interactive) {
      result = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _handleTap,
        child: result,
      );
    }
    final String? label = widget.semanticLabel;
    if (label != null && label.isNotEmpty) {
      result = Semantics(
        label: label,
        image: true,
        button: interactive,
        child: ExcludeSemantics(child: result),
      );
    } else {
      result = ExcludeSemantics(child: result);
    }
    return result;
  }

  Widget _buildFallback(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isDark = scheme.brightness == Brightness.dark;
    final Color base = scheme.surfaceContainerHighest;
    final Color topFace = isDark
        ? Color.lerp(base, scheme.onSurface, 0.10)!
        : Color.lerp(base, scheme.surfaceContainerLowest, 0.75)!;
    final Color bottomFace = Color.lerp(
      base,
      isDark ? scheme.surfaceContainerLowest : scheme.outlineVariant,
      isDark ? 0.45 : 0.25,
    )!;
    final Color rimColor = Color.lerp(base, scheme.outlineVariant, 0.6)!;

    return Container(
      width: widget.size,
      height: widget.size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: AppRadius.allMD,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topFace, base, bottomFace],
          stops: const [0.0, 0.45, 1.0],
        ),
        border: Border.all(color: rimColor),
      ),
      child: widget.fallbackChild,
    );
  }
}

class _LoadedTexture {
  const _LoadedTexture(this.image, {required this.owned});

  final ui.Image image;
  final bool owned;
}

class _BrandBadgePainter extends CustomPainter {
  _BrandBadgePainter({
    required this.shader,
    required this.texture,
    required this.angle,
    required this.baseColor,
    required this.darkColor,
    required this.lightColor,
  });

  final ui.FragmentShader shader;
  final ui.Image texture;
  final double angle;
  final Color baseColor;
  final Color darkColor;
  final Color lightColor;

  @override
  void paint(Canvas canvas, Size size) {
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, angle)
      ..setFloat(3, baseColor.r)
      ..setFloat(4, baseColor.g)
      ..setFloat(5, baseColor.b)
      ..setFloat(6, darkColor.r)
      ..setFloat(7, darkColor.g)
      ..setFloat(8, darkColor.b)
      ..setFloat(9, lightColor.r)
      ..setFloat(10, lightColor.g)
      ..setFloat(11, lightColor.b)
      ..setImageSampler(0, texture, filterQuality: FilterQuality.medium);

    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _BrandBadgePainter oldDelegate) {
    return oldDelegate.shader != shader ||
        oldDelegate.texture != texture ||
        oldDelegate.angle != angle ||
        oldDelegate.baseColor != baseColor ||
        oldDelegate.darkColor != darkColor ||
        oldDelegate.lightColor != lightColor;
  }
}
