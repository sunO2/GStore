// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_model_store.dart';
import 'package:gstore/core/webview/web_page_chat_store.dart';
import 'package:gstore/page/web/web_page_chat_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AgentModelStore.resetForTest();
    await WebPageChatStore.instance.debugReset();
  });

  testWidgets('从浏览器打开页面问答：底部 sheet、不跳页、带输入框', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showWebPageChatSheet(
                  context,
                  text: 'x' * 300,
                  title: '示例页面',
                  url: 'https://example.com/a',
                  sessionId: 3,
                ),
                child: const Text('打开问答'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开问答'));
    await tester.pumpAndSettle();

    expect(find.text('页面问答'), findsOneWidget);
    expect(find.textContaining('示例页面'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    // 测试环境没有配置模型：显示配置提示，而不是跳到独立页面。
    expect(find.textContaining('请先配置 LLM 模型'), findsOneWidget);
    expect(find.text('打开问答'), findsOneWidget); // 底层页面仍在
  });

  testWidgets('收起为悬浮球后可以重新展开', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: WebPageChatSheet(
              text: 'x' * 300,
              title: '示例页面',
              url: 'https://example.com/a',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byTooltip('收起为悬浮球'));
    await tester.pumpAndSettle();

    // 面板收起，只剩悬浮球。
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('展开页面问答'), findsOneWidget);

    await tester.tap(find.byTooltip('展开页面问答'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('绑定标签页后重新打开会恢复上次对话', (tester) async {
    await WebPageChatStore.instance.save(
      7,
      const WebPageChatSession(
        url: 'https://example.com/a',
        title: '示例页面',
        messages: [
          WebPageChatMessage(text: '总结这个页面', fromUser: true),
          WebPageChatMessage(text: '要点一\n要点二', fromUser: false),
          WebPageChatMessage(
            text: '',
            fromUser: false,
            isTool: true,
            toolName: 'webView',
            toolType: 'webView',
            toolStatus: 'done',
            toolDetail: 'https://example.com/a',
            toolResult: '已抓取页面',
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: WebPageChatSheet(
              sessionId: 7,
              text: 'x' * 300,
              title: '示例页面',
              url: 'https://example.com/a',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('总结这个页面'), findsOneWidget);
    expect(find.textContaining('要点一'), findsOneWidget);
    expect(find.textContaining('网页调试'), findsWidgets);

    // 重新打开（新的 sheet 实例）仍然恢复同一份对话。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: WebPageChatSheet(
              sessionId: 7,
              text: 'x' * 300,
              title: '示例页面',
              url: 'https://example.com/a#section',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('要点一'), findsOneWidget);
  });

  testWidgets('会话绑定标签页：页面跳转后仍然保留对话', (tester) async {
    await WebPageChatStore.instance.save(
      9,
      const WebPageChatSession(
        url: 'https://old.example.com/a',
        title: '旧页面',
        messages: [
          WebPageChatMessage(text: '总结这个页面', fromUser: true),
          WebPageChatMessage(text: '旧页面的要点', fromUser: false),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: WebPageChatSheet(
              sessionId: 9,
              text: 'x' * 300,
              title: '新页面',
              url: 'https://new.example.com/b',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 同一个窗口换了网址：对话仍然接着上次，不重新总结。
    expect(find.text('旧页面的要点'), findsOneWidget);
    expect(find.textContaining('新页面'), findsOneWidget);
    expect(await WebPageChatStore.instance.load(9), isNotNull);
  });
}
