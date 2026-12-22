import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/script/rust_script_lane.dart';

import 'gstore_browse_page.dart';
import 'logic.dart';
import 'state.dart';
import 'widgets/discovery_app_card.dart';
import 'widgets/discovery_channel_nav.dart';
import 'widgets/discovery_search_field.dart';

class DiscoveryPage extends ConsumerStatefulWidget {
  const DiscoveryPage({super.key});

  @override
  ConsumerState<DiscoveryPage> createState() => _DiscoveryPageState();
}

/// 保持页面状态（tab 切换不销毁：滚动位置/筛选状态保留）
class _DiscoveryPageState extends ConsumerState<DiscoveryPage>
    with AutomaticKeepAliveClientMixin {
  static const double _narrowLayoutBreakpoint = 600;
  static const double _bottomDockClearance = 80;

  /// 图标预热：每批数量 / 批次间隔 / 批内并发（与首页一致，避免长列表滚动
  /// 时集中解码上传纹理）。
  static const int _warmBatchSize = 6;
  static const Duration _warmBatchGap = Duration(milliseconds: 80);
  static const int _warmMaxConcurrent = 2;
  static const int _maxWarmUrlsPerBatch = 24;
  static const double _iconWarmSize = AppTypography.iconXXL;

  /// 卡片缓存上限（LRU 简单淘汰，避免长列表滚动后长期持有旧 widget 引用）。
  static const int _maxCardCacheEntries = 512;

  late final DiscoveryNotifier logic;

  final ScrollController _gridScrollController = ScrollController();

  /// 卡片 widget 缓存：仅当应用对象/选中/已添加/多选/处理中状态变化时重建，
  /// 其余状态变化（例如别的卡片 pending 切换）复用同一 widget 实例，跳过
  /// Flutter Element.updateChild 的子树重建。
  final Map<String, _CachedDiscoveryCard> _cardCache =
      <String, _CachedDiscoveryCard>{};
  List<(AppSummary, String)>? _cardIndexSource;
  Map<String, int> _cardIndexByKey = const <String, int>{};

  /// 图标预热队列与基线。
  List<(AppSummary, String)>? _observedDisplayApps;
  int _observedLength = 0;
  final Set<String> _knownIconKeys = <String>{};
  final Set<String> _pendingWarmUrls = <String>{};
  bool _warmPumpRunning = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    // 触发 Notifier 建立（首帧初始化 loadData），并缓存稳定引用。
    logic = ref.read(discoveryProvider.notifier);
  }

  @override
  void dispose() {
    _gridScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // AutomaticKeepAliveClientMixin 要求
    final state = ref.watch(discoveryProvider);

    // 顶层一次性获取渠道与显示列表，向下传递，避免侧栏/itemBuilder 逐项调用 notifier getter。
    final channelCodes = logic.sortedChannelCodes;
    final displayApps = logic.getDisplayApps();
    final totalAppCount = logic.getTotalAppCount();
    _observeDiscoveryIcons(displayApps);

    final channelEntries = <DiscoveryChannelEntry>[
      DiscoveryChannelEntry(
        code: null,
        icon: TablerIcons.apps_filled,
        label: '全部',
        tooltip: '全部渠道',
        count: totalAppCount,
        selected: state.selectedChannel == null,
      ),
      for (final code in channelCodes)
        DiscoveryChannelEntry(
          code: code,
          icon: logic.getChannelIcon(code),
          label: _getChannelShortName(code),
          tooltip: logic.getChannelName(code),
          count: state.channelApps[code]?.length ?? 0,
          selected: state.selectedChannel == code,
        ),
    ];

    var selectedChannelName = '';
    if (state.selectedChannel != null) {
      selectedChannelName = state.selectedChannel!;
      for (final entry in channelEntries) {
        if (entry.code == state.selectedChannel) {
          selectedChannelName = entry.tooltip;
          break;
        }
      }
    }

    final scene = Scaffold(
      appBar: _buildAppBar(context, state),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < _narrowLayoutBreakpoint;
          final content = _buildContentArea(
            context,
            state,
            displayApps: displayApps,
            selectedChannelName: selectedChannelName,
          );

          if (isNarrow) {
            return Column(
              children: [
                DiscoveryChannelChips(
                  entries: channelEntries,
                  onSelected: logic.selectChannel,
                ),
                Expanded(child: content),
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DiscoverySidebar(
                entries: channelEntries,
                onSelected: logic.selectChannel,
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
    );

    return PopScope(
      canPop: !state.isMultiSelectMode,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && state.isMultiSelectMode) {
          logic.toggleMultiSelectMode();
        }
      },
      child: scene,
    );
  }

  /// AppBar
  PreferredSizeWidget _buildAppBar(BuildContext context, DiscoveryState state) {
    final scheme = Theme.of(context).colorScheme;

    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 0,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(
          height: 1,
          decoration: BoxDecoration(
            border: Border(
              bottom: AppBorders.sideOf(context, color: scheme.outlineVariant),
            ),
          ),
        ),
      ),
      title: const Text('发现'),
      actions: [
        // GStore 目录浏览入口（本地 catalog，可加入 GStore 渠道）
        Tooltip(
          message: '浏览 GStore 目录',
          child: TextButton.icon(
            onPressed: () => _openGStoreBrowse(context),
            icon: StreamBuilder<Map<String, int>>(
              stream: BadgeService.instance.badgesStream,
              initialData: BadgeService.instance.badges,
              builder: (context, snapshot) {
                final count = snapshot.data?[BadgeKey.dbUpdate.code] ?? 0;
                return AppBadge(
                  count: count,
                  showCount: false,
                  child: const Icon(
                    TablerIcons.database,
                    size: AppTypography.iconMD,
                  ),
                );
              },
            ),
            label: const Text('GStore'),
          ),
        ),

        // 添加应用按钮
        IconButton(
          tooltip: '添加应用',
          icon: const Icon(TablerIcons.plus),
          onPressed: () => logic.showAddAppSheet(context),
        ),

        // 多选模式入口 / 退出
        if (state.isMultiSelectMode)
          Tooltip(
            message: '退出多选',
            child: TextButton(
              onPressed: () => logic.toggleMultiSelectMode(),
              child: const Text('取消'),
            ),
          )
        else ...[
          IconButton(
            tooltip: '多选',
            icon: const Icon(TablerIcons.list_check),
            onPressed: () => logic.toggleMultiSelectMode(),
          ),
          PopupMenuButton<DisplayMode>(
            icon: Icon(_getDisplayModeIcon(state.displayMode)),
            tooltip: '显示模式',
            onSelected: (mode) => logic.setDisplayMode(mode),
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: DisplayMode.all,
                child: Row(
                  children: [
                    Icon(TablerIcons.apps_filled, size: AppTypography.iconMD),
                    SizedBox(width: AppSpacing.sm),
                    Text('全部'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: DisplayMode.added,
                child: Row(
                  children: [
                    Icon(
                      TablerIcons.circle_check_filled,
                      size: AppTypography.iconMD,
                    ),
                    SizedBox(width: AppSpacing.sm),
                    Text('已添加'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: DisplayMode.notAdded,
                child: Row(
                  children: [
                    Icon(TablerIcons.circle_plus, size: AppTypography.iconMD),
                    SizedBox(width: AppSpacing.sm),
                    Text('未添加'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// 打开 GStore 目录浏览页（顶部入口）
  void _openGStoreBrowse(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GStoreBrowsePage(discovery: logic),
      ),
    );
  }

  /// 右侧内容区
  Widget _buildContentArea(
    BuildContext context,
    DiscoveryState state, {
    required List<(AppSummary, String)> displayApps,
    required String selectedChannelName,
  }) {
    final hintText = state.selectedChannel == null
        ? '搜索应用...'
        : '在「$selectedChannelName」中搜索应用...';

    return Column(
      children: [
        DiscoverySearchField(
          keyword: state.searchKeyword,
          hintText: hintText,
          onKeywordChanged: logic.setSearchKeyword,
        ),
        Expanded(child: _buildBodyArea(context, state, displayApps)),
        if (state.isMultiSelectMode) _buildMultiSelectToolbar(context, state),
      ],
    );
  }

  /// Grid / 加载 / 错误 / 空态
  Widget _buildBodyArea(
    BuildContext context,
    DiscoveryState state,
    List<(AppSummary, String)> displayApps,
  ) {
    final hasExistingApps = state.channelApps.values.any(
      (apps) => apps.isNotEmpty,
    );
    final isInitialLoading = state.isLoading && !hasExistingApps;

    if (isInitialLoading) {
      return _buildSkeletonGrid(context);
    }

    if (state.errorMessage.isNotEmpty && !state.isLoading) {
      return _buildErrorState(context, state);
    }

    // 与首页保持一致：不再渲染顶部水平刷新进度条，刷新期间保留旧列表。
    return displayApps.isEmpty
        ? _buildEmptyState(context, state)
        : _buildAppGrid(context, state, displayApps);
  }

  SliverGridDelegate _buildGridDelegate(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final scaleExtra = (textScale - 1.0).clamp(0.0, 1.5).toDouble() * 40.0;

    return SliverGridDelegateWithMaxCrossAxisExtent(
      // 手机竖屏约 3 列（旧版 3 列），宽屏自动增加列数。
      maxCrossAxisExtent: 130,
      mainAxisExtent: 126.0 + scaleExtra,
      crossAxisSpacing: AppSpacing.sm,
      mainAxisSpacing: AppSpacing.sm,
    );
  }

  EdgeInsets _gridPadding(BuildContext context) {
    return EdgeInsets.fromLTRB(
      AppSpacing.lg,
      AppSpacing.lg,
      AppSpacing.lg,
      // 底部避让悬浮导航胶囊（extendBody 后内容延伸至胶囊后方）
      _bottomDockClearance + MediaQuery.paddingOf(context).bottom,
    );
  }

  Widget _buildSkeletonGrid(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Semantics(
      label: '正在加载应用',
      container: true,
      child: ExcludeSemantics(
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          padding: _gridPadding(context),
          gridDelegate: _buildGridDelegate(context),
          itemCount: 8,
          itemBuilder: (context, index) {
            return Container(
              decoration: BoxDecoration(
                color: scheme.inputFill.withValues(alpha: 0.6),
                borderRadius: AppRadius.allMD,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildErrorState(BuildContext context, DiscoveryState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.allLG,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              TablerIcons.alert_circle,
              size: AppTypography.iconHuge,
              color: scheme.error,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              state.errorMessage,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton.icon(
              onPressed: logic.loadData,
              icon: const Icon(TablerIcons.refresh, size: AppTypography.iconMD),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, DiscoveryState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasKeyword = state.searchKeyword.isNotEmpty;

    final IconData icon;
    final String actionLabel;
    final IconData actionIcon;
    final VoidCallback onAction;

    if (hasKeyword) {
      icon = TablerIcons.search_off;
      actionLabel = '清除搜索';
      actionIcon = TablerIcons.x;
      onAction = () => logic.setSearchKeyword('');
    } else if (state.displayMode != DisplayMode.all) {
      icon = _getDisplayModeIcon(state.displayMode);
      actionLabel = '查看全部';
      actionIcon = TablerIcons.apps_filled;
      onAction = () => logic.setDisplayMode(DisplayMode.all);
    } else {
      icon = TablerIcons.circle_plus;
      actionLabel = '添加应用';
      actionIcon = TablerIcons.plus;
      onAction = () => logic.showAddAppSheet(context);
    }

    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.allLG,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: AppTypography.iconHuge,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              _getEmptyMessage(state),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton.tonalIcon(
              onPressed: onAction,
              icon: Icon(actionIcon, size: AppTypography.iconMD),
              label: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
  }

  /// 多选模式底部操作栏
  Widget _buildMultiSelectToolbar(BuildContext context, DiscoveryState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selectedCount = state.selectedApps.length;
    final hasSelection = selectedCount > 0;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceOverlay,
        border: Border(
          top: AppBorders.sideOf(context, color: scheme.outlineVariant),
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        _bottomDockClearance +
            MediaQuery.paddingOf(context).bottom +
            AppSpacing.sm,
      ),
      child: Wrap(
        alignment: WrapAlignment.start,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        children: [
          Text('已选 $selectedCount 个', style: theme.textTheme.titleSmall),
          TextButton.icon(
            onPressed: logic.selectAllInView,
            icon: const Icon(TablerIcons.checks, size: AppTypography.iconSM),
            label: const Text('全选'),
          ),
          TextButton.icon(
            onPressed: hasSelection ? logic.deselectAll : null,
            icon: const Icon(TablerIcons.x, size: AppTypography.iconSM),
            label: const Text('清空'),
          ),
          FilledButton.icon(
            onPressed: hasSelection ? logic.batchAddSelected : null,
            icon: const Icon(
              TablerIcons.circle_plus_filled,
              size: AppTypography.iconSM,
            ),
            label: const Text('添加'),
          ),
          OutlinedButton.icon(
            onPressed: hasSelection ? logic.batchRemoveSelected : null,
            icon: const Icon(
              TablerIcons.circle_minus,
              size: AppTypography.iconSM,
            ),
            label: const Text('移除'),
          ),
          TextButton.icon(
            onPressed: logic.toggleMultiSelectMode,
            icon: const Icon(TablerIcons.x, size: AppTypography.iconSM),
            label: const Text('退出'),
          ),
        ],
      ),
    );
  }

  /// 应用 Grid
  Widget _buildAppGrid(
    BuildContext context,
    DiscoveryState state,
    List<(AppSummary, String)> displayApps,
  ) {
    _ensureCardIndex(displayApps);
    return GridView.builder(
      controller: _gridScrollController,
      padding: _gridPadding(context),
      gridDelegate: _buildGridDelegate(context),
      // 按稳定 key 查找 item 的新下标：渠道加载/筛选/搜索插入或重排时
      // 已有 Element 可复用，不按位置错配重建。
      findChildIndexCallback: _findDiscoveryChildIndex,
      itemCount: displayApps.length,
      // 卡片纯 Stateless，无 KeepAlive 需求；关闭 AutomaticKeepAlive 包装。
      addAutomaticKeepAlives: false,
      addRepaintBoundaries: true,
      addSemanticIndexes: true,
      itemBuilder: (context, index) {
        final (app, code) = displayApps[index];
        final appKey = _discoveryCardKey(code, app.appId);
        final isSelected = state.selectedApps.contains('$code:${app.appId}');
        final isMultiSelect = state.isMultiSelectMode;
        final isAdded = logic.isAppAdded(code, app.appId);
        final isPending = logic.isAppPending(code, app.appId);

        final signature =
            '${identityHashCode(app)}|$isAdded|$isSelected|'
            '$isMultiSelect|$isPending';
        final cached = _cardCache.remove(appKey);
        if (cached != null && cached.signature == signature) {
          // LRU：命中后移到末尾。
          _cardCache[appKey] = cached;
          return cached.widget;
        }

        final widget = DiscoveryAppCard(
          key: ValueKey<String>(appKey),
          app: app,
          isAdded: isAdded,
          isSelected: isSelected,
          isMultiSelect: isMultiSelect,
          isPending: isPending,
          onTap: () {
            if (isMultiSelect) {
              logic.toggleAppSelection(code, app.appId);
            } else {
              logic.toggleApp(context, code, app);
            }
          },
          onLongPress: () {
            // 多选模式下长按切换选择，否则弹出操作菜单
            if (isMultiSelect) {
              logic.toggleAppSelection(code, app.appId);
            } else {
              logic.showAppActions(context, code, app);
            }
          },
          onToggleSelection: () {
            logic.toggleAppSelection(code, app.appId);
          },
        );
        if (_cardCache.length >= _maxCardCacheEntries) {
          _cardCache.remove(_cardCache.keys.first);
        }
        _cardCache[appKey] = _CachedDiscoveryCard(signature, widget);
        return widget;
      },
    );
  }

  static String _discoveryCardKey(String code, String appId) =>
      'discovery\u0000$code\u0000$appId';

  void _ensureCardIndex(List<(AppSummary, String)> displayApps) {
    if (identical(_cardIndexSource, displayApps)) return;
    final index = <String, int>{};
    for (var i = 0; i < displayApps.length; i++) {
      final (app, code) = displayApps[i];
      index[_discoveryCardKey(code, app.appId)] = i;
    }
    _cardIndexSource = displayApps;
    _cardIndexByKey = index;
  }

  int? _findDiscoveryChildIndex(Key key) {
    if (key is! ValueKey<String>) return null;
    return _cardIndexByKey[key.value];
  }

  /// 记录显示列表，为首次加载/筛选切换/渠道增量加载的新图标安排分批预热。
  void _observeDiscoveryIcons(List<(AppSummary, String)> list) {
    final previous = _observedDisplayApps;
    if (identical(previous, list)) return;
    final shouldReset = previous == null || list.length <= _observedLength;
    _observedDisplayApps = list;
    _observedLength = list.length;

    final urls = <String>[];
    final seen = <String>{};

    if (shouldReset) {
      _knownIconKeys.clear();
      for (final (app, code) in list) {
        _knownIconKeys.add(_discoveryCardKey(code, app.appId));
        if (urls.length >= _maxWarmUrlsPerBatch) continue;
        final icon = app.icon;
        if (icon.isNotEmpty && seen.add(icon)) urls.add(icon);
      }
    } else {
      for (final (app, code) in list) {
        if (!_knownIconKeys.add(_discoveryCardKey(code, app.appId))) continue;
        if (urls.length >= _maxWarmUrlsPerBatch) continue;
        final icon = app.icon;
        if (icon.isNotEmpty && seen.add(icon)) urls.add(icon);
      }
    }
    if (urls.isEmpty) return;
    _pendingWarmUrls.addAll(urls);
    _scheduleWarmup();
  }

  void _scheduleWarmup() {
    if (_warmPumpRunning || _pendingWarmUrls.isEmpty) return;
    _warmPumpRunning = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _warmPumpRunning = false;
        _pendingWarmUrls.clear();
        return;
      }
      unawaited(_pumpWarmup());
    });
  }

  Future<void> _pumpWarmup() async {
    if (!mounted) {
      _warmPumpRunning = false;
      _pendingWarmUrls.clear();
      return;
    }
    if (_pendingWarmUrls.isEmpty) {
      _warmPumpRunning = false;
      return;
    }
    final batch = _pendingWarmUrls.take(_warmBatchSize).toList(growable: false);
    for (final url in batch) {
      _pendingWarmUrls.remove(url);
    }
    try {
      await AppIcon.warmUpIcons(
        context,
        batch,
        size: _iconWarmSize,
        maxConcurrent: _warmMaxConcurrent,
      );
    } catch (error) {
      debugPrint('DiscoveryPage: 图标预热失败（忽略） - $error');
    }
    if (!mounted) {
      _warmPumpRunning = false;
      _pendingWarmUrls.clear();
      return;
    }
    if (_pendingWarmUrls.isEmpty) {
      _warmPumpRunning = false;
      return;
    }
    await Future<void>.delayed(_warmBatchGap);
    if (!mounted) {
      _warmPumpRunning = false;
      _pendingWarmUrls.clear();
      return;
    }
    _warmPumpRunning = false;
    _scheduleWarmup();
  }

  /// 获取显示模式图标
  IconData _getDisplayModeIcon(DisplayMode mode) {
    switch (mode) {
      case DisplayMode.all:
        return TablerIcons.apps_filled;
      case DisplayMode.added:
        return TablerIcons.circle_check_filled;
      case DisplayMode.notAdded:
        return TablerIcons.circle_plus;
    }
  }

  /// 获取空状态消息
  String _getEmptyMessage(DiscoveryState state) {
    if (state.searchKeyword.isNotEmpty) {
      return '没有找到匹配的应用';
    }

    switch (state.displayMode) {
      case DisplayMode.added:
        return '还没有添加任何应用';
      case DisplayMode.notAdded:
        return '所有应用都已添加';
      case DisplayMode.all:
        return '暂无可用的应用';
    }
  }

  /// 获取渠道简称
  String _getChannelShortName(String code) {
    switch (ChannelType.fromCode(code)) {
      case ChannelType.localDb:
        return '本地';
      case ChannelType.gstore:
        return 'GStore';
      case ChannelType.github:
        return 'GitHub';
      case ChannelType.http:
        return 'HTTP';
      case ChannelType.vivo:
        return 'vivo';
      case ChannelType.fdroid:
        return 'FD';
      case ChannelType.custom:
        return '自定义';
      case null:
        // 脚本渠道：显示其名称（截断 4 字），缺失回退 code。
        // Rust 通道包名优先（flag on 时 Dart 渠道已注销）。
        final rustName = RustScriptChannelLane.instance.packFor(code)?.name;
        final name = (rustName != null && rustName.isNotEmpty)
            ? rustName
            : ChannelManager.instance.getChannelByKey(code)?.info.name;
        if (name != null && name.isNotEmpty) {
          return name.length <= 4 ? name : name.substring(0, 4);
        }
        return code;
    }
  }
}

/// 发现页卡片缓存项：签名不变时复用同一 Widget 实例，跳过子树 rebuild。
class _CachedDiscoveryCard {
  const _CachedDiscoveryCard(this.signature, this.widget);

  final String signature;
  final DiscoveryAppCard widget;
}
