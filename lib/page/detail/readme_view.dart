/// 详情页 README 渲染器（box + sliver 两种形态）
///
/// - [ReadmeSection]：原有 box 版本（SectionCard + Column），用于独立页面/测试；
/// - [ReadmeSliverSection]：详情页 CustomScrollView.slivers 使用的懒构建版本；
/// - [ReadmeChunkView]：单个 Markdown chunk 渲染单元（RepaintBoundary +
///   MarkdownBody，仅解析当前 chunk）。
library;

// ignore_for_file: deprecated_member_use
// Flutter 3.50 的 material_ui import 全仓迁移另行排期，新文件与既有页面保持一致。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/image/app_image.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/page/detail/widgets.dart';

import 'readme_blocks.dart';
import 'readme_preparation_cache.dart';

/// 测试用：README chunk 累计构建次数（验证懒构建/缓存复用）。
@visibleForTesting
int debugReadmeChunkBuildCount = 0;

/// 重置 README 渲染相关测试计数器。
@visibleForTesting
void resetReadmeDebugCounters() {
  debugReadmeChunkBuildCount = 0;
}

/// 超大代码块阈值：超过任一阈值先渲染轻量预览，点击后再创建重型编辑器。
const int kReadmeLargeCodeBlockCharThreshold = 20000;
const int kReadmeLargeCodeBlockLineThreshold = 400;

/// 自定义代码块构建器（flutter_markdown_plus）
///
/// README 代码块统一交给 [AppMarkdownCodeBlock]：语言标签 + 复制 +
/// re_editor 只读视图（语法高亮/长行横向滚动）；超大代码块先走轻量预览。
class _ReadmeCodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final codeText = element.textContent.replaceFirst(RegExp(r'\n+$'), '');
    if (codeText.trim().isEmpty) return const SizedBox.shrink();

    var language = '';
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

    final lineCount = codeText.split('\n').length;
    if (codeText.length > kReadmeLargeCodeBlockCharThreshold ||
        lineCount > kReadmeLargeCodeBlockLineThreshold) {
      return _DeferredReadmeCodeBlock(
        code: codeText,
        language: language,
        lineCount: lineCount,
      );
    }

    return AppMarkdownCodeBlock(
      code: codeText,
      language: language,
      showLineNumbers: true,
    );
  }
}

/// 超大代码块延迟重型渲染：先展示轻量等宽预览 + 展开按钮，
/// 点击后才创建 [AppMarkdownCodeBlock]（re_editor 只读编辑器）。
class _DeferredReadmeCodeBlock extends StatefulWidget {
  const _DeferredReadmeCodeBlock({
    required this.code,
    required this.language,
    required this.lineCount,
  });

  final String code;
  final String language;
  final int lineCount;

  @override
  State<_DeferredReadmeCodeBlock> createState() =>
      _DeferredReadmeCodeBlockState();
}

class _DeferredReadmeCodeBlockState extends State<_DeferredReadmeCodeBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (_expanded) {
      return AppMarkdownCodeBlock(
        code: widget.code,
        language: widget.language,
        showLineNumbers: true,
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = widget.code.length > 1200
        ? widget.code.substring(0, 1200)
        : widget.code;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppRadius.allMD,
        border: AppBorders.all(context, color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.language.isNotEmpty) ...[
            Text(
              widget.language,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
          ],
          Text(
            preview,
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              fontSize: AppTypography.sizeXS,
              height: 1.4,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _expanded = true),
              icon: const Icon(
                TablerIcons.arrows_maximize,
                size: AppTypography.iconSM,
              ),
              label: Text('展开代码（${widget.lineCount} 行）'),
              style: TextButton.styleFrom(
                foregroundColor: scheme.primary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: AppTypography.weightMedium,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 判断 URL 是否为 SVG 图片（README 徽章常见）
bool isSvgUrl(String url) {
  final lower = url.toLowerCase();
  return lower.endsWith('.svg') ||
      lower.contains('.svg?') ||
      // shields.io 动态徽章无 .svg 后缀但返回 SVG 内容
      lower.contains('img.shields.io');
}

/// README 图片组件
class _ReadmeImage extends StatelessWidget {
  final String url;
  final BuildContext buildContext;
  final String? alt;
  final double? htmlWidth;
  final double? htmlHeight;

  const _ReadmeImage({
    required this.url,
    required this.buildContext,
    this.alt,
    this.htmlWidth,
    this.htmlHeight,
  });

  /// GitHub 相关图片 URL 应用代理
  String get _proxiedUrl {
    final proxied = applyProxyIfNeeded(url, getProxy());
    debugPrint(
      'ReadmeImage: url=$url proxied=$proxied proxy=${getProxy().isEmpty ? '(空)' : getProxy()}',
    );
    return proxied;
  }

  /// 长按复制原始图片链接（未代理）
  Future<void> _copyUrl() async {
    await Clipboard.setData(ClipboardData(text: url));
    if (buildContext.mounted) {
      AppDialogs.showSuccess('已复制图片链接');
    }
  }

  /// 图片加载成功日志（含缓存命中，imageBuilder 为成功路径）
  void _logLoadSuccess() {
    appLog.info('README 图片加载成功', data: {'url': url, 'proxiedUrl': _proxiedUrl});
  }

  /// 图片加载失败日志
  void _logLoadFailure(Object error) {
    appLog.error(
      'README 图片加载失败',
      data: {
        'url': url,
        'proxiedUrl': _proxiedUrl,
        'proxy': getProxy(),
        'error': error.toString(),
      },
    );
  }

  /// 构建 README 图片：经 [AppImage] 自动判型（SVG/位图）。
  /// HTML width/height 优先（tight）；未指定时 loose 自适应：
  /// SVG 按固有尺寸显示（badge 高度钳制 30），位图等比 clamp 于显示区。
  /// [placeholder] / [errorWidget] 由调用方提供（列表与全屏预览样式不同）；
  /// 内嵌（列表）默认隐藏加载占位与失败占位，全屏预览传 false 保留反馈。
  Widget _buildImage({
    required Widget placeholder,
    required Widget errorWidget,
    bool hideOnLoading = true,
    bool hideOnError = true,
  }) {
    final maxWidth = MediaQuery.of(buildContext).size.width - AppSpacing.lg * 2;
    final maxHeight = maxWidth * 0.8;
    // HTML/markdown 显式尺寸先收敛到可用区域：超宽盒子会被父级裁剪，
    // 看起来像"只渲染了一块"（README 里 <img width=大数> 的常见坑）。
    final safeWidth = (htmlWidth != null && htmlWidth! > 0)
        ? (htmlWidth! > maxWidth ? maxWidth : htmlWidth)
        : null;
    final safeHeight = (htmlHeight != null && htmlHeight! > 0)
        ? (htmlHeight! > maxHeight ? maxHeight : htmlHeight)
        : null;
    return AppImage(
      url: _proxiedUrl,
      width: safeWidth,
      height: safeHeight,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      fit: BoxFit.contain,
      alignment: Alignment.center,
      allowDrawingOutsideViewBox: false,
      placeholder: placeholder,
      errorWidget: errorWidget,
      hideOnLoading: hideOnLoading,
      hideOnError: hideOnError,
      onSuccess: _logLoadSuccess,
      onError: _logLoadFailure,
    );
  }

  /// 全屏预览
  void _preview(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final backdrop = scheme.scrim.withValues(alpha: 0.87);
    AppDialogs.showFullscreenPreview<void>(
      context: context,
      barrierColor: backdrop,
      builder: (dialogContext) => Dialog(
        backgroundColor: backdrop,
        child: GestureDetector(
          onTap: () => Navigator.of(dialogContext).pop(),
          child: InteractiveViewer(
            maxScale: 5,
            child: Center(
              child: _buildImage(
                placeholder: const Center(
                  child: AppLoading(size: AppLoadingSize.medium),
                ),
                errorWidget: Icon(
                  TablerIcons.photo_off,
                  // 深色预览遮罩上的高对比前景色（语义常量，固定白色系）
                  color: AppColors.textOnDark.withValues(alpha: 0.7),
                  size: 48,
                ),
                // 全屏预览保留加载转圈与失败反馈
                hideOnLoading: false,
                hideOnError: false,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => _preview(buildContext),
      onLongPress: _copyUrl,
      child: ClipRRect(
        borderRadius: AppRadius.allMD,
        child: _buildImage(
          placeholder: Container(
            height: 100,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(child: AppLoading(size: AppLoadingSize.small)),
          ),
          errorWidget: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  TablerIcons.photo_off,
                  size: AppTypography.iconSM,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                if (alt != null && alt!.trim().isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Text(
                      alt!.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 应用截图横向滑动列表（懒加载；点击卡片全屏预览）
/// 卡片按标准 9:16 竖屏比例：宽 = 高 × 9/16
class _ScreenshotGallery extends StatelessWidget {
  static const double _cardHeight = 200;
  static const double _cardWidth = _cardHeight * 9 / 16;

  final List<ScreenshotInfo> screenshots;

  const _ScreenshotGallery({required this.screenshots});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: _cardHeight,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: screenshots.length,
        itemBuilder: (context, index) {
          final screenshot = screenshots[index];
          return GestureDetector(
            onTap: () => _showPreview(context, index),
            child: Container(
              width: _cardWidth,
              margin: AppSpacing.onlyRightMD,
              child: ClipRRect(
                borderRadius: AppRadius.allMD,
                child: CachedNetworkImage(
                  imageUrl: screenshot.url,
                  // cover 满铺：圆角完整作用于图片本身
                  // （容器 120×200 与竖屏截图比例接近，裁剪量极小）
                  fit: BoxFit.cover,
                  placeholder: (context, url) => Container(
                    color: scheme.surfaceContainerHighest,
                    child: const Center(
                      child: AppLoading(size: AppLoadingSize.small),
                    ),
                  ),
                  errorWidget: (context, url, error) => Container(
                    color: scheme.surfaceContainerHighest,
                    child: Icon(
                      TablerIcons.photo_off,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 全屏预览（InteractiveViewer 缩放，页码指示，点击关闭）
  void _showPreview(BuildContext context, int index) {
    final scheme = Theme.of(context).colorScheme;
    AppDialogs.showFullscreenPreview<void>(
      context: context,
      barrierColor: scheme.scrim.withValues(alpha: 0.9),
      builder: (dialogContext) => Dialog(
        backgroundColor: scheme.surface.withValues(alpha: 0),
        insetPadding: const EdgeInsets.all(AppSpacing.sm),
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                maxScale: 4,
                child: Center(
                  child: CachedNetworkImage(
                    imageUrl: screenshots[index].url,
                    fit: BoxFit.contain,
                    placeholder: (context, url) =>
                        const AppLoading(size: AppLoadingSize.medium),
                    errorWidget: (context, url, error) => Icon(
                      TablerIcons.photo_off,
                      size: AppTypography.iconHuge,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton(
                tooltip: '关闭',
                icon: Icon(TablerIcons.x, color: scheme.onSurface),
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
            ),
            Positioned(
              bottom: 16,
              left: 0,
              right: 0,
              child: Text(
                '${index + 1} / ${screenshots.length}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: scheme.onSurface),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// README 单个 chunk 渲染单元。
///
/// 外层 [RepaintBoundary] 隔离重绘范围；内部 [MarkdownBody] 只解析当前
/// chunk 的小段 Markdown；`selectable` 默认 false（避免大量 SelectableText）。
class ReadmeChunkView extends StatelessWidget {
  const ReadmeChunkView({
    super.key,
    required this.text,
    required this.styleSheet,
    this.selectable = false,
    this.onLinkTap,
  });

  final String text;
  final MarkdownStyleSheet styleSheet;
  final bool selectable;
  final void Function(String)? onLinkTap;

  @override
  Widget build(BuildContext context) {
    debugReadmeChunkBuildCount++;
    return RepaintBoundary(
      child: MarkdownBody(
        // selectable 在解析阶段写入 children；切换时以 key 触发重新解析
        key: ValueKey<bool>(selectable),
        data: text,
        selectable: selectable,
        styleSheet: styleSheet,
        onTapLink: (text, href, title) {
          // 目录锚点（#简介）不打开浏览器：README 内部跳转暂不支持滚动定位
          if (href == null || href.isEmpty || href.startsWith('#')) return;
          onLinkTap?.call(href);
        },
        imageBuilder: (uri, title, alt) {
          final size = _parseImageTitleSize(title);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: _ReadmeImage(
              url: uri.toString(),
              buildContext: context,
              alt: alt,
              htmlWidth: size?.$1,
              htmlHeight: size?.$2,
            ),
          );
        },
        // README 代码块：统一由 AppMarkdownCodeBlock 渲染（语言标签 + 复制 +
        // re_editor 只读视图）；超大代码块延迟展开。
        builders: {'pre': _ReadmeCodeBlockBuilder()},
      ),
    );
  }
}

/// 解析 markdown 图片 title（convertHtmlImgsToMarkdown 编码为 "WxH" / 单边 "Wx"、"xH"，
/// 仅数字）。解析失败（null/非法）→ null（不传尺寸，交由 _ReadmeImage loose 自适应）。
/// 缺失的一边返回 null（AppImage 单边尺寸由固有尺寸等比补全）。
(double?, double?)? _parseImageTitleSize(String? title) {
  if (title == null) return null;
  final m = RegExp(r'^(\d*)[xX](\d*)$').firstMatch(title.trim());
  if (m == null) return null;
  final wRaw = m.group(1)!;
  final hRaw = m.group(2)!;
  if (wRaw.isEmpty && hRaw.isEmpty) return null;
  final w = wRaw.isEmpty ? null : double.tryParse(wRaw);
  final h = hRaw.isEmpty ? null : double.tryParse(hRaw);
  if (w == null && h == null) return null;
  return (w, h);
}

/// 移植原 flutter_html style map → flutter_markdown_plus MarkdownStyleSheet。
///
/// 逐项对照说明（无法 1:1 的取最接近字段）：
/// - body（sizeMD/1.5/onSurface）→ p；p/li 原 lineHeight 1.6 由 blockSpacing 补偿
/// - 标题原 margin+padding 合并进 h*Padding（块间距由 blockSpacing 承担）
/// - 行内 code 原 padding(6,3) 无法表达 → 保留背景/颜色/字体
/// - pre 原背景/内边距由 AppMarkdownCodeBlock 自带，codeblock* 清空避免双重样式
/// - td 原 border-top → TableBorder.all 近似（flutter_markdown_plus 无逐行边框）
MarkdownStyleSheet _buildReadmeStyleSheet(
  BuildContext context,
  ThemeData theme,
) {
  final colorScheme = theme.colorScheme;

  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    // 块间基础间距（原各块 margin 的近似）
    blockSpacing: AppSpacing.xs,

    // 正文基础样式
    p: TextStyle(
      fontSize: AppTypography.sizeMD,
      height: 1.5,
      color: colorScheme.onSurface,
    ),
    pPadding: EdgeInsets.zero,

    // 标题样式
    h1: TextStyle(
      fontSize: AppTypography.sizeXXL,
      fontWeight: AppTypography.weightSemiBold,
      color: colorScheme.onSurface,
    ),
    h1Padding: const EdgeInsets.only(bottom: AppSpacing.xs * 2),
    h2: TextStyle(
      fontSize: AppTypography.sizeXL,
      fontWeight: AppTypography.weightSemiBold,
      color: colorScheme.onSurface,
    ),
    h2Padding: const EdgeInsets.only(
      bottom: AppSpacing.xs,
      left: AppSpacing.sm,
    ),
    h3: TextStyle(
      fontSize: AppTypography.sizeLG,
      fontWeight: AppTypography.weightSemiBold,
      color: colorScheme.onSurface,
    ),
    h3Padding: const EdgeInsets.only(bottom: AppSpacing.xs),
    h4: TextStyle(
      fontSize: AppTypography.sizeMD,
      fontWeight: AppTypography.weightSemiBold,
      color: colorScheme.onSurface,
    ),
    h4Padding: const EdgeInsets.only(bottom: AppSpacing.xs),

    // 链接样式
    a: TextStyle(
      color: colorScheme.primary,
      decoration: TextDecoration.underline,
      decorationColor: colorScheme.primary,
      fontWeight: AppTypography.weightMedium,
    ),

    // 行内代码样式
    code: TextStyle(
      backgroundColor: colorScheme.surfaceContainerHighest,
      color: colorScheme.primary,
      fontFamily: 'monospace',
      fontSize: AppTypography.sizeSM - 1,
    ),

    // 代码块：样式由 AppMarkdownCodeBlock 自带（复制按钮 + 深色工具栏），
    // 清掉 fromTheme 默认装饰避免双重样式
    codeblockPadding: EdgeInsets.zero,
    codeblockDecoration: const BoxDecoration(),

    // 引用块样式
    blockquote: TextStyle(
      color: colorScheme.onSurfaceVariant.withAlpha(AppColors.alphaMedium),
    ),
    blockquotePadding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      AppSpacing.xs,
      0,
      AppSpacing.xs,
    ),
    blockquoteDecoration: BoxDecoration(
      color: colorScheme.surfaceContainerHighest.withAlpha(
        AppColors.alphaLowest,
      ),
      border: Border(
        left: BorderSide(
          color: colorScheme.primary,
          // 语义色强调（引用块左侧强调条），宽度固定 4 不随主题 borderStyle
          width: 4,
        ),
      ),
    ),

    // 列表样式
    listIndent: AppSpacing.md,
    listBullet: TextStyle(
      fontSize: AppTypography.sizeMD,
      height: 1.5,
      color: colorScheme.onSurface,
    ),

    // 表格样式（TableBorder 非 BoxBorder，仅宽度取主题）
    tableBorder: TableBorder.all(
      color: colorScheme.outline.withAlpha(AppColors.alphaLower),
      width: AppBorders.sideOf(context).width,
    ),
    tablePadding: const EdgeInsets.only(bottom: AppSpacing.xs),
    tableBody: TextStyle(
      fontSize: AppTypography.sizeMD,
      height: 1.5,
      color: colorScheme.onSurface,
    ),
    tableHead: TextStyle(
      color: colorScheme.onSurface,
      fontWeight: AppTypography.weightSemiBold,
    ),
    tableHeadAlign: TextAlign.center,
    tableCellsPadding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm,
    ),
    tableHeadCellsPadding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm,
    ),
    tableHeadCellsDecoration: BoxDecoration(
      color: colorScheme.surfaceContainerHighest,
    ),

    // 分隔线样式（宽度随主题 borderStyle）
    horizontalRuleDecoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: colorScheme.outlineVariant.withAlpha(AppColors.alphaLower),
          width: AppBorders.sideOf(context).width,
        ),
      ),
    ),

    // 强调文本
    strong: TextStyle(
      fontWeight: AppTypography.weightSemiBold,
      color: colorScheme.onSurface,
    ),

    // 斜体文本
    em: const TextStyle(fontStyle: FontStyle.italic),

    // 删除线
    del: TextStyle(
      decoration: TextDecoration.lineThrough,
      color: colorScheme.onSurfaceVariant.withAlpha(AppColors.alphaMedium),
    ),
  );
}

/// README 准备状态控制器：同步快路径 / 异步准备 / epoch 过期保护。
class _ReadmePreparer {
  _ReadmePreparer({required this.onChanged});

  final VoidCallback onChanged;

  String? _raw;
  ReadmePreparedDocument? _prepared;
  bool _preparing = false;
  int _epoch = 0;
  bool _disposed = false;

  ReadmePreparedDocument? get prepared => _prepared;

  bool get hasReadme => _raw != null && _raw!.isNotEmpty;

  /// raw 变化才重新准备；raw 相同不因 rebuild/loading 变化清空或重跑。
  void update({required String? raw, required bool loading}) {
    if (raw != _raw) {
      _raw = raw;
      _epoch++;
      _prepared = null;
      _preparing = false;
    }
    // loading: true 不发起正文准备（已有缓存保留，待 loading 结束后展示）
    if (loading) return;
    if (raw == null || raw.isEmpty) return;
    if (_prepared != null || _preparing) return;
    _startPrepare(raw);
  }

  void _startPrepare(String raw) {
    ReadmePreparedDocument? sync;
    try {
      sync = ReadmePreparationCache.instance.prepareSyncIfSmall(raw);
    } catch (_) {
      sync = null;
    }
    if (sync != null) {
      _prepared = sync;
      _preparing = false;
      return;
    }

    _preparing = true;
    final epoch = ++_epoch;
    ReadmePreparationCache.instance
        .prepare(raw)
        .then((doc) {
          if (_disposed || epoch != _epoch) return;
          _prepared = doc;
          _preparing = false;
          onChanged();
        })
        .catchError((Object _) {
          if (_disposed || epoch != _epoch) return;
          // 预处理失败：回退原始文本（保底不空白）
          _prepared = ReadmePreparedDocument(converted: raw, chunks: [raw]);
          _preparing = false;
          onChanged();
        });
  }

  void dispose() {
    _disposed = true;
    _epoch++;
  }
}

/// MarkdownStyleSheet 按 ThemeData 实例缓存复用，避免 chunk 重复解析。
class _ReadmeStyleSheetCache {
  ThemeData? _theme;
  MarkdownStyleSheet? _styleSheet;

  MarkdownStyleSheet resolve(BuildContext context, ThemeData theme) {
    final cached = _styleSheet;
    if (cached != null && identical(_theme, theme)) return cached;
    final sheet = _buildReadmeStyleSheet(context, theme);
    _theme = theme;
    _styleSheet = sheet;
    return sheet;
  }
}

mixin _ReadmeSectionMixin<T extends StatefulWidget> on State<T> {
  IDetailInfo get readmeInfo;
  bool get readmeLoading;

  late final _ReadmePreparer _preparer = _ReadmePreparer(
    onChanged: _handlePreparedChanged,
  );
  final _ReadmeStyleSheetCache _styleSheetCache = _ReadmeStyleSheetCache();
  bool _selectable = false;

  void _handlePreparedChanged() {
    if (mounted) setState(() {});
  }

  String? get _readmeRaw {
    final fromExtra = readmeInfo.extra['readme'];
    if (fromExtra != null) return fromExtra.toString();
    return readmeInfo.readme;
  }

  ReadmePreparedDocument? get preparedDocument => _preparer.prepared;

  bool get hasReadme => _preparer.hasReadme;

  bool get readmeSelectable => _selectable;

  @override
  void initState() {
    super.initState();
    _preparer.update(raw: _readmeRaw, loading: readmeLoading);
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _preparer.update(raw: _readmeRaw, loading: readmeLoading);
  }

  @override
  void dispose() {
    _preparer.dispose();
    super.dispose();
  }

  void toggleReadmeSelectable() {
    setState(() => _selectable = !_selectable);
  }

  Future<void> copyFullReadme() async {
    final text = _preparer.prepared?.converted ?? '';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppDialogs.showSuccess('已复制全文');
  }

  MarkdownStyleSheet readmeStyleSheet(BuildContext context, ThemeData theme) {
    return _styleSheetCache.resolve(context, theme);
  }
}

Widget _buildReadmeLoadingCard() {
  return const SectionCard(
    title: '详细介绍',
    icon: TablerIcons.file_description,
    children: [
      SizedBox(
        height: 60,
        child: Center(child: AppLoading(size: AppLoadingSize.small)),
      ),
    ],
  );
}

Widget _buildReadmeHeader(BuildContext context, {Widget? trailing}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  return Row(
    children: [
      Icon(
        TablerIcons.file_description,
        size: AppTypography.iconMD,
        color: scheme.primary,
      ),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: Text(
          '详细介绍',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
      ),
      if (trailing != null) trailing,
    ],
  );
}

Widget _buildReadmeHeaderActions(
  BuildContext context, {
  required bool selectable,
  required VoidCallback onCopyFull,
  required VoidCallback onToggleSelectable,
}) {
  final scheme = Theme.of(context).colorScheme;

  Widget action({
    required String tooltip,
    required IconData icon,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: AppTypography.iconMD),
      color: color,
      padding: const EdgeInsets.all(AppSpacing.xs),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      visualDensity: VisualDensity.compact,
    );
  }

  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      action(
        tooltip: '复制全文',
        icon: TablerIcons.copy,
        color: scheme.onSurfaceVariant,
        onPressed: onCopyFull,
      ),
      action(
        tooltip: selectable ? '退出文本选择' : '选择文本',
        icon: TablerIcons.cursor_text,
        color: selectable ? scheme.primary : scheme.onSurfaceVariant,
        onPressed: onToggleSelectable,
      ),
    ],
  );
}

/// README/详情文本 Section（box 版本，兼容既有调用/测试）
class ReadmeSection extends StatefulWidget {
  final IDetailInfo info;
  final void Function(String)? onLinkTap;

  /// 是否加载中（分块加载未就绪时渲染轻量占位，完成态渲染真实内容）
  final bool loading;

  const ReadmeSection({
    super.key,
    required this.info,
    this.onLinkTap,
    this.loading = false,
  });

  @override
  State<ReadmeSection> createState() => _ReadmeSectionState();
}

class _ReadmeSectionState extends State<ReadmeSection>
    with _ReadmeSectionMixin<ReadmeSection> {
  @override
  IDetailInfo get readmeInfo => widget.info;

  @override
  bool get readmeLoading => widget.loading;

  @override
  Widget build(BuildContext context) {
    if (widget.loading) return _buildReadmeLoadingCard();

    final info = widget.info;
    final screenshots = info.screenshots ?? const <ScreenshotInfo>[];
    final prepared = preparedDocument;

    // 有正文但预处理未完成：轻量占位（与旧行为一致，截图暂不先行渲染）
    if (hasReadme && prepared == null) return _buildReadmeLoadingCard();

    final chunks = prepared?.chunks ?? const <String>[];
    if (chunks.isEmpty && screenshots.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final styleSheet = chunks.isNotEmpty
        ? readmeStyleSheet(context, theme)
        : null;

    return SectionCard(
      title: '详细介绍',
      icon: TablerIcons.file_description,
      trailing: hasReadme
          ? _buildReadmeHeaderActions(
              context,
              selectable: readmeSelectable,
              onCopyFull: copyFullReadme,
              onToggleSelectable: toggleReadmeSelectable,
            )
          : null,
      children: [
        // 截图横向滑动列表（点击全屏预览），统一收纳进详情区
        if (screenshots.isNotEmpty) ...[
          _ScreenshotGallery(screenshots: screenshots),
          const SizedBox(height: AppSpacing.md),
        ],
        if (chunks.isNotEmpty)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < chunks.length; i++)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : AppSpacing.xs),
                  child: ReadmeChunkView(
                    text: chunks[i],
                    styleSheet: styleSheet!,
                    selectable: readmeSelectable,
                    onLinkTap: widget.onLinkTap,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// README Sliver 版本：放入详情页 CustomScrollView.slivers 使用。
///
/// 卡片 header + SliverList 按 chunk 懒构建 + 卡片 footer 统一由
/// [DecoratedSliver] 包裹，视觉上与 [SectionCard] 保持一张连续卡片。
class ReadmeSliverSection extends StatefulWidget {
  const ReadmeSliverSection({
    super.key,
    required this.info,
    this.onLinkTap,
    this.loading = false,
  });

  final IDetailInfo info;
  final void Function(String)? onLinkTap;
  final bool loading;

  @override
  State<ReadmeSliverSection> createState() => _ReadmeSliverSectionState();
}

class _ReadmeSliverSectionState extends State<ReadmeSliverSection>
    with _ReadmeSectionMixin<ReadmeSliverSection> {
  @override
  IDetailInfo get readmeInfo => widget.info;

  @override
  bool get readmeLoading => widget.loading;

  @override
  Widget build(BuildContext context) {
    if (widget.loading) {
      return SliverToBoxAdapter(child: _buildReadmeLoadingCard());
    }

    final info = widget.info;
    final screenshots = info.screenshots ?? const <ScreenshotInfo>[];
    final prepared = preparedDocument;

    if (hasReadme && prepared == null) {
      return SliverToBoxAdapter(child: _buildReadmeLoadingCard());
    }

    final chunks = prepared?.chunks ?? const <String>[];
    if (chunks.isEmpty && screenshots.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final styleSheet = chunks.isNotEmpty
        ? readmeStyleSheet(context, theme)
        : null;

    return SliverPadding(
      // 底部外边距与 SectionCard 的 margin 语义一致；左右 padding 由外部提供
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      sliver: DecoratedSliver(
        decoration: BoxDecoration(
          color: scheme.surface,
          border: AppBorders.all(context, color: scheme.outlineVariant),
          borderRadius: AppRadius.allLG,
        ),
        sliver: SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.md,
                ),
                child: _buildReadmeHeader(
                  context,
                  trailing: hasReadme
                      ? _buildReadmeHeaderActions(
                          context,
                          selectable: readmeSelectable,
                          onCopyFull: copyFullReadme,
                          onToggleSelectable: toggleReadmeSelectable,
                        )
                      : null,
                ),
              ),
            ),
            if (screenshots.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    0,
                    AppSpacing.lg,
                    AppSpacing.md,
                  ),
                  child: _ScreenshotGallery(screenshots: screenshots),
                ),
              ),
            if (chunks.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                sliver: SliverList.builder(
                  itemCount: chunks.length,
                  itemBuilder: (context, index) {
                    final chunk = ReadmeChunkView(
                      text: chunks[index],
                      styleSheet: styleSheet!,
                      selectable: readmeSelectable,
                      onLinkTap: widget.onLinkTap,
                    );
                    if (index == 0) return chunk;
                    return Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.xs),
                      child: chunk,
                    );
                  },
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
          ],
        ),
      ),
    );
  }
}
