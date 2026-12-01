import 'package:flutter/foundation.dart';
// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/web_site_color.dart';

/// 标签页切换器里的一张卡片。
class BrowserTabCardData {
  const BrowserTabCardData({
    required this.index,
    required this.title,
    required this.url,
    required this.active,
    required this.suspended,
    this.thumbnail,
    this.siteColor,
  });

  final int index;
  final String title;
  final String url;
  final bool active;

  /// 超出保活上限后按钮被释放，切回时会重新加载。
  final bool suspended;

  final Uint8List? thumbnail;

  /// 这个标签页取到的站点主色；卡片标题条会用它上色。
  final Color? siteColor;
}

/// Chrome 风格的标签页切换器（底部弹层，2 列卡片）。
Future<void> showBrowserTabsSheet(
  BuildContext context, {
  required ValueListenable<List<BrowserTabCardData>> cards,
  required ValueChanged<int> onSelect,
  required ValueChanged<int> onClose,
  required VoidCallback onNewTab,
  required VoidCallback onCloseAll,
  required VoidCallback onUndo,
}) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (_) => _TabsSheet(
      cards: cards,
      onSelect: onSelect,
      onClose: onClose,
      onNewTab: onNewTab,
      onCloseAll: onCloseAll,
      onUndo: onUndo,
    ),
  );
}

class _TabsSheet extends StatefulWidget {
  const _TabsSheet({
    required this.cards,
    required this.onSelect,
    required this.onClose,
    required this.onNewTab,
    required this.onCloseAll,
    required this.onUndo,
  });

  final ValueListenable<List<BrowserTabCardData>> cards;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onClose;
  final VoidCallback onNewTab;
  final VoidCallback onCloseAll;
  final VoidCallback onUndo;

  @override
  State<_TabsSheet> createState() => _TabsSheetState();
}

class _TabsSheetState extends State<_TabsSheet> {
  /// 首帧先放占位，下一帧立刻换成缩略图（不再人为等 220ms）。
  /// 缩略图已由浏览器页在后台预热进 ImageCache，这里解码开销很小。
  bool _showThumbnails = false;
  final TextEditingController _search = TextEditingController();
  String _query = '';
  bool _closedOne = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _showThumbnails = true);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _closeAll() {
    Navigator.of(context).pop();
    widget.onCloseAll();
  }

  void _close(int index) {
    widget.onClose(index);
    setState(() => _closedOne = true);
  }

  Widget _buildCard(BuildContext sheetContext, BrowserTabCardData data) {
    return AspectRatio(
      aspectRatio: 0.76,
      child: _TabCard(
        data: data,
        showThumbnail: _showThumbnails,
        onSelect: () {
          Navigator.of(sheetContext).pop();
          widget.onSelect(data.index);
        },
        onClose: () => _close(data.index),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '标签页',
      // 卡片网格左右留边，和列表类弹层保持一致。
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      icon: const Icon(TablerIcons.layout_grid),
      actions: [
        if (_closedOne)
          TextButton(
            onPressed: () {
              widget.onUndo();
              setState(() => _closedOne = false);
            },
            child: const Text('撤销关闭'),
          ),
        TextButton(
          onPressed: _closeAll,
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
          child: const Text('关闭全部'),
        ),
        TextButton.icon(
          onPressed: () {
            Navigator.of(context).pop();
            widget.onNewTab();
          },
          icon: const Icon(TablerIcons.plus, size: 20),
          label: const Text('新建'),
        ),
      ],
      content: ValueListenableBuilder<List<BrowserTabCardData>>(
        valueListenable: widget.cards,
        builder: (context, items, _) {
          if (items.isEmpty) {
            return const SizedBox(
              height: 120,
              child: Center(child: Text('没有标签页')),
            );
          }
          final query = _query.trim().toLowerCase();
          final visible = query.isEmpty
              ? items
              : [
                  for (final item in items)
                    if ('${item.title} ${item.url}'
                        .toLowerCase()
                        .contains(query))
                      item,
                ];
          return Column(
            children: [
              if (items.length > 3)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: TextField(
                    controller: _search,
                    onChanged: (value) => setState(() => _query = value),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '搜索标签页',
                      prefixIcon: Icon(TablerIcons.search, size: 18),
                      border: InputBorder.none,
                    ),
                  ),
                ),
              if (visible.isEmpty)
                const SizedBox(
                  height: 120,
                  child: Center(child: Text('没有匹配的标签页')),
                ),
              // 不用 GridView(shrinkWrap) + SingleChildScrollView 的嵌套滚动：
              // 两层 viewport 会让首帧布局明显变慢。这里直接两列 Row + AspectRatio。
              for (var row = 0; row < visible.length; row += 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildCard(context, visible[row])),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: row + 1 < visible.length
                            ? _buildCard(context, visible[row + 1])
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TabCard extends StatelessWidget {
  const _TabCard({
    required this.data,
    required this.showThumbnail,
    required this.onSelect,
    required this.onClose,
  });

  final BrowserTabCardData data;
  final bool showThumbnail;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final host = Uri.tryParse(data.url)?.host ?? '';
    final title = data.title.trim().isEmpty
        ? (host.isEmpty ? '新标签页' : host)
        : data.title.trim();
    // 标签卡标题条用这个页面取到的站点色，和底栏/状态栏是同一个颜色。
    final tint = data.siteColor == null ? null : siteBarColor(data.siteColor!);
    final onTint = tint == null ? null : siteBarForeground(tint);
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: data.active ? scheme.primary : scheme.outlineVariant,
          width: data.active ? 1.6 : 1,
        ),
      ),
      // 不用 Material(clipBehavior: antiAlias)：每张卡片会多一个 saveLayer，
      // 叠在 platform view 上时 draw 阶段会明显变慢。
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onSelect,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                decoration: tint == null
                    ? null
                    : BoxDecoration(
                        color: tint,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(13),
                        ),
                      ),
                padding: const EdgeInsets.fromLTRB(8, 4, 0, 4),
                child: Row(
                  children: [
                    _Favicon(
                      host: host,
                      size: 18,
                      foreground: onTint,
                      background: onTint?.withValues(alpha: 0.16),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelMedium?.copyWith(color: onTint),
                      ),
                    ),
                    SizedBox(
                      width: 30,
                      height: 30,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        tooltip: '关闭标签页',
                        color: onTint,
                        onPressed: onClose,
                        icon: const Icon(TablerIcons.x),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: !showThumbnail || data.thumbnail == null
                    ? ColoredBox(
                        color: scheme.surfaceContainerHighest,
                        child: Center(
                          child: _Favicon(host: host, size: 30),
                        ),
                      )
                    : ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(14),
                        ),
                        child: Image.memory(
                          data.thumbnail!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          filterQuality: FilterQuality.low,
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
                child: Text(
                  data.suspended
                      ? '已释放 · 点按重新加载'
                      : (host.isEmpty ? '新标签页' : host),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Favicon extends StatelessWidget {
  const _Favicon({
    required this.host,
    this.size = 20,
    this.foreground,
    this.background,
  });

  final String host;
  final double size;

  /// 有站点色时用派生前景/背景，避免彩色标题条上还挂一个主题色徽标。
  final Color? foreground;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final letter = host.isEmpty
        ? '新'
        : host.replaceFirst('www.', '').substring(0, 1).toUpperCase();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background ?? scheme.primaryContainer,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Text(
        letter,
        style: TextStyle(
          fontSize: size * 0.55,
          fontWeight: FontWeight.w600,
          color: foreground ?? scheme.onPrimaryContainer,
        ),
      ),
    );
  }
}
