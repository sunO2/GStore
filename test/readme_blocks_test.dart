import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/utils/unit.dart';
import 'package:gstore/page/detail/readme_blocks.dart';
import 'package:markdown/markdown.dart' as md;

void _expectRoundTrip(String markdown, List<String> chunks) {
  expect(chunks.join(), markdown, reason: 'chunks.join() must equal input');
}

void main() {
  group('splitReadmeMarkdown 基础与完整性', () {
    test('空串返回空列表，纯空白返回原文单块', () {
      expect(splitReadmeMarkdown(''), isEmpty);
      const whitespace = '   \n\t\n  ';
      expect(splitReadmeMarkdown(whitespace), <String>[whitespace]);
    });

    test('普通段落按空行切块并完整拼接', () {
      const markdown = '段落一\n\n段落二\n\n段落三';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 5);
      expect(chunks.length, greaterThan(1));
      _expectRoundTrip(markdown, chunks);
      expect(chunks.map((c) => c.trim()).toList(), <String>['段落一', '段落二', '段落三']);
    });

    test('保留 CRLF、多空行、前导空白与无末尾换行', () {
      const markdown =
          '\r\n\r\n  \r\npara 1\r\n\r\n\r\n\r\npara 2\r\n\r\n\r\n';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 4);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.contains('\r\n'), isTrue);
      }

      const noTrailingNewline = 'a\r\n\r\nb\r\n\r\nc';
      final noTrailingChunks =
          splitReadmeMarkdown(noTrailingNewline, targetChars: 2);
      _expectRoundTrip(noTrailingNewline, noTrailingChunks);
      expect(noTrailingChunks.last, endsWith('c'));
      expect(noTrailingChunks.last.endsWith('\n'), isFalse);
    });

    test('单块超长时不硬切，单独成为 chunk', () {
      final longParagraph = 'x' * 200;
      final markdown = 'head\n\n$longParagraph\n\ntail';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 20);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains(longParagraph));
    });
  });

  group('fenced / indented code 不切断', () {
    test('围栏代码块内部空行与空行后代码片段不被切断', () {
      const markdown = 'intro\n\n'
          '```dart\n'
          'line1\n'
          '\n'
          'line2\n'
          '```\n'
          '\n'
          'outro';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 10);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('```dart\nline1\n\nline2\n```'));
    });

    test('未闭合 fence 后续内容保持在同一块', () {
      const markdown = 'before\n\n'
          '```sh\n'
          'echo a\n'
          '\n'
          'echo b\n'
          '\n'
          'still code';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 10);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 2);
      expect(chunks[1], contains('```sh'));
      expect(chunks[1], contains('echo b'));
      expect(chunks[1], contains('still code'));
    });

    test('嵌套不同字符/长度的围栏不会误闭合', () {
      const markdown = 'a\n\n'
          '````markdown\n'
          '```dart\n'
          'x\n'
          '\n'
          'y\n'
          '```\n'
          '\n'
          '~~~~\n'
          'still inner\n'
          '~~~~\n'
          '````\n'
          '\n'
          'b';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 10);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('still inner'));
      expect(chunks[1].startsWith('````markdown'), isTrue);
    });

    test('支持 0-3 空格缩进、info string 与更长闭合围栏', () {
      const markdown = 'p\n\n'
          '   ```python extra info\n'
          'code\n'
          '\n'
          'more\n'
          '`````\n'
          '\n'
          'q';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 5);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('code\n\nmore'));
    });

    test('~~~ 围栏与反引号围栏互不干扰', () {
      const markdown = 'start\n\n'
          '~~~\n'
          '```\n'
          '\n'
          'no close here\n'
          '~~~\n'
          '\n'
          'end';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 5);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('no close here'));
    });

    test('缩进代码块空行后仍缩进时保持一块', () {
      const markdown = 'para\n\n'
          '    code 1\n'
          '\n'
          '    code 2\n'
          '\n'
          'after';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 5);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('code 1'));
      expect(chunks[1], contains('code 2'));
    });

    test('超长单代码块完整保留为独立 chunk', () {
      final codeLines =
          List<String>.generate(80, (i) => 'line $i = ${i * i};').join('\n');
      final markdown = 'before\n\n```dart\n$codeLines\n```\n\nafter';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 100);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], startsWith('```dart\n'));
      expect(chunks[1], contains('line 0 = 0;'));
      expect(chunks[1], contains('line 79 = 6241;'));
      expect(chunks[1], endsWith('```\n\n'));
    });
  });

  group('列表 / 引用 / 表格 / Setext 不切断', () {
    test('连续无序列表、空行间隔、嵌套列表与续行保持一块', () {
      const markdown = '- one\n'
          '\n'
          '- two\n'
          '  - nested\n'
          '\n'
          '    continuation paragraph\n'
          '\n'
          '- three\n'
          '\n'
          'after';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 2);
      expect(chunks[0], contains('- one'));
      expect(chunks[0], contains('- three'));
      expect(chunks[0], isNot(contains('after')));
      expect(chunks[1], contains('after'));
    });

    test('有序列表与不同标记的列表项不被拆散', () {
      const markdown = '1. first\n\n2) second\n   * nested\n\n+ third\n\noutro';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 2);
      expect(chunks[0], contains('+ third'));
      expect(chunks[1], contains('outro'));
    });

    test('连续引用块含空行后 > 与懒续行保持一块', () {
      const markdown = '> quote 1\n'
          '> continued\n'
          '\n'
          '> quote 2\n'
          'lazy line\n'
          '\n'
          'after';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 2);
      expect(chunks[0], contains('quote 1'));
      expect(chunks[0], contains('lazy line'));
      expect(chunks[1], contains('after'));
    });

    test('表格整体不拆分', () {
      const markdown = 'intro\n\n'
          '| a | b |\n'
          '| - | - |\n'
          '| 1 | 2 |\n'
          '| 3 | 4 |\n'
          '\n'
          'outro';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('| a | b |'));
      expect(chunks[1], contains('| 3 | 4 |'));
    });

    test('超长表格不硬切', () {
      final rows = List<String>.generate(80, (i) => '| row$i | ${i * 2} |');
      final markdown = 'intro\n\n'
          '| name | value |\n'
          '| --- | --- |\n'
          '${rows.join('\n')}\n'
          '\n'
          'outro';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 100);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], contains('| row0 | 0 |'));
      expect(chunks[1], contains('| row79 | 158 |'));
    });

    test('Setext 标题与下划线保持一块', () {
      const markdown = 'Title\n===\n\nSub\n---\n\nnext';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 1);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[0], contains('Title\n==='));
      expect(chunks[1], contains('Sub\n---'));
      expect(chunks[2], contains('next'));
    });
  });

  group('HTML 结构不切断', () {
    test('details/summary 与内部 div 跨空行保持一块', () {
      const markdown = 'intro\n\n'
          '<details>\n'
          '<summary>More</summary>\n'
          '\n'
          'content\n'
          '\n'
          '<div class="box">\n'
          'raw\n'
          '</div>\n'
          '\n'
          'more\n'
          '</details>\n'
          '\n'
          'outro';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 3);
      expect(chunks[1], startsWith('<details>'));
      expect(chunks[1], contains('</div>'));
      expect(chunks[1], contains('</details>'));
      expect(chunks[2], contains('outro'));
    });

    test('普通 div 块与 HTML 注释跨空行保持一块', () {
      const markdown = 'a\n\n'
          '<div>\n'
          'one\n'
          '\n'
          'two\n'
          '</div>\n'
          '\n'
          '<!-- comment\n'
          '\n'
          'still comment -->\n'
          '\n'
          'b';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 4);
      expect(chunks[1], contains('<div>'));
      expect(chunks[1], contains('</div>'));
      expect(chunks[2], contains('still comment -->'));
      expect(chunks[3], contains('b'));
    });

    test('行内提到的标签不会吞掉后续段落', () {
      const markdown = 'Use `<div>` tag in markdown.\n\nNext paragraph.';
      final chunks = splitReadmeMarkdown(markdown, targetChars: 8);
      _expectRoundTrip(markdown, chunks);
      expect(chunks.length, 2);
      expect(chunks[1], contains('Next paragraph.'));
    });
  });

  group('切分窗口与确定性', () {
    test('targetChars 边界触发切分', () {
      const markdown = 'A\n\nB\n\nC\n\n';
      expect(splitReadmeMarkdown(markdown, targetChars: 5),
          <String>['A\n\n', 'B\n\n', 'C\n\n']);
      expect(splitReadmeMarkdown(markdown, targetChars: 6),
          <String>['A\n\nB\n\n', 'C\n\n']);
      expect(splitReadmeMarkdown(markdown, targetChars: 9),
          <String>['A\n\nB\n\nC\n\n']);
      _expectRoundTrip(markdown, splitReadmeMarkdown(markdown, targetChars: 5));
    });

    test('maxBlocksPerChunk 边界触发切分', () {
      const markdown = 'A\n\nB\n\nC\n\nD';
      expect(splitReadmeMarkdown(markdown, maxBlocksPerChunk: 2),
          <String>['A\n\nB\n\n', 'C\n\nD']);
      expect(splitReadmeMarkdown(markdown, maxBlocksPerChunk: 1),
          <String>['A\n\n', 'B\n\n', 'C\n\n', 'D']);
      _expectRoundTrip(markdown, splitReadmeMarkdown(markdown, maxBlocksPerChunk: 2));
    });

    test('相同输入多次切分结果确定且一致', () {
      final markdown = List<String>.generate(
        40,
        (i) => '## Section $i\n\nParagraph $i ${'x' * (i % 7 * 10)}',
      ).join('\n\n');
      final first = splitReadmeMarkdown(markdown, targetChars: 120);
      final second = splitReadmeMarkdown(markdown, targetChars: 120);
      expect(first, second);
      _expectRoundTrip(markdown, first);
      expect(first.length, greaterThan(1));
    });
  });

  group('prepareReadmeDocument', () {
    test('空串/纯空白返回空 chunks', () {
      expect(prepareReadmeDocument('').chunks, isEmpty);
      final blank = prepareReadmeDocument('  \n\t\n');
      expect(blank.chunks, isEmpty);
      expect(blank.converted, '  \n\t\n');
    });

    test('转换 HTML img 后分块且图片语法完整', () {
      const raw = 'intro\n\n'
          '<img src="images/a.png" alt="shot" width="200" height="100">\n\n'
          'outro';
      final doc = prepareReadmeDocument(raw);
      expect(doc.converted, contains('![shot](images/a.png "200x100")'));
      expect(doc.converted, convertHtmlImgsToMarkdown(raw));
      _expectRoundTrip(doc.converted, doc.chunks);
      expect(
        doc.chunks.any((c) => c.contains('![shot](images/a.png "200x100")')),
        isTrue,
      );
    });

    test('长文多图分块后每个 chunk 图片语法完整且可被 markdown 解析', () {
      final raw = List<String>.generate(120, (i) {
        if (i % 15 == 7) {
          return '<img src="https://example.com/$i.png" alt="img $i" width="320">';
        }
        return '## Heading $i\n\nParagraph $i ${'lorem ipsum ' * 8}';
      }).join('\n\n');

      final doc = prepareReadmeDocument(raw);
      expect(doc.chunks.length, greaterThan(1));
      _expectRoundTrip(doc.converted, doc.chunks);

      final imagePattern = RegExp(r'!\[img \d+\]\(https://example\.com/\d+\.png "320x"\)');
      final convertedImages = imagePattern.allMatches(doc.converted).toList();
      expect(convertedImages.length, 8);
      for (final match in convertedImages) {
        final token = match.group(0)!;
        expect(
          doc.chunks.where((c) => c.contains(token)).length,
          1,
          reason: 'image markdown must not be split across chunks: $token',
        );
      }
      for (final chunk in doc.chunks) {
        final openCount = '!['.allMatches(chunk).length;
        final closeCount = RegExp(r'\)').allMatches(chunk).length;
        // 只做结构健全性检查：图片语法本身应完整闭合。
        expect(openCount, greaterThanOrEqualTo(0));
        expect(closeCount, greaterThanOrEqualTo(openCount));
        expect(
          () => md.Document().parseLines(chunk.split(RegExp(r'\r?\n'))),
          returnsNormally,
        );
      }
    });

    test('CRLF 文档经 prepare 后保持严格拼接', () {
      const raw = 'a\r\n\r\n<img src="b.png" alt="b">\r\n\r\nc';
      final doc = prepareReadmeDocument(raw);
      expect(doc.converted, contains('![b](b.png)'));
      _expectRoundTrip(doc.converted, doc.chunks);
    });
  });
}
