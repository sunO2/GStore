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

  /// 距底部多少像素内触发加载更多
  static const double _loadMoreThreshold = 400;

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
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold &&
        logic.canLoadMore) {
      logic.loadMoreApps();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Container(
          height: 40,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.circle),
          ),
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
    // 只订阅影响本层分支/网格的数据；isLoadingMore/isRefreshing 等状态变化
    // 不再重建整棵 CustomScrollView（顶部筛选/横向区/网格）。
    final view = ref.watch(
      applistProvider.select(
        (s) => (
          s.isLoading,
          s.errorMessage,
          s.searchKeyword,
          s.filteredApps,
          s.updateStates,
          s.totalCount,
          s.apps.isEmpty,
        ),
      ),
    );
    final isLoading = view.$1;
    final errorMessage = view.$2;
    final searchKeyword = view.$3;
    final filteredApps = view.$4;
    final updateStates = view.$5;
    final totalCount = view.$6;
    final appsEmpty = view.$7;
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
    if (filteredApps.isEmpty) {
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
    // 网格列数只依赖可用宽度，与滚动无关：在 build 里算一次，
    // 避免用 SliverLayoutBuilder（其 layoutInfo 含 scrollOffset，会让
    // 整个网格在每个滚动帧重建）。
    final gridCrossAxisExtent =
        MediaQuery.sizeOf(context).width - AppSpacing.sm * 2;
    final gridCrossAxisCount = (gridCrossAxisExtent / 90).floor().clamp(3, 6);

    return RefreshIndicator(
      // 下拉刷新走静默刷新：不置 isLoading，保留旧列表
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
          SliverToBoxAdapter(
            child: SectionTitle(
              title: isSearching ? '搜索结果' : '全部应用',
              subtitle: logic.hasMore
                  ? '已加载 ${filteredApps.length}/$totalCount 个应用 · 添加时间排序'
                  : '${filteredApps.length} 个应用 · 添加时间排序',
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: gridCrossAxisCount,
                mainAxisSpacing: AppSpacing.sm,
                crossAxisSpacing: AppSpacing.sm,
                childAspectRatio: 0.75,
              ),
              // 卡片是纯 Stateless、无需 KeepAlive：关掉 AutomaticKeepAlive /
              // _SelectionKeepAlive 包装，减少每个可见网格项的 State/监听开销。
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final app = filteredApps[index];
                  return AppCardWidget(
                    app: app,
                    hasUpdate: updateStates[app.appInfo.appId] ?? false,
                    onTap: () => logic.appDetail(app),
                  );
                },
                childCount: filteredApps.length,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                addSemanticIndexes: true,
              ),
            ),
          ),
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

/// 分类筛选栏 + 细进度条。
class _CategoryFilterSection extends ConsumerWidget {
  const _CategoryFilterSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      applistProvider.select(
        (s) => (s.isRefreshing, s.categories, s.selectedCategory, s.sortMode),
      ),
    );
    final logic = ref.read(applistProvider.notifier);
    final isRefreshing = data.$1;
    final categories = data.$2;
    final selectedCategory = data.$3;
    final sortMode = data.$4;

    return Column(
      children: [
        if (isRefreshing)
          LinearProgressIndicator(
            minHeight: 3,
            color: Theme.of(context).colorScheme.primary,
          ),
        _CategoryFilterBar(
          categories: categories,
          selectedCategory: selectedCategory,
          sortMode: sortMode,
          logic: logic,
        ),
      ],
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

    // 正在加载更多：显示小型 loading
    if (isLoadingMore) {
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const AppLoading(size: AppLoadingSize.small),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '加载更多...',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    // 已全部加载：显示完成提示（仅当列表超过一屏数据时）
    if (!logic.hasMore && totalCount > 0) {
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Center(
          child: Text(
            '已全部加载 · 共 $totalCount 个应用',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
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
        onTap: onTap,
        child: AnimatedContainer(
          duration: AppMotion.fast,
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
