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
  fontSize,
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
  aiScript,
  pageScripts,
  settings,
}

/// 选择默认搜索引擎（地址栏地球按钮 / 浏览器设置页共用）。
Future<WebSearchEngine?> showSearchEngineSheet(
  BuildContext context, {
  required WebSearchEngine current,
}) {
  final scheme = Theme.of(context).colorScheme;
  return AppSheet.show<WebSearchEngine>(
    context: context,
    title: '默认搜索引擎',
    icon: const Icon(TablerIcons.search),
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    content: Material(
      type: MaterialType.transparency,
      child: Column(
        children: [
          for (final engine in WebSearchEngine.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(kSearchEngineLabels[engine] ?? engine.name),
              subtitle: engine == WebSearchEngine.custom
                  ? const Text('在浏览器设置中填写搜索地址模板')
                  : null,
              trailing: engine == current
                  ? Icon(TablerIcons.check, color: scheme.primary)
                  : null,
              onTap: () => Navigator.of(context).pop(engine),
            ),
        ],
      ),
    ),
  );
}

/// 底部工具宫格：标准 5 列网格，只有内部分割线，无单元格底色/边框。
Future<WebMoreAction?> showWebMoreSheet(
  BuildContext context, {
  required bool hasUrl,
  required bool nightMode,
  bool bookmarked = false,
  bool hasPageScripts = false,
}) {
  final tiles = <_ToolTileData>[
    const _ToolTileData(
      action: WebMoreAction.bookmarks,
      icon: TablerIcons.bookmarks,
      label: '书签',
    ),
    const _ToolTileData(
      action: WebMoreAction.history,
      icon: TablerIcons.history,
      label: '历史',
    ),
    const _ToolTileData(
      action: WebMoreAction.downloads,
      icon: TablerIcons.download,
      label: '下载',
    ),
    _ToolTileData(
      action: WebMoreAction.findInPage,
      icon: TablerIcons.zoom_in,
      label: '页内查找',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.nightMode,
      icon: TablerIcons.moon,
      label: '夜间模式',
      enabled: hasUrl,
      active: nightMode,
    ),
    _ToolTileData(
      action: WebMoreAction.desktopMode,
      icon: TablerIcons.device_desktop,
      label: '电脑模式',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.fontSize,
      icon: TablerIcons.typography,
      label: '字体大小',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.viewSource,
      icon: TablerIcons.code,
      label: '查看源码',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.pageInfo,
      icon: TablerIcons.info_circle,
      label: '页面信息',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.resources,
      icon: TablerIcons.photo_search,
      label: '资源嗅探',
      enabled: hasUrl,
    ),
    // 导航头的位置让给了「本页脚本」，收藏入口挪到这里。
    _ToolTileData(
      action: WebMoreAction.bookmarkPage,
      icon: bookmarked ? TablerIcons.star_filled : TablerIcons.star,
      label: bookmarked ? '取消收藏' : '收藏本页',
      enabled: hasUrl,
      active: bookmarked,
    ),
    _ToolTileData(
      action: WebMoreAction.reader,
      icon: TablerIcons.book_2,
      label: '阅读模式',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.qrCode,
      icon: TablerIcons.qrcode,
      label: '二维码',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.print,
      icon: TablerIcons.printer,
      label: '打印',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.savePage,
      icon: TablerIcons.device_floppy,
      label: '保存网页',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.clearSiteData,
      icon: TablerIcons.trash,
      label: '清除本站',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.aiSummary,
      icon: TablerIcons.sparkles,
      label: 'AI 问答',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.aiScript,
      icon: TablerIcons.robot,
      label: 'AI 写脚本',
      enabled: hasUrl,
    ),
    _ToolTileData(
      action: WebMoreAction.pageScripts,
      icon: TablerIcons.puzzle,
      label: '本页脚本',
      enabled: hasPageScripts,
    ),
  ];

  return AppSheet.showCustom<WebMoreAction>(
    context: context,
    builder: (sheetContext) => AppSheetScaffold(
      // 无标题、无左右内边距：整块就是功能宫格。
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 没有标题栏；右上角保留设置入口，不占用宫格。
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs),
              child: IconButton(
                tooltip: '浏览器设置',
                visualDensity: VisualDensity.compact,
                icon: const Icon(TablerIcons.settings, size: 20),
                onPressed: () =>
                    Navigator.of(sheetContext).pop(WebMoreAction.settings),
              ),
            ),
          ),
          _ToolPager(
            tiles: tiles,
            onTap: (action) => Navigator.of(sheetContext).pop(action),
          ),
        ],
      ),
    ),
  );
}

class _ToolTileData {
  const _ToolTileData({
    required this.action,
    required this.icon,
    required this.label,
    this.enabled = true,
    this.active = false,
  });

  final WebMoreAction action;
  final IconData icon;
  final String label;
  final bool enabled;
  final bool active;
}

class _ToolPager extends StatefulWidget {
  const _ToolPager({required this.tiles, required this.onTap});

  static const int columns = 5;
  static const int rowsPerPage = 2;
  static const int pageSize = columns * rowsPerPage;

  final List<_ToolTileData> tiles;
  final ValueChanged<WebMoreAction> onTap;

  @override
  State<_ToolPager> createState() => _ToolPagerState();
}

class _ToolPagerState extends State<_ToolPager> {
  final PageController _controller = PageController();
  final ValueNotifier<int> _page = ValueNotifier<int>(0);

  /// 页面在 initState 一次构建，滑动时不再跑 itemBuilder / 重建宫格。
  late final List<Widget> _pages;

  int get _pageCount =>
      ((widget.tiles.length + _ToolPager.pageSize - 1) ~/ _ToolPager.pageSize)
          .clamp(1, 99);

  @override
  void initState() {
    super.initState();
    _pages = _buildPages();
  }

  @override
  void dispose() {
    _controller.dispose();
    _page.dispose();
    super.dispose();
  }

  List<Widget> _buildPages() {
    return [
      for (var page = 0; page < _pageCount; page++)
        // 每页独立成层：PageView 平移时直接复用缓存层，减少逐帧重绘。
        RepaintBoundary(child: _buildPage(page)),
    ];
  }

  Widget _buildPage(int page) {
    final start = page * _ToolPager.pageSize;
    final end = (start + _ToolPager.pageSize).clamp(0, widget.tiles.length);
    final pageTiles = widget.tiles.sublist(start, end);
    // 固定 5 列 × 2 行：最后一页不满时补空槽位，避免单个图标
    // 被 Expanded 拉成一整行。
    return Column(
      children: [
        for (var rowStart = 0;
            rowStart < _ToolPager.pageSize;
            rowStart += _ToolPager.columns)
          Row(
            children: [
              for (var i = rowStart; i < rowStart + _ToolPager.columns; i++)
                Expanded(
                  child: i < pageTiles.length
                      ? _ToolCell(
                          data: pageTiles[i],
                          onTap: widget.onTap,
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _ToolCell.height * _ToolPager.rowsPerPage,
          child: RepaintBoundary(
            child: PageView(
              controller: _controller,
              // 不要 Bouncing 的弹簧回弹：横向翻页更干脆，少一批动画帧。
              physics: _pageCount > 1
                  ? const PageScrollPhysics()
                  : const NeverScrollableScrollPhysics(),
              // 禁用边缘 overscroll 光晕，翻页时不额外绘制光效。
              scrollBehavior:
                  ScrollConfiguration.of(context).copyWith(overscroll: false),
              // 不 setState 重建 PageView；指示器由独立 notifier 刷新。
              onPageChanged: (page) => _page.value = page,
              children: _pages,
            ),
          ),
        ),
        if (_pageCount > 1) ...[
          const SizedBox(height: AppSpacing.sm),
          RepaintBoundary(
            child: ValueListenableBuilder<int>(
              valueListenable: _page,
              builder: (context, page, _) => Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _pageCount; i++)
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == page ? 16 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color:
                            i == page ? scheme.primary : scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _ToolCell extends StatelessWidget {
  const _ToolCell({required this.data, required this.onTap});

  static const double height = 86;

  final _ToolTileData data;
  final ValueChanged<WebMoreAction> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final color = !data.enabled
        ? scheme.onSurfaceVariant.withValues(alpha: 0.4)
        : data.active
            ? scheme.primary
            : scheme.onSurfaceVariant;
    return InkWell(
      onTap: data.enabled ? () => onTap(data.action) : null,
      child: SizedBox(
        height: height,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(data.icon, size: 22, color: color),
            const SizedBox(height: AppSpacing.xs),
            Text(
              data.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(color: color),
            ),
          ],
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
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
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
        () => _entries = widget.bookmarks ? store.bookmarks : store.history);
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
    Navigator.of(context).pop((
      username: username,
      password: _password.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final realm = widget.realm?.trim() ?? '';
    return AppSheetScaffold(
      title: '需要登录',
      subtitle: realm.isEmpty ? widget.host : '${widget.host} · $realm',
      icon: const Icon(TablerIcons.lock),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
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
    final resolved =
        _remember ? _location.copyWith(askEachTime: false) : _location;
    Navigator.of(context).pop(
      WebDownloadChoice(location: resolved, remember: _remember),
    );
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
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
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
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('应用下载目录'),
            subtitle: const Text('下载中心里可以直接打开'),
            trailing: _location.target == WebDownloadTarget.appDownloads
                ? Icon(TablerIcons.check, color: scheme.primary)
                : null,
            onTap: () => setState(
              () => _location = _location.copyWith(
                target: WebDownloadTarget.appDownloads,
              ),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            enabled: _location.treeUri.isNotEmpty,
            title: const Text('自选文件夹'),
            subtitle: Text(
              _location.treeUri.isEmpty ? '还没有选择文件夹' : _location.label,
            ),
            trailing: _location.target == WebDownloadTarget.safDirectory
                ? Icon(TablerIcons.check, color: scheme.primary)
                : null,
            onTap: _location.treeUri.isEmpty
                ? null
                : () => setState(
                      () => _location = _location.copyWith(
                        target: WebDownloadTarget.safDirectory,
                      ),
                    ),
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
