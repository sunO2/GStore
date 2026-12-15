/// 流式 Markdown 分块辅助函数。
///
/// 流式生成时每个 chunk 都重新解析整段 Markdown 成本较高（尤其是长回复中
/// 已完成的段落/代码块/表格），本模块提供一个纯函数把流式文本切分为：
///
/// - **稳定块**：位于围栏代码块之外、已在顶层块边界处闭合的块；
/// - **末尾可变块**：最后一段仍可能继续增长的文本。
///
/// 切分只在顶层块边界（空行）进行，且不会切进围栏代码块、连续列表、引用块、
/// 表格等结构内部。所有块按顺序直接拼接后与原文完全一致（含换行与空白）。
library;

/// [splitMarkdownStreamBlocks] 的切分结果。
class MarkdownStreamSplit {
  const MarkdownStreamSplit({required this.stableBlocks, required this.tail});

  /// 已稳定、可缓存渲染结果的块（按原文顺序，保留原始换行/空白）。
  final List<String> stableBlocks;

  /// 末尾仍可能继续增长的可变块（原文切片）。
  final String tail;

  bool get hasStableBlocks => stableBlocks.isNotEmpty;

  /// 稳定块 + 末尾块，恒等于原始输入文本。
  String get fullText => '${stableBlocks.join()}$tail';
}

/// 把流式 Markdown 文本切分为稳定块与末尾可变块。
///
/// 规则：
/// - 只在顶层空行分隔的块边界切分；
/// - 围栏代码块（``` / ~~~，含未闭合）内部的空行不切分；
/// - 空行后紧接同属连续列表/引用块的内容时不切分；
/// - 表头/分隔行/数据行之间没有空行，天然保持在同一块；
/// - 原文末尾若存在空行，说明最后一个非空块已闭合，全部归入稳定块；
/// - 支持 CRLF，所有切片保留原始换行符。
MarkdownStreamSplit splitMarkdownStreamBlocks(String text) {
  if (text.isEmpty) {
    return const MarkdownStreamSplit(stableBlocks: <String>[], tail: '');
  }

  final lines = _splitSourceLines(text);
  var lastNonBlank = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].content.trim().isNotEmpty) lastNonBlank = i;
  }
  // 纯空白文本没有可见块，全部留在 tail。
  if (lastNonBlank < 0) {
    return MarkdownStreamSplit(stableBlocks: const <String>[], tail: text);
  }
  final endsWithBlankLine = lastNonBlank < lines.length - 1;

  final starts = <int>[];
  _BlockKind? currentKind;
  var sawBlank = false;
  _Fence? fence;

  for (var i = 0; i <= lastNonBlank; i++) {
    final content = lines[i].content;

    // 围栏代码块内部：只检测闭合围栏，空行不参与块边界判定。
    if (fence != null) {
      if (_isFenceClose(content, fence)) fence = null;
      continue;
    }

    if (content.trim().isEmpty) {
      if (currentKind != null) sawBlank = true;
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
      if (_continuesAcrossBlank(currentKind, content)) {
        sawBlank = false;
      } else {
        starts.add(lines[i].start);
        currentKind = kind;
        sawBlank = false;
      }
    }

    if (opening != null) fence = opening;
  }

  final blocks = <String>[];
  for (var i = 0; i < starts.length; i++) {
    final end = i + 1 < starts.length ? starts[i + 1] : text.length;
    blocks.add(text.substring(starts[i], end));
  }

  if (endsWithBlankLine) {
    return MarkdownStreamSplit(stableBlocks: blocks, tail: '');
  }
  final tail = blocks.removeLast();
  return MarkdownStreamSplit(stableBlocks: blocks, tail: tail);
}

enum _BlockKind { paragraph, list, quote, table, fence }

class _SourceLine {
  const _SourceLine(this.content, this.start, this.end);

  /// 去掉行尾 `\r` / `\n` 后的行内容（仅用于分析）。
  final String content;

  /// 行起始偏移（含换行符之前的原始文本）。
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
  final idx = _fenceMarkerIndex(content);
  final start = idx ?? 0;
  final trimmed = content.substring(start);
  if (trimmed.startsWith('>')) return _BlockKind.quote;
  if (_isListMarker(trimmed)) return _BlockKind.list;
  if (trimmed.contains('|')) return _BlockKind.table;
  return _BlockKind.paragraph;
}

bool _continuesAcrossBlank(_BlockKind kind, String line) {
  switch (kind) {
    case _BlockKind.list:
      // 空行后仍是列表项或缩进续行 → 视为同一连续列表，避免拆散列表结构。
      if (_leadingIndent(line) >= 2) return true;
      final idx = _fenceMarkerIndex(line);
      return idx != null && _isListMarker(line.substring(idx));
    case _BlockKind.quote:
      // 空行后仍以 > 开头 → 保持在同一引用块中。
      final idx = _fenceMarkerIndex(line);
      return idx != null && line.substring(idx).startsWith('>');
    case _BlockKind.paragraph:
    case _BlockKind.table:
    case _BlockKind.fence:
      return false;
  }
}
