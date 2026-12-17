/// 详情页 README 长文预处理与安全分块。
///
/// 纯 Dart、顶层函数，可在 Flutter `compute` isolate 中执行：
/// 1. [prepareReadmeDocument] 先用 `convertHtmlImgsToMarkdown` 转换 HTML 图片；
/// 2. 再用 [splitReadmeMarkdown] 按安全 Markdown 顶层块边界切分。
///
/// 分块只发生在顶层块边界（空行分隔的块之间），不会切进围栏代码块、缩进代码、
/// 连续列表、引用块、表格、HTML 结构（如 `<details>`）、Setext 标题等需要上下文
/// 的连续块。所有 chunk 按顺序直接拼接后与输入文本严格一致（保留原始换行/空白）。
///
/// 约定：
/// - `splitReadmeMarkdown('')` 返回空列表；
/// - 非空纯空白输入返回 `[markdown]`，保证 `chunks.join() == markdown`；
/// - [prepareReadmeDocument] 对空串/纯空白输入返回空 `chunks`（见其文档）。
library;

import 'package:gstore/core/utils/unit.dart';

/// README 预处理结果。
class ReadmePreparedDocument {
  const ReadmePreparedDocument({
    required this.converted,
    required this.chunks,
  });

  /// `convertHtmlImgsToMarkdown` 后的完整文本。
  final String converted;

  /// 安全分块后的 chunk 原文切片；非空文档满足 `chunks.join() == converted`。
  final List<String> chunks;
}

/// compute 兼容顶层函数：HTML 图片转换 + 安全分块。
///
/// 空串/纯空白输入（转换后）返回空 `chunks`；非空输入返回按
/// [splitReadmeMarkdown] 切分的结果，且 `chunks.join() == converted`。
ReadmePreparedDocument prepareReadmeDocument(String raw) {
  final converted = convertHtmlImgsToMarkdown(raw);
  if (converted.trim().isEmpty) {
    return ReadmePreparedDocument(
      converted: converted,
      chunks: const <String>[],
    );
  }
  return ReadmePreparedDocument(
    converted: converted,
    chunks: splitReadmeMarkdown(converted),
  );
}

/// 仅分块（纯函数，便于单测/复用）。
///
/// 规则：
/// - 只在顶层块边界切分，不切进围栏代码块（含未闭合/嵌套）、缩进代码块、
///   连续列表及其嵌套/续行、连续引用块、表格、HTML 块 / `<details>` / `<summary>`、
///   Setext 标题等连续块；
/// - 支持 LF / CRLF，切片保留原始换行符与空白，`chunks.join() == markdown`；
/// - `markdown.isEmpty` 返回 `[]`；非空纯空白返回 `[markdown]`；
/// - 累积块达到约 [targetChars] 字符或 [maxBlocksPerChunk] 个块后切分；
///   单块超过 [targetChars]（如超长代码块/表格）完整保留为独立 chunk，不硬切；
/// - 块间空行归属前一块。
List<String> splitReadmeMarkdown(
  String markdown, {
  int targetChars = 6000,
  int maxBlocksPerChunk = 16,
}) {
  if (markdown.isEmpty) return const <String>[];
  if (markdown.trim().isEmpty) return <String>[markdown];

  final blocks = _splitSafeBlocks(markdown);
  if (blocks.length <= 1) {
    return blocks.isEmpty ? const <String>[] : <String>[blocks.first];
  }

  final charLimit = targetChars < 1 ? 1 : targetChars;
  final blockLimit = maxBlocksPerChunk < 1 ? 1 : maxBlocksPerChunk;

  final chunks = <String>[];
  final current = StringBuffer();
  var currentChars = 0;
  var currentBlocks = 0;

  for (final block in blocks) {
    if (currentBlocks > 0 &&
        (currentBlocks >= blockLimit ||
            currentChars + block.length > charLimit)) {
      chunks.add(current.toString());
      current.clear();
      currentChars = 0;
      currentBlocks = 0;
    }
    current.write(block);
    currentChars += block.length;
    currentBlocks++;
  }
  if (currentBlocks > 0) {
    chunks.add(current.toString());
  }
  return chunks;
}

enum _BlockKind { paragraph, list, quote, table, fence, indentedCode }

class _SourceLine {
  const _SourceLine(this.content, this.start, this.end);

  /// 去掉行尾 `\r` / `\n` 后的行内容（仅用于分析）。
  final String content;

  /// 行起始偏移。
  final int start;

  /// 行结束偏移（包含原始行尾换行符）。
  final int end;
}

List<_SourceLine> _splitSourceLines(String text) {
  final result = <_SourceLine>[];
  var start = 0;
  while (start < text.length) {
    final nl = text.indexOf('\n', start);
    if (nl < 0) {
      result.add(_SourceLine(text.substring(start), start, text.length));
      break;
    }
    var contentEnd = nl;
    if (contentEnd > start && text.codeUnitAt(contentEnd - 1) == 0x0D) {
      contentEnd--;
    }
    result.add(_SourceLine(text.substring(start, contentEnd), start, nl + 1));
    start = nl + 1;
  }
  return result;
}

/// 把原文按安全顶层块边界切成原始切片（每块包含其后的空行）。
List<String> _splitSafeBlocks(String text) {
  final lines = _splitSourceLines(text);
  var lastNonBlank = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].content.trim().isNotEmpty) lastNonBlank = i;
  }
  if (lastNonBlank < 0) return <String>[text];

  final starts = <int>[];
  _BlockKind? currentKind;
  var sawBlank = false;
  _Fence? fence;
  final html = _HtmlState();

  for (var i = 0; i <= lastNonBlank; i++) {
    final content = lines[i].content;

    // 围栏代码块内部：只检测闭合围栏，空行不参与块边界判定。
    if (fence != null) {
      if (_isFenceClose(content, fence)) fence = null;
      continue;
    }

    if (content.trim().isEmpty) {
      if (currentKind != null && !html.active) sawBlank = true;
      continue;
    }

    final opening = _parseFenceOpen(content);
    final kind = _classifyLine(content, opening);

    if (currentKind == null) {
      // 第一块从原文起点开始，保留可能的前导空行。
      starts.add(0);
      currentKind = kind;
      sawBlank = false;
    } else if (sawBlank) {
      if (_continuesAcrossBlank(currentKind, content, html)) {
        sawBlank = false;
      } else {
        starts.add(lines[i].start);
        currentKind = kind;
        sawBlank = false;
      }
    }

    final inIndentedCodeBlock = currentKind == _BlockKind.indentedCode &&
        _leadingIndent(content) >= 4;
    if (opening != null) {
      fence = opening;
    } else if (!inIndentedCodeBlock) {
      html.consume(content);
    }
  }

  final blocks = <String>[];
  for (var i = 0; i < starts.length; i++) {
    final end = i + 1 < starts.length ? starts[i + 1] : text.length;
    blocks.add(text.substring(starts[i], end));
  }
  return blocks;
}

class _Fence {
  const _Fence(this.char, this.length);

  final String char;
  final int length;
}

final RegExp _bulletListPattern = RegExp(r'^[-+*](?:[ \t]|$)');
final RegExp _orderedListPattern = RegExp(r'^\d{1,9}[.)](?:[ \t]|$)');

bool _isListMarker(String trimmedLine) {
  return _bulletListPattern.hasMatch(trimmedLine) ||
      _orderedListPattern.hasMatch(trimmedLine);
}

int _leadingIndent(String line) {
  var col = 0;
  var i = 0;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c == 0x20) {
      col++;
      i++;
    } else if (c == 0x09) {
      col += 4 - (col % 4);
      i++;
    } else {
      break;
    }
  }
  return col;
}

int _leadingWhitespaceIndex(String line) {
  var i = 0;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c != 0x20 && c != 0x09) break;
    i++;
  }
  return i;
}

String _stripLeadingWhitespace(String line) {
  return line.substring(_leadingWhitespaceIndex(line));
}

/// 行首缩进 ≤ 3 列时返回第一个非空白字符下标；否则返回 null。
int? _fenceMarkerIndex(String line) {
  var col = 0;
  var i = 0;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c == 0x20) {
      col++;
      i++;
    } else if (c == 0x09) {
      col += 4 - (col % 4);
      i++;
    } else {
      break;
    }
    if (col > 3) return null;
  }
  return col > 3 ? null : i;
}

_Fence? _parseFenceOpen(String line) {
  final idx = _fenceMarkerIndex(line);
  if (idx == null || idx >= line.length) return null;
  final code = line.codeUnitAt(idx);
  if (code != 0x60 && code != 0x7E) return null; // ` 或 ~
  var end = idx;
  while (end < line.length && line.codeUnitAt(end) == code) {
    end++;
  }
  final length = end - idx;
  if (length < 3) return null;
  // CommonMark：反引号围栏的 info string 不能包含反引号。
  if (code == 0x60 && line.substring(end).contains('`')) return null;
  return _Fence(String.fromCharCode(code), length);
}

bool _isFenceClose(String line, _Fence fence) {
  final idx = _fenceMarkerIndex(line);
  if (idx == null || idx >= line.length) return false;
  final code = fence.char.codeUnitAt(0);
  var end = idx;
  while (end < line.length && line.codeUnitAt(end) == code) {
    end++;
  }
  if (end - idx < fence.length) return false;
  for (var i = end; i < line.length; i++) {
    final c = line.codeUnitAt(i);
    if (c != 0x20 && c != 0x09 && c != 0x0D) return false;
  }
  return true;
}

_BlockKind _classifyLine(String content, _Fence? opening) {
  if (opening != null) return _BlockKind.fence;
  if (_leadingIndent(content) >= 4) return _BlockKind.indentedCode;
  final trimmed = _stripLeadingWhitespace(content);
  if (trimmed.startsWith('>')) return _BlockKind.quote;
  if (_isListMarker(trimmed)) return _BlockKind.list;
  if (trimmed.contains('|')) return _BlockKind.table;
  return _BlockKind.paragraph;
}

bool _continuesAcrossBlank(
  _BlockKind kind,
  String line,
  _HtmlState html,
) {
  if (html.active) return true;
  switch (kind) {
    case _BlockKind.list:
      // 空行后仍是列表项、缩进续行（嵌套列表/代码/段落）→ 同一连续列表。
      if (_leadingIndent(line) >= 2) return true;
      return _isListMarker(_stripLeadingWhitespace(line));
    case _BlockKind.quote:
      // 空行后仍以 > 开头 → 保持在同一引用块中。
      return _stripLeadingWhitespace(line).startsWith('>');
    case _BlockKind.indentedCode:
      // 缩进代码块内部的空行后仍为缩进行 → 继续同一代码块。
      return _leadingIndent(line) >= 4;
    case _BlockKind.paragraph:
    case _BlockKind.table:
    case _BlockKind.fence:
      return false;
  }
}

/// 跟踪跨空行的 HTML 容器/注释/原始文本标签，避免把 HTML 结构切一半。
class _HtmlState {
  /// 需要跟踪闭合的块级容器标签。
  static const Set<String> _containerTags = <String>{
    'details',
    'summary',
    'div',
    'section',
    'article',
    'aside',
    'header',
    'footer',
    'nav',
    'main',
    'figure',
    'figcaption',
    'table',
    'thead',
    'tbody',
    'tfoot',
    'ul',
    'ol',
    'dl',
    'blockquote',
    'form',
    'fieldset',
    'iframe',
    'picture',
    'video',
    'audio',
    'canvas',
    'svg',
    'center',
  };

  static const Set<String> _rawTags = <String>{
    'script',
    'style',
    'pre',
    'textarea',
  };

  final List<String> _stack = <String>[];
  bool _inComment = false;
  String? _rawTag;
  bool _inTag = false;
  final StringBuffer _tagBuf = StringBuffer();
  String? _tagQuote;

  bool get active =>
      _stack.isNotEmpty || _inComment || _rawTag != null || _inTag;

  void consume(String line) {
    var i = 0;
    while (i < line.length) {
      if (_rawTag != null) {
        final lower = line.toLowerCase();
        final close = '</$_rawTag';
        final idx = lower.indexOf(close, i);
        if (idx < 0) return;
        final end = line.indexOf('>', idx + close.length);
        if (end < 0) return;
        _rawTag = null;
        i = end + 1;
        continue;
      }
      if (_inComment) {
        final idx = line.indexOf('-->', i);
        if (idx < 0) return;
        _inComment = false;
        i = idx + 3;
        continue;
      }
      if (_inTag) {
        i = _consumeTagChars(line, i);
        continue;
      }

      final lt = line.indexOf('<', i);
      if (lt < 0) return;

      if (line.startsWith('<!--', lt)) {
        if (active || _onlyLeadingIndent(line, lt)) {
          _inComment = true;
          i = lt + 4;
        } else {
          i = lt + 1;
        }
        continue;
      }

      if (lt + 1 >= line.length) return;
      final next = line.codeUnitAt(lt + 1);
      final looksTag = next == 0x2F || // /
          next == 0x21 || // !
          next == 0x3F || // ?
          _isAsciiLetter(next);
      if (!looksTag) {
        i = lt + 1;
        continue;
      }

      if (!(active || _onlyLeadingIndent(line, lt))) {
        i = lt + 1;
        continue;
      }

      _inTag = true;
      _tagBuf.clear();
      _tagQuote = null;
      i = _consumeTagChars(line, lt + 1);
    }
  }

  int _consumeTagChars(String line, int start) {
    for (var i = start; i < line.length; i++) {
      final ch = line[i];
      if (_tagQuote != null) {
        if (ch == _tagQuote) _tagQuote = null;
        _tagBuf.write(ch);
      } else if (ch == '"' || ch == "'") {
        _tagQuote = ch;
        _tagBuf.write(ch);
      } else if (ch == '>') {
        final raw = _tagBuf.toString();
        _tagBuf.clear();
        _tagQuote = null;
        _inTag = false;
        _recordTag(raw);
        return i + 1;
      } else {
        _tagBuf.write(ch);
      }
    }
    return line.length;
  }

  void _recordTag(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return;
    if (s.startsWith('!') || s.startsWith('?')) return;

    var p = 0;
    var closing = false;
    if (s.codeUnitAt(0) == 0x2F) {
      closing = true;
      p = 1;
      while (p < s.length &&
          (s.codeUnitAt(p) == 0x20 || s.codeUnitAt(p) == 0x09)) {
        p++;
      }
    }
    final nameStart = p;
    while (p < s.length) {
      final c = s.codeUnitAt(p);
      final isName = _isAsciiLetter(c) ||
          (c >= 0x30 && c <= 0x39) ||
          c == 0x2D ||
          c == 0x5F;
      if (!isName) break;
      p++;
    }
    if (p == nameStart) return;
    final tag = s.substring(nameStart, p).toLowerCase();

    if (closing) {
      final idx = _stack.lastIndexOf(tag);
      if (idx >= 0) _stack.removeRange(idx, _stack.length);
      return;
    }

    final selfClosing = s.endsWith('/');
    if (selfClosing) return;

    if (_rawTags.contains(tag)) {
      _rawTag = tag;
      return;
    }
    if (_containerTags.contains(tag)) {
      _stack.add(tag);
    }
  }

  static bool _onlyLeadingIndent(String line, int idx) {
    var col = 0;
    for (var i = 0; i < idx; i++) {
      final c = line.codeUnitAt(i);
      if (c == 0x20) {
        col++;
      } else if (c == 0x09) {
        col += 4 - (col % 4);
      } else {
        return false;
      }
    }
    return col <= 3;
  }

  static bool _isAsciiLetter(int c) {
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
  }
}
