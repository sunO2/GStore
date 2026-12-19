import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/browser/browser_open_requests.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/webview_url_normalizer.dart';
import 'package:gstore/page/agent/markdown_blocks.dart';
import 'package:markdown/markdown.dart' as md;

/// 检测 markdown 文本中是否存在**未闭合的围栏代码块**。
///
/// 流式输出时正文是逐 chunk 增长的，` ``` ` 代码块可能只写了开围栏、
/// 闭合围栏还没到（甚至开围栏本身还在输入中）。此时 `flutter_markdown`
/// 仍会把未闭合的部分解析成 `pre` 元素 → 代码卡片骨架（顶栏/语言标签/
/// 粗 padding）一次性插入，消息高度瞬间暴涨 → reverse 列表中跳动。
///
/// 判定规则（CommonMark 简版）：
/// - 逐行匹配围栏开闭标记（三个及以上反引号/波浪号，允许 0-3 空格缩进）；
/// - 遇开标记进入代码块，遇闭标记离开；
/// - 文本读完仍处于代码块内 → 未闭合。
///
/// [inFence] 用于嵌套解析（本文件不嵌套调用，供测试）。
final RegExp _fenceLinePattern = RegExp(r'^(?<marker>`{3,}|~{3,})');

bool hasUnclosedCodeBlock(String text, {bool inFence = false}) {
  // 快速路径：没有围栏标记的纯文本直接返回，避免逐行扫描 + 正则匹配。
  if (!text.contains('```') && !text.contains('~~~')) return inFence;
  var inBlock = inFence;
  final lines = text.split('\n');
  for (final line in lines) {
    final trimmed = line.trimLeft();
    final indent = line.length - trimmed.length;
    if (indent > 3) continue;
    // 围栏：行首 0-3 空格 + 连续 3+ 个 ` 或 ~
    final match = _fenceLinePattern.firstMatch(trimmed);
    if (match == null) continue;
    inBlock = !inBlock;
  }
  return inBlock;
}

/// 代码块 compact ↔ full 切换动画时长。
///
/// 测试 `agent_markdown_stream_test` 断言精确 170ms + `Curves.easeOutCubic`，
/// 属于需保留精确时序的动画，暂不替换为 [AppMotion] 令牌。
const Duration _kCodeTransitionDuration = Duration(milliseconds: 170);

/// 代码块 compact ↔ full 切换动画曲线（同上，随测试精确断言保留）。
const Curve _kCodeTransitionCurve = Curves.easeOutCubic;

/// 测试接缝：流式期间稳定块 `MarkdownBody` 实际构建次数（缓存命中不增加）。
@visibleForTesting
int debugAgentMarkdownStableBlockBuildCount = 0;

/// 测试接缝：流式期间末尾可变块 `MarkdownBody` 实际构建次数。
@visibleForTesting
int debugAgentMarkdownTailBlockBuildCount = 0;

/// 重置 [AgentMarkdownMessage] 的调试构建计数。
@visibleForTesting
void resetAgentMarkdownDebugCounters() {
  debugAgentMarkdownStableBlockBuildCount = 0;
  debugAgentMarkdownTailBlockBuildCount = 0;
}

/// 对话消息 Markdown 渲染组件（增强版）
///
/// 增强能力：
/// - 代码块：语言标签、复制按钮、re_editor 只读高亮视图、深色主题、行内滚动
/// - 图片：圆角、加载占位、点击全屏预览
/// - 链接：主题色 + 下划线，点击跳转内置浏览器
/// - 表格：表头高亮、边框、斑马纹
/// - 行内代码：胶囊背景样式
/// - 引用块：左侧竖线 + 淡背景
class AgentMarkdownMessage extends StatefulWidget {
  final String text;

  /// 是否仍在流式生成。
  ///
  /// 流式期间关闭文本选择（SelectionArea 每帧重建成本高）并让代码块走
  /// compact 渲染，避免每个 chunk 重排完整代码卡片；生成结束后自动切回
  /// 可选择 + 完整代码卡片。
  final bool streaming;

  const AgentMarkdownMessage({
    super.key,
    required this.text,
    this.streaming = false,
  });

  @override
  State<AgentMarkdownMessage> createState() => _AgentMarkdownMessageState();
}

class _CachedMarkdownBlock {
  const _CachedMarkdownBlock(this.text, this.widget);

  final String text;
  final Widget widget;
}

class _AgentMarkdownMessageState extends State<AgentMarkdownMessage> {
  String? _cachedText;
  bool? _cachedStreaming;
  Widget? _cachedBody;
  MarkdownStyleSheet? _cachedStyleSheet;
  List<_CachedMarkdownBlock> _stableBlockCache = <_CachedMarkdownBlock>[];
  Key _sizeAnimationKey = const ValueKey('agent-markdown-size-0');
  int _sizeAnimationSerial = 0;
  final GlobalKey _bodyKey = GlobalKey();

  void _resetSizeAnimationKey() {
    _sizeAnimationSerial++;
    _sizeAnimationKey = ValueKey('agent-markdown-size-$_sizeAnimationSerial');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 主题/字号/尺寸等依赖变化时清理样式与稳定块缓存。
    _cachedStyleSheet = null;
    _stableBlockCache = <_CachedMarkdownBlock>[];
    _cachedBody = null;
    // 尺寸依赖变化后立即适配新布局，不播放过渡动画。
    _resetSizeAnimationKey();
  }

  @override
  void didUpdateWidget(covariant AgentMarkdownMessage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streaming && !widget.streaming) {
      // 流式结束 compact → full 切换：保留同一个 AnimatedSize 状态，
      // 让高度从上一帧流式高度平滑过渡到完整卡片高度。
      return;
    }
    if (oldWidget.text != widget.text ||
        oldWidget.streaming != widget.streaming) {
      // 流式逐 chunk 增长 / 普通文本更新保持即时高度，不播放高度动画。
      _resetSizeAnimationKey();
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _resolveBody(context);
    return ClipRect(
      child: AnimatedSize(
        key: _sizeAnimationKey,
        duration: _kCodeTransitionDuration,
        curve: _kCodeTransitionCurve,
        alignment: Alignment.topCenter,
        child: KeyedSubtree(key: _bodyKey, child: body),
      ),
    );
  }

  Widget _resolveBody(BuildContext context) {
    if (_cachedBody != null &&
        _cachedText == widget.text &&
        _cachedStreaming == widget.streaming) {
      return _cachedBody!;
    }
    _cachedText = widget.text;
    _cachedStreaming = widget.streaming;
    final theme = Theme.of(context);
    final styleSheet = _cachedStyleSheet ??= _buildStyleSheet(
      theme.colorScheme,
    );
    if (widget.streaming) {
      _cachedBody = _buildStreamingBody(context, styleSheet);
    } else {
      // 非流式走完整 MarkdownBody，释放流式期间的稳定块缓存。
      _stableBlockCache = <_CachedMarkdownBlock>[];
      _cachedBody = _buildMarkdownBody(
        context,
        text: widget.text,
        styleSheet: styleSheet,
        streaming: false,
      );
    }
    return _cachedBody!;
  }

  /// 流式期间按稳定块缓存渲染结果，只重建末尾可变块。
  Widget _buildStreamingBody(
    BuildContext context,
    MarkdownStyleSheet styleSheet,
  ) {
    final split = splitMarkdownStreamBlocks(widget.text);
    final children = <Widget>[];
    final nextCache = <_CachedMarkdownBlock>[];

    for (var i = 0; i < split.stableBlocks.length; i++) {
      final blockText = split.stableBlocks[i];
      if (i < _stableBlockCache.length &&
          _stableBlockCache[i].text == blockText) {
        final cached = _stableBlockCache[i];
        nextCache.add(cached);
        children.add(cached.widget);
      } else {
        final widget = _buildMarkdownBody(
          context,
          text: blockText,
          styleSheet: styleSheet,
          streaming: true,
          key: ValueKey('agent-markdown-stable-$i-${blockText.hashCode}'),
        );
        debugAgentMarkdownStableBlockBuildCount++;
        nextCache.add(_CachedMarkdownBlock(blockText, widget));
        children.add(widget);
      }
    }
    _stableBlockCache = nextCache;

    final tail = split.tail;
    if (tail.trim().isNotEmpty) {
      debugAgentMarkdownTailBlockBuildCount++;
      children.add(
        _buildMarkdownBody(
          context,
          text: tail,
          styleSheet: styleSheet,
          streaming: true,
          key: const ValueKey('agent-markdown-tail'),
        ),
      );
    }

    if (children.isEmpty) return const SizedBox.shrink();
    if (children.length == 1) return children.single;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _buildMarkdownBody(
    BuildContext context, {
    required String text,
    required MarkdownStyleSheet styleSheet,
    required bool streaming,
    Key? key,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      key: key,
      data: text,
      styleSheet: styleSheet,
      onTapLink: (text, href, title) {
        if (href != null && href.isNotEmpty) {
          _openLink(context, href);
        }
      },
      imageBuilder: (uri, title, alt) {
        return _buildImage(context, uri);
      },
      builders: {
        // 流式输出期间 markdown 是"未完成"的：围栏代码块可能还没闭合。
        // 未闭合时库仍会生成 pre 元素 → 完整代码卡片（顶栏+语言标签+粗
        // padding）一次性插入，消息高度瞬间暴涨（单行 26px → 127px+），
        // 在 reverse 列表中表现为"新 chunk 一到就跳动"。因此检测到未闭合
        // 围栏时用 compact 模式（简洁等宽文本，无卡片骨架）渲染，
        // 闭合后再切回完整代码卡片，高度增量降到 ~20px/行。
        'pre': _CodeBlockBuilder(
          compact: streaming || hasUnclosedCodeBlock(text),
        ),
        'table': _StyledTableBuilder(scheme),
      },
      selectable: !streaming,
    );
  }

  MarkdownStyleSheet _buildStyleSheet(ColorScheme scheme) {
    return MarkdownStyleSheet(
      // 段落
      p: TextStyle(fontSize: 14, height: 1.6, color: scheme.onSurface),
      pPadding: const EdgeInsets.symmetric(vertical: 2),

      // 标题
      h1: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.bold,
        color: scheme.onSurface,
        height: 1.4,
      ),
      h2: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
        height: 1.4,
      ),
      h3: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
        height: 1.4,
      ),
      h4: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
        height: 1.4,
      ),
      h1Padding: const EdgeInsets.only(top: 14, bottom: 6),
      h2Padding: const EdgeInsets.only(top: 12, bottom: 6),
      h3Padding: const EdgeInsets.only(top: 10, bottom: 4),
      h4Padding: const EdgeInsets.only(top: 8, bottom: 4),

      // 强调
      strong: TextStyle(fontWeight: FontWeight.w700, color: scheme.primary),
      em: const TextStyle(fontStyle: FontStyle.italic),
      del: const TextStyle(decoration: TextDecoration.lineThrough),

      // 行内代码
      code: TextStyle(
        fontSize: 13,
        fontFamily: 'monospace',
        color: scheme.primary,
        backgroundColor: scheme.primaryContainer.withAlpha(60),
      ),

      // 代码块
      codeblockPadding: EdgeInsets.zero,
      codeblockDecoration: const BoxDecoration(),

      // 引用块
      blockquote: TextStyle(
        fontSize: 13.5,
        height: 1.5,
        color: scheme.onSurfaceVariant,
        fontStyle: FontStyle.italic,
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      blockquoteDecoration: BoxDecoration(
        color: scheme.primaryContainer.withAlpha(40),
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: scheme.primary, width: 3)),
      ),

      // 列表
      listBullet: TextStyle(
        fontSize: 14,
        color: scheme.primary,
        fontWeight: FontWeight.bold,
      ),
      listBulletPadding: const EdgeInsets.only(right: 6),
      listIndent: 20,

      // 链接
      a: TextStyle(
        fontSize: 14,
        color: scheme.primary,
        decoration: TextDecoration.underline,
        decorationColor: scheme.primary.withAlpha(120),
        fontWeight: FontWeight.w500,
      ),

      // 表格
      tableBorder: TableBorder.all(
        color: scheme.outlineVariant.withAlpha(120),
        borderRadius: BorderRadius.circular(8),
      ),
      tableHead: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: scheme.onPrimaryContainer,
      ),
      tableBody: TextStyle(fontSize: 13, color: scheme.onSurface, height: 1.4),
      tableHeadAlign: TextAlign.center,
      tableCellsPadding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 7,
      ),
      tableColumnWidth: const FlexColumnWidth(),

      // 分隔线
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant, width: 1)),
      ),
    );
  }

  /// 图片：圆角 + 点击全屏预览
  /// GitHub 相关域名走代理
  Widget _buildImage(BuildContext context, Uri uri) {
    final scheme = Theme.of(context).colorScheme;
    final imageUrl = _proxiedImageUrl(uri);
    return GestureDetector(
      onTap: () => _previewImage(context, uri),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: CachedNetworkImage(
          imageUrl: imageUrl,
          fit: BoxFit.fitWidth,
          placeholder: (context, url) => Container(
            height: 120,
            color: scheme.surfaceRaised,
            child: const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: AppLoading(size: AppLoadingSize.small),
              ),
            ),
          ),
          errorWidget: (context, url, error) => Container(
            height: 80,
            color: scheme.surfaceRaised,
            child: const Icon(TablerIcons.photo_off),
          ),
        ),
      ),
    );
  }

  /// GitHub 相关图片 URL 应用代理
  String _proxiedImageUrl(Uri uri) {
    final url = uri.toString();
    final proxied = applyProxyIfNeeded(url, getProxy());
    debugPrint(
      'AgentMarkdown 图片: url=$url proxied=$proxied proxy=${getProxy().isEmpty ? '(空)' : getProxy()}',
    );
    return proxied;
  }

  /// 图片全屏预览
  void _previewImage(BuildContext context, Uri uri) {
    // 全屏图片预览固定使用深色遮罩/背景，保证任意主题下图片对比度。
    // 合理例外：固定深色媒体查看器底色不随主题切换，遮罩白色 loading/图标同理。
    AppDialogs.showFullscreenPreview<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.black87,
        child: GestureDetector(
          onTap: () => Navigator.of(dialogContext).pop(),
          child: InteractiveViewer(
            maxScale: 5,
            child: Center(
              child: CachedNetworkImage(
                imageUrl: _proxiedImageUrl(uri),
                fit: BoxFit.contain,
                placeholder: (context, url) => const Center(
                  // 深色预览遮罩上固定使用白色 loading，避免浅色主题 onSurface 不可见。
                  child: AppLoading(
                    size: AppLoadingSize.medium,
                    color: Colors.white,
                  ),
                ),
                errorWidget: (context, url, error) => const Icon(
                  TablerIcons.photo_off,
                  // 深色预览遮罩上固定使用白色图标。
                  color: Colors.white70,
                  size: 48,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 打开链接（用内置浏览器）
  void _openLink(BuildContext context, String url) {
    // 锚点直接忽略；裸域名补 https://；mailto/tel 等不进内置浏览器。
    final normalized = normalizeWebViewUrl(url);
    if (normalized == null) return;
    final host = Uri.tryParse(normalized)?.host ?? '';
    BrowserOpenRequests.push(
      BrowserOpenRequest(url: normalized, title: host.isEmpty ? '链接' : host),
    );
    // 浏览器是常驻分支：切分支 + 由已挂载的 WebPage 新建标签页。
    AppShellNavigator.showBrowser();
  }
}

/// 代码块构建器：语言标签 + 复制按钮 + 深色主题
class _CodeBlockBuilder extends MarkdownElementBuilder {
  /// 紧凑模式（流式中间态）：只渲染等宽文本，不渲染完整代码卡片骨架。
  ///
  /// 流式输出时围栏代码块未闭合，库仍会生成 pre 元素并交给本 builder；
  /// 完整卡片（顶栏 + 语言标签 + 深色背景 + 粗 padding）会让消息高度瞬间
  /// 暴涨 100px+，在 reverse 列表中表现为"新 chunk 一到就跳动"。未闭合时
  /// 退化为简洁等宽文本，高度随行数线性增长；闭合后切回完整卡片。
  final bool compact;

  _CodeBlockBuilder({this.compact = false});

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final text = element.textContent;
    if (text.trim().isEmpty) return const SizedBox.shrink();

    // 提取语言（pre > code[class="language-xx"]）
    String language = '';
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is md.Element && child.tag == 'code') {
        final cls = child.attributes['class'] ?? '';
        final idx = cls.indexOf('language-');
        if (idx >= 0) {
          language = cls.substring(idx + 'language-'.length).trim();
        }
        break;
      }
    }

    // 去掉结尾多余换行
    final code = text.replaceFirst(RegExp(r'\n+$'), '');

    // 流式中间态：未闭合代码块 → 简洁等宽文本（无卡片骨架，防高度暴涨）
    final Widget child = compact
        ? _CompactCodeBlock(text: code, language: language)
        : AppMarkdownCodeBlock(code: code, language: language, maxHeight: 320);
    return _AnimatedCodeBlock(compact: compact, child: child);
  }
}

/// 代码块 compact ↔ full 切换动画容器。
///
/// 仅在 compact 状态切换时启用高度动画；同一状态下（如流式 compact 文本
/// 持续追加行）保持零时长即时布局，避免流式高度增长被动画拖慢。
class _AnimatedCodeBlock extends StatefulWidget {
  const _AnimatedCodeBlock({required this.compact, required this.child});

  final bool compact;
  final Widget child;

  @override
  State<_AnimatedCodeBlock> createState() => _AnimatedCodeBlockState();
}

class _AnimatedCodeBlockState extends State<_AnimatedCodeBlock> {
  Key _sizeKey = const ValueKey('agent-code-size-0');
  int _sizeSerial = 0;

  @override
  void didUpdateWidget(covariant _AnimatedCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.compact == widget.compact) {
      // 同一状态下（如流式 compact 文本追加行）重置 AnimatedSize 状态，
      // 让新高度即时生效，不播放动画。
      _sizeSerial++;
      _sizeKey = ValueKey('agent-code-size-$_sizeSerial');
    }
    // compact ↔ full 切换时保留 key，让同一个 AnimatedSize 状态从旧高度
    // 平滑过渡到新高度。
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSize(
        key: _sizeKey,
        duration: _kCodeTransitionDuration,
        curve: _kCodeTransitionCurve,
        alignment: Alignment.topCenter,
        child: widget.child,
      ),
    );
  }
}

/// 流式中间态的代码块：等宽文本 + 淡背景，无顶栏/语言标签/粗 padding。
/// 高度 ≈ 行数 × 行高，与普通多行文本相当，避免未闭合时 +100px 暴涨。
class _CompactCodeBlock extends StatelessWidget {
  final String text;
  final String language;

  const _CompactCodeBlock({required this.text, required this.language});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        // 代码块专用等宽文本底：使用 L2 浮起色，保持与正文层级区分。
        color: scheme.surfaceRaised.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontFamily: 'monospace',
          height: 1.5,
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

/// 表格构建器：斑马纹行
class _StyledTableBuilder extends MarkdownElementBuilder {
  _StyledTableBuilder(this.scheme);

  final ColorScheme scheme;

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final scheme = this.scheme;

    // 解析表格
    final rows = <List<md.Element>>[];
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is! md.Element) continue;
      if (child.tag == 'thead' || child.tag == 'tbody') {
        for (final tr in child.children ?? const <md.Node>[]) {
          if (tr is md.Element && tr.tag == 'tr') {
            final cells = tr.children
                ?.whereType<md.Element>()
                .where((c) => c.tag == 'th' || c.tag == 'td')
                .toList();
            if (cells != null) rows.add(cells);
          }
        }
      } else if (child.tag == 'tr') {
        final cells = child.children
            ?.whereType<md.Element>()
            .where((c) => c.tag == 'th' || c.tag == 'td')
            .toList();
        if (cells != null) rows.add(cells);
      }
    }

    if (rows.isEmpty) return null;

    final colCount = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withAlpha(120)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Table(
        columnWidths: {
          for (var i = 0; i < colCount; i++) i: const FlexColumnWidth(),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        border: TableBorder(
          horizontalInside: BorderSide(
            color: scheme.outlineVariant.withAlpha(60),
            width: 0.5,
          ),
          verticalInside: BorderSide(
            color: scheme.outlineVariant.withAlpha(40),
            width: 0.5,
          ),
        ),
        children: [
          for (var r = 0; r < rows.length; r++)
            TableRow(
              decoration: BoxDecoration(
                color: r == 0
                    ? scheme.primaryContainer.withAlpha(80)
                    // 斑马纹：偶数行透明透出底层（纯常量例外）；奇数行走 L2 浮起色。
                    : (r.isEven
                          ? Colors.transparent
                          : scheme.surfaceRaised.withAlpha(50)),
              ),
              children: [
                for (var c = 0; c < colCount; c++)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    child: _renderCell(rows[r], c, r == 0),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _renderCell(List<md.Element> row, int index, bool isHeader) {
    if (index >= row.length) {
      return const SizedBox.shrink();
    }
    final cell = row[index];
    final text = cell.textContent;

    // 从子节点构建富文本（支持行内 markdown）
    final children = cell.children;
    if (children != null && children.isNotEmpty) {
      final spans = <TextSpan>[];
      for (final node in children) {
        if (node is md.Text) {
          spans.add(TextSpan(text: node.text));
        } else if (node is md.Element) {
          spans.add(
            TextSpan(text: node.textContent, style: _cellInlineStyle(node.tag)),
          );
        }
      }
      return Text.rich(
        TextSpan(children: spans),
        style: TextStyle(
          fontSize: isHeader ? 13 : 12.5,
          fontWeight: isHeader ? FontWeight.w700 : FontWeight.w400,
          color: schemeOnSurface(isHeader),
        ),
      );
    }

    return Text(
      text,
      style: TextStyle(
        fontSize: isHeader ? 13 : 12.5,
        fontWeight: isHeader ? FontWeight.w700 : FontWeight.w400,
        color: schemeOnSurface(isHeader),
      ),
    );
  }

  TextStyle? _cellInlineStyle(String tag) {
    final primary = scheme.primary;
    switch (tag) {
      case 'strong':
      case 'b':
        return const TextStyle(fontWeight: FontWeight.w700);
      case 'em':
      case 'i':
        return const TextStyle(fontStyle: FontStyle.italic);
      case 'code':
        return TextStyle(fontFamily: 'monospace', fontSize: 12, color: primary);
      case 'a':
        return TextStyle(color: primary, decoration: TextDecoration.underline);
      default:
        return null;
    }
  }

  Color schemeOnSurface(bool isHeader) {
    return isHeader ? scheme.onPrimaryContainer : scheme.onSurface;
  }
}
