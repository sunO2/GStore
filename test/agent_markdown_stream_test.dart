import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/agent/markdown_message.dart';
import 'package:re_editor/re_editor.dart';

/// 回归测试：流式输出时未闭合代码块的高度暴涨防护。
///
/// 背景：流式 chunk 到达时 markdown 是未完成的，` ``` ` 代码块未闭合
/// 仍会被解析成 pre 元素。修复前完整代码卡片（顶栏+语言标签+粗 padding）
/// 一次性插入 → 高度瞬间暴涨 100px+ → reverse 列表中"新 chunk 一到就跳动"。
/// 修复后未闭合时用 compact 等宽文本渲染，高度随行数线性增长。
void main() {
  group('hasUnclosedCodeBlock（未闭合围栏检测）', () {
    test('纯文本/闭合代码块 → false', () {
      expect(hasUnclosedCodeBlock('普通文本'), isFalse);
      expect(hasUnclosedCodeBlock('```dart\nvoid main() {}\n```'), isFalse);
      expect(hasUnclosedCodeBlock('开头\n```bash\nls\n```\n结尾'), isFalse);
    });

    test('未闭合代码块（缺闭合围栏）→ true', () {
      expect(hasUnclosedCodeBlock('```bash\nflutter pu'), isTrue);
      expect(hasUnclosedCodeBlock('用法：\n\n```dart\nvoid m'), isTrue);
    });

    test('围栏在缩进内（≤3 空格）也算', () {
      expect(hasUnclosedCodeBlock('   ```python\nprint('), isTrue);
    });

    test('多个围栏：开-闭-开 → true（最后一个未闭合）', () {
      expect(hasUnclosedCodeBlock('```a\nx\n```\n\n```b\ny'), isTrue);
    });

    test('围栏完全闭合 → false', () {
      expect(hasUnclosedCodeBlock('```a\nx\n```\n\n```b\ny\n```'), isFalse);
    });
  });

  group('AgentMarkdownMessage 流式中间态渲染', () {
    Future<double> heightOf(WidgetTester tester, String text) async {
      double? h;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final box = context.findRenderObject() as RenderBox?;
                  if (box != null && box.hasSize) h = box.size.height;
                });
                return Container(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: AgentMarkdownMessage(text: text),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return h ?? 0;
    }

    testWidgets('未闭合代码块：高度增量有限（不再暴涨）', (tester) async {
      final plainH = await heightOf(tester, '这是普通文本');
      final unclosedH = await heightOf(tester, '用法示例：\n\n```bash\nflutter pu');
      // 未闭合代码块不应引入 100px+ 的卡片骨架开销
      expect(
        unclosedH,
        lessThan(plainH + 90),
        reason:
            '未闭合代码块高度 $unclosedH vs 普通文本 $plainH，'
            '完整卡片骨架会让差值超过 100px（修复前实测 +101px）',
      );
    });

    testWidgets('闭合代码块：渲染完整代码卡片（带语言标签）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              child: const AgentMarkdownMessage(
                text: '```dart\nvoid main() {}\n```',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 完整卡片：语言标签 dart 可见（compact 模式没有语言标签）
      expect(find.text('dart'), findsOneWidget);
      // 代码内容由 re_editor 只读视图渲染
      expect(find.byType(CodeEditor), findsOneWidget);
    });

    testWidgets('未闭合代码块：不渲染语言标签卡片（compact 模式）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Container(
              constraints: const BoxConstraints(maxWidth: 320),
              child: const AgentMarkdownMessage(text: '```dart\nvoid m'),
            ),
          ),
        ),
      );
      await tester.pump();
      // compact 等宽文本：无顶栏语言标签
      expect(find.text('dart'), findsNothing);
    });

    testWidgets('流式结束 compact → full：AnimatedSize 平滑高度过渡且无溢出', (tester) async {
      Widget build(String text, {required bool streaming}) {
        return MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 320,
                child: AgentMarkdownMessage(
                  key: const ValueKey('agent-md-animated'),
                  text: text,
                  streaming: streaming,
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(
        build('```dart\nvoid main() {}', streaming: true),
      );
      await tester.pump();
      expect(find.text('dart'), findsNothing);
      final compactHeight = tester
          .getSize(find.byKey(const ValueKey('agent-md-animated')))
          .height;

      await tester.pumpWidget(
        build('```dart\nvoid main() {}\n```', streaming: false),
      );
      await tester.pump();
      final startHeight = tester
          .getSize(find.byKey(const ValueKey('agent-md-animated')))
          .height;
      await tester.pump(const Duration(milliseconds: 85));
      final midHeight = tester
          .getSize(find.byKey(const ValueKey('agent-md-animated')))
          .height;
      await tester.pump(const Duration(milliseconds: 200));
      final endHeight = tester
          .getSize(find.byKey(const ValueKey('agent-md-animated')))
          .height;

      // 完整卡片比 compact 高，且高度经过连续过渡而非单帧跳变。
      expect(endHeight, greaterThan(compactHeight));
      expect(startHeight, lessThan(endHeight));
      expect(midHeight, greaterThan(startHeight + 1));
      expect(midHeight, lessThan(endHeight - 1));
      expect(tester.takeException(), isNull);

      // 过渡结束后完整代码卡片（语言标签 + 只读代码视图）正常存在。
      expect(find.text('dart'), findsOneWidget);
      expect(find.byType(CodeEditor), findsOneWidget);

      // 动画时长/曲线/对齐满足规范。
      final animatedSizes = tester
          .widgetList<AnimatedSize>(find.byType(AnimatedSize))
          .toList();
      expect(
        animatedSizes.any(
          (size) =>
              size.duration == const Duration(milliseconds: 170) &&
              size.curve == Curves.easeOutCubic &&
              size.alignment == Alignment.topCenter,
        ),
        isTrue,
      );
    });

    testWidgets('流式 compact 文本持续追加：高度即时增长（不被动画拖慢）', (tester) async {
      Widget build(String text) {
        return MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 320,
                child: AgentMarkdownMessage(
                  key: const ValueKey('agent-md-compact-growth'),
                  text: text,
                  streaming: true,
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(build('```bash\nline1'));
      await tester.pump();
      final oneLine = tester
          .getSize(find.byKey(const ValueKey('agent-md-compact-growth')))
          .height;

      await tester.pumpWidget(build('```bash\nline1\nline2\nline3'));
      // 仅 pump 一帧：零时长即时布局应已到达新高度。
      await tester.pump();
      final threeLines = tester
          .getSize(find.byKey(const ValueKey('agent-md-compact-growth')))
          .height;
      expect(threeLines, greaterThan(oneLine + 10));
      expect(tester.takeException(), isNull);
    });
  });
}
