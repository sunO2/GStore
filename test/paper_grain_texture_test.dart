import 'dart:typed_data';
import 'dart:ui';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/paper_grain_texture.dart';

Future<Uint8List> _readRgba(ui.Image image) async {
  final data = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  expect(data, isNotNull);
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PaperGrainTile.resetForTest();
    PaperCanvasTile.resetForTest();
  });

  group('PaperGrainTile', () {
    test('180×180 确定性缓存，浅色黑噪点/深色白噪点，alpha 范围正确', () async {
      final light = PaperGrainTile.tile(dark: false);
      final dark = PaperGrainTile.tile(dark: true);
      expect(light.width, PaperGrainTile.tileSize);
      expect(light.height, PaperGrainTile.tileSize);
      expect(dark.width, PaperGrainTile.tileSize);
      expect(dark.height, PaperGrainTile.tileSize);
      expect(identical(PaperGrainTile.tile(dark: false), light), isTrue);
      expect(identical(PaperGrainTile.tile(dark: true), dark), isTrue);
      expect(PaperGrainTile.debugHasTile(dark: false), isTrue);
      expect(PaperGrainTile.debugHasTile(dark: true), isTrue);

      final lightBytes = await _readRgba(light);
      final darkBytes = await _readRgba(dark);
      var lightMaxAlpha = 0;
      var darkMaxAlpha = 0;
      var lightNonZero = 0;
      var darkNonZero = 0;
      for (var i = 0; i < lightBytes.length; i += 4) {
        final lightAlpha = lightBytes[i + 3];
        final darkAlpha = darkBytes[i + 3];
        if (lightAlpha > 0) {
          lightNonZero++;
          expect(lightBytes[i], 0, reason: '浅色 RGB 应为 black');
          expect(lightBytes[i + 1], 0);
          expect(lightBytes[i + 2], 0);
        }
        if (darkAlpha > 0) {
          darkNonZero++;
          expect(darkBytes[i], 255, reason: '深色 RGB 应为 white');
          expect(darkBytes[i + 1], 255);
          expect(darkBytes[i + 2], 255);
        }
        if (lightAlpha > lightMaxAlpha) lightMaxAlpha = lightAlpha;
        if (darkAlpha > darkMaxAlpha) darkMaxAlpha = darkAlpha;
      }
      expect(lightNonZero, greaterThan(0));
      expect(darkNonZero, greaterThan(0));
      expect(lightMaxAlpha, greaterThan(200));
      expect(lightMaxAlpha, lessThanOrEqualTo(230));
      expect(darkMaxAlpha, greaterThan(200));
      expect(darkMaxAlpha, lessThanOrEqualTo(230));

      // 重置后重新生成应得到完全一致的确定性纹理。
      PaperGrainTile.resetForTest();
      expect(PaperGrainTile.debugHasTile(dark: false), isFalse);
      expect(PaperGrainTile.debugHasTile(dark: true), isFalse);
      final regenerated = await _readRgba(PaperGrainTile.tile(dark: false));
      expect(regenerated, orderedEquals(lightBytes));
    });

    test('shader 缓存 identity 稳定', () {
      final a = PaperGrainTile.shader(dark: false);
      final b = PaperGrainTile.shader(dark: false);
      expect(identical(a, b), isTrue);
      expect(
        identical(
          PaperGrainTile.shader(dark: true),
          PaperGrainTile.shader(dark: true),
        ),
        isTrue,
      );
      PaperGrainTile.resetForTest();
      expect(identical(PaperGrainTile.shader(dark: false), a), isFalse);
    });

    test('overlayAlpha 随明暗与强度变化并 clamp 到 0..2', () {
      double light(double intensity) => PaperGrainTile.overlayAlpha(
        brightness: Brightness.light,
        intensity: intensity,
      );
      double dark(double intensity) => PaperGrainTile.overlayAlpha(
        brightness: Brightness.dark,
        intensity: intensity,
      );

      expect(light(0), 0.0);
      expect(light(1), closeTo(0.03, 1e-9));
      expect(light(2), closeTo(0.06, 1e-9));
      expect(light(99), closeTo(0.06, 1e-9));

      expect(dark(0), 0.0);
      expect(dark(1), closeTo(0.035 * 0.24, 1e-9));
      expect(dark(2), closeTo(0.035 * 2 * 0.24, 1e-9));
      expect(dark(99), closeTo(0.035 * 2 * 0.24, 1e-9));

      // 负强度夹到 0。
      expect(light(-3), 0.0);
      expect(dark(-3), 0.0);
    });

    test('paintOverlay 使用 srcOver 绘制且空尺寸/零强度不绘制', () async {
      Future<Uint8List> render(
        Size size, {
        Brightness brightness = Brightness.light,
        double intensity = 1.0,
      }) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        PaperGrainTile.paintOverlay(
          canvas,
          size,
          brightness: brightness,
          intensity: intensity,
        );
        final picture = recorder.endRecording();
        final image = picture.toImageSync(180, 180);
        picture.dispose();
        final bytes = await _readRgba(image);
        image.dispose();
        return bytes;
      }

      final painted = await render(const Size(180, 180));
      var nonZero = 0;
      var maxAlpha = 0;
      for (var i = 3; i < painted.length; i += 4) {
        final alpha = painted[i];
        if (alpha > 0) nonZero++;
        if (alpha > maxAlpha) maxAlpha = alpha;
      }
      expect(nonZero, greaterThan(0));
      // 浅色标准强度：瓦片最大 alpha ≈ 230/255 × 0.03 ≈ 0.027，8bit 最大约 7。
      expect(maxAlpha, inInclusiveRange(5, 9));

      final dark = await render(
        const Size(180, 180),
        brightness: Brightness.dark,
      );
      var darkMaxAlpha = 0;
      for (var i = 3; i < dark.length; i += 4) {
        if (dark[i] > darkMaxAlpha) darkMaxAlpha = dark[i];
      }
      expect(darkMaxAlpha, inInclusiveRange(1, 3));

      // 强度来回切换时 Paint 缓存 alpha 必须生效（不能沿用旧 Paint）。
      final doubleStrength = await render(const Size(180, 180), intensity: 2);
      var doubleMaxAlpha = 0;
      for (var i = 3; i < doubleStrength.length; i += 4) {
        if (doubleStrength[i] > doubleMaxAlpha) {
          doubleMaxAlpha = doubleStrength[i];
        }
      }
      expect(doubleMaxAlpha, greaterThan(maxAlpha));
      expect(doubleMaxAlpha, inInclusiveRange(11, 16));

      final backToSingle = await render(const Size(180, 180));
      expect(backToSingle, orderedEquals(painted));

      final empty = await render(Size.zero);
      expect(empty.every((b) => b == 0), isTrue);

      final off = await render(const Size(180, 180), intensity: 0);
      expect(off.every((b) => b == 0), isTrue);
    });
  });

  group('PaperCanvasTile', () {
    const color = Color(0xFFF7F5F0);
    const otherColor = Color(0xFF20242A);

    test('相同参数返回相同 shader；颜色/强度/亮度变化会重建', () {
      PaperCanvasTile.resetForTest();
      final base = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 1.0,
      );
      final same = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 1.0,
      );
      expect(identical(base, same), isTrue);
      expect(PaperCanvasTile.debugCacheLength, 1);

      // 强度量化到 1/1000，微小噪声不重建。
      final quantized = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 1.0002,
      );
      expect(identical(base, quantized), isTrue);
      expect(PaperCanvasTile.debugCacheLength, 1);

      final differentColor = PaperCanvasTile.shader(
        canvasColor: otherColor,
        brightness: Brightness.light,
        intensity: 1.0,
      );
      final differentIntensity = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 1.5,
      );
      final differentBrightness = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.dark,
        intensity: 1.0,
      );
      expect(identical(base, differentColor), isFalse);
      expect(identical(base, differentIntensity), isFalse);
      expect(identical(base, differentBrightness), isFalse);
      expect(PaperCanvasTile.debugCacheLength, 4);
    });

    test('缓存有上限并淘汰旧条目，reset 清理缓存', () {
      PaperCanvasTile.resetForTest();
      expect(PaperCanvasTile.debugCacheLength, 0);
      for (var i = 0; i < 12; i++) {
        PaperCanvasTile.shader(
          canvasColor: Color(0xFF000000 | i),
          brightness: Brightness.light,
          intensity: 1.0,
        );
        expect(PaperCanvasTile.debugCacheLength, lessThanOrEqualTo(8));
      }
      expect(PaperCanvasTile.debugCacheLength, 8);

      PaperCanvasTile.resetForTest();
      expect(PaperCanvasTile.debugCacheLength, 0);
      final rebuilt = PaperCanvasTile.shader(
        canvasColor: const Color(0xFF000000),
        brightness: Brightness.light,
        intensity: 1.0,
      );
      expect(rebuilt, isNotNull);
      expect(PaperCanvasTile.debugCacheLength, 1);
    });

    test('预合成瓦片不透明、含纸基色且强度 0 回退纯底色', () async {
      final shader = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 1.0,
      );

      Future<Uint8List> render(ui.ImageShader shader) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawRect(
          const Rect.fromLTWH(0, 0, 180, 180),
          Paint()..shader = shader,
        );
        final picture = recorder.endRecording();
        final image = picture.toImageSync(180, 180);
        picture.dispose();
        final bytes = await _readRgba(image);
        image.dispose();
        return bytes;
      }

      final bytes = await render(shader);

      var sawBaseColor = false;
      final distinct = <int>{};
      for (var i = 0; i < bytes.length; i += 4) {
        expect(bytes[i + 3], 255, reason: '预合成瓦片应为不透明');
        final rgb = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
        distinct.add(rgb);
        if (rgb == 0xF7F5F0) sawBaseColor = true;
      }
      expect(sawBaseColor, isTrue);
      expect(distinct.length, greaterThan(1), reason: '预合成瓦片必须包含颗粒变化');

      // 半透明纸色也必须按不透明纸面生成，避免路由转场透出旧页面。
      final semiShader = PaperCanvasTile.shader(
        canvasColor: color.withValues(alpha: 0.2),
        brightness: Brightness.light,
        intensity: 1.0,
      );
      final semiBytes = await render(semiShader);
      for (var i = 3; i < semiBytes.length; i += 4) {
        expect(semiBytes[i], 255, reason: '半透明输入不能产生半透明纸面瓦片');
      }

      final zeroShader = PaperCanvasTile.shader(
        canvasColor: color,
        brightness: Brightness.light,
        intensity: 0,
      );
      final zeroBytes = await render(zeroShader);
      for (var i = 0; i < zeroBytes.length; i += 4) {
        expect(
          (zeroBytes[i] << 16) | (zeroBytes[i + 1] << 8) | zeroBytes[i + 2],
          0xF7F5F0,
          reason: '强度 0 时 canvas 瓦片应只剩纯纸基色',
        );
        expect(zeroBytes[i + 3], 255);
      }
    });
  });
}
