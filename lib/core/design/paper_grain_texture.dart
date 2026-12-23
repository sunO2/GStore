import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:gstore/core/theme/app_theme_config.dart';

/// Paperlight 纸纹噪声瓦片与着色器缓存。
///
/// 纹理只保存归一化高斯噪声（浅色黑噪点 / 深色白噪点），固定种子确定性生成，
/// 整进程按明暗各缓存一次；实际强度由 Paint alpha 在绘制时调制，调节强度不需要
/// 重新生成瓦片。前景叠层使用普通 [BlendMode.srcOver]，避免全屏混合模式开销。
class PaperGrainTile {
  PaperGrainTile._();

  /// 瓦片边长（逻辑像素，1 纹素 = 1dp，对齐 FluxDown 的 180px 瓦片）。
  static const int tileSize = 180;

  /// 固定随机种子，保证每次启动纹理一致。
  static const int seed = 0x5EED;

  /// 浅色颗粒最大不透明度。
  static const double lightStrength = 0.03;

  /// 深色颗粒最大不透明度。
  static const double darkStrength = 0.035;

  static final List<ui.Image?> _tiles = <ui.Image?>[null, null];
  static final List<ui.ImageShader?> _shaders = <ui.ImageShader?>[null, null];
  static final List<Paint?> _paints = <Paint?>[null, null];
  static final List<double> _paintAlphas = <double>[-1.0, -1.0];
  static final Float64List _identityMatrix = Float64List.fromList(
    const <double>[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
  );

  /// 获取（并缓存）指定明暗的透明噪声瓦片。
  ///
  /// 浅色 RGB = black，深色 RGB = white，alpha 为归一化噪声（最大约 230）。
  static ui.Image tile({required bool dark}) {
    final index = dark ? 0 : 1;
    final cached = _tiles[index];
    if (cached != null) return cached;
    final image = _generate(dark: dark);
    _tiles[index] = image;
    return image;
  }

  /// 获取（并缓存）指定明暗的平铺 [ui.ImageShader]（[ui.TileMode.repeated]）。
  static ui.ImageShader shader({required bool dark}) {
    final index = dark ? 0 : 1;
    final cached = _shaders[index];
    if (cached != null) return cached;
    final created = ui.ImageShader(
      tile(dark: dark),
      ui.TileMode.repeated,
      ui.TileMode.repeated,
      _identityMatrix,
      // 1 纹素 = 1dp，最近邻采样成本最低，且颗粒本身就是高频噪声。
      filterQuality: FilterQuality.none,
    );
    _shaders[index] = created;
    return created;
  }

  /// 生成 180×180 颗粒图：每像素 alpha = 近似高斯噪声 × 0.9 × 255。
  ///
  /// 通过 `Picture.toImageSync` 同步栅格化：按 alpha 量化分桶后用
  /// `drawRawPoints` 一次性写入，避免逐像素 drawRect；只在首次切到该明暗时执行。
  static ui.Image _generate({required bool dark}) {
    final random = math.Random(seed);
    // 瓦片保存归一化噪声（最大 0.9）；实际强度由 paintOverlay 的 Paint alpha
    // 调制，这样调节强度无需重新生成/缓存瓦片。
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

  /// 供 [BlendMode.srcOver] 绘制使用的 paint alpha。
  ///
  /// 强度先夹到 0..2；深色乘 0.24 近似原 softLight 的视觉强度。
  static double overlayAlpha({
    required Brightness brightness,
    required double intensity,
  }) {
    final clamped = AppThemeConfig.normalizePaperTextureIntensity(intensity);
    if (brightness == Brightness.dark) {
      return darkStrength * clamped * 0.24;
    }
    return lightStrength * clamped;
  }

  /// 用 [BlendMode.srcOver] 绘制全屏纸纹；尺寸为空或 alpha <= 0 时直接返回。
  ///
  /// 复用缓存 shader 与按 (明暗, alpha) 缓存的 Paint，避免每帧重建。
  static void paintOverlay(
    Canvas canvas,
    Size size, {
    required Brightness brightness,
    required double intensity,
  }) {
    if (size.isEmpty) return;
    final alpha = overlayAlpha(brightness: brightness, intensity: intensity);
    if (alpha <= 0) return;
    final dark = brightness == Brightness.dark;
    final index = dark ? 0 : 1;
    var paint = _paints[index];
    if (paint == null || _paintAlphas[index] != alpha) {
      paint = Paint()
        ..shader = shader(dark: dark)
        ..blendMode = BlendMode.srcOver
        // shader 存在时仅 alpha 参与调制；颜色与瓦片同色以兼容各后端。
        ..color = (dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000))
            .withValues(alpha: alpha);
      _paints[index] = paint;
      _paintAlphas[index] = alpha;
    }
    canvas.drawRect(Offset.zero & size, paint);
  }

  /// 测试用：是否已缓存该明暗瓦片。
  @visibleForTesting
  static bool debugHasTile({required bool dark}) =>
      _tiles[dark ? 0 : 1] != null;

  /// 测试用：释放缓存（重新测试生成逻辑时调用）。
  @visibleForTesting
  static void resetForTest() {
    _paints[0] = null;
    _paints[1] = null;
    _paintAlphas[0] = -1.0;
    _paintAlphas[1] = -1.0;
    for (var i = 0; i < _shaders.length; i++) {
      _shaders[i]?.dispose();
      _shaders[i] = null;
    }
    for (final image in _tiles) {
      image?.dispose();
    }
    _tiles[0] = null;
    _tiles[1] = null;
  }
}

/// 将纸基色 + 颗粒预合成为不透明 180×180 小瓦片的缓存着色器。
///
/// 全屏只需一次不透明纹理绘制（[BlendMode.srcOver]），不再逐帧执行混合模式与
/// 全屏混合；按 (canvasColor ARGB, 亮度, 量化强度) 缓存，最多保留
/// [_maxCacheEntries] 条（LRU 淘汰）。
class PaperCanvasTile {
  PaperCanvasTile._();

  static const int _maxCacheEntries = 8;
  static final Float64List _identityMatrix = Float64List.fromList(
    const <double>[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
  );
  static final LinkedHashMap<(int, int, int), _PaperCanvasTileEntry> _cache =
      LinkedHashMap<(int, int, int), _PaperCanvasTileEntry>();

  /// 最近一次命中的缓存键/条目，避免转场等连续 `draw` 调用每帧改动 LRU 顺序。
  static (int, int, int)? _lastKey;
  static _PaperCanvasTileEntry? _lastEntry;

  /// 获取（并缓存）与纸基色、亮度、强度对应的不透明平铺着色器。
  ///
  /// 返回的 shader 由内部 LRU 缓存托管所有权；调用方应在当次绘制中使用，
  /// 不要跨缓存淘汰/reset 长期持有。颜料底色 `canvasColor` 的 alpha 会被强制
  /// 归一为不透明，保证纸面与路由转场的完全不透明语义。
  static ui.ImageShader shader({
    required Color canvasColor,
    required Brightness brightness,
    required double intensity,
  }) => _entryFor(
    canvasColor: canvasColor,
    brightness: brightness,
    intensity: intensity,
  ).shader;

  /// 用缓存好的 `Paint + ImageShader` 一次性绘制全屏不透明纸面瓦片。
  ///
  /// 命中最近一次缓存时不触发 LRU map 删除/重插，避免路由转场逐帧产生额外
  /// map 操作和 `Paint` 分配。
  static void draw(
    Canvas canvas,
    Size size, {
    required Color canvasColor,
    required Brightness brightness,
    required double intensity,
  }) {
    if (size.isEmpty) return;
    final entry = _entryFor(
      canvasColor: canvasColor,
      brightness: brightness,
      intensity: intensity,
    );
    canvas.drawRect(Offset.zero & size, entry.paint);
  }

  static _PaperCanvasTileEntry _entryFor({
    required Color canvasColor,
    required Brightness brightness,
    required double intensity,
  }) {
    final clamped = AppThemeConfig.normalizePaperTextureIntensity(intensity);
    final quantized = (clamped * 1000).round();
    final opaqueColor = canvasColor.withValues(alpha: 1.0);
    final key = (
      opaqueColor.toARGB32(),
      brightness == Brightness.dark ? 1 : 0,
      quantized,
    );
    if (key == _lastKey && _lastEntry != null) {
      return _lastEntry!;
    }
    final cached = _cache.remove(key);
    if (cached != null) {
      // 命中后移到末尾，维持 LRU 顺序。
      _cache[key] = cached;
      _lastKey = key;
      _lastEntry = cached;
      return cached;
    }

    final entry = _build(
      canvasColor: opaqueColor,
      brightness: brightness,
      intensity: quantized / 1000.0,
    );
    _cache[key] = entry;
    _lastKey = key;
    _lastEntry = entry;
    while (_cache.length > _maxCacheEntries) {
      final oldestKey = _cache.keys.first;
      final evicted = _cache.remove(oldestKey);
      if (identical(evicted, _lastEntry)) {
        _lastKey = null;
        _lastEntry = null;
      }
      evicted?.dispose();
    }
    return entry;
  }

  static _PaperCanvasTileEntry _build({
    required Color canvasColor,
    required Brightness brightness,
    required double intensity,
  }) {
    const side = PaperGrainTile.tileSize;
    final sideF = side.toDouble();
    final rect = Rect.fromLTWH(0, 0, sideF, sideF);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, rect);
    canvas.drawRect(rect, Paint()..color = canvasColor);
    PaperGrainTile.paintOverlay(
      canvas,
      Size(sideF, sideF),
      brightness: brightness,
      intensity: intensity,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(side, side);
    picture.dispose();
    final shader = ui.ImageShader(
      image,
      ui.TileMode.repeated,
      ui.TileMode.repeated,
      _identityMatrix,
      filterQuality: FilterQuality.none,
    );
    return _PaperCanvasTileEntry(image: image, shader: shader);
  }

  /// 测试用：当前缓存条数。
  @visibleForTesting
  static int get debugCacheLength => _cache.length;

  /// 测试用：清理并释放全部缓存。
  @visibleForTesting
  static void resetForTest() {
    for (final entry in _cache.values) {
      entry.dispose();
    }
    _cache.clear();
    _lastKey = null;
    _lastEntry = null;
  }
}

class _PaperCanvasTileEntry {
  _PaperCanvasTileEntry({required this.image, required this.shader}) {
    paint = Paint()..shader = shader;
  }

  final ui.Image image;
  final ui.ImageShader shader;
  late final Paint paint;

  void dispose() {
    shader.dispose();
    image.dispose();
  }
}
