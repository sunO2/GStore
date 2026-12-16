import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';

/// AppSheetScaffold 键盘（viewInsets）几何验收。
///
/// 本文件拥有「键盘弹出时弹层不被顶出/裁剪」的几何验收（todo 4 只测表面行为）。
/// 直接 pump [AppSheetScaffold] 到带 `viewInsets` 的 [MediaQuery] 下，
/// **不**经过 `AppSheet.showCustom`（后者已用底部 padding 上推，会让测试
/// 在缺少 clamp 时也误通过）。
void main() {
  const double screenHeight = 800.0;
  const double topPadding = 24.0;
  const double factor = 0.8;

  MediaQueryData media({double insetBottom = 0}) => MediaQueryData(
    size: const Size(400, screenHeight),
    padding: const EdgeInsets.only(top: topPadding, bottom: 12),
    viewInsets: EdgeInsets.only(bottom: insetBottom),
  );

  Widget host(MediaQueryData data) => MaterialApp(
    home: MediaQuery(
      data: data,
      child: Scaffold(
        // 隔离 AppSheetScaffold 自身几何：不让 Scaffold 替我们压缩 viewInsets。
        resizeToAvoidBottomInset: false,
        body: AppSheetScaffold(
          title: '键盘测试',
          // 超长内容：正常情况下限高后由内部滚动消化。
          content: const SizedBox(height: 5000),
          actions: [FilledButton(onPressed: () {}, child: const Text('确认'))],
        ),
      ),
    ),
  );

  /// 覆盖测试窗口尺寸，使 MediaQuery.size 与实际约束一致（默认 800x600
  /// 会把弹层约束压在 600，测不出 0.8 * 800 的比例限高）。
  void useTestSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, screenHeight);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('键盘弹出：高度被 viewInsets 压缩到可用高度内', (tester) async {
    useTestSurface(tester);
    await tester.pumpWidget(host(media(insetBottom: 300)));

    // 键盘压缩后的可用高度（扣掉 viewInsets 与顶部安全区）。
    final double available = screenHeight - 300 - topPadding; // 476
    // 未 clamp 时的比例限高。
    const double unclampedCap = screenHeight * factor; // 640

    // 反证：0.8 比例限高本身超过键盘压缩后的可用高度，
    // 若不做 clamp，弹层高度会是 640 而非 476 —— 证明 clamp 才是通过原因。
    expect(unclampedCap, greaterThan(available));

    final size = tester.getSize(find.byType(AppSheetScaffold));
    expect(
      size.height,
      lessThanOrEqualTo(available),
      reason: '键盘弹出时弹层不得高于可用高度，否则会被顶出/裁剪',
    );
    expect(size.height, moreOrLessEquals(available, epsilon: 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('无键盘：0.8 比例限高行为保持不变', (tester) async {
    useTestSurface(tester);
    await tester.pumpWidget(host(media()));

    final size = tester.getSize(find.byType(AppSheetScaffold));
    expect(
      size.height,
      moreOrLessEquals(screenHeight * factor, epsilon: 0.5),
      reason: 'viewInsets.bottom == 0 时保持原有 0.8 比例限高',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认三段式结构：外层圆角 + 内容卡片圆角/裁切/浅主题色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppSheetScaffold(
            title: '标题',
            content: const ColoredBox(
              key: Key('sheet-content'),
              color: Colors.red,
              child: SizedBox(height: 80, child: Text('内容')),
            ),
            actions: [FilledButton(onPressed: () {}, child: const Text('确定'))],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scheme = Theme.of(tester.element(find.byType(AppSheetScaffold)))
        .colorScheme;
    final clips = tester
        .widgetList<ClipRRect>(
          find.descendant(
            of: find.byType(AppSheetScaffold),
            matching: find.byType(ClipRRect),
          ),
        )
        .toList();
    final materials = tester
        .widgetList<Material>(
          find.descendant(
            of: find.byType(AppSheetScaffold),
            matching: find.byType(Material),
          ),
        )
        .toList();

    // 外层弹层圆角 + 裁切 + 外层纸白底
    expect(clips.first.clipBehavior, Clip.antiAlias);
    expect(
      clips.first.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(AppRadius.xxl)),
    );
    expect(materials.first.color, scheme.sheetSurface);

    // 内容卡片：圆角裁切 + 浅主题色背景（与标题/操作区分层）
    final cardClip = clips.firstWhere(
      (c) => c.borderRadius == AppSheetScaffold.defaultContentBorderRadius,
    );
    expect(cardClip.clipBehavior, Clip.antiAlias);
    final cardMaterial = materials.firstWhere(
      (m) => m.color == scheme.sheetContentSurface,
    );
    expect(cardMaterial.color, scheme.sheetContentSurface);

    // 标题在内容卡片外（紧贴外层），内容在卡片内
    final titleTop = tester.getTopLeft(find.text('标题')).dy;
    final contentTop = tester
        .getTopLeft(find.byKey(const Key('sheet-content')))
        .dy;
    expect(contentTop, greaterThan(titleTop));
    expect(tester.takeException(), isNull);
  });

  testWidgets('支持自定义 header / footer，且内容卡片可关闭', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppSheetScaffold(
            header: const Text('custom-header', key: Key('custom-header')),
            content: const Text('custom-content', key: Key('custom-content')),
            footer: const Text('custom-footer', key: Key('custom-footer')),
            contentCard: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('custom-header')), findsOneWidget);
    expect(find.byKey(const Key('custom-footer')), findsOneWidget);
    final clips = find.descendant(
      of: find.byType(AppSheetScaffold),
      matching: find.byType(ClipRRect),
    );
    // contentCard:false 时仅外层弹层有一层圆角裁切
    expect(clips, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('统一内容 padding 默认值', () {
    Widget sheetWithContent({
      EdgeInsetsGeometry? contentPadding,
      EdgeInsetsGeometry? contentMargin,
      bool contentCard = true,
    }) => MaterialApp(
      home: Scaffold(
        body: AppSheetScaffold(
          title: 'padding',
          contentPadding: contentPadding,
          contentMargin: contentMargin,
          contentCard: contentCard,
          content: const SizedBox.shrink(key: Key('sheet-content')),
          actions: [FilledButton(onPressed: () {}, child: const Text('确定'))],
        ),
      ),
    );

    testWidgets('默认外边距 8 + 内容 padding 12 = 距弹层边缘 20（与标题对齐）', (tester) async {
      await tester.pumpWidget(sheetWithContent());
      await tester.pumpAndSettle();

      expect(AppSheetScaffold.defaultContentPadding, AppSpacing.allMD);
      expect(
        AppSheetScaffold.defaultContentMargin,
        const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      );
      final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
      final contentLeft = tester
          .getTopLeft(find.byKey(const Key('sheet-content')))
          .dx;
      expect(
        contentLeft - scaffoldLeft,
        closeTo(AppSpacing.xl, 0.5),
        reason: '默认内容距弹层边缘应为 8 + 12 = 20px',
      );
    });

    testWidgets('显式 EdgeInsets.zero 只保留卡片外边距（不叠加默认 padding）', (tester) async {
      await tester.pumpWidget(
        sheetWithContent(contentPadding: EdgeInsets.zero),
      );
      await tester.pumpAndSettle();

      final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
      final contentLeft = tester
          .getTopLeft(find.byKey(const Key('sheet-content')))
          .dx;
      expect(contentLeft - scaffoldLeft, closeTo(AppSpacing.sm, 0.5));
    });

    testWidgets('contentMargin + contentPadding 均为 zero 时贴弹层边缘', (
      tester,
    ) async {
      await tester.pumpWidget(
        sheetWithContent(
          contentPadding: EdgeInsets.zero,
          contentMargin: EdgeInsets.zero,
        ),
      );
      await tester.pumpAndSettle();

      final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
      final contentLeft = tester
          .getTopLeft(find.byKey(const Key('sheet-content')))
          .dx;
      expect(contentLeft - scaffoldLeft, closeTo(0, 0.5));
    });

    testWidgets('显式自定义 padding 按调用方值生效（不额外叠加）', (tester) async {
      await tester.pumpWidget(
        sheetWithContent(
          contentPadding: const EdgeInsets.symmetric(horizontal: 7),
        ),
      );
      await tester.pumpAndSettle();

      final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
      final contentLeft = tester
          .getTopLeft(find.byKey(const Key('sheet-content')))
          .dx;
      expect(contentLeft - scaffoldLeft, closeTo(AppSpacing.sm + 7, 0.5));
    });

    testWidgets('contentCard=false 时不套卡片外边距/背景', (tester) async {
      await tester.pumpWidget(
        sheetWithContent(contentCard: false, contentPadding: EdgeInsets.zero),
      );
      await tester.pumpAndSettle();

      final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
      final contentLeft = tester
          .getTopLeft(find.byKey(const Key('sheet-content')))
          .dx;
      expect(contentLeft - scaffoldLeft, closeTo(0, 0.5));
    });
  });

  test('生产页面无裸 showModalBottomSheet（统一走 AppSheet/AppDialogs）', () {
    const paths = [
      'lib/core/design/app_sheet.dart',
      'lib/page/backup/logic.dart',
      'lib/page/detail/detail_ui_mixins.dart',
      'lib/page/detail/widgets/more_actions_sheet.dart',
    ];
    for (final path in paths) {
      final source = File(path).readAsStringSync();
      if (path == 'lib/core/design/app_sheet.dart') {
        // 统一骨架自身允许是唯一 showModalBottomSheet 实现点。
        expect(source.contains('showModalBottomSheet'), isTrue);
      } else {
        expect(
          RegExp(r'\bshowModalBottomSheet\s*\(').hasMatch(source),
          isFalse,
          reason: '$path 不得直接调用 showModalBottomSheet',
        );
      }
    }
  });
}
