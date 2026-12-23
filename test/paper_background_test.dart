import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_config_normalizer.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    PaperGrainTile.resetForTest();
    PaperCanvasTile.resetForTest();
  });

  group('AppThemeConfig 纸张纹理', () {
    test('默认 canvas + 1.0 强度，JSON 往返，copyWith 保留，非法索引返回 null', () {
      const defaults = AppThemeConfig.default_;
      expect(defaults.paperTexture, AppPaperTexture.canvas);
      expect(defaults.paperTextureIntensity, 1.0);
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{}).paperTexture,
        AppPaperTexture.canvas,
      );
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{}).paperTextureIntensity,
        1.0,
      );

      final overlay = defaults.copyWith(
        paperTexture: AppPaperTexture.overlay,
        paperTextureIntensity: 1.65,
      );
      expect(overlay.paperTexture, AppPaperTexture.overlay);
      expect(overlay.paperTextureIntensity, 1.65);
      final restored = AppThemeConfig.fromJson(overlay.toJson());
      expect(restored.paperTexture, AppPaperTexture.overlay);
      expect(restored.paperTextureIntensity, closeTo(1.65, 1e-9));
      expect(restored, overlay);

      // 切换其它配置项不会丢失纸张纹理设置。
      final copied = overlay.copyWith(fontStyle: AppFontStyle.large);
      expect(copied.paperTexture, AppPaperTexture.overlay);
      expect(copied.paperTextureIntensity, 1.65);

      // 强度越界/非法值规范化到 0~2 或回落默认值。
      expect(AppThemeConfig.normalizePaperTextureIntensity(-1), 0.0);
      expect(AppThemeConfig.normalizePaperTextureIntensity(3.5), 2.0);
      expect(
        AppThemeConfig.normalizePaperTextureIntensity('bad'),
        AppThemeConfig.paperTextureIntensityDefault,
      );
      expect(
        AppThemeConfig.normalizePaperTextureIntensity(double.nan),
        AppThemeConfig.paperTextureIntensityDefault,
      );
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{'paperTextureIntensity': 9})
            .paperTextureIntensity,
        2.0,
      );

      expect(
        ThemeConfigNormalizer.parse(<String, dynamic>{
          'paperTexture': AppPaperTexture.off.index,
        })!.paperTexture,
        AppPaperTexture.off,
      );
      expect(
        ThemeConfigNormalizer.parse(<String, dynamic>{'paperTexture': 99}),
        isNull,
      );
    });

    test('ThemeDataBuilder 写入 PaperTextureThemeData 强度扩展', () {
      final theme = ThemeDataBuilder.buildLightTheme(
        null,
        config: const AppThemeConfig(paperTextureIntensity: 1.5),
      );
      final paper = theme.extension<PaperTextureThemeData>();
      expect(paper, isNotNull);
      expect(paper!.intensity, 1.5);
      expect(paper.clampedIntensity, 1.5);

      final clamped = ThemeDataBuilder.buildDarkTheme(
        null,
        config: const AppThemeConfig(paperTextureIntensity: 99),
      );
      expect(clamped.extension<PaperTextureThemeData>()!.clampedIntensity, 2.0);
    });
  });

  group('纸面色 surfaceCanvas', () {
    test('亮/暗画布均混入冷中性纸色，不再是纯动态表面色', () {
      final lightScheme = ThemeDataBuilder.buildLightTheme(null).colorScheme;
      final darkScheme = ThemeDataBuilder.buildDarkTheme(null).colorScheme;

      expect(
        lightScheme.surfaceCanvas,
        Color.alphaBlend(
          AppColors.paperTintLight.withValues(alpha: 0.55),
          lightScheme.surfaceContainerLowest,
        ),
      );
      expect(
        darkScheme.surfaceCanvas,
        Color.alphaBlend(
          AppColors.paperTintDark.withValues(alpha: 0.45),
          darkScheme.surface,
        ),
      );
      expect(
        lightScheme.surfaceCanvas,
        isNot(lightScheme.surfaceContainerLowest),
      );
      expect(darkScheme.surfaceCanvas, isNot(darkScheme.surface));
    });
  });

  group('PaperGrainTile', () {
    test('180×180 确定性缓存的低 alpha 颗粒图', () async {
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

      final data = await light.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(data, isNotNull);
      final bytes = data!.buffer.asUint8List();
      var nonZero = 0;
      var maxAlpha = 0;
      for (var i = 3; i < bytes.length; i += 4) {
        final alpha = bytes[i];
        if (alpha > 0) nonZero++;
        if (alpha > maxAlpha) maxAlpha = alpha;
      }
      expect(nonZero, greaterThan(0));
      // 瓦片保存 0.9 归一化噪声（0.9 * 255 ≈ 230），强度在绘制时调制。
      expect(maxAlpha, greaterThan(200));
      expect(maxAlpha, lessThanOrEqualTo(230));
    });
  });

  group('PaperGrainPainter', () {
    test('统一 srcOver 叠加，亮度/强度变化才重绘', () {
      const light = PaperGrainPainter(brightness: Brightness.light);
      const dark = PaperGrainPainter(brightness: Brightness.dark);
      expect(light.blendMode, BlendMode.srcOver);
      expect(dark.blendMode, BlendMode.srcOver);
      expect(light.shouldRepaint(dark), isTrue);
      expect(
        light.shouldRepaint(
          const PaperGrainPainter(brightness: Brightness.light),
        ),
        isFalse,
      );
      expect(
        light.shouldRepaint(
          const PaperGrainPainter(brightness: Brightness.light, intensity: 1.5),
        ),
        isTrue,
      );
    });

    test('强度倍率调制有效 srcOver alpha 并夹到 0~2', () {
      const light = PaperGrainPainter(brightness: Brightness.light);
      const dark = PaperGrainPainter(brightness: Brightness.dark);
      expect(
        light.effectiveStrength,
        closeTo(
          PaperGrainTile.overlayAlpha(
            brightness: Brightness.light,
            intensity: 1.0,
          ),
          1e-9,
        ),
      );
      expect(
        dark.effectiveStrength,
        closeTo(
          PaperGrainTile.overlayAlpha(
            brightness: Brightness.dark,
            intensity: 1.0,
          ),
          1e-9,
        ),
      );
      // 浅色标准强度 0.03；深色为 darkStrength * 0.24 的等效 srcOver alpha。
      expect(light.effectiveStrength, closeTo(0.03, 1e-9));
      expect(dark.effectiveStrength, closeTo(0.035 * 0.24, 1e-9));

      const lightStrong = PaperGrainPainter(
        brightness: Brightness.light,
        intensity: 2,
      );
      expect(
        lightStrong.effectiveStrength,
        closeTo(
          PaperGrainTile.overlayAlpha(
            brightness: Brightness.light,
            intensity: 2.0,
          ),
          1e-9,
        ),
      );
      expect(lightStrong.effectiveStrength, closeTo(0.06, 1e-9));

      const lightOff = PaperGrainPainter(
        brightness: Brightness.light,
        intensity: 0,
      );
      expect(lightOff.effectiveStrength, 0.0);

      const lightClamped = PaperGrainPainter(
        brightness: Brightness.light,
        intensity: 99,
      );
      expect(lightClamped.clampedIntensity, 2.0);
      expect(lightClamped.effectiveStrength, closeTo(0.06, 1e-9));
    });
  });

  group('PaperCanvasPainter', () {
    test('颜色/明暗/强度变化才重绘', () {
      const painter = PaperCanvasPainter(
        canvasColor: Color(0xFFF5F3EE),
        brightness: Brightness.light,
      );
      expect(
        painter.shouldRepaint(
          const PaperCanvasPainter(
            canvasColor: Color(0xFFF5F3EE),
            brightness: Brightness.light,
          ),
        ),
        isFalse,
      );
      expect(
        painter.shouldRepaint(
          const PaperCanvasPainter(
            canvasColor: Color(0xFF000000),
            brightness: Brightness.light,
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          const PaperCanvasPainter(
            canvasColor: Color(0xFFF5F3EE),
            brightness: Brightness.dark,
          ),
        ),
        isTrue,
      );
      expect(
        painter.shouldRepaint(
          const PaperCanvasPainter(
            canvasColor: Color(0xFFF5F3EE),
            brightness: Brightness.light,
            intensity: 1.5,
          ),
        ),
        isTrue,
      );
    });
  });

  group('PaperBackdrop', () {
    testWidgets('off：不渲染纸纹层', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(null),
          builder: (context, child) => const PaperBackdrop(
            mode: AppPaperTexture.off,
            child: Scaffold(body: SizedBox()),
          ),
          home: const SizedBox(),
        ),
      );
      expect(find.byType(PaperGrainOverlay), findsNothing);
      expect(find.byType(PaperCanvasPainter), findsNothing);
    });

    testWidgets('canvas：单层预合成纸面绘制，子树 Scaffold/AppBar 透明且读取强度扩展', (
      tester,
    ) async {
      ThemeData? captured;
      ThemeData? outer;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(
            null,
            config: const AppThemeConfig(paperTextureIntensity: 1.5),
          ),
          builder: (context, child) {
            outer = Theme.of(context);
            return PaperBackdrop(
              mode: AppPaperTexture.canvas,
              child: Builder(
                builder: (innerContext) {
                  captured = Theme.of(innerContext);
                  return const Scaffold(body: SizedBox());
                },
              ),
            );
          },
          home: const SizedBox(),
        ),
      );
      expect(captured, isNotNull);
      expect(outer, isNotNull);
      expect(captured!.scaffoldBackgroundColor, Colors.transparent);
      expect(captured!.appBarTheme.backgroundColor, Colors.transparent);
      // 内容层外仍保持原画布纸面色。
      expect(outer!.scaffoldBackgroundColor, outer!.colorScheme.surfaceCanvas);

      final canvasPaintFinder = find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is PaperCanvasPainter,
      );
      expect(canvasPaintFinder, findsOneWidget);
      final canvasPainter =
          tester.widget<CustomPaint>(canvasPaintFinder).painter!
              as PaperCanvasPainter;
      expect(canvasPainter.canvasColor, outer!.colorScheme.surfaceCanvas);
      expect(canvasPainter.brightness, outer!.brightness);
      expect(canvasPainter.intensity, 1.5);

      // 回归保护：canvas 模式不再额外嵌套前景叠层或单独 ColoredBox。
      expect(find.byType(PaperGrainOverlay), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox &&
              widget.color == outer!.colorScheme.surfaceCanvas,
        ),
        findsNothing,
      );
    });

    testWidgets('canvas 模式路由转场：新页面自带不透明纸面，不透视上一页', (tester) async {
      ThemeData? capturedInnerTheme;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(null),
          builder: (context, child) => PaperBackdrop(
            mode: AppPaperTexture.canvas,
            child: child ?? const SizedBox(),
          ),
          home: Builder(
            builder: (context) {
              capturedInnerTheme = Theme.of(context);
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const Scaffold(body: Center(child: Text('第二页'))),
                        ),
                      );
                    },
                    child: const Text('打开第二页'),
                  ),
                ),
              );
            },
          ),
        ),
      );
      expect(capturedInnerTheme!.scaffoldBackgroundColor, Colors.transparent);

      await tester.tap(find.text('打开第二页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 转场进行中：新页的 CustomPaint 绘制不透明纸面，旧页不会从其背后透出。
      final paperSurface = find.ancestor(
        of: find.text('第二页'),
        matching: find.byType(PaperPageSurface),
      );
      expect(paperSurface, findsOneWidget);
      final surfacePaintFinder = find.descendant(
        of: paperSurface,
        matching: find.byKey(const ValueKey('paper_page_surface_paint')),
      );
      expect(surfacePaintFinder, findsOneWidget);
      expect(tester.widget<CustomPaint>(surfacePaintFinder).painter, isNotNull);
      expect(
        find.descendant(
          of: paperSurface,
          matching: find.byType(PaperGrainOverlay),
        ),
        findsNothing,
        reason: '单 CustomPaint 绘制纸面，不再嵌套 RepaintBoundary/纸纹组件',
      );

      await tester.pumpAndSettle();
      expect(find.text('第二页'), findsOneWidget);

      // 转场完成后：painter 为 null，常态由根层 PaperBackdrop 提供纸面。
      final settledSurface = find.ancestor(
        of: find.text('第二页'),
        matching: find.byType(PaperPageSurface),
      );
      expect(settledSurface, findsOneWidget);
      final settledPaintFinder = find.descendant(
        of: settledSurface,
        matching: find.byKey(const ValueKey('paper_page_surface_paint')),
      );
      expect(tester.widget<CustomPaint>(settledPaintFinder).painter, isNull);

      // 返回转场进行中：再次恢复独立纸面，避免透出旧页。
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final poppingPaintFinder = find.descendant(
        of: settledSurface,
        matching: find.byKey(const ValueKey('paper_page_surface_paint')),
      );
      expect(tester.widget<CustomPaint>(poppingPaintFinder).painter, isNotNull);
      await tester.pumpAndSettle();
    });

    testWidgets('off 模式路由转场不额外包裹纸面层', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildLightTheme(null),
          builder: (context, child) => PaperBackdrop(
            mode: AppPaperTexture.off,
            child: child ?? const SizedBox(),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const Scaffold(body: Center(child: Text('第二页'))),
                      ),
                    );
                  },
                  child: const Text('打开第二页'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开第二页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.ancestor(
          of: find.text('第二页'),
          matching: find.byType(PaperPageSurface),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
    });

    testWidgets('overlay：纸纹叠在内容之上，不改变 Scaffold 背景', (tester) async {
      ThemeData? captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDataBuilder.buildDarkTheme(null),
          builder: (context, child) => PaperBackdrop(
            mode: AppPaperTexture.overlay,
            child: Builder(
              builder: (innerContext) {
                captured = Theme.of(innerContext);
                return const Scaffold(body: SizedBox());
              },
            ),
          ),
          home: const SizedBox(),
        ),
      );
      expect(find.byType(PaperGrainOverlay), findsOneWidget);
      expect(find.byType(PaperCanvasPainter), findsNothing);
      expect(captured!.scaffoldBackgroundColor, isNot(Colors.transparent));

      final stack = tester.widget<Stack>(
        find
            .ancestor(
              of: find.byType(PaperGrainOverlay),
              matching: find.byType(Stack),
            )
            .first,
      );
      expect(stack.children.length, 2);
      expect(stack.children.last, isA<PaperGrainOverlay>());
      expect(
        find.descendant(
          of: find.byType(PaperGrainOverlay),
          matching: find.byType(IgnorePointer),
        ),
        findsOneWidget,
      );
    });
  });
}
