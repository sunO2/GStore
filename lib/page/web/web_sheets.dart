// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/webview/web_browser_store.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:gstore/core/webview/web_view_settings.dart';

/// 内置浏览器「工具」菜单里的功能。
enum WebMoreAction {
  bookmarks,
  history,
  downloads,
  findInPage,
  nightMode,
  desktopMode,
  viewSource,
  pageInfo,
  resources,
  bookmarkPage,
  reader,
  qrCode,
  print,
  savePage,
  clearSiteData,
  aiSummary,
  pageScripts,
  settings,
  goBack,
  goForward,
  share,
  reload,
}

/// 选择默认搜索引擎（地址栏地球按钮 / 浏览器设置页共用）。
Future<WebSearchEngine?> showSearchEngineSheet(
  BuildContext context, {
  required WebSearchEngine current,
}) {
  return AppSheet.show<WebSearchEngine>(
    context: context,
    title: '默认搜索引擎',
    icon: const Icon(TablerIcons.search),
    content: Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          for (final engine in WebSearchEngine.values)
            Builder(
              builder: (context) {
                final selected = engine == current;
                final scheme = Theme.of(context).colorScheme;
                return Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Semantics(
                    selected: selected,
                    child: AppSelectionStyle.wrapRow(
                      context: context,
                      selected: selected,
                      child: Material(
                        type: MaterialType.transparency,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          selected: selected,
                          selectedColor: scheme.primary,
                          title: Text(
                            kSearchEngineLabels[engine] ?? engine.name,
                            style: TextStyle(
                              color: selected
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                          ),
                          subtitle: engine == WebSearchEngine.custom
                              ? Text(
                                  '在浏览器设置中填写搜索地址模板',
                                  style: TextStyle(
                                    color: selected
                                        ? scheme.primary
                                        : scheme.onSurfaceVariant,
                                  ),
                                )
                              : null,
                          onTap: () => Navigator.of(context).pop(engine),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    ),
  );
}

/// 地址栏检索源文案（设置页与弹层共用）。
String webSearchSourceLabel(WebSearchSource source) {
  switch (source) {
    case WebSearchSource.searchHistory:
      return '搜索记录';
    case WebSearchSource.history:
      return '浏览历史';
    case WebSearchSource.bookmarks:
      return '书签';
    case WebSearchSource.topSites:
      return '常用站点';
  }
}

/// 勾选地址栏输入时参与本地检索的数据源（切换即刻生效）。
Future<void> showSearchSourcesSheet(
  BuildContext context, {
  required Set<WebSearchSource> sources,
  required ValueChanged<Set<WebSearchSource>> onChanged,
  int searchHistoryCount = 0,
  Future<void> Function()? onClearSearchHistory,
}) {
  return AppSheet.show<void>(
    context: context,
    title: '地址栏可检索',
    subtitle: '输入时在下面这些本地数据里找匹配项',
    icon: const Icon(TablerIcons.list_search),
    content: _SearchSourcesSheet(
      sources: sources,
      onChanged: onChanged,
      searchHistoryCount: searchHistoryCount,
      onClearSearchHistory: onClearSearchHistory,
    ),
  );
}

class _SearchSourcesSheet extends StatefulWidget {
  const _SearchSourcesSheet({
    required this.sources,
    required this.onChanged,
    this.searchHistoryCount = 0,
    this.onClearSearchHistory,
  });

  final Set<WebSearchSource> sources;
  final ValueChanged<Set<WebSearchSource>> onChanged;
  final int searchHistoryCount;
  final Future<void> Function()? onClearSearchHistory;

  @override
  State<_SearchSourcesSheet> createState() => _SearchSourcesSheetState();
}

class _SearchSourcesSheetState extends State<_SearchSourcesSheet> {
  late final Set<WebSearchSource> _selected = {...widget.sources};
  late int _historyCount = widget.searchHistoryCount;

  void _toggle(WebSearchSource source, bool value) {
    setState(() {
      if (value) {
        _selected.add(source);
      } else {
        _selected.remove(source);
      }
    });
    widget.onChanged({..._selected});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          for (final source in WebSearchSource.values)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(webSearchSourceLabel(source)),
              value: _selected.contains(source),
              onChanged: (value) => _toggle(source, value),
            ),
          if (widget.onClearSearchHistory != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('清空搜索记录'),
              subtitle: Text(
                _historyCount == 0 ? '暂无搜索记录' : '$_historyCount 条',
              ),
              trailing: const Icon(TablerIcons.trash, size: 18),
              onTap: _historyCount == 0
                  ? null
                  : () async {
                      await widget.onClearSearchHistory!();
                      if (!mounted) return;
                      setState(() => _historyCount = 0);
                    },
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _selected.isEmpty
                  ? TablerIcons.alert_triangle
                  : TablerIcons.info_circle,
              size: 18,
              color: _selected.isEmpty ? scheme.error : scheme.onSurfaceVariant,
            ),
            title: Text(
              _selected.isEmpty ? '全部关闭：地址栏不再检索本地数据' : '按前缀匹配的条目排在前面',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: _selected.isEmpty
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 同一组内条目之间的细缝（相当于透明分割线）。
const double _segmentGap = 2;

/// 分段圆角：首尾外侧大圆角，内侧和中间是小圆角。
BorderRadius _segmentRadius(int index, int count) {
  if (count <= 1) return AppRadius.allLG;
  const big = Radius.circular(AppRadius.lg);
  const small = Radius.circular(AppRadius.xs);
  if (index == 0) {
    return const BorderRadius.vertical(top: big, bottom: small);
  }
  if (index == count - 1) {
    return const BorderRadius.vertical(top: small, bottom: big);
  }
  return AppRadius.allXS;
}

/// 底部「更多」面板：Firefox 风格的分组卡片 + 固定底部操作栏。
///
/// 布局：
/// ```
/// ┌───────────────────────────────┐
/// │ ⭐ 收藏本页                   │  主操作组
/// │ 🔍 页内查找                   │
/// │ 🖥 电脑模式          [未启用] │
/// │ 🌙 夜间模式          [未启用] │
/// │ 🧩 本页脚本            2 ›    │
/// └───────────────────────────────┘
/// ┌──────┬──────┬──────┬──────┐
/// │ 历史 │ 书签 │ 下载 │ 设置 │  快捷分段栏
/// └──────┴──────┴──────┴──────┘
/// ┌───────────────────────────────┐
/// │ ⋯ 更多                    ⌄   │  展开其余工具
/// └───────────────────────────────┘
///  ← 后退   前进   分享   刷新 →   固定在底部
/// ```
Future<WebMoreAction?> showWebMoreSheet(
  BuildContext context, {
  required bool hasUrl,
  required bool nightMode,
  bool desktopMode = false,
  bool bookmarked = false,
  int pageScriptCount = 0,
  bool canGoBack = false,
  bool canGoForward = false,
  int textZoom = 100,
  ValueChanged<int>? onTextZoomChanged,
}) {
  return AppSheet.showCustom<WebMoreAction>(
    context: context,
    builder: (sheetContext) => AppSheetScaffold(
      // 无标题；滚动区由面板自己管理，底部操作栏固定不滚。
      scrollable: false,
      // 全宽复杂面板自带左右 padding、卡片底色与圆角遮罩，不套骨架内容卡片。
      contentCard: false,
      contentPadding: EdgeInsets.zero,
      content: _WebMorePanel(
        hasUrl: hasUrl,
        nightMode: nightMode,
        desktopMode: desktopMode,
        bookmarked: bookmarked,
        pageScriptCount: pageScriptCount,
        canGoBack: canGoBack,
        canGoForward: canGoForward,
        textZoom: textZoom,
        onTextZoomChanged: onTextZoomChanged,
        onAction: (action) => Navigator.of(sheetContext).pop(action),
      ),
    ),
  );
}

/// 「更多」里默认折叠的次要工具（AI 相关的排在最前）。
const _aiTools = <({WebMoreAction action, IconData icon, String label})>[
  (action: WebMoreAction.aiSummary, icon: TablerIcons.sparkles, label: 'AI 问答'),
];

/// 「更多」里字体大小之后的工具。
const _overflowTools = <({WebMoreAction action, IconData icon, String label})>[
  (action: WebMoreAction.reader, icon: TablerIcons.book_2, label: '阅读模式'),
  (
    action: WebMoreAction.resources,
    icon: TablerIcons.photo_search,
    label: '资源嗅探',
  ),
  (action: WebMoreAction.viewSource, icon: TablerIcons.code, label: '查看源码'),
  (
    action: WebMoreAction.pageInfo,
    icon: TablerIcons.info_circle,
    label: '页面信息',
  ),
  (action: WebMoreAction.qrCode, icon: TablerIcons.qrcode, label: '二维码'),
  (action: WebMoreAction.print, icon: TablerIcons.printer, label: '打印'),
  (
    action: WebMoreAction.savePage,
    icon: TablerIcons.device_floppy,
    label: '保存网页',
  ),
  (action: WebMoreAction.clearSiteData, icon: TablerIcons.trash, label: '清除本站'),
];

class _WebMorePanel extends StatefulWidget {
  const _WebMorePanel({
    required this.hasUrl,
    required this.nightMode,
    required this.desktopMode,
    required this.bookmarked,
    required this.pageScriptCount,
    required this.canGoBack,
    required this.canGoForward,
    required this.textZoom,
    required this.onTextZoomChanged,
    required this.onAction,
  });

  final bool hasUrl;
  final bool nightMode;
  final bool desktopMode;
  final bool bookmarked;
  final int pageScriptCount;
  final bool canGoBack;
  final bool canGoForward;
  final int textZoom;
  final ValueChanged<int>? onTextZoomChanged;
  final ValueChanged<WebMoreAction> onAction;

  @override
  State<_WebMorePanel> createState() => _WebMorePanelState();
}

class _WebMorePanelState extends State<_WebMorePanel> {
  static const int _textZoomMin = 70;
  static const int _textZoomMax = 200;
  static const int _textZoomStep = 10;

  bool _toolsExpanded = false;

  /// 字体大小用内联步进器调节：先改 UI，停手 240ms 再下发到 WebView，
  /// 避免连点时每一下都触发一次页面重建 + 平台 setSettings。
  late int _textZoom = widget.textZoom.clamp(_textZoomMin, _textZoomMax);
  Timer? _textZoomTimer;

  @override
  void dispose() {
    _textZoomTimer?.cancel();
    super.dispose();
  }

  void _setTextZoom(int value) {
    final next = value.clamp(_textZoomMin, _textZoomMax);
    if (next == _textZoom) return;
    setState(() => _textZoom = next);
    final callback = widget.onTextZoomChanged;
    if (callback == null) return;
    _textZoomTimer?.cancel();
    _textZoomTimer = Timer(const Duration(milliseconds: 240), () {
      callback(_textZoom);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canUsePage = widget.hasUrl;

    // 「更多」组的条目：收起行 + 展开后的次要工具。
    final moreRows = <Widget>[
      _MoreRow(
        icon: TablerIcons.dots,
        label: _toolsExpanded ? '收起' : '更多',
        trailing: AnimatedRotation(
          turns: _toolsExpanded ? 0.5 : 0,
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          child: Icon(
            TablerIcons.chevron_down,
            size: AppTypography.iconMD,
            color: scheme.onSurfaceVariant,
          ),
        ),
        onTap: () => setState(() => _toolsExpanded = !_toolsExpanded),
      ),
      if (_toolsExpanded) ...[
        for (final tool in _aiTools)
          _MoreRow(
            icon: tool.icon,
            label: tool.label,
            enabled: canUsePage,
            onTap: () => widget.onAction(tool.action),
          ),
        // 字体大小不做跳转：直接在行右侧加减，比例实时显示。
        _MoreRow(
          icon: TablerIcons.typography,
          label: '字体大小',
          enabled: canUsePage,
          tappable: false,
          onTap: () {},
          trailing: _FontSizeStepper(
            value: _textZoom,
            min: _textZoomMin,
            max: _textZoomMax,
            step: _textZoomStep,
            enabled: canUsePage,
            onChanged: _setTextZoom,
          ),
        ),
        for (final tool in _overflowTools)
          _MoreRow(
            icon: tool.icon,
            label: tool.label,
            enabled: canUsePage,
            onTap: () => widget.onAction(tool.action),
          ),
      ],
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          // 左右留白放在裁切外层：裁切区正好和条目左右边缘对齐，
          // 滚动时被上下边缘切开的行才会呈现和卡片一致的大圆角。
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Stack(
              children: [
                // 滚动视图作为非定位子节点，Stack 高度跟随内容收缩。
                // 关掉 overscroll 光晕：在浅色弹层上快速甩动到底部时，
                // 光晕一明一暗看起来像「上下闪烁」。
                ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context)
                      .copyWith(overscroll: false),
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    padding: const EdgeInsets.only(
                      top: AppSpacing.xs,
                      bottom: AppSpacing.md,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MoreGroup(
                          children: [
                            _MoreRow(
                              icon: widget.bookmarked
                                  ? TablerIcons.star_filled
                                  : TablerIcons.star,
                              label: widget.bookmarked ? '取消收藏' : '收藏本页',
                              accent: widget.bookmarked,
                              enabled: canUsePage,
                              onTap: () =>
                                  widget.onAction(WebMoreAction.bookmarkPage),
                            ),
                            _MoreRow(
                              icon: TablerIcons.zoom_in,
                              label: '页内查找',
                              enabled: canUsePage,
                              onTap: () =>
                                  widget.onAction(WebMoreAction.findInPage),
                            ),
                            _MoreRow(
                              icon: TablerIcons.device_desktop,
                              label: '电脑模式',
                              enabled: canUsePage,
                              trailing: _StatusPill(
                                on: widget.desktopMode,
                                onText: '已启用',
                                offText: '未启用',
                              ),
                              onTap: () =>
                                  widget.onAction(WebMoreAction.desktopMode),
                            ),
                            _MoreRow(
                              icon: TablerIcons.moon,
                              label: '夜间模式',
                              enabled: canUsePage,
                              trailing: _StatusPill(
                                on: widget.nightMode,
                                onText: '已启用',
                                offText: '未启用',
                              ),
                              onTap: () =>
                                  widget.onAction(WebMoreAction.nightMode),
                            ),
                            _MoreRow(
                              icon: TablerIcons.puzzle,
                              label: '本页脚本',
                              enabled: widget.pageScriptCount > 0,
                              trailing: widget.pageScriptCount > 0
                                  ? _CountBadge(count: widget.pageScriptCount)
                                  : null,
                              onTap: () =>
                                  widget.onAction(WebMoreAction.pageScripts),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        // 一条「分段」快捷栏：只有两端是大圆角，中间是很小的圆角，
                        // 段与段之间留一条细缝当分割线。
                        Row(
                          children: [
                            _QuickTile(
                              icon: TablerIcons.history,
                              label: '历史',
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(AppRadius.lg),
                                right: Radius.circular(AppRadius.xs),
                              ),
                              onTap: () =>
                                  widget.onAction(WebMoreAction.history),
                            ),
                            const SizedBox(width: _segmentGap),
                            _QuickTile(
                              icon: TablerIcons.bookmarks,
                              label: '书签',
                              borderRadius: AppRadius.allXS,
                              onTap: () =>
                                  widget.onAction(WebMoreAction.bookmarks),
                            ),
                            const SizedBox(width: _segmentGap),
                            _QuickTile(
                              icon: TablerIcons.download,
                              label: '下载',
                              borderRadius: AppRadius.allXS,
                              onTap: () =>
                                  widget.onAction(WebMoreAction.downloads),
                            ),
                            const SizedBox(width: _segmentGap),
                            _QuickTile(
                              icon: TablerIcons.settings,
                              label: '设置',
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(AppRadius.xs),
                                right: Radius.circular(AppRadius.lg),
                              ),
                              onTap: () =>
                                  widget.onAction(WebMoreAction.settings),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        AnimatedSize(
                          duration: AppMotion.fast,
                          curve: AppMotion.standard,
                          alignment: Alignment.topCenter,
                          child: _MoreGroup(children: moreRows),
                        ),
                      ],
                    ),
                  ),
                ),
                // 圆角裁切用「四角遮罩」实现：只画 4 个角，
                // 比 ClipRRect 少一层离屏裁切，拖动/滚动的光栅开销更小。
                Positioned.fill(
                  child: _RoundedCornerMask(
                    color: scheme.sheetSurface,
                    radius: AppRadius.lg,
                  ),
                ),
              ],
            ),
          ),
        ),
        _MoreBottomBar(
          canGoBack: widget.canGoBack,
          canGoForward: widget.canGoForward,
          hasUrl: canUsePage,
          onAction: widget.onAction,
        ),
      ],
    );
  }
}

/// 一组条目：每条自己有底色和圆角，条目之间用细缝分开（相当于透明分割线）。
class _MoreGroup extends StatelessWidget {
  const _MoreGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = children.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(height: _segmentGap),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: scheme.surfaceRaised,
              borderRadius: _segmentRadius(i, count),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: children[i],
            ),
          ),
        ],
      ],
    );
  }
}

/// 组里的一行：左图标 + 标签 + 可选右侧状态。
class _MoreRow extends StatelessWidget {
  const _MoreRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
    this.enabled = true,
    this.accent = false,
    this.tappable = true,
  });

  static const double height = 56;

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool enabled;

  /// 高亮态（已收藏 / 已启用）：图标和文字用主色。
  final bool accent;

  /// 行本身是否可点（右侧带内联控件时传 false，避免误触）。
  final bool tappable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final iconColor = !enabled
        ? scheme.textDisabled
        : accent
        ? scheme.primary
        : scheme.onSurfaceVariant;
    final labelColor = !enabled
        ? scheme.textDisabled
        : accent
        ? scheme.primary
        : scheme.onSurface;
    return InkWell(
      onTap: enabled && tappable ? onTap : null,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: [
              Icon(icon, size: AppTypography.iconXL, color: iconColor),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(color: labelColor),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: AppSpacing.sm),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 状态药丸（未启用 / 已启用）。
class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.on,
    required this.onText,
    required this.offText,
  });

  final bool on;
  final String onText;
  final String offText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        // 关闭态用比卡片更亮的底色（Firefox 的药丸比卡片亮一档）。
        color: on ? scheme.primaryContainer : scheme.surface,
        borderRadius: AppRadius.allCircle,
      ),
      child: Text(
        on ? onText : offText,
        style: theme.textTheme.labelMedium?.copyWith(
          color: on ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 数量 + 右箭头（对应 Firefox 的「1 ⌄」）。
class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$count',
          style: theme.textTheme.labelLarge?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 2),
        Icon(
          TablerIcons.chevron_right,
          size: AppTypography.iconMD,
          color: scheme.onSurfaceVariant,
        ),
      ],
    );
  }
}

/// 快捷磁贴：图标在上、文字在下。
class _QuickTile extends StatelessWidget {
  const _QuickTile({
    required this.icon,
    required this.label,
    required this.borderRadius,
    required this.onTap,
  });

  static const double height = 62;

  final IconData icon;
  final String label;
  final BorderRadius borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Expanded(
      child: Container(
        height: height,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: scheme.surfaceRaised,
          borderRadius: borderRadius,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: AppTypography.iconXL,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 内联的字体大小调节：− 比例 +。
class _FontSizeStepper extends StatelessWidget {
  const _FontSizeStepper({
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.enabled,
    required this.onChanged,
  });

  final int value;
  final int min;
  final int max;
  final int step;
  final bool enabled;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _FontStepButton(
          icon: TablerIcons.minus,
          tooltip: '减小字体',
          onTap: enabled && value > min ? () => onChanged(value - step) : null,
        ),
        SizedBox(
          width: 52,
          child: Text(
            '$value%',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelLarge?.copyWith(
              color: enabled ? scheme.onSurface : scheme.textDisabled,
              fontWeight: AppTypography.weightSemiBold,
            ),
          ),
        ),
        _FontStepButton(
          icon: TablerIcons.plus,
          tooltip: '增大字体',
          onTap: enabled && value < max ? () => onChanged(value + step) : null,
        ),
      ],
    );
  }
}

class _FontStepButton extends StatelessWidget {
  const _FontStepButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(
        backgroundColor: scheme.surface,
        disabledBackgroundColor: scheme.surface.withValues(alpha: 0.5),
        foregroundColor: scheme.onSurfaceVariant,
        minimumSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, size: AppTypography.iconMD),
    );
  }
}

/// 固定在弹层底部的浏览器操作：后退 / 前进 / 分享 / 刷新。
class _MoreBottomBar extends StatelessWidget {
  const _MoreBottomBar({
    required this.canGoBack,
    required this.canGoForward,
    required this.hasUrl,
    required this.onAction,
  });

  static const double height = 56;

  final bool canGoBack;
  final bool canGoForward;
  final bool hasUrl;
  final ValueChanged<WebMoreAction> onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        0,
      ),
      child: Row(
        children: [
          _MoreBottomButton(
            icon: TablerIcons.arrow_left,
            label: '后退',
            enabled: canGoBack,
            onTap: () => onAction(WebMoreAction.goBack),
          ),
          _MoreBottomButton(
            icon: TablerIcons.arrow_right,
            label: '前进',
            enabled: canGoForward,
            onTap: () => onAction(WebMoreAction.goForward),
          ),
          _MoreBottomButton(
            icon: TablerIcons.share,
            label: '分享',
            enabled: hasUrl,
            onTap: () => onAction(WebMoreAction.share),
          ),
          _MoreBottomButton(
            icon: TablerIcons.refresh,
            label: '刷新',
            enabled: hasUrl,
            onTap: () => onAction(WebMoreAction.reload),
          ),
        ],
      ),
    );
  }
}

class _MoreBottomButton extends StatelessWidget {
  const _MoreBottomButton({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = enabled ? scheme.onSurfaceVariant : scheme.textDisabled;
    return Expanded(
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: AppRadius.allMD,
        child: SizedBox(
          height: _MoreBottomBar.height,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: AppTypography.iconXL, color: color),
              const SizedBox(height: AppSpacing.xs),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 历史记录 / 书签列表；点条目返回该条，关闭返回 null。
Future<WebPageEntry?> showWebEntriesSheet(
  BuildContext context, {
  required bool bookmarks,
}) {
  return AppSheet.show<WebPageEntry>(
    context: context,
    title: bookmarks ? '书签' : '历史记录',
    icon: Icon(bookmarks ? TablerIcons.bookmarks : TablerIcons.history),
    scrollable: false,
    content: _WebEntryList(bookmarks: bookmarks),
  );
}

class _WebEntryList extends StatefulWidget {
  const _WebEntryList({required this.bookmarks});

  final bool bookmarks;

  @override
  State<_WebEntryList> createState() => _WebEntryListState();
}

class _WebEntryListState extends State<_WebEntryList> {
  static const int _maxShown = 60;

  late List<WebPageEntry> _entries = widget.bookmarks
      ? WebBrowserStore.instance.bookmarks
      : WebBrowserStore.instance.history;

  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _remove(WebPageEntry entry) async {
    final store = WebBrowserStore.instance;
    if (widget.bookmarks) {
      await store.removeBookmark(entry.url);
    } else {
      await store.removeHistory(entry.url);
    }
    if (!mounted) return;
    setState(
      () => _entries = widget.bookmarks ? store.bookmarks : store.history,
    );
  }

  Future<void> _clear() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清空历史记录',
      message: '确定清空全部浏览历史吗？书签不受影响。',
      confirmText: '清空',
      isDangerous: true,
    );
    if (ok != true) return;
    await WebBrowserStore.instance.clearHistory();
    if (!mounted) return;
    setState(() => _entries = WebBrowserStore.instance.history);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (_entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: Column(
          children: [
            Icon(
              widget.bookmarks
                  ? TablerIcons.bookmarks_off
                  : TablerIcons.history_off,
              size: 36,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              widget.bookmarks ? '还没有收藏的页面' : '还没有浏览记录',
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? _entries
        : [
            for (final entry in _entries)
              if ('${entry.title} ${entry.url}'.toLowerCase().contains(query))
                entry,
          ];
    final shown = filtered.take(_maxShown).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_entries.length > 6)
          TextField(
            controller: _search,
            onChanged: (value) => setState(() => _query = value),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '搜索标题或网址',
              prefixIcon: Icon(TablerIcons.search, size: 18),
              border: InputBorder.none,
            ),
          ),
        if (!widget.bookmarks)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _clear,
              icon: const Icon(TablerIcons.trash, size: 16),
              label: const Text('清空'),
            ),
          ),
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Text(
              '没有匹配的记录',
              textAlign: TextAlign.center,
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        for (final entry in shown)
          _WebEntryRow(
            entry: entry,
            onOpen: () => Navigator.of(context).pop(entry),
            onDelete: () => _remove(entry),
          ),
        if (filtered.length > _maxShown)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              '仅显示最近 $_maxShown 条',
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ),
      ],
    );
  }
}

class _WebEntryRow extends StatelessWidget {
  const _WebEntryRow({
    required this.entry,
    required this.onOpen,
    required this.onDelete,
  });

  final WebPageEntry entry;
  final VoidCallback onOpen;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onOpen,
      borderRadius: AppRadius.allSM,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Icon(TablerIcons.world, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _subtitle(entry),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '删除',
              icon: Icon(
                TablerIcons.x,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }

  String _subtitle(WebPageEntry entry) {
    final time = DateTime.fromMillisecondsSinceEpoch(entry.time);
    final now = DateTime.now();
    final sameDay =
        time.year == now.year && time.month == now.month && time.day == now.day;
    final stamp = sameDay
        ? '${time.hour.toString().padLeft(2, '0')}:'
              '${time.minute.toString().padLeft(2, '0')}'
        : '${time.month}/${time.day} '
              '${time.hour.toString().padLeft(2, '0')}:'
              '${time.minute.toString().padLeft(2, '0')}';
    return '${entry.host} · $stamp';
  }
}

/// 网站要求 HTTP 身份验证（Basic/Digest）时的账号密码输入框。
Future<({String username, String password})?> showWebHttpAuthSheet(
  BuildContext context, {
  required String host,
  String? realm,
}) {
  return AppSheet.showCustom<({String username, String password})>(
    context: context,
    builder: (_) => _HttpAuthSheet(host: host, realm: realm),
  );
}

class _HttpAuthSheet extends StatefulWidget {
  const _HttpAuthSheet({required this.host, this.realm});

  final String host;
  final String? realm;

  @override
  State<_HttpAuthSheet> createState() => _HttpAuthSheetState();
}

class _HttpAuthSheetState extends State<_HttpAuthSheet> {
  final TextEditingController _username = TextEditingController();
  final TextEditingController _password = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final username = _username.text.trim();
    if (username.isEmpty) return;
    Navigator.of(context).pop((username: username, password: _password.text));
  }

  @override
  Widget build(BuildContext context) {
    final realm = widget.realm?.trim() ?? '';
    return AppSheetScaffold(
      title: '需要登录',
      subtitle: realm.isEmpty ? widget.host : '${widget.host} · $realm',
      icon: const Icon(TablerIcons.lock),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('登录')),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _username,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '用户名',
              prefixIcon: Icon(TablerIcons.user, size: 18),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _password,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(TablerIcons.key, size: 18),
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                icon: Icon(
                  _obscure ? TablerIcons.eye : TablerIcons.eye_off,
                  size: 18,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 下载位置选择结果。
class WebDownloadChoice {
  const WebDownloadChoice({required this.location, required this.remember});

  final WebDownloadLocation location;

  /// 勾选后写入默认位置，并且以后不再询问。
  final bool remember;
}

/// 浏览器下载前的保存位置弹层。
Future<WebDownloadChoice?> showWebDownloadSheet(
  BuildContext context, {
  required String fileName,
  required String host,
  required int? size,
  required WebDownloadLocation initial,
}) {
  return AppSheet.showCustom<WebDownloadChoice>(
    context: context,
    builder: (_) => _DownloadSheet(
      fileName: fileName,
      host: host,
      size: size,
      initial: initial,
    ),
  );
}

class _DownloadSheet extends StatefulWidget {
  const _DownloadSheet({
    required this.fileName,
    required this.host,
    required this.size,
    required this.initial,
  });

  final String fileName;
  final String host;
  final int? size;
  final WebDownloadLocation initial;

  @override
  State<_DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<_DownloadSheet> {
  late WebDownloadLocation _location = widget.initial;
  bool _remember = false;
  bool _picking = false;

  Future<void> _pickFolder() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await SafWorkspaceFs.pickDirectory();
      if (picked == null || !mounted) return;
      setState(() {
        _location = _location.copyWith(
          target: WebDownloadTarget.safDirectory,
          treeUri: picked.uri,
          label: picked.name,
        );
      });
    } catch (error) {
      if (mounted) AppDialogs.showError('选择文件夹失败：$error');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _submit() {
    final resolved = _remember
        ? _location.copyWith(askEachTime: false)
        : _location;
    Navigator.of(context)
        .pop(WebDownloadChoice(location: resolved, remember: _remember));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final size = widget.size == null || widget.size! <= 0
        ? null
        : formatFileSize(widget.size);
    return AppSheetScaffold(
      title: '保存下载',
      subtitle: widget.host.isEmpty ? null : widget.host,
      icon: const Icon(TablerIcons.download),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('下载')),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.fileName,
            style: textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (size != null) ...[
            const SizedBox(height: 2),
            Text(
              size,
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Builder(
            builder: (context) {
              final selected =
                  _location.target == WebDownloadTarget.appDownloads;
              final scheme = Theme.of(context).colorScheme;
              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Semantics(
                  selected: selected,
                  child: AppSelectionStyle.wrapRow(
                    context: context,
                    selected: selected,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        selected: selected,
                        selectedColor: scheme.primary,
                        title: Text(
                          '应用下载目录',
                          style: TextStyle(
                            color: selected
                                ? scheme.primary
                                : scheme.onSurface,
                          ),
                        ),
                        subtitle: Text(
                          '下载中心里可以直接打开',
                          style: TextStyle(
                            color: selected
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                        onTap: () => setState(
                          () => _location = _location.copyWith(
                            target: WebDownloadTarget.appDownloads,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          Builder(
            builder: (context) {
              final selected =
                  _location.target == WebDownloadTarget.safDirectory;
              final scheme = Theme.of(context).colorScheme;
              return Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Semantics(
                  selected: selected,
                  child: AppSelectionStyle.wrapRow(
                    context: context,
                    selected: selected,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        enabled: _location.treeUri.isNotEmpty,
                        selected: selected,
                        selectedColor: scheme.primary,
                        title: Text(
                          '自选文件夹',
                          style: TextStyle(
                            color: selected
                                ? scheme.primary
                                : scheme.onSurface,
                          ),
                        ),
                        subtitle: Text(
                          _location.treeUri.isEmpty
                              ? '还没有选择文件夹'
                              : _location.label,
                          style: TextStyle(
                            color: selected
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                        onTap: _location.treeUri.isEmpty
                            ? null
                            : () => setState(
                                () => _location = _location.copyWith(
                                  target: WebDownloadTarget.safDirectory,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _picking ? null : _pickFolder,
              icon: const Icon(TablerIcons.folder, size: 18),
              label: Text(_picking ? '正在选择…' : '选择其它文件夹…'),
            ),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _remember,
            onChanged: (value) => setState(() => _remember = value ?? false),
            title: const Text('记住这个位置，以后不再询问'),
          ),
          Text(
            '文件会同时保留在应用下载目录（下载中心可查看），'
            '并复制一份到所选文件夹。',
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 用弹层底色盖住四角，等价于圆角裁切，但不产生离屏裁切层。
class _RoundedCornerMask extends StatelessWidget {
  const _RoundedCornerMask({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        painter: _RoundedCornerMaskPainter(color: color, radius: radius),
      ),
    );
  }
}

class _RoundedCornerMaskPainter extends CustomPainter {
  _RoundedCornerMaskPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  Path? _path;
  Size? _pathSize;
  final Paint _paint = Paint()..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    if (_path == null || _pathSize != size) {
      final rect = Offset.zero & size;
      _path = Path.combine(
        PathOperation.difference,
        Path()..addRect(rect),
        Path()
          ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius))),
      );
      _pathSize = size;
    }
    _paint.color = color;
    canvas.drawPath(_path!, _paint);
  }

  @override
  bool shouldRepaint(_RoundedCornerMaskPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
