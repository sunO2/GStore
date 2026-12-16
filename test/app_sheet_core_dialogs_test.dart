import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_sheet.dart';

/// core design 层 AppDialogs 弹层在 AppSheetScaffold v2 下的布局回归：
/// - showSelectionBottomSheet：内容卡片 margin 8 + 行内 padding 12 = 20
///   与标题区对齐，且选择项可正常返回结果。
/// - showBottomSheet：children 位于默认内容卡片内（距弹层左缘 20），
///   并可通过 [AppDialogs.popSheet] 关闭。
void main() {
  Future<void> openFromButton(
    WidgetTester tester, {
    required Future<void> Function(BuildContext context) onPressed,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => onPressed(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('showSelectionBottomSheet：卡片默认外边距 + 行 padding 对齐标题 20px', (
    tester,
  ) async {
    late Future<int?> result;
    await openFromButton(
      tester,
      onPressed: (context) async {
        result = AppDialogs.showSelectionBottomSheet<int>(
          context: context,
          title: '自动更新间隔',
          items: const [0, 1],
          selectedItem: 1,
          itemLabel: (v) => v == 0 ? '仅手动' : '每 1 小时',
        );
      },
    );

    expect(find.text('自动更新间隔'), findsOneWidget);
    final scaffold = tester.widget<AppSheetScaffold>(
      find.byType(AppSheetScaffold),
    );
    expect(scaffold.contentCard, isTrue);
    expect(scaffold.contentPadding, EdgeInsets.zero);

    final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
    expect(
      tester.getTopLeft(find.text('自动更新间隔')).dx - scaffoldLeft,
      closeTo(20, 0.5),
    );
    expect(
      tester.getTopLeft(find.text('仅手动')).dx - scaffoldLeft,
      closeTo(20, 0.5),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('每 1 小时'));
    await tester.pumpAndSettle();
    expect(await result, 1);
  });

  testWidgets('showBottomSheet：children 位于默认内容卡片内且距左缘 20px', (tester) async {
    await openFromButton(
      tester,
      onPressed: (context) async {
        AppDialogs.showBottomSheet<void>(
          context: context,
          title: '历史记录',
          children: [
            const Text('点击历史项回填输入框', key: Key('sheet-child-text')),
            TextButton(
              onPressed: () =>
                  AppDialogs.popSheet<void>(null, context: context),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );

    final scaffold = tester.widget<AppSheetScaffold>(
      find.byType(AppSheetScaffold),
    );
    expect(scaffold.contentCard, isTrue);
    expect(scaffold.contentPadding, isNull);

    final scaffoldLeft = tester.getTopLeft(find.byType(AppSheetScaffold)).dx;
    expect(
      tester.getTopLeft(find.byKey(const Key('sheet-child-text'))).dx -
          scaffoldLeft,
      closeTo(20, 0.5),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSheetScaffold), findsNothing);
  });
}
