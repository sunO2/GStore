// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/app_design_preview.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';

/// Paperlight 设计系统预览页渲染测试（亮 / 暗各一次）。
///
/// 覆盖：色板（含表面阶梯 / statusColors）、字体阶梯、圆角、间距、按钮、
/// 输入框、Chip/分段、选中行、卡片、Snackbar/AppSheet 入口、空态 / 加载、动效。
Future<void> _pumpPreview(
  WidgetTester tester, {
  required Brightness brightness,
}) async {
  final theme = brightness == Brightness.dark
      ? ThemeDataBuilder.buildDarkTheme(null)
      : ThemeDataBuilder.buildLightTheme(null);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: const AppDesignPreviewPage(),
    ),
  );
  await tester.pump();
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 80,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
}

Future<void> _disposePreview(WidgetTester tester) async {
  // AppLoading 带循环动画，结束前卸载页面以释放 ticker。
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  for (final brightness in <Brightness>[Brightness.light, Brightness.dark]) {
    final modeName = brightness == Brightness.dark ? '深色' : '浅色';

    testWidgets('AppDesignPreviewPage $modeName：渲染全部分组且无异常', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpPreview(tester, brightness: brightness);

      expect(find.text('Paperlight 设计预览'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 1. 色板（核心色 / 表面阶梯 / 状态语义色）
      expect(
        find.byKey(const ValueKey('preview_section_palette')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_swatch_primary')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_swatch_L0 surfaceCanvas')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_swatch_success')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_swatch_infoContainer')),
        findsOneWidget,
      );

      // 2. 字体阶梯
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_typography')),
      );
      expect(find.text('字体阶梯 · Typography'), findsOneWidget);
      expect(find.text('轻纸 Paperlight 0123456789'), findsWidgets);
      expect(find.textContaining('headlineLarge'), findsOneWidget);

      // 3. 圆角
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_radius')),
      );
      expect(find.text('圆角 · Radius'), findsOneWidget);
      expect(find.textContaining('角色：按钮'), findsOneWidget);

      // 4. 间距
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_spacing')),
      );
      expect(find.text('间距 · Spacing'), findsOneWidget);
      expect(find.textContaining('页面左右 16'), findsOneWidget);

      // 5. 按钮
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_buttons')),
      );
      expect(find.text('按钮 · Button'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview_button_primary')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_button_danger')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_button_loading')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_button_disabled')),
        findsOneWidget,
      );
      expect(find.byType(AppButton), findsWidgets);

      // 6. 输入框（正常 + 错误）
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_inputs')),
      );
      expect(find.text('输入框 · Input'), findsOneWidget);
      expect(find.byType(AppTextField), findsNWidgets(2));
      expect(find.text('请输入有效内容'), findsOneWidget);

      // 7. Chip / 分段
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_selection_controls')),
      );
      expect(find.text('Chip 与分段 · Selection'), findsOneWidget);
      expect(find.text('已安装'), findsOneWidget);
      expect(find.text('列表'), findsOneWidget);
      expect(find.byType(AppSegmentedButton<int>), findsOneWidget);

      // 8. 选中行（AppSelectionStyle）
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_selected_rows')),
      );
      expect(find.text('选中行 · AppSelectionStyle'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview_selection_selected')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_selection_unselected')),
        findsOneWidget,
      );

      // 9. 卡片
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_cards')),
      );
      expect(find.text('卡片 · Card'), findsOneWidget);
      expect(find.text('可点击卡片'), findsOneWidget);
      expect(find.byType(AppCard), findsWidgets);

      // 10. Snackbar 演示入口
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_snackbar')),
      );
      expect(find.text('反馈 · Snackbar'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview_snackbar_success')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview_snackbar_error')),
        findsOneWidget,
      );

      // 11. AppSheet 演示入口
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_sheet')),
      );
      expect(find.text('弹层 · AppSheet'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview_sheet_content')), findsOneWidget);

      // 12. 空态 / 加载
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_state')),
      );
      expect(find.text('空态与加载 · State'), findsOneWidget);
      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.byType(AppLoading), findsNWidgets(3));
      expect(find.text('AppLoading · 禁止裸 CircularProgressIndicator'), findsOneWidget);

      // 13. 动效
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('preview_section_motion')),
      );
      expect(find.text('动效 · Motion'), findsOneWidget);
      expect(find.textContaining('fast 160ms'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _disposePreview(tester);
    });
  }

  testWidgets('AppDesignPreviewPage：Snackbar 与 AppSheet 演示按钮可交互', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpPreview(tester, brightness: Brightness.light);

    // Snackbar：点击成功提示后出现对应文案，停留后自动消失
    final snakeSuccess = find.byKey(
      const ValueKey('preview_snackbar_success'),
    );
    await _scrollTo(tester, snakeSuccess);
    await tester.tap(snakeSuccess);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('预览成功提示'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // 等待 Snackbar 停留计时与退场动画结束
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 500));

    // AppSheet：点击打开内容弹层，再关闭
    final sheetButton = find.byKey(const ValueKey('preview_sheet_content'));
    await _scrollTo(tester, sheetButton);
    await tester.tap(sheetButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Paperlight 弹层'), findsOneWidget);
    expect(find.text('清单项 1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Paperlight 弹层'), findsNothing);

    await _disposePreview(tester);
  });
}
