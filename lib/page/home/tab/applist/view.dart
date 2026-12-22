import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/icons/Icons.dart';
import 'package:gstore/page/web/browser.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/page/home/logic.dart';

import 'logic.dart';
import 'state.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/page/auth/state.dart';

import 'widgets/app_card_widget.dart';
import 'widgets/empty_state_widget.dart';
import 'widgets/horizontal_app_row.dart';
import 'widgets/section_title_widget.dart';

class ApplistPage extends ConsumerStatefulWidget {
  const ApplistPage({super.key});

  @override
  ConsumerState<ApplistPage> createState() => AppListState();
}

class AppListState extends ConsumerState<ApplistPage>
    with AutomaticKeepAliveClientMixin {
  /// 页面控制器（Riverpod；build 中取，保活 tab 不销毁）
  late ApplistNotifier logic;

  @override
  bool get wantKeepAlive => true;

  /// 列表滚动控制器（ApplistNotifier 持有；initState 取引用，dispose 时 ref 不可用）
  late final ScrollController _scroll;

  /// 距底部多少像素内触发加载更多（随视口高度自适应，在 build 中更新）
  double _loadMoreThreshold = 600;

  /// 是否已调度过延迟加载更多（避免滚动帧内同步写 state / 重复调度）
  bool _loadScheduled = false;

  @override
  void initState() {
    super.initState();
    // 触发 Notifier 建立（首帧初始化）
    logic = ref.read(applistProvider.notifier);
    _scroll = logic.scrollController;
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadScheduled) return;
    final position = _scroll.position;
    if (position.pixels < position.maxScrollExtent - _loadMoreThreshold) {
      return;
    }
    if (!logic.canLoadMore) return;
    // 不在滚动监听里同步写 provider state（会让当前滚动帧 dirty）：
    // 推迟到帧结束再启动，回调内重新检查 mounted / canLoadMore。
    _loadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (!mounted) return;
      if (!logic.canLoadMore) return;
      unawaited(logic.loadMoreApps());
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    // 提前一屏多触发分页：给第二页数据返回、布局和图标预热留出提前量，
    // 避免用户滑到新页时才集中处理；限制上下界防止小屏首帧就触发或大屏过晚。
    _loadMoreThreshold = (MediaQuery.sizeOf(context).height * 1.35)
        .clamp(900.0, 1500.0)
        .toDouble();
    return Scaffold(
      appBar: AppBar(
        title: SizedBox(
          height: 40,
          child: TextField(
            controller: logic.searchController,
            focusNode: logic.searchFocusNode,
            decoration: InputDecoration(
              hintText: '搜索应用...',
              hintStyle: textTheme.bodyLarge?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              prefixIcon: const Icon(TablerIcons.search, size: 20),
              suffixIcon: const _SearchClearSuffix(),
              border: OutlineInputBorder(
                // 胶囊形搜索框（48 高 + 全圆）
                borderRadius: BorderRadius.circular(AppRadius.circle),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.circle),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.circle),
                borderSide: BorderSide.none,
              ),
              disabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppRadius.circle),
                borderSide: BorderSide.none,
              ),
              filled: true,
              // 半透明填充（透出磨砂质感，随主题变化）
              fillColor: scheme.inputFill.withValues(alpha: 0.75),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ),
              isDense: true,
            ),
            style: textTheme.bodyLarge?.copyWith(color: scheme.onSurface),
            onChanged: (value) => logic.searchApps(value),
          ),
        ),
        actions: [
          IconButton(
            tooltip: '内置浏览器',
            icon: const Icon(TablerIcons.world),
            onPressed: () => AppShellNavigator.showBrowser(),
          ),
          IconButton(
            tooltip: "应用更新",
            icon: const _UpdateBadgeIcon(),
            onPressed: () => context.push(AppRoute.updateCenter),
          ),
          IconButton(
            tooltip: "下载中心",
            icon: const ColoredAliIcon(
              icon: AliIcon.appDownloadCenter,
              // 与 AppBar 默认图标/用户头像(iconXL) 对齐
              size: AppTypography.iconXL,
            ),
            onPressed: () => context.push(AppRoute.downloadCenter),
          ),
          const _UserActionButton(),
        ],
      ),
      body: GestureDetector(
        onTap: () => logic.searchFocusNode.unfocus(),
        behavior: HitTestBehavior.translucent,
        child: const _ApplistBody(),
      ),
    );
  }
}

/// 搜索框清空按钮（搜索词非空时显示）
class _SearchClearSuffix extends ConsumerWidget {
  const _SearchClearSuffix();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(applistProvider.notifier);
    final hasKeyword = ref.watch(
      applistProvider.select((s) => s.searchKeyword.isNotEmpty),
    );
    if (!hasKeyword) return const SizedBox.shrink();
    return IconButton(
      icon: const Icon(TablerIcons.x, size: 18),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(),
      onPressed: () {
        notifier.searchController.clear();
        notifier.searchAppsImmediate('');
        notifier.searchFocusNode.unfocus();
      },
    );
  }
}

/// 应用更新红点角标
class _UpdateBadgeIcon extends ConsumerWidget {
  const _UpdateBadgeIcon();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(applistProvider.select((s) => s.appUpdateBadge));
    return AppBadge(
      count: count,
      child: const ColoredAliIcon(
        icon: AliIcon.appUpdateCenter,
        // 与 AppBar 默认图标/用户头像(iconXL) 对齐，避免与其他 tab 不协调
        size: AppTypography.iconXL,
      ),
    );
  }
}

/// 用户头像/登录按钮（读 applist state 镜像的用户信息）
class _UserActionButton extends ConsumerWidget {
  const _UserActionButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(applistProvider.select((s) => s.user));

    Widget icon() {
      if (user.avatarUrl?.isNotEmpty ?? false) {
        return Container(
          width:
              Theme.of(context).appBarTheme.iconTheme?.size ??
              AppTypography.iconXL,
          height:
              Theme.of(context).appBarTheme.iconTheme?.size ??
              AppTypography.iconXL,
          decoration: BoxDecoration(
            border: AppBorders.all(
              context,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            borderRadius: AppRadius.allCircle,
          ),
          child: ClipOval(
            child: CachedNetworkImage(
              width:
                  Theme.of(context).appBarTheme.iconTheme?.size ??
                  AppTypography.iconXL,
              height:
                  Theme.of(context).appBarTheme.iconTheme?.size ??
                  AppTypography.iconXL,
              placeholder: (context, url) =>
                  const AppLoading(size: AppLoadingSize.small),
              errorWidget: (context, url, error) =>
                  const Icon(TablerIcons.user_circle),
              imageUrl: user.avatarUrl ?? "",
            ),
          ),
        );
      }
      return const Icon(TablerIcons.user_circle);
    }

    Future<void> onPressed() async {
      if (user.avatarUrl?.isEmpty ?? true) {
        final result = await context.push<AuthStatus>(AppRoute.auth);
        if (result == AuthStatus.success && context.mounted) {
          AppDialogs.showSuccess('您可以访问更多功能了！');
        }
      } else {
        GStoreInAppBrowser inAppBrowser = GStoreInAppBrowser();
        final settings = ChromeSafariBrowserSettings(
          shareState: CustomTabsShareState.SHARE_STATE_ON,
          barCollapsingEnabled: true,
        );
        inAppBrowser.open(url: WebUri(user.htmlUrl ?? ""), settings: settings);
      }
    }

    return IconButton(
      tooltip: user.name ?? "登陆",
      icon: icon(),
      onPressed: onPressed,
    );
  }
}

/// 首页应用列表主体（加载/错误/空态/列表 + 分页）
class _ApplistBody extends ConsumerWidget {
  const _ApplistBody();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 只订阅决定当前分支的标量；filteredApps/updateStates/totalCount 由
    // 标题、网格、footer 各自独立订阅，分页追加不会重建整棵
    // RefreshIndicator/CustomScrollView 外壳。
    final view = ref.watch(
      applistProvider.select(
        (s) => (
          s.isLoading,
          s.errorMessage,
          s.searchKeyword,
          s.apps.isEmpty,
          s.filteredApps.isEmpty,
        ),
      ),
    );
    final isLoading = view.$1;
    final errorMessage = view.$2;
    final searchKeyword = view.$3;
    final appsEmpty = view.$4;
    final filteredEmpty = view.$5;
    final logic = ref.read(applistProvider.notifier);

    // 加载状态（仅列表为空时的首屏加载；已有列表时绝不白屏）
    if (isLoading && appsEmpty) {
      return const LoadingState();
    }

    // 错误状态
    if (errorMessage.isNotEmpty) {
      return ErrorState(
        message: errorMessage,
        retryLabel: '重试',
        onRetryPressed: logic.loadAggregatedApps,
      );
    }

    // 空状态
    if (filteredEmpty) {
      // 搜索无结果
      if (searchKeyword.isNotEmpty) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final textTheme = theme.textTheme;
        return Center(
          child: Padding(
            padding: AppSpacing.allXXL,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  TablerIcons.search_off,
                  size: AppTypography.iconXXXL,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  '未找到相关应用',
                  style: textTheme.titleMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '尝试使用其他关键词搜索',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      }

      // 还没有添加任何应用 - 使用独立的空状态组件
      return EmptyStateWidget(
        onImportSample: () {
          ref.read(homeProvider.notifier).jumpToPage(1); // 切换到发现页
          AppDialogs.showSuccess('请在"发现"页面浏览并添加您感兴趣的应用');
        },
      );
    }

    // 应用列表
    final isSearching = searchKeyword.isNotEmpty;

    return RefreshIndicator(
      // 下拉刷新走静默刷新：不置 isLoading，保留旧列表。
      onRefresh: logic.refreshSilently,
      child: CustomScrollView(
        controller: logic.scrollController,
        // 预取窗口从默认 250 收窄到 ~1 行：网格行高约 117dp+8dp 间距，
        // 避免分页/快速滑动时同一帧把 2 行（8 张卡片+图标解析）一起构建造成
        // UI/光栅尖峰；100dp 仍保留近一行预取，高速滑动不易露白。
        scrollCacheExtent: const ScrollCacheExtent.pixels(100),
        slivers: [
          // 分类筛选 Chips + 排序（独立订阅刷新/分类状态，不随网格重建）
          const SliverToBoxAdapter(child: _CategoryFilterSection()),

          // 搜索时只显示搜索结果，隐藏分区
          if (!isSearching) const _TopRowsSection(),

          // 全部应用（增强网格）
          _ApplistSectionTitle(isSearching: isSearching),
          const _ApplistGrid(),
          // 底部加载更多 / 已全部加载 指示（独立订阅 isLoadingMore）
          const SliverToBoxAdapter(child: _LoadMoreFooter()),
          // 底部避让悬浮导航胶囊（extendBody 后内容延伸至胶囊后方）
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: 80 + MediaQuery.paddingOf(context).bottom,
            ),
            sliver: const SliverToBoxAdapter(child: SizedBox.shrink()),
          ),
        ],
      ),
    );
  }
}

/// 全部应用/搜索结果标题（独立订阅标题所需标量，避免追加时随父级重建）。
class _ApplistSectionTitle extends ConsumerWidget {
  const _ApplistSectionTitle({required this.isSearching});

  final bool isSearching;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(
      applistProvider.select(
        (s) => (s.filteredApps.length, s.totalCount, s.isLoadingMore),
      ),
    );
    final loadedCount = view.$1;
    final totalCount = view.$2;
    // isLoadingMore 参与订阅：分页结束时即使 totalCount/长度不变，
    // 也重新读取 logic.hasMore 更新副标题。
    final logic = ref.read(applistProvider.notifier);
    return SliverToBoxAdapter(
      child: SectionTitle(
        title: isSearching ? '搜索结果' : '全部应用',
        subtitle: logic.hasMore
            ? '已加载 $loadedCount/$totalCount 个应用 · 添加时间排序'
            : '$loadedCount 个应用 · 添加时间排序',
      ),
    );
  }
}

/// 应用网格（独立订阅 filteredApps/updateStates，并协调新追加页图标预热）。
class _ApplistGrid extends ConsumerStatefulWidget {
  const _ApplistGrid();

  @override
  ConsumerState<_ApplistGrid> createState() => _ApplistGridState();
}

class _ApplistGridState extends ConsumerState<_ApplistGrid> {
  /// 单次重置/追加最多登记的预热图标数（避免一次性登记过多）。
  static const int _maxWarmUrlsPerBatch = 24;

  /// 预热队列每批处理的图标数：分小批 + 间隔，避免第二页 20 个图标一次性
  /// 解码/上传纹理与滚动帧撞车。
  static const int _warmBatchSize = 6;

  /// 预热批次之间的让出间隔。
  static const Duration _warmBatchGap = Duration(milliseconds: 80);

  /// 预热单批内的最大并发数（低于全局页面预热，减少 raster 峰值）。
  static const int _warmMaxConcurrent = 2;

  /// 与 AppCardWidget 中图标槽位一致。
  static const double _iconWarmSize = 64;

  List<AggregatedAppInfo>? _observedList;
  int _observedLength = 0;
  bool _resetBaseline = false;
  final Set<String> _knownAppKeys = <String>{};
  final Set<String> _pendingWarmUrls = <String>{};
  bool _warmPumpRunning = false;

  static String _appKey(AggregatedAppInfo app) =>
      '${app.channelCode}\u0000${app.appInfo.appId}';

  @override
  Widget build(BuildContext context) {
    // 搜索/分类/排序切换时重置预热基线（不触发本组件重建，仅登记标记）。
    ref.listen(
      applistProvider.select(
        (s) => (s.searchKeyword, s.selectedCategory, s.sortMode),
      ),
      (_, __) => _resetBaseline = true,
    );

    final view = ref.watch(
      applistProvider.select((s) => (s.filteredApps, s.updateStates)),
    );
    final filteredApps = view.$1;
    final updateStates = view.$2;
    _observeIconList(filteredApps);

    // 网格列数只依赖可用宽度，与滚动无关：在 build 里算一次，
    // 避免用 SliverLayoutBuilder（其 layoutInfo 含 scrollOffset，会让
    // 整个网格在每个滚动帧重建）。
    final gridCrossAxisExtent =
        MediaQuery.sizeOf(context).width - AppSpacing.sm * 2;
    final gridCrossAxisCount = (gridCrossAxisExtent / 90).floor().clamp(3, 6);
    final logic = ref.read(applistProvider.notifier);

    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      sliver: SliverGrid(
        // gridDelegate 携带 childCount：纯追加时虽然跳过旧子项 rebuild，
        // 仍通过 shouldRelayout 触发重新布局，让新页在滚动到附近时按需创建，
        // 而不是重建所有已挂载卡片。
        gridDelegate: _ApplistGridLayoutDelegate(
          crossAxisCount: gridCrossAxisCount,
          mainAxisSpacing: AppSpacing.sm,
          crossAxisSpacing: AppSpacing.sm,
          childAspectRatio: 0.75,
          childCount: filteredApps.length,
        ),
        // 增量委托：刷新/筛选/排序/更新状态变化时正常 rebuild；纯追加时
        // 保留已挂载卡片 widget 实例，只让后续布局懒构建新增索引。
        // 卡片是纯 Stateless、无需 KeepAlive：关掉 AutomaticKeepAlive /
        // _SelectionKeepAlive 包装，减少每个可见网格项的 State/监听开销。
        delegate: _IncrementalAppGridDelegate(
          builder: (context, index) {
            final app = filteredApps[index];
            return AppCardWidget(
              key: ValueKey('applist_${app.channelCode}_${app.appInfo.appId}'),
              app: app,
              hasUpdate: updateStates[app.appInfo.appId] ?? false,
              onTap: () => logic.appDetail(app),
            );
          },
          apps: filteredApps,
          updateStates: updateStates,
          addSemanticIndexes: true,
        ),
      ),
    );
  }

  /// 记录已见应用列表，仅在分页追加（列表增长）时安排新增页图标预热。
  void _observeIconList(List<AggregatedAppInfo> list) {
    final previous = _observedList;
    if (identical(previous, list) && !_resetBaseline) return;

    final shouldReset =
        _resetBaseline || previous == null || list.length <= _observedLength;
    _observedList = list;
    _resetBaseline = false;
    _observedLength = list.length;

    if (shouldReset) {
      // 首次挂载 / 缩短 / 搜索、分类、排序切换：重置基线，避免旧前缀错位。
      _knownAppKeys
        ..clear()
        ..addAll(list.map(_appKey));
      _pendingWarmUrls.clear();
      // 首屏与筛选切换同样需要预热：否则首屏可见区之外的图标会在
      // 用户第一次滑动进入视口时集中读取/解码，造成首滑掉帧。
      final resetUrls = _collectWarmUrls(list);
      if (resetUrls.isNotEmpty) {
        _pendingWarmUrls.addAll(resetUrls);
        _scheduleWarmup();
      }
      return;
    }

    // 列表增长：只取未见过的新增应用图标，单次最多 24 个。
    final urls = <String>[];
    final seen = <String>{};
    for (final app in list) {
      if (!_knownAppKeys.add(_appKey(app))) continue;
      if (urls.length >= _maxWarmUrlsPerBatch) continue;
      final icon = app.appInfo.icon;
      if (icon.isNotEmpty && seen.add(icon)) urls.add(icon);
    }
    if (urls.isEmpty) return;
    _pendingWarmUrls.addAll(urls);
    _scheduleWarmup();
  }

  List<String> _collectWarmUrls(List<AggregatedAppInfo> list) {
    final urls = <String>[];
    final seen = <String>{};
    for (final app in list) {
      if (urls.length >= _maxWarmUrlsPerBatch) break;
      final icon = app.appInfo.icon;
      if (icon.isNotEmpty && seen.add(icon)) urls.add(icon);
    }
    return urls;
  }

  void _scheduleWarmup() {
    if (_warmPumpRunning || _pendingWarmUrls.isEmpty) return;
    _warmPumpRunning = true;
    // 不在 build 中同步预热：等当前帧布局完成后再用同一 provider 缓存解码。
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
      debugPrint('ApplistGrid: 图标预热失败（忽略） - $error');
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
    // 批间让出：避免新页图标连续解码/上传纹理与用户滚动抢帧。
    await Future<void>.delayed(_warmBatchGap);
    if (!mounted) {
      _warmPumpRunning = false;
      _pendingWarmUrls.clear();
      return;
    }
    _warmPumpRunning = false;
    _scheduleWarmup();
  }
}

/// 首页网格布局委托：仅通过 childCount 变化触发 relayout，配合
/// [_IncrementalAppGridDelegate] 实现纯追加时不 rebuild 旧卡片、仍扩展可滚动范围。
class _ApplistGridLayoutDelegate
    extends SliverGridDelegateWithFixedCrossAxisCount {
  const _ApplistGridLayoutDelegate({
    required super.crossAxisCount,
    required super.mainAxisSpacing,
    required super.crossAxisSpacing,
    required super.childAspectRatio,
    required this.childCount,
  });

  final int childCount;

  @override
  bool shouldRelayout(covariant _ApplistGridLayoutDelegate oldDelegate) {
    return oldDelegate.childCount != childCount ||
        super.shouldRelayout(oldDelegate);
  }
}

/// 增量分页网格委托：纯追加（旧前缀元素与更新状态均不变）时跳过
/// [SliverMultiBoxAdaptorElement.performRebuild]，避免分页追加那一帧把当前
/// 视口与缓存区内所有已挂载卡片重新 build；新增索引用新 delegate 在进入
/// 布局/缓存区时懒创建。刷新、筛选、排序、更新状态变化仍走完整重建。
class _IncrementalAppGridDelegate extends SliverChildBuilderDelegate {
  _IncrementalAppGridDelegate({
    required NullableIndexedWidgetBuilder builder,
    required this.apps,
    required this.updateStates,
    bool addSemanticIndexes = true,
  }) : super(
         builder,
         childCount: apps.length,
         addAutomaticKeepAlives: false,
         addRepaintBoundaries: true,
         addSemanticIndexes: addSemanticIndexes,
       );

  final List<AggregatedAppInfo> apps;
  final Map<String, bool> updateStates;

  bool _isPureAppend(_IncrementalAppGridDelegate oldDelegate) {
    if (apps.length <= oldDelegate.apps.length) return false;
    final oldCount = oldDelegate.apps.length;
    for (var i = 0; i < oldCount; i++) {
      final app = apps[i];
      if (!identical(app, oldDelegate.apps[i])) return false;
      final id = app.appInfo.appId;
      if ((updateStates[id] ?? false) !=
          (oldDelegate.updateStates[id] ?? false)) {
        return false;
      }
    }
    return true;
  }

  @override
  bool shouldRebuild(covariant SliverChildBuilderDelegate oldDelegate) {
    if (oldDelegate is! _IncrementalAppGridDelegate) return true;
    if (apps.length == oldDelegate.apps.length) {
      // 内容/状态引用都没变的重复 build（如上层无关重建）直接复用。
      return !(identical(apps, oldDelegate.apps) &&
          identical(updateStates, oldDelegate.updateStates));
    }
    return !_isPureAppend(oldDelegate);
  }
}

/// 分类筛选栏。
class _CategoryFilterSection extends ConsumerWidget {
  const _CategoryFilterSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      applistProvider.select(
        (s) => (s.categories, s.selectedCategory, s.sortMode),
      ),
    );
    final logic = ref.read(applistProvider.notifier);
    final categories = data.$1;
    final selectedCategory = data.$2;
    final sortMode = data.$3;

    return _CategoryFilterBar(
      categories: categories,
      selectedCategory: selectedCategory,
      sortMode: sortMode,
      logic: logic,
    );
  }
}

/// 可更新 / 最近添加分区（横向行）。
///
/// 使用按元素身份的 [_TopRowsKey] 订阅：分页追加旧应用时 top 列表实例不变，
/// 不触发横向区（8 张卡片）的整体重建。
class _TopRowsSection extends ConsumerWidget {
  const _TopRowsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logic = ref.read(applistProvider.notifier);
    final key = ref.watch(
      applistProvider.select(
        (_) => _TopRowsKey(logic.updatableApps, logic.recentApps()),
      ),
    );
    final updatableApps = key.updatable;
    final recentApps = key.recent;

    return SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 可更新分区（横向行，数据来自 UpdateManager）
          if (updatableApps.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionTitle(
                  title: '可更新',
                  subtitle: '有可用新版本的应用',
                  trailing: IconButton(
                    tooltip: '去更新中心',
                    icon: const ColoredAliIcon(
                      icon: AliIcon.appUpdateCenter,
                      size: AppTypography.iconSM,
                    ),
                    onPressed: () => context.push(AppRoute.updateCenter),
                  ),
                ),
                HorizontalAppRow(apps: updatableApps, onTap: logic.appDetail),
              ],
            ),
          // 最近添加分区（横向行）
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionTitle(title: '最近添加'),
              HorizontalAppRow(apps: recentApps, onTap: logic.appDetail),
            ],
          ),
        ],
      ),
    );
  }
}

/// 按元素 identity 比较的顶部行列表 key（列表重建但元素不变时不触发 UI 重建）。
class _TopRowsKey {
  const _TopRowsKey(this.updatable, this.recent);

  final List<AggregatedAppInfo> updatable;
  final List<AggregatedAppInfo> recent;

  static bool _same(List<AggregatedAppInfo> a, List<AggregatedAppInfo> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _TopRowsKey &&
          _same(updatable, other.updatable) &&
          _same(recent, other.recent));

  @override
  int get hashCode => Object.hash(
    updatable.length,
    recent.length,
    updatable.isEmpty ? null : identityHashCode(updatable.first),
    recent.isEmpty ? null : identityHashCode(recent.first),
  );
}

/// 底部加载状态组件（滚动分页时显示 loading，全部加载完成时显示提示）
class _LoadMoreFooter extends ConsumerWidget {
  const _LoadMoreFooter();

  /// 固定占位高度（40 + 16 = 56）：加载更多 / 已全部加载 / 仍有更多占位
  /// 统一同高，避免 footer 出现或消失导致 maxScrollExtent 跳变。
  static const double footerHeight = AppSpacing.huge + AppSpacing.lg;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      applistProvider.select(
        (s) => (
          s.isLoading,
          s.errorMessage,
          s.isLoadingMore,
          s.filteredApps.isEmpty,
          s.totalCount,
        ),
      ),
    );
    final logic = ref.read(applistProvider.notifier);
    final isLoading = data.$1;
    final errorMessage = data.$2;
    final isLoadingMore = data.$3;
    final filteredEmpty = data.$4;
    final totalCount = data.$5;

    // 首屏/错误/搜索无结果时不显示"加载更多"脚注（避免空态下出现多余 UI）
    if (isLoading || errorMessage.isNotEmpty || filteredEmpty) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: scheme.onSurfaceVariant);

    Widget content;
    if (isLoadingMore) {
      // 正在加载更多：显示小型 loading
      content = Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const RepaintBoundary(
            child: AppLoading(size: AppLoadingSize.small, lightweight: true),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text('加载更多...', style: textStyle),
        ],
      );
    } else if (!logic.hasMore && totalCount > 0) {
      // 已全部加载：显示完成提示（仅当列表超过一屏数据时）
      content = Text(
        '已全部加载 · 共 $totalCount 个应用',
        style: textStyle,
        textAlign: TextAlign.center,
      );
    } else {
      // 仍有更多未加载：保留同高占位，避免 footer 高度跳变
      content = const SizedBox.shrink();
    }

    return SizedBox(
      key: const Key('applist_load_more_footer'),
      height: footerHeight,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: FittedBox(fit: BoxFit.scaleDown, child: content),
        ),
      ),
    );
  }
}

/// 分类筛选 + 排序栏
class _CategoryFilterBar extends StatelessWidget {
  final List<String> categories;
  final String selectedCategory;
  final AppSortMode sortMode;
  final ApplistNotifier logic;

  const _CategoryFilterBar({
    required this.categories,
    required this.selectedCategory,
    required this.sortMode,
    required this.logic,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.md,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          // 分类 Chips（横向滚动）
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _CategoryChip(
                    label: '全部',
                    selected: selectedCategory.isEmpty,
                    onTap: () => logic.setCategory(''),
                  ),
                  for (final cat in categories)
                    _CategoryChip(
                      label: cat,
                      selected: selectedCategory == cat,
                      onTap: () => logic.setCategory(cat),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          // 排序菜单
          PopupMenuButton<AppSortMode>(
            icon: const Icon(TablerIcons.arrows_sort, size: 20),
            tooltip: '排序',
            initialValue: sortMode,
            onSelected: logic.setSortMode,
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: AppSortMode.recent,
                child: Text('最近添加'),
              ),
              const PopupMenuItem(value: AppSortMode.name, child: Text('按名称')),
              const PopupMenuItem(
                value: AppSortMode.updateFirst,
                child: Text('可更新优先'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.sm),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: selected ? scheme.primary : scheme.inputFill,
            borderRadius: AppRadius.allCircle,
          ),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
              fontWeight: selected
                  ? AppTypography.weightSemiBold
                  : AppTypography.weightMedium,
            ),
          ),
        ),
      ),
    );
  }
}
