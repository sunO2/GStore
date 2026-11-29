import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/web/web_page_chat_page.dart';

void main() {
  testWidgets('页面问答：没有助手时提示，并且可以继续输入追问', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: WebPageChatPage(
          text: 'x' * 300,
          title: '示例页面',
          url: 'https://example.com/a',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('示例页面'), findsOneWidget);
    expect(find.textContaining('AI 助手未启用'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    // 首条总结指令以「总结这个页面」展示。
    expect(find.text('总结这个页面'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '具体说说第三条');
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();

    expect(find.text('具体说说第三条'), findsOneWidget);
    expect(find.textContaining('AI 助手未启用'), findsNWidgets(2));
  });
}
