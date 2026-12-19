import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/download/download_share_intent.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/compent/pressable_scale.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_settings_sheet.dart';
import 'package:gstore/page/download/widgets/download_action_button.dart';
import 'package:gstore/page/download/widgets/download_add_sheet.dart';
import 'package:gstore/page/download/widgets/download_app_icon.dart';
import 'package:gstore/page/download/widgets/download_detail_sheet.dart';
import 'package:gstore/page/download/widgets/download_file_type_icon.dart';
import 'package:gstore/page/download/widgets/download_hero_card.dart';

/// 筛选标签文案（[DownloadFilter.downloading] 实际包含下载中/连接中/暂停/
/// 排队/已取消，因此显示为「进行中」）。
String _filterLabel(DownloadFilter filter) {
  switch (filter) {
    case DownloadFilter.all:
      return '全部';
    case DownloadFilter.downloading:
      return '进行中';
    case DownloadFilter.completed:
      return '已完成';
    case DownloadFilter.failed:
      return '失败';
  }
}

IconData _filterIcon(DownloadFilter filter) {
  switch (filter) {
    case DownloadFilter.all:
      return TablerIcons.apps;
    case DownloadFilter.downloading:
      return TablerIcons.download;
    case DownloadFilter.completed:
      return TablerIcons.circle_check;
    case DownloadFilter.failed:
      return TablerIcons.alert_circle;
  }
}

/// 当前文本缩放因子（以 body 14sp 为基准），用于给固定高度的 sliver 头
/// 计算能容纳大字体所需的最小高度。
double _textScaleFactorOf(BuildContext context) {
  final scaler = MediaQuery.textScalerOf(context);
  final scale = scaler.scale(14) / 14;
  if (!scale.isFinite) return 1;
  return scale.clamp(1.0, 3.0).toDouble();
}

double _filterChipHeight(double scale) =>
    AppSpacing.massive + (scale - 1) * 32;

/// 组标题：优先应用信息缓存名称，其次任务 appName，再回退文件名 / resourceId。
String _groupTitle(DownloadTask item, AppInfo? info) {
  final infoName = info?.name.trim() ?? '';
  if (infoName.isNotEmpty) return infoName;
  final appName = item.appName.trim();
  if (appName.isNotEmpty) return appName;
  final fileName = item.fileName.trim();
  if (fileName.isNotEmpty) return fileName;
  final resourceId = item.resourceId.trim();
  if (resourceId.isNotEmpty) return resourceId;
  return '下载任务';
}

/// 多文件组等待态文案：全部 paused → 已暂停；全部 cancelled → 已取消；
/// 混合 → 等待中。
String _waitingStatusLabel(List<DownloadTask> items) {
  var paused = 0;
  var cancelled = 0;
  for (final item in items) {
    if (item.status == DownloadStatusEnum.paused) {
      paused++;
    } else if (item.status == DownloadStatusEnum.cancelled) {
      cancelled++;
    }
  }
  if (cancelled == 0) return '已暂停';
  if (paused == 0) return '已取消';
  return '等待中';
}

IconData _waitingStatusIcon(List<DownloadTask> items) {
  final label = _waitingStatusLabel(items);
  if (label == '已取消') return TablerIcons.circle_x;
  return TablerIcons.player_pause;
}

class DownloadManager extends ConsumerStatefulWidget {
  const DownloadManager({super.key});

  @override
  ConsumerState<DownloadManager> createState() => _DownloadManagerState();
}

class _DownloadManagerState extends ConsumerState<DownloadManager> {
  /// 列表滚动控制器（筛选切换时回到顶部，避免停留在旧偏移）。
  final ScrollController _scrollController = ScrollController();

  /// 是否已经触发过首次加载（转场监听可能被多次 didChangeDependencies 触发）。
  bool _loadStarted = false;

  /// 页面收到分享/外链 URL 时打开「添加下载」弹层；防止重复叠加同一弹层。
  StreamSubscription<String>? _shareIntentSub;
  bool _addSheetOpen = false;

  DownloadManagerNotifier get _notifier =>
      ref.read(downloadManagerProvider.notifier);

  @override
  void initState() {
    super.initState();
    _listenShareIntent();
  }

  /// 监听系统分享/外链进入的下载链接；未监听时系统仍走原浏览器行为。
  void _listenShareIntent() {
    try {
      _shareIntentSub = DownloadShareIntent.watch().listen(
        _onShareIntentUrl,
        onError: (Object error, StackTrace stackTrace) {
          debugPrint('DownloadManager: 分享下载链接监听异常 - $error');
        },
      );
    } catch (error) {
      // EventChannel 未注册/平台不支持时静默降级，不影响下载页使用。
      debugPrint('DownloadManager: 无法监听分享下载链接 - $error');
    }
  }

  void _onShareIntentUrl(String rawUrl) {
    final url = rawUrl.trim();
    if (url.isEmpty || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_openAddSheet(initialUrl: url));
    });
    // addPostFrameCallback 本身不会调度新帧；页面空闲时收到的分享事件需要
    // 显式请求一帧，否则弹层要等到下一次无关重绘才会打开。
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _openAddSheet({String? initialUrl}) async {
    if (_addSheetOpen || !mounted) return;
    _addSheetOpen = true;
    try {
      await showDownloadAddSheet(context, initialUrl: initialUrl);
    } finally {
      _addSheetOpen = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loadAfterTransition();
  }

  /// 首次挂载加载任务（等价原 GetxController.onReady）。
  ///
  /// 列表首帧布局较重（分组卡片 + 固定头部）。如果入场转场还没结束就拉数据，
  /// 数据一到就整页重建 + 布局，和 300ms 的路由动画抢帧，看起来就是卡顿。
  /// 这里监听路由动画，等转场结束再加载；页面直接作为首屏时（动画已完成）
  /// 立即加载。
  void _loadAfterTransition() {
    if (_loadStarted) return;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.status == AnimationStatus.completed) {
      _startLoad();
      return;
    }
    void listener(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      animation.removeStatusListener(listener);
      _startLoad();
    }

    animation.addStatusListener(listener);
  }

  void _startLoad() {
    if (_loadStarted || !mounted) return;
    _loadStarted = true;
    ref.read(downloadManagerProvider.notifier).load();
  }

  @override
  void dispose() {
    final shareSub = _shareIntentSub;
    _shareIntentSub = null;
    if (shareSub != null) unawaited(shareSub.cancel());
    _scrollController.dispose();
    super.dispose();
  }

  /// 批量操作回调统一入口：busy 时忽略，避免重复触发。
  void _runBatch(
    Future<void> Function(DownloadManagerNotifier notifier) action,
  ) {
    if (!mounted) return;
    if (ref.read(downloadManagerProvider).batchBusy) return;
    unawaited(action(ref.read(downloadManagerProvider.notifier)));
  }

  @override
  Widget build(BuildContext context) {
    // 外壳只选择少量结构字段：单任务进度变化（分组/顺序不变）不会重建整页。
    final shell = ref.watch(
      downloadManagerProvider.select(
        (s) => (
          groupKeys: s.effectiveGroupKeys,
          hasLoaded: s.hasLoaded,
          isLoading: s.isLoading,
          errorMessage: s.errorMessage,
          hasData: s.groups.isNotEmpty,
          batchBusy: s.batchBusy,
        ),
      ),
    );

    final firstLoading =
        !shell.hasLoaded && (shell.isLoading || shell.errorMessage == null);
    final firstError = !shell.hasLoaded && shell.errorMessage != null;

    final Widget body;
    if (firstLoading) {
      body = const _DownloadLoadingState();
    } else if (firstError) {
      body = _DownloadErrorState(
        message: shell.errorMessage ?? '加载下载任务失败',
        onRetry: () => unawaited(_notifier.loadTasks(force: true)),
      );
    } else {
      body = _buildLoadedBody(
        context,
        groupKeys: shell.groupKeys,
        hasData: shell.hasData,
        errorMessage: shell.hasLoaded ? shell.errorMessage : null,
      );
    }

    return Scaffold(
      appBar: _buildAppBar(context, batchBusy: shell.batchBusy),
      body: body,
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context, {
    required bool batchBusy,
  }) {
    return AppBar(
      title: const Text('下载管理'),
      actions: [
        IconButton(
          key: const Key('download_add_button'),
          icon: const Icon(TablerIcons.plus),
          tooltip: '添加下载',
          onPressed: () => unawaited(_openAddSheet()),
        ),
        IconButton(
          key: const Key('download_settings_button'),
          icon: const Icon(TablerIcons.settings),
          tooltip: '下载设置',
          onPressed: () => showDownloadSettingsSheet(context),
        ),
        // 批量操作（暂停全部/取消排队/重试失败）+ 清理：放入导航头部，
        // 避免 body 中条件显示整行导致布局跳动。
        PopupMenuButton<String>(
          key: const Key('download_more_menu'),
          icon: const Icon(TablerIcons.dots_vertical),
          tooltip: '更多操作',
          onSelected: (value) {
            if (value == 'pause_all') {
              _runBatch((n) => n.pauseAll());
            } else if (value == 'cancel_queued') {
              _runBatch((n) => n.cancelAllQueued());
            } else if (value == 'retry_failed') {
              _runBatch((n) => n.retryAllFailed());
            } else if (value == 'clear_completed') {
              _runBatch((n) => n.clearCompleted());
            } else if (value == 'clear_all') {
              _runBatch((n) => n.clearAll());
            }
          },
          itemBuilder: (context) =>
              _buildMoreMenuItems(context, batchBusy: batchBusy),
        ),
      ],
    );
  }

  Widget _buildLoadedBody(
    BuildContext context, {
    required List<String> groupKeys,
    required bool hasData,
    required String? errorMessage,
  }) {
    return RefreshIndicator(
      onRefresh: () => _notifier.loadTasks(force: true),
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // 实时吞吐英雄卡：独立 Consumer，只监听 overview 标量。
          const _HeroSliver(),

          // 筛选标签固定在英雄卡下方（内容滚动时保持可见）。
          _FilterHeaderSliver(scrollController: _scrollController),

          if (errorMessage != null)
            SliverToBoxAdapter(
              child: _RefreshErrorBanner(
                message: errorMessage,
                onRetry: () => unawaited(_notifier.loadTasks(force: true)),
              ),
            ),

          // 下载列表
          if (!hasData || groupKeys.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _DownloadEmptyState(
                onAdd: () => unawaited(_openAddSheet()),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.lg + MediaQuery.paddingOf(context).bottom,
              ),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final groupKey = groupKeys[index];
                    return DownloadGroupCard(
                      key: ValueKey(groupKey),
                      groupKey: groupKey,
                    );
                  },
                  childCount: groupKeys.length,
                  findChildIndexCallback: (key) {
                    if (key is ValueKey<String>) {
                      final index = groupKeys.indexOf(key.value);
                      return index < 0 ? null : index;
                    }
                    return null;
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 构建头部"更多操作"菜单项：批量操作（暂停全部/取消排队/重试失败）按存在性
  /// 条件显示，末尾固定清理项。batchBusy 时禁用全部菜单项。
  List<PopupMenuEntry<String>> _buildMoreMenuItems(
    BuildContext context, {
    required bool batchBusy,
  }) {
    final groups = ref.read(downloadManagerProvider).groups;
    final hasDownloading = groups.any((g) => g.any((item) =>
        item.status == DownloadStatusEnum.downloading ||
        item.status == DownloadStatusEnum.connecting));
    final hasQueued = groups
        .any((g) => g.any((item) => item.status == DownloadStatusEnum.queued));
    final hasFailed = groups
        .any((g) => g.any((item) => item.status == DownloadStatusEnum.failed));
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final enabled = !batchBusy;

    PopupMenuItem<String> item({
      required String value,
      required Widget child,
      Key? key,
    }) {
      return PopupMenuItem<String>(
        key: key,
        value: value,
        enabled: enabled,
        child: child,
      );
    }

    return <PopupMenuEntry<String>>[
      if (hasDownloading)
        item(
          key: const ValueKey('download_menu_pause_all'),
          value: 'pause_all',
          child: Row(
            children: [
              Icon(
                TablerIcons.player_pause,
                size: AppTypography.iconLG,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.md),
              Text('暂停全部', style: textTheme.bodyLarge),
            ],
          ),
        ),
      if (hasQueued)
        item(
          key: const ValueKey('download_menu_cancel_queued'),
          value: 'cancel_queued',
          child: Row(
            children: [
              Icon(
                TablerIcons.circle_x,
                size: AppTypography.iconLG,
                color: scheme.error,
              ),
              const SizedBox(width: AppSpacing.md),
              Text('取消排队', style: textTheme.bodyLarge),
            ],
          ),
        ),
      if (hasFailed)
        item(
          key: const ValueKey('download_menu_retry_failed'),
          value: 'retry_failed',
          child: Row(
            children: [
              Icon(
                TablerIcons.refresh,
                size: AppTypography.iconLG,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.md),
              Text('重试失败', style: textTheme.bodyLarge),
            ],
          ),
        ),
      if (hasDownloading || hasQueued || hasFailed) const PopupMenuDivider(),
      item(
        key: const ValueKey('download_menu_clear_completed'),
        value: 'clear_completed',
        child: Row(
          children: [
            Icon(
              TablerIcons.clear_all,
              size: AppTypography.iconLG,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.md),
            Text('清理已完成', style: textTheme.bodyLarge),
          ],
        ),
      ),
      item(
        key: const ValueKey('download_menu_clear_all'),
        value: 'clear_all',
        child: Row(
          children: [
            Icon(
              TablerIcons.trash_x,
              size: AppTypography.iconLG,
              color: scheme.error,
            ),
            const SizedBox(width: AppSpacing.md),
            Text(
              '清空全部',
              style: textTheme.bodyLarge?.copyWith(color: scheme.error),
            ),
          ],
        ),
      ),
    ];
  }
}

/// 静态骨架块（Paperlight 低对比占位，不含无限动画）。
class _SkeletonBlock extends StatelessWidget {
  const _SkeletonBlock({
    required this.height,
    this.width,
    this.radius = AppRadius.xs,
  });

  final double height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// 首次加载占位：静态骨架（英雄卡 + 筛选 + 分组卡片），避免额外动画帧。
class _DownloadLoadingState extends StatelessWidget {
  const _DownloadLoadingState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: '正在加载下载任务',
      child: ListView(
        key: const Key('download_loading_skeleton'),
        padding: AppSpacing.pagePadding,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          // 英雄卡骨架
          Container(
            height: 156,
            padding: AppSpacing.allLG,
            decoration: BoxDecoration(
              color: scheme.surfaceCard,
              borderRadius: AppRadius.allXL,
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _SkeletonBlock(height: 8, width: 8, radius: 4),
                    SizedBox(width: AppSpacing.sm),
                    _SkeletonBlock(height: 12, width: 64),
                    Spacer(),
                    _SkeletonBlock(height: 40, width: 40, radius: 20),
                  ],
                ),
                SizedBox(height: AppSpacing.md),
                _SkeletonBlock(height: 30, width: 128),
                SizedBox(height: AppSpacing.md),
                _SkeletonBlock(height: 28, width: double.infinity, radius: 8),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xxl),
          // 筛选 chips 骨架
          const Row(
            children: [
              _SkeletonBlock(height: 36, width: 76, radius: 999),
              SizedBox(width: AppSpacing.sm),
              _SkeletonBlock(height: 36, width: 88, radius: 999),
              SizedBox(width: AppSpacing.sm),
              _SkeletonBlock(height: 36, width: 88, radius: 999),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          // 分组卡片骨架
          for (var i = 0; i < 3; i++) ...[
            Container(
              padding: AppSpacing.allLG,
              decoration: BoxDecoration(
                color: scheme.surfaceCard,
                borderRadius: AppRadius.allLG,
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _SkeletonBlock(height: 48, width: 48, radius: 12),
                      SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _SkeletonBlock(height: 14, width: 128),
                            SizedBox(height: AppSpacing.sm),
                            _SkeletonBlock(height: 10, width: 72),
                          ],
                        ),
                      ),
                      SizedBox(width: AppSpacing.sm),
                      _SkeletonBlock(height: 24, width: 60, radius: 999),
                    ],
                  ),
                  SizedBox(height: AppSpacing.md),
                  _SkeletonBlock(height: 6, width: double.infinity, radius: 999),
                  SizedBox(height: AppSpacing.sm),
                  _SkeletonBlock(height: 10, width: 160),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
      ),
    );
  }
}

/// 首次加载失败态：错误提示 + 重试按钮。
class _DownloadErrorState extends StatelessWidget {
  const _DownloadErrorState({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      key: const Key('download_error_state'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: AppSpacing.huge * 2,
              height: AppSpacing.huge * 2,
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                shape: BoxShape.circle,
              ),
              child: Icon(
                TablerIcons.alert_circle,
                size: AppTypography.iconXXL,
                color: scheme.error,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '加载下载任务失败',
              textAlign: TextAlign.center,
              style: text.titleLarge?.copyWith(
                color: scheme.onSurface,
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpacing.xl),
            FilledButton.icon(
              key: const Key('download_retry_button'),
              onPressed: onRetry,
              icon: const Icon(TablerIcons.refresh, size: AppTypography.iconLG),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 已有旧数据时刷新失败：轻量错误条，不清空现有列表。
class _RefreshErrorBanner extends StatelessWidget {
  const _RefreshErrorBanner({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      key: const Key('download_refresh_error'),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: AppRadius.allMD,
        ),
        child: Row(
          children: [
            Icon(
              TablerIcons.alert_triangle,
              size: AppTypography.iconSM,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: onRetry,
              child: Text(
                '重试',
                style: text.labelLarge?.copyWith(
                  color: scheme.onErrorContainer,
                  fontWeight: AppTypography.weightSemiBold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 空状态：Paperlight 克制插画（主色容器 + 图标，零阴影零渐变）。
class _DownloadEmptyState extends StatelessWidget {
  const _DownloadEmptyState({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      key: const Key('download_empty_state'),
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: AppSpacing.huge * 2 + AppSpacing.lg,
              height: AppSpacing.huge * 2 + AppSpacing.lg,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primaryContainer.withValues(alpha: 0.55),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.16),
                ),
              ),
              alignment: Alignment.center,
              child: Container(
                width: AppSpacing.huge + AppSpacing.xxl,
                height: AppSpacing.huge + AppSpacing.xxl,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.surfaceCard,
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Icon(
                  TablerIcons.download,
                  size: AppTypography.iconXXL,
                  color: scheme.primary,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            Text(
              '暂无下载记录',
              style: text.titleLarge?.copyWith(color: scheme.onSurface),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '下载的应用会显示在这里',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton.icon(
              key: const Key('download_add_empty_button'),
              onPressed: onAdd,
              icon: const Icon(TablerIcons.plus, size: AppTypography.iconLG),
              label: const Text('添加下载'),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '支持 HTTP/HTTPS 直链与系统分享导入',
              textAlign: TextAlign.center,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// 实时吞吐英雄卡区域：只 select effectiveOverview 的标量记录。
class _HeroSliver extends ConsumerWidget {
  const _HeroSliver();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(
      downloadManagerProvider.select((s) {
        final o = s.effectiveOverview;
        return (
          hasTasks: o.hasTasks,
          speedBps: o.totalSpeedBps,
          active: o.active,
          queued: o.queued,
          completed: o.completed,
          failed: o.failed,
          waiting: o.waiting,
          canPause: o.canPause,
          canResume: o.canResume,
        );
      }),
    );
    if (!overview.hasTasks) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final scale = _textScaleFactorOf(context);
    final cardMax = 226 + (scale - 1) * 140;
    final cardMin = 66 + (scale - 1) * 36;

    void pauseAll() {
      if (ref.read(downloadManagerProvider).batchBusy) return;
      unawaited(ref.read(downloadManagerProvider.notifier).pauseAll());
    }

    void resumeAll() {
      if (ref.read(downloadManagerProvider).batchBusy) return;
      unawaited(ref.read(downloadManagerProvider.notifier).resumeAll());
    }

    return SliverPersistentHeader(
      pinned: true,
      delegate: _DownloadHeroHeaderDelegate(
        overview: DownloadOverview(
          totalSpeedBps: overview.speedBps,
          active: overview.active,
          queued: overview.queued,
          completed: overview.completed,
          failed: overview.failed,
          waiting: overview.waiting,
        ),
        maxExtent: _DownloadHeroHeaderDelegate.outerTop +
            cardMax +
            _DownloadHeroHeaderDelegate.outerBottom,
        minExtent: _DownloadHeroHeaderDelegate.outerTop +
            cardMin +
            _DownloadHeroHeaderDelegate.outerBottom,
        onPauseAll: pauseAll,
        onResumeAll: resumeAll,
      ),
    );
  }
}

/// 筛选条头部：动态高度适配大字体。
class _FilterHeaderSliver extends StatelessWidget {
  const _FilterHeaderSliver({required this.scrollController});

  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scale = _textScaleFactorOf(context);
    final chipHeight = _filterChipHeight(scale);
    final extent = chipHeight + AppSpacing.md;
    return SliverPersistentHeader(
      pinned: true,
      delegate: _FixedHeaderDelegate(
        extent: extent,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
          ),
          child: Column(
            children: [
              SizedBox(
                height: chipHeight,
                child: _FilterChipsBar(scrollController: scrollController),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
          ),
        ),
      ),
    );
  }
}

/// 筛选 chips：只 select 当前 filter 与 effectiveFilterCounts。
class _FilterChipsBar extends ConsumerWidget {
  const _FilterChipsBar({required this.scrollController});

  final ScrollController scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selection = ref.watch(
      downloadManagerProvider.select(
        (s) => (filter: s.filter, counts: s.effectiveFilterCounts),
      ),
    );
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final currentFilter = selection.filter;
    final counts = selection.counts;

    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      children: [
        for (final filter in DownloadFilter.values)
          _buildChip(
            context,
            ref,
            filter,
            currentFilter: currentFilter,
            counts: counts,
            scheme: scheme,
            text: text,
          ),
      ],
    );
  }

  Widget _buildChip(
    BuildContext context,
    WidgetRef ref,
    DownloadFilter filter, {
    required DownloadFilter currentFilter,
    required Map<DownloadFilter, int> counts,
    required ColorScheme scheme,
    required TextTheme text,
  }) {
    final isSelected = currentFilter == filter;
    final count = counts[filter] ?? 0;
    final label = _filterLabel(filter);
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.sm),
      child: Center(
        child: FilterChip(
          key: ValueKey('download_filter_${filter.name}'),
          showCheckmark: false,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _filterIcon(filter),
                size: AppTypography.iconSM,
                color: isSelected
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(label),
              const SizedBox(width: AppSpacing.xs),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? scheme.primary.withValues(alpha: 0.14)
                      : scheme.surfaceRaised,
                  borderRadius: AppRadius.allCircle,
                ),
                child: Text(
                  '$count',
                  style: AppTypography.tabular(
                    (text.labelSmall ?? const TextStyle()).copyWith(
                      color: isSelected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      fontWeight: AppTypography.weightSemiBold,
                    ),
                  ),
                ),
              ),
            ],
          ),
          selected: isSelected,
          onSelected: (_) {
            if (filter == currentFilter) return;
            ref.read(downloadManagerProvider.notifier).setFilter(filter);
            // 筛选后内容变化，直接回到顶部（英雄卡恢复完整模式）。
            if (scrollController.hasClients) {
              scrollController.jumpTo(0);
            }
          },
          selectedColor: scheme.primaryContainer,
          backgroundColor: scheme.surfaceCard,
          shape: const StadiumBorder(),
          side: BorderSide(
            color: isSelected
                ? scheme.primary.withValues(alpha: 0.4)
                : scheme.outlineVariant.withValues(alpha: 0.55),
          ),
          labelStyle: text.labelLarge?.copyWith(
            color: isSelected
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
            fontWeight: isSelected
                ? AppTypography.weightSemiBold
                : AppTypography.weightMedium,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
        ),
      ),
    );
  }
}

/// 单个下载分组卡片：按 groupKey 独立 select，任务进度变化只重建所属组。
class DownloadGroupCard extends ConsumerStatefulWidget {
  const DownloadGroupCard({
    super.key,
    required this.groupKey,
  });

  final String groupKey;

  /// 测试接缝：记录分组卡片 build 次数，验证局部重建。
  @visibleForTesting
  static void Function(String groupKey)? onGroupBuildForTest;

  @override
  ConsumerState<DownloadGroupCard> createState() => _DownloadGroupCardState();
}

class _DownloadGroupCardState extends ConsumerState<DownloadGroupCard> {
  bool _expanded = false;

  void _toggle() {
    setState(() => _expanded = !_expanded);
  }

  void _runServiceAction(
    Future<void> Function(DownloadManagerNotifier notifier) action,
  ) {
    if (!mounted) return;
    unawaited(action(ref.read(downloadManagerProvider.notifier)));
  }

  @override
  Widget build(BuildContext context) {
    DownloadGroupCard.onGroupBuildForTest?.call(widget.groupKey);

    final items = ref.watch(
      downloadManagerProvider.select((s) => s.groupFor(widget.groupKey)),
    );
    final summary = ref.watch(
      downloadManagerProvider
          .select((s) => s.groupSummaryFor(widget.groupKey)),
    );
    final appId = items.isEmpty ? '' : items.first.appId;
    final info = ref.watch(
      downloadManagerProvider.select((s) => s.cachedAppInfo(appId)),
    );
    final missingFileIds = ref.watch(
      downloadManagerProvider.select((s) => s.missingFileIds),
    );
    if (items.isEmpty) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final isMulti = items.length > 1;
    final isExpanded = _expanded;

    final expandedBody = (!isMulti || isExpanded)
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 文件行：多文件组点击卡片头展开显示；单文件组直接显示
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                    indent: AppSpacing.lg,
                    endIndent: AppSpacing.lg,
                  ),
                _buildDownloadItem(
                  context,
                  items[i],
                  showFileName: isMulti,
                  missingFileIds: missingFileIds,
                ),
              ],
            ],
          )
        : _buildGroupSummary(
            context,
            items,
            summary,
          );

    // 外层 PressableScale 仅做按压反馈；多文件组展开/收起由内部 header
    // GestureDetector 承接，单文件组无点击动作。
    return PressableScale(
      child: AppCard(
        key: ValueKey('download_card_${widget.groupKey}'),
        // 单文件组整卡可点击 → 下载详情；多文件组由头部负责展开/收起。
        onTap: isMulti
            ? null
            : () => showDownloadDetailSheet(context, items.first),
        // 关闭长按/按压水波纹与高亮，避免出现“长按阴影”效果。
        // Colors.transparent 仅用于关闭按压反馈，非语义色。
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        margin: const EdgeInsets.only(bottom: AppSpacing.md),
        padding: EdgeInsets.zero,
        borderRadius: BorderRadius.circular(AppRadius.radiusCard),
        border: AppBorders.all(
          context,
          color: scheme.outlineVariant.withValues(alpha: 0.6),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 卡片首行：图标 + 应用名 + 版本 + 聚合状态徽标 + 展开箭头
            _buildGroupHeader(
              context,
              items,
              info,
              summary: summary,
              isExpanded: isExpanded,
              missingFileIds: missingFileIds,
            ),

            // 折叠区：收起显示组聚合摘要、展开显示组内每条文件行，二者互斥。
            // 仅多文件组使用 AnimatedSize，单文件组直接渲染。
            if (isMulti)
              AnimatedSize(
                duration: AppMotion.medium,
                curve: AppMotion.standard,
                alignment: Alignment.topCenter,
                child: expandedBody,
              )
            else
              expandedBody,
          ],
        ),
      ),
    );
  }

  /// 多文件组收起时的聚合摘要：进度条（可下载时）+ 状态/计数/大小一行。
  ///
  /// 按聚合状态分形态，保证收起时也能看出「几个文件、下到哪了、有没有失败」：
  /// - 下载中：聚合进度条 + 合计速度 + 已完成计数 + 剩余时间
  /// - 排队/等待：进度条（有已下字节时）+ 状态文案 + 已完成计数
  /// - 失败：已完成数 + 失败数（红）+「重试失败」快捷按钮
  /// - 全部完成：总大小 + 来源渠道 + 已删除提示（安装统一在详情页操作）
  Widget _buildGroupSummary(
    BuildContext context,
    List<DownloadTask> items,
    DownloadGroupSummary summary,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final statuses = Theme.of(context).statusColors;
    final failedItems = items
        .where((item) => item.status == DownloadStatusEnum.failed)
        .toList();

    final action = switch (summary.kind) {
      DownloadGroupKind.failed when failedItems.isNotEmpty => _actionButton(
          context,
          label: '重试失败',
          icon: TablerIcons.refresh,
          onPressed: () => unawaited(_retryFailedInGroup(failedItems)),
        ),
      _ => null,
    };

    // (文案, 图标, 颜色覆盖)
    final metas = <(String, IconData?, Color?)>[];
    switch (summary.kind) {
      case DownloadGroupKind.downloading:
        if (summary.speedBps > 0) {
          metas.add(
              ('合计 ${formatSpeed(summary.speedBps)}', TablerIcons.gauge, null));
        }
        metas.add(('${summary.completed}/${summary.total} 已完成', null, null));
        if ((summary.etaSec ?? 0) > 0) {
          metas.add((formatDuration(summary.etaSec!), TablerIcons.clock, null));
        }
      case DownloadGroupKind.queued:
        metas.add(('等待下载槽位', TablerIcons.playlist, null));
        metas.add(('${summary.completed}/${summary.total} 已完成', null, null));
      case DownloadGroupKind.waiting:
        metas.add((
          _waitingStatusLabel(items),
          _waitingStatusIcon(items),
          null,
        ));
        metas.add(('${summary.completed}/${summary.total} 已完成', null, null));
      case DownloadGroupKind.failed:
        if (summary.completed > 0) {
          metas.add((
            '${summary.completed} 个已完成',
            TablerIcons.circle_check,
            statuses.success,
          ));
        }
        metas.add((
          '${summary.failed} 个失败',
          TablerIcons.alert_circle_filled,
          scheme.error
        ));
      case DownloadGroupKind.completed:
        if (summary.totalBytes > 0) {
          metas.add((
            formatBytes(summary.totalBytes),
            TablerIcons.folder,
            null,
          ));
        }
        final channel = inferChannelLabel(items.first.url);
        if (channel != null) {
          metas.add((channel, TablerIcons.building_store, null));
        }
    }
    if (summary.deleted > 0) {
      metas.add((
        '${summary.deleted} 个文件已删除',
        TablerIcons.trash,
        scheme.error,
      ));
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (summary.hasProgress)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Semantics(
                label: '下载进度',
                value: '${(summary.progress * 100).round()}%',
                child: ClipRRect(
                  borderRadius: AppRadius.allCircle,
                  child: LinearProgressIndicator(
                    value: summary.progress,
                    minHeight: AppSpacing.xs + 2,
                    backgroundColor: scheme.surfaceContainerHighest,
                    color: summary.kind == DownloadGroupKind.failed
                        ? scheme.error
                        : scheme.primary,
                  ),
                ),
              ),
            ),
          Row(
            children: [
              // 点摘要文字区也能展开（右侧按钮单独响应自己的点击）
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggle,
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (var i = 0; i < metas.length; i++) ...[
                        if (i > 0)
                          Text(
                            '·',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.outline),
                          ),
                        _metaChip(
                          context,
                          metas[i].$1,
                          icon: metas[i].$2,
                          color: metas[i].$3,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (action != null) ...[
                const SizedBox(width: AppSpacing.sm),
                action,
              ],
            ],
          ),
        ],
      ),
    );
  }

  /// 折叠摘要里的元信息（小号图标 + 次要文字色）
  Widget _metaChip(
    BuildContext context,
    String text, {
    IconData? icon,
    Color? color,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final tint = color ?? scheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: AppTypography.iconSM, color: tint),
          const SizedBox(width: AppSpacing.xs),
        ],
        Text(
          text,
          style: AppTypography.tabular(
            (Theme.of(context).textTheme.bodySmall ?? const TextStyle())
                .copyWith(color: tint),
          ),
        ),
      ],
    );
  }

  /// 重试组内全部失败任务
  Future<void> _retryFailedInGroup(List<DownloadTask> failed) async {
    final notifier = ref.read(downloadManagerProvider.notifier);
    for (final item in failed) {
      await notifier.retryDownload(item);
    }
  }

  /// 卡片首行：应用图标 + 应用名 + 版本 + 状态徽标（多文件组用聚合状态）
  Widget _buildGroupHeader(
    BuildContext context,
    List<DownloadTask> items,
    AppInfo? info, {
    required DownloadGroupSummary summary,
    required bool isExpanded,
    required Set<int> missingFileIds,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final appName = _groupTitle(items.first, info);
    final isMulti = summary.isMulti;
    final version = items.first.version.trim();
    final subtitle = isMulti
        ? (version.isEmpty
            ? '共 ${summary.total} 个文件'
            : '$version · 共 ${summary.total} 个文件')
        : version;

    final header = Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md + AppSpacing.xs / 2,
        AppSpacing.lg,
        isMulti ? AppSpacing.sm : AppSpacing.xs,
      ),
      child: Row(
        children: [
          _buildGroupIcon(
            context,
            items,
            info,
            appName: appName,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  appName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: AppTypography.weightSemiBold,
                      ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          // 多文件组用聚合状态徽标（只看第一条会把组内失败藏起来）
          if (isMulti)
            _buildGroupStatusBadge(context, items, summary)
          else
            _buildStatusBadge(context, items[0], missingFileIds),
          // 多文件组：展开指示（箭头随展开状态旋转过渡）
          if (isMulti) ...[
            const SizedBox(width: AppSpacing.xs),
            AnimatedRotation(
              turns: isExpanded ? 0.5 : 0.0,
              duration: AppMotion.fast,
              curve: AppMotion.standard,
              child: Icon(
                TablerIcons.chevron_down,
                size: AppTypography.iconMD,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );

    // 单文件组无需展开，直接显示
    if (!isMulti) return header;

    // 多文件组：点击卡片头展开/收起文件行
    return Semantics(
      button: true,
      expanded: isExpanded,
      label: '$appName，共 ${summary.total} 个文件',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggle,
        child: header,
      ),
    );
  }

  /// 多文件组的聚合状态徽标：展示整组状态而不是组内第一条。
  Widget _buildGroupStatusBadge(
    BuildContext context,
    List<DownloadTask> items,
    DownloadGroupSummary summary,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final statuses = Theme.of(context).statusColors;
    // 整组都已完成但文件全部被删 → 与单条一致的"已删除"警示
    if (summary.allCompleted && summary.deleted == summary.total) {
      return _statusChip(context, label: '已删除', color: scheme.error);
    }
    final (label, color) = switch (summary.kind) {
      DownloadGroupKind.downloading => ('下载中', scheme.primary),
      DownloadGroupKind.completed => ('已完成', statuses.success),
      DownloadGroupKind.failed => ('失败', scheme.error),
      DownloadGroupKind.queued => ('排队中', statuses.warning),
      DownloadGroupKind.waiting => (
          _waitingStatusLabel(items),
          scheme.onSurfaceVariant,
        ),
    };
    return _statusChip(context, label: label, color: color);
  }

  /// 是否通用文件任务（手动添加/非应用下载）：`kind == 'file'` 或旧数据中
  /// 无 appId 且无 kind 的通用文件。
  static bool _isGenericFileTask(DownloadTask task) {
    final kind = task.kind.trim();
    return kind == 'file' || (kind.isEmpty && task.appId.trim().isEmpty);
  }

  /// 构建组头图标：通用文件组用文件类型图标，其它保持应用图标。
  Widget _buildGroupIcon(
    BuildContext context,
    List<DownloadTask> items,
    AppInfo? info, {
    required String appName,
  }) {
    final first = items.first;
    final isGenericFile =
        items.isNotEmpty && items.every(_isGenericFileTask);
    if (isGenericFile) {
      return DownloadFileTypeIcon(
        fileName: first.fileName,
        filePath: first.filePath,
        size: AppSpacing.massive,
        completed: first.isCompleted,
      );
    }
    return _buildAppIcon(
      context,
      info,
      appId: first.appId,
      appName: appName,
    );
  }

  /// 构建应用图标：优先本地/网络图标，缺失时回退已安装应用图标或首字母头像。
  Widget _buildAppIcon(
    BuildContext context,
    AppInfo? info, {
    required String appId,
    required String appName,
  }) {
    return DownloadAppIcon(
      appId: appId,
      appName: appName,
      iconUrl: info?.icon,
      size: AppSpacing.massive,
    );
  }

  /// 构建下载项（文件行）。
  ///
  /// - 单文件组不再重复显示文件名（应用名/版本已在卡片头）；
  /// - 整行点击 → 下载详情 sheet；
  /// - 只保留进行中状态的主操作（暂停/继续/取消/重试），安装按钮已移除。
  Widget _buildDownloadItem(
    BuildContext context,
    DownloadTask downStatus, {
    required bool showFileName,
    required Set<int> missingFileIds,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final action = _buildPrimaryAction(context, downStatus, missingFileIds);

    return Semantics(
      button: true,
      label: '${downStatus.fileName} 下载详情',
      child: GestureDetector(
        key: Key(
          'download_item_${downStatus.id ?? downStatus.fileName}',
        ),
        behavior: HitTestBehavior.opaque,
        onTap: () => showDownloadDetailSheet(context, downStatus),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.md + AppSpacing.xs / 2,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 多文件组才有必要显示文件名（单文件时与应用名重复）
              if (showFileName) ...[
                Text(
                  downStatus.fileName,
                  style: text.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: AppTypography.weightMedium,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              // 进度/大小 + 圆形暂停/继续/重试/取消按钮（图标更轻，不再占一整行）
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: _buildTransferMeta(
                      context,
                      downStatus,
                      missingFileIds,
                    ),
                  ),
                  if (action != null) ...[
                    const SizedBox(width: AppSpacing.md),
                    action,
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 主操作（由 download_status_utils.dart 的 primaryActionFor 决定）。
  ///
  /// 列表项不提供「安装」（已完成项的卡片保持纯展示，点击查看详情）；
  /// 文件已被外部删除时返回 null；其余状态用圆形图标按钮。
  Widget? _buildPrimaryAction(
    BuildContext context,
    DownloadTask item,
    Set<int> missingFileIds,
  ) {
    if (isCompletedFileMissing(item, missingFileIds)) {
      return null;
    }

    final action = primaryActionFor(item);
    if (action == null || action == DownloadAction.install) return null;

    final scheme = Theme.of(context).colorScheme;
    final (label, icon, color) = switch (action) {
      DownloadAction.pause => ('暂停', TablerIcons.player_pause, null),
      DownloadAction.resume => ('继续', TablerIcons.player_play, null),
      DownloadAction.retry => ('重试', TablerIcons.refresh, null),
      DownloadAction.install => ('安装', TablerIcons.device_mobile_down, null),
      DownloadAction.cancel => ('取消', TablerIcons.circle_x, scheme.error),
    };
    final VoidCallback onPressed;
    switch (action) {
      case DownloadAction.pause:
        onPressed = () => _runServiceAction(
              (notifier) => notifier.pauseDownload(item),
            );
      case DownloadAction.resume:
        onPressed = () => _runServiceAction(
              (notifier) => notifier.resumeDownload(item),
            );
      case DownloadAction.retry:
        onPressed = () => _runServiceAction(
              (notifier) => notifier.retryDownload(item),
            );
      case DownloadAction.install:
        onPressed = () => _runServiceAction(
              (notifier) => notifier.installApp(item),
            );
      case DownloadAction.cancel:
        onPressed = () => _runServiceAction(
              (notifier) => notifier.cancelDownload(item),
            );
    }

    return DownloadRoundActionButton(
      icon: icon,
      tooltip: label,
      onPressed: onPressed,
      color: color,
    );
  }

  /// 卡片内统一的紧凑操作按钮（文件行主操作与折叠摘要快捷动作共用同一视觉规格）
  Widget _actionButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return FilledButton.tonalIcon(
      onPressed: onPressed,
      icon: Icon(icon, size: AppTypography.iconSM),
      label: Text(label),
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
              fontWeight: AppTypography.weightMedium,
            ),
        shape: const StadiumBorder(),
      ),
    );
  }

  /// 构建状态标签（颜色全部取自主题）
  /// [missingFileIds] 已完成但文件已被外部删除的任务 id（命中显示"已删除"）
  Widget _buildStatusBadge(
    BuildContext context,
    DownloadTask item,
    Set<int> missingFileIds,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final statuses = Theme.of(context).statusColors;
    final missing = isCompletedFileMissing(item, missingFileIds);
    final label = downloadStatusLabel(item, missing: missing);
    final color = switch (item.status) {
      DownloadStatusEnum.downloading || DownloadStatusEnum.connecting =>
        scheme.primary,
      DownloadStatusEnum.completed =>
        missing ? scheme.error : statuses.success,
      DownloadStatusEnum.failed => scheme.error,
      DownloadStatusEnum.queued => statuses.warning,
      DownloadStatusEnum.paused || DownloadStatusEnum.cancelled =>
        scheme.onSurfaceVariant,
    };

    return _statusChip(context, label: label, color: color);
  }

  /// 状态徽标外观：圆点 + 文本，浅色底 + 同色描边（非 Material Chip）
  Widget _statusChip(
    BuildContext context, {
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs / 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: AppRadius.allCircle,
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: AppSpacing.xs + 2,
            height: AppSpacing.xs + 2,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: (Theme.of(context).textTheme.labelSmall ?? const TextStyle())
                .copyWith(
                  color: color,
                  fontWeight: AppTypography.weightSemiBold,
                ),
          ),
        ],
      ),
    );
  }

  /// 文件行传输信息：进度条（可下载时）+ 一行「已下载/总量 … 速度/剩余/百分比」。
  ///
  /// 完成后只保留文件总大小，避免 100% 等多余信息。
  Widget _buildTransferMeta(
    BuildContext context,
    DownloadTask data,
    Set<int> missingFileIds,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final isDownloading = data.status == DownloadStatusEnum.downloading;
    final isFailed = data.status == DownloadStatusEnum.failed ||
        isCompletedFileMissing(data, missingFileIds);
    final hasTotal = data.total > 0;
    final progress =
        hasTotal ? (data.received / data.total).clamp(0.0, 1.0) : 0.0;
    final isComplete = hasTotal && data.received >= data.total;
    final percent = (progress * 100).toInt();

    final rightParts = <String>[
      if (isDownloading && data.speedBps > 0) formatSpeed(data.speedBps),
      if (isDownloading && (data.etaSec ?? 0) > 0) formatDuration(data.etaSec!),
      if (hasTotal && !isComplete) '$percent%',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasTotal && !isComplete) ...[
          Semantics(
            label: '下载进度',
            value: '$percent%',
            child: ClipRRect(
              borderRadius: AppRadius.allCircle,
              child: LinearProgressIndicator(
                value: progress,
                minHeight: AppSpacing.xs + 2,
                backgroundColor: scheme.surfaceContainerHighest,
                color: isFailed ? scheme.error : scheme.primary,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        Row(
          children: [
            Expanded(
              child: hasTotal
                  ? Text(
                      isComplete
                          ? formatBytes(data.total)
                          : '${formatBytes(data.received)} / '
                              '${formatBytes(data.total)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.tabular(
                        (text.bodySmall ?? const TextStyle()).copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (rightParts.isNotEmpty) ...[
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text(
                  rightParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: AppTypography.tabular(
                    (text.bodySmall ?? const TextStyle()).copyWith(
                      color: isFailed
                          ? scheme.error
                          : (isDownloading
                              ? scheme.primary
                              : scheme.onSurfaceVariant),
                      fontWeight: AppTypography.weightMedium,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// 实时吞吐英雄卡的 pinned sliver 头：高度随滚动偏移连续收缩。
///
/// 折叠进度 t 直接由 [shrinkOffset] 计算（不是阈值切换），卡片内容再按 t
/// 连续压扁/淡出，因此动画完全跟手。
class _DownloadHeroHeaderDelegate extends SliverPersistentHeaderDelegate {
  _DownloadHeroHeaderDelegate({
    required this.overview,
    required this.maxExtent,
    required this.minExtent,
    required this.onPauseAll,
    required this.onResumeAll,
  });

  static const double outerTop = AppSpacing.sm;
  static const double outerBottom = AppSpacing.md;

  final DownloadOverview overview;
  final VoidCallback onPauseAll;
  final VoidCallback onResumeAll;

  @override
  final double maxExtent;

  @override
  final double minExtent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final available =
        (maxExtent - shrinkOffset).clamp(minExtent, maxExtent).toDouble();
    final t = ((maxExtent - available) / (maxExtent - minExtent))
        .clamp(0.0, 1.0)
        .toDouble();

    return SizedBox(
      height: available,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceCanvas,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            outerTop,
            AppSpacing.lg,
            outerBottom,
          ),
          child: DownloadHeroCard(
            speedBps: overview.totalSpeedBps,
            active: overview.active,
            queued: overview.queued,
            completed: overview.completed,
            failed: overview.failed,
            waiting: overview.waiting,
            canPause: overview.canPause,
            canResume: overview.canResume,
            onPauseAll: onPauseAll,
            onResumeAll: onResumeAll,
            collapse: t,
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _DownloadHeroHeaderDelegate oldDelegate) {
    return oldDelegate.maxExtent != maxExtent ||
        oldDelegate.minExtent != minExtent ||
        oldDelegate.overview.totalSpeedBps != overview.totalSpeedBps ||
        oldDelegate.overview.active != overview.active ||
        oldDelegate.overview.queued != overview.queued ||
        oldDelegate.overview.completed != overview.completed ||
        oldDelegate.overview.failed != overview.failed ||
        oldDelegate.overview.waiting != overview.waiting ||
        oldDelegate.overview.canPause != overview.canPause ||
        oldDelegate.overview.canResume != overview.canResume ||
        oldDelegate.onPauseAll != onPauseAll ||
        oldDelegate.onResumeAll != onResumeAll;
  }
}

/// 固定高度的 pinned sliver 头（筛选 chips 用）。
class _FixedHeaderDelegate extends SliverPersistentHeaderDelegate {
  _FixedHeaderDelegate({required this.extent, required this.child});

  final double extent;
  final Widget child;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox(
      height: extent,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceCanvas,
        child: child,
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _FixedHeaderDelegate oldDelegate) {
    return oldDelegate.extent != extent || oldDelegate.child != child;
  }
}
