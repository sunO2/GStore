import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/agent/markdown_blocks.dart';
import 'package:gstore/page/agent/markdown_message.dart';
import 'package:re_editor/re_editor.dart';

void main() {
  group('splitMarkdownStreamBlocks（纯函数）', () {
    test('空文本 / 纯空白：没有稳定块', () {
      final empty = splitMarkdownStreamBlocks('');
      expect(empty.stableBlocks, isEmpty);
      expect(empty.tail, '');
      expect(empty.hasStableBlocks, isFalse);

      const whitespace = '  \n\n \t\n';
      final ws = splitMarkdownStreamBlocks(whitespace);
      expect(ws.stableBlocks, isEmpty);
      expect(ws.tail, whitespace);
      expect(ws.fullText, whitespace);
    });

    test('单块无空行：整段留在末尾可变块', () {
      const text = '只有一段\n第二行软换行';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, isEmpty);
      expect(split.tail, text);
      expect(split.fullText, text);
    });

    test('普通段落按空行切分：前缀稳定、末尾可变', () {
      const text = '第一段\n\n第二段\n\n第三段';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['第一段\n\n', '第二段\n\n']);
      expect(split.tail, '第三段');
      expect(split.fullText, text);
    });

    test('原文末尾有空行：最后一块视为闭合，全部稳定', () {
      const text = '第一段\n\n第二段\n\n';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['第一段\n\n', '第二段\n\n']);
      expect(split.tail, '');
      expect(split.fullText, text);
    });

    test('前导空行保留且拼接后与原文一致', () {
      const text = '\n\n第一段\n\n第二段';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['\n\n第一段\n\n']);
      expect(split.tail, '第二段');
      expect(split.fullText, text);
    });

    test('CRLF：保留原始换行符，完整切分', () {
      const text = '第一段\r\n\r\n第二段\r\n\r\n第三段';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['第一段\r\n\r\n', '第二段\r\n\r\n']);
      expect(split.tail, '第三段');
      expect(split.fullText, text);
    });

    test('围栏代码块：内部空行不切分，代码块完整保留', () {
      const fence = '```dart\nvoid a() {}\n\nvoid b() {}\n```';
      const text = '说明\n\n$fence\n\n后续';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['说明\n\n', '$fence\n\n']);
      expect(split.tail, '后续');
      expect(split.fullText, text);
    });

    test('未闭合围栏：后续空行不切分，整段代码留在 tail', () {
      const fence = '```bash\nls\n\necho hi';
      const text = '说明\n\n$fence';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['说明\n\n']);
      expect(split.tail, fence);
      expect(split.fullText, text);

      final onlyFence = splitMarkdownStreamBlocks(fence);
      expect(onlyFence.stableBlocks, isEmpty);
      expect(onlyFence.tail, fence);
    });

    test('未闭合围栏（CRLF）不误切内部空行', () {
      const fence = '```dart\r\nvoid m() {\r\n\r\n  x();';
      const text = '前\r\n\r\n$fence';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['前\r\n\r\n']);
      expect(split.tail, fence);
      expect(split.fullText, text);
    });

    test('波浪号围栏 / 闭合标记需同字符且长度足够', () {
      const fence = '~~~\ncode\n\n```\nstill code\n~~~';
      const text = '前\n\n$fence\n\n后';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['前\n\n', '$fence\n\n']);
      expect(split.tail, '后');
      expect(split.fullText, text);

      const longerFence = '````md\n```\ninner\n````';
      const nestedText = '前\n\n$longerFence\n\n后';
      final nested = splitMarkdownStreamBlocks(nestedText);
      expect(nested.stableBlocks, ['前\n\n', '$longerFence\n\n']);
      expect(nested.tail, '后');
      expect(nested.fullText, nestedText);
    });

    test('连续无序列表：空行后仍是列表项不拆散', () {
      const list = '- 第一项\n- 第二项\n\n- 第三项';
      const text = '列表：\n\n$list\n\n结尾';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['列表：\n\n', '$list\n\n']);
      expect(split.tail, '结尾');
      expect(split.fullText, text);
    });

    test('有序列表及缩进续行：不误切', () {
      const list = '1. 第一项\n\n   续行内容\n2. 第二项';
      const text = '前\n\n$list\n\n后';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['前\n\n', '$list\n\n']);
      expect(split.tail, '后');
      expect(split.fullText, text);
    });

    test('表格：表头/分隔行/数据行保持在同一块', () {
      const table = '| A | B |\n| --- | --- |\n| 1 | 2 |';
      const text = '前\n\n$table\n\n后';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['前\n\n', '$table\n\n']);
      expect(split.tail, '后');
      expect(split.fullText, text);
    });

    test('引用块：内部 >> 空行与空行后继续引用不拆散', () {
      const quote = '> 引用一\n>\n> 引用二';
      const text = '前\n\n$quote\n\n后';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['前\n\n', '$quote\n\n']);
      expect(split.tail, '后');
      expect(split.fullText, text);

      const lazyQuote = '> 第一段\n\n> 第二段';
      const lazyText = '前\n\n$lazyQuote\n\n后';
      final lazy = splitMarkdownStreamBlocks(lazyText);
      expect(lazy.stableBlocks, ['前\n\n', '$lazyQuote\n\n']);
      expect(lazy.tail, '后');
      expect(lazy.fullText, lazyText);
    });

    test('标题与段落块边界', () {
      const text = '# 标题\n\n正文第一段\n\n正文第二段';
      final split = splitMarkdownStreamBlocks(text);
      expect(split.stableBlocks, ['# 标题\n\n', '正文第一段\n\n']);
      expect(split.tail, '正文第二段');
      expect(split.fullText, text);
    });
  });

  group('AgentMarkdownMessage 流式稳定块渲染', () {
    Widget buildApp(String text, {bool streaming = true, ThemeData? theme}) {
      return MaterialApp(
        theme: theme ?? ThemeData.light(),
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: AgentMarkdownMessage(
                key: const ValueKey('agent-md-stream'),
                text: text,
                streaming: streaming,
              ),
            ),
          ),
        ),
      );
    }

    String renderedText(WidgetTester tester) {
      final buffer = StringBuffer();
      for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
        buffer.writeln(widget.text.toPlainText());
      }
      // 非流式（selectable: true）正文由 SelectableText/EditableText 渲染。
      for (final widget in tester.widgetList<EditableText>(
        find.byType(EditableText),
      )) {
        buffer.writeln(widget.controller.text);
      }
      return buffer.toString();
    }

    int countOccurrences(String haystack, String needle) {
      var count = 0;
      var index = 0;
      while (true) {
        final found = haystack.indexOf(needle, index);
        if (found < 0) break;
        count++;
        index = found + needle.length;
      }
      return count;
    }

    testWidgets('长文本逐 chunk 流式追加：最终文本完整、无丢字/重复', (tester) async {
      const chunks = <String>[
        '第一段内容。\n\n第二',
        '第一段内容。\n\n第二段继续。\n\n- 列表一\n- 列表二',
        '第一段内容。\n\n第二段继续。\n\n- 列表一\n- 列表二\n\n'
            '| A | B |\n| --- | --- |\n| 1 | 2 |',
        '第一段内容。\n\n第二段继续。\n\n- 列表一\n- 列表二\n\n'
            '| A | B |\n| --- | --- |\n| 1 | 2 |\n\n'
            '```dart\nvoid main() {\n  print("hi");\n}',
      ];

      for (final chunk in chunks) {
        await tester.pumpWidget(buildApp(chunk));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(renderedText(tester), contains('第一段内容'));
      }

      final finalChunk = '${chunks.last}\n```\n\n结束语：全部完成。';
      await tester.pumpWidget(buildApp(finalChunk));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // streaming 期间持续 compact：无语言标签卡片。
      expect(find.text('dart'), findsNothing);
      final streamingText = renderedText(tester);
      expect(streamingText, contains('结束语：全部完成。'));
      expect(countOccurrences(streamingText, '第一段内容'), 1);
      expect(countOccurrences(streamingText, '第二段继续'), 1);
      expect(countOccurrences(streamingText, '列表一'), 1);
      expect(countOccurrences(streamingText, '列表二'), 1);

      // 非流式：走完整 MarkdownBody，语言标签与只读代码视图恢复。
      await tester.pumpWidget(buildApp(finalChunk, streaming: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(find.text('dart'), findsOneWidget);
      expect(find.byType(CodeEditor), findsOneWidget);
      final finalText = renderedText(tester);
      expect(countOccurrences(finalText, '第一段内容'), 1);
      expect(countOccurrences(finalText, '第二段继续'), 1);
      expect(countOccurrences(finalText, '列表一'), 1);
      expect(countOccurrences(finalText, '列表二'), 1);
      expect(countOccurrences(finalText, '结束语：全部完成。'), 1);
    });

    testWidgets('稳定块缓存复用：后续 chunk 只重建末尾块', (tester) async {
      resetAgentMarkdownDebugCounters();

      const text1 = '第一段稳定内容。\n\n第二段正在写';
      await tester.pumpWidget(buildApp(text1));
      await tester.pump();
      expect(debugAgentMarkdownStableBlockBuildCount, 1);
      expect(debugAgentMarkdownTailBlockBuildCount, 1);
      final bodies1 = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .toList();
      expect(bodies1, hasLength(2));
      final stableWidget1 = bodies1.first;
      expect(stableWidget1.data, '第一段稳定内容。\n\n');

      const text2 = '第一段稳定内容。\n\n第二段正在写，继续增长';
      await tester.pumpWidget(buildApp(text2));
      await tester.pump();
      // 稳定块缓存命中：稳定块构建次数不增加，末尾块重建一次。
      expect(debugAgentMarkdownStableBlockBuildCount, 1);
      expect(debugAgentMarkdownTailBlockBuildCount, 2);
      final bodies2 = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .toList();
      expect(identical(bodies2.first, stableWidget1), isTrue);
      expect(bodies2.last.data, '第二段正在写，继续增长');

      const text3 = '$text2\n\n第三段开始';
      await tester.pumpWidget(buildApp(text3));
      await tester.pump();
      // 第二段刚闭合成为稳定块：仅新增该块构建，第一段仍复用。
      expect(debugAgentMarkdownStableBlockBuildCount, 2);
      expect(debugAgentMarkdownTailBlockBuildCount, 3);
      final bodies3 = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .toList();
      expect(bodies3, hasLength(3));
      expect(identical(bodies3[0], stableWidget1), isTrue);
      expect(bodies3[1].data, '第二段正在写，继续增长\n\n');
      expect(bodies3[2].data, '第三段开始');

      const text4 = '$text3，再加一点';
      await tester.pumpWidget(buildApp(text4));
      await tester.pump();
      expect(debugAgentMarkdownStableBlockBuildCount, 2);
      expect(debugAgentMarkdownTailBlockBuildCount, 4);
      final bodies4 = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .toList();
      expect(identical(bodies4[0], stableWidget1), isTrue);
      expect(identical(bodies4[1], bodies3[1]), isTrue);
      expect(bodies4.last.data, '第三段开始，再加一点');
    });

    testWidgets('主题依赖变化：清空稳定块缓存并重新构建', (tester) async {
      resetAgentMarkdownDebugCounters();
      const text = '稳定段落。\n\n尾部内容';

      await tester.pumpWidget(buildApp(text, theme: ThemeData.light()));
      await tester.pump();
      expect(debugAgentMarkdownStableBlockBuildCount, 1);
      final lightBody = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .first;
      expect(
        lightBody.styleSheet!.p!.color,
        ThemeData.light().colorScheme.onSurface,
      );

      await tester.pumpWidget(buildApp(text, theme: ThemeData.dark()));
      await tester.pump();
      expect(debugAgentMarkdownStableBlockBuildCount, 2);
      final darkBody = tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .first;
      expect(
        darkBody.styleSheet!.p!.color,
        ThemeData.dark().colorScheme.onSurface,
      );
      expect(identical(darkBody, lightBody), isFalse);
    });

    testWidgets('连续列表被后续 chunk 延续：丢弃旧稳定缓存且不重复渲染', (tester) async {
      resetAgentMarkdownDebugCounters();

      const textA = '前言段落。\n\n- 项一\n\n';
      await tester.pumpWidget(buildApp(textA));
      await tester.pump();
      // 末尾空行让列表项闭合为稳定块。
      expect(debugAgentMarkdownStableBlockBuildCount, 2);

      const textB = '前言段落。\n\n- 项一\n\n- 项二';
      await tester.pumpWidget(buildApp(textB));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final rendered = renderedText(tester);
      expect(countOccurrences(rendered, '项一'), 1);
      expect(countOccurrences(rendered, '项二'), 1);
      expect(countOccurrences(rendered, '前言段落'), 1);
    });
  });
}
