import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/page/detail/widgets.dart';
import 'package:installed_apps/installed_apps.dart';
import 'logic.dart';
import 'state.dart';

class DetailPage extends ConsumerStatefulWidget {
  const DetailPage({super.key});

  /// 测试计数：整页根 `build` 次数。
  ///
  /// 用于证明「下载进度 tick 不重建整页」——修复前每个进度 tick 会因根节点
  /// `ref.watch(detailStateProvider)` 失效而 +1，修复后保持 +0。
  @visibleForTesting
  static int debugBuildCount = 0;

  /// 测试计数：FAB/进度区 `_buildFab` 次数。
  ///
  /// 进度区经独立 [ValueNotifier]（`state.downloadProgressRevision`）驱动，
  /// 进度 tick 时只重建此处，不重建整页。
  @visibleForTesting
  static int debugProgressBuildCount = 0;

  @override
  ConsumerState<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends ConsumerState<DetailPage>
    with SingleTickerProviderStateMixin {
  /// 页面逻辑（每 push 独立实例）。
  ///
  /// 详情页是"每 push 独立状态"语义：Riverpod 下 [detailStateProvider] 为
  /// autoDispose，页面 pop、状态 provider 无监听即自动销毁，下一次 push 拿到
  /// 全新状态（等价旧实现「dispose 时显式删除控制器」）。
  DetailLogic? _logicCached;
  DetailLogic get logic => _logicCached!;

  /// 所属路由的入场动画（用于把首屏正文渲染放到转场结束后）。
  Animation<double>? _routeAnimation;

  /// 路由入场动画是否已结束。
  ///
  /// 详情数据（尤其本地库/缓存/近瞬时响应）可能在 push 转场还在进行时到达；
  /// 若此时立刻构建 AppInfoSection / DownloadsSection / README 等高成本子树，
  /// 会与转场动画抢占同一帧预算，造成进入卡顿。转场未完成时 Header 只渲染
  /// 路由请求快照，正文用占位骨架，等动画 completed 后再一次性填充真实数据。
  bool _routeTransitionCompleted = false;

  /// 初始绑定路由时是否存在入场转场（路由页而非无转场的首页）。
  bool _hadRouteTransition = false;

  /// 详情正文章节的共享入场进度（只播一次；滚动到后续懒挂载区块时不重播）。
  late final AnimationController _sectionRevealController;

  bool _sectionRevealStarted = false;

  @override
  void initState() {
    super.initState();
    _sectionRevealController = AnimationController(
      vsync: this,
      duration: AppMotion.medium,
    );
    // 与状态 provider（autoDispose ChangeNotifier 状态）绑定同一实例；
    // 页面自身持有逻辑实例，start 顺延到首帧后（等价原 GetX onReady post-frame）。
    _logicCached = DetailLogic(state: ref.read(detailStateProvider));
    Future.microtask(() {
      if (!mounted) return;
      logic.start();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindRouteAnimation(notify: false);
  }

  /// 绑定当前路由动画，并把「首帧离屏测量」与真实转场区分开。
  ///
  /// ModalRoute 首帧为了 Hero 测量会处于 offstage，此时 `route.animation`
  /// 是代理到 `kAlwaysCompleteAnimation` 的占位值（status=completed），
  /// 不能据此认为转场已结束；等首帧 post-frame 解除 offstage 后再读真实状态。
  void _bindRouteAnimation({required bool notify}) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
      _routeAnimation = animation;
    }
    if (route == null || animation == null) {
      _applyRouteTransitionCompleted(true, notify: notify);
      return;
    }
    if (route.offstage) {
      _hadRouteTransition = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _bindRouteAnimation(notify: true);
      });
      return;
    }
    if (animation.status == AnimationStatus.completed) {
      _applyRouteTransitionCompleted(true, notify: notify);
      return;
    }
    _hadRouteTransition = true;
    // 转场进行中：只监听状态变化（completed 一次），不逐帧重建页面。
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = animation;
    animation.addStatusListener(_onRouteAnimationStatus);
    _applyRouteTransitionCompleted(false, notify: notify);
  }

  void _applyRouteTransitionCompleted(bool value, {required bool notify}) {
    if (_routeTransitionCompleted == value) return;
    if (notify && mounted) {
      setState(() => _routeTransitionCompleted = value);
    } else {
      _routeTransitionCompleted = value;
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _routeTransitionCompleted) {
      return;
    }
    if (!mounted) return;
    // 首帧 offstage 的占位动画、或 ProxyAnimation 切换父动画时可能误报
    // completed；只有路由已在台且动画值确实走到终态才算转场真正结束。
    final route = ModalRoute.of(context);
    if (route == null || route.offstage) return;
    if ((_routeAnimation?.value ?? 1.0) < 1.0) return;
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    setState(() => _routeTransitionCompleted = true);
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _sectionRevealController.dispose();
    _logicCached?.shutdown();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    DetailPage.debugBuildCount++;
    final logic = this.logic;
    // 任一「非下载进度」状态字段变更（channel 写入 / loadDetail / setActionBusy
    // 等）→ ref.watch 触发整页重建，等价原 Obx 覆盖范围。
    // 下载进度**不**经此 provider 通知：进度写入 state.currentDownload 时只递增
    // state.downloadProgressRevision（独立 ValueNotifier），由下方 FAB 的
    // ValueListenableBuilder 消费 → 进度 tick 不重建整页（滑动卡顿修复）。
    final state = ref.watch(detailStateProvider);
    // go_router extra（等价原路由 arguments）→ logic（start 前设置，幂等）
    logic.setRouteExtra(goRouterExtraOf(context));
    // UI 上下文注入（channel 回调驱动选择器/弹窗时消费）
    logic.setContext(context);

    return Scaffold(
      appBar: _buildAppBar(context, logic, state),
      body: state.errorMessage.isNotEmpty
          ? _buildErrorBody(context, logic, state)
          : _buildBody(context, logic, state),
      // 进度区独立订阅进度修订号：只有此子树随进度 tick 重建。
      floatingActionButton: ValueListenableBuilder<int>(
        valueListenable: state.downloadProgressRevision,
        builder: (context, _, __) => _buildFab(context, logic, state),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
  ) {
    return AppBar(
      title: Builder(builder: (context) {
        // 转场未完成时只展示路由请求快照，避免数据早到时 AppBar 标题在转场中跳变。
        final title = _routeTransitionCompleted
            ? state.displayName
            : state.requestName;
        if (title.isEmpty) return const SizedBox();

        return Text(
          title,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        );
      }),
      actions: [
        // 更多：分类标签编辑 + 动作宫格（完善应用信息 / 项目主页等）；
        // JS 慢操作（切版本/切 UA 等）进行中 → 忙碌 spinner 禁点，
        // 消除「选择器已关、refreshDetail 未到」的无反馈死窗口
        if (state.actionBusy) ...[
          IconButton(
            onPressed: null,
            tooltip: state.actionBusyLabel.isNotEmpty
                ? state.actionBusyLabel
                : '处理中…',
            icon: const SizedBox(
              width: 20,
              height: 20,
              child: AppLoading(size: AppLoadingSize.small),
            ),
          ),
        ] else ...[
          IconButton(
            onPressed: () => logic.showMoreActions(context),
            icon: const Icon(TablerIcons.dots_vertical),
            tooltip: "更多",
          ),
        ],
      ],
    );
  }

  Widget _buildErrorBody(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
  ) {
    return ErrorState(
      message: state.errorMessage,
      retryLabel: '重试',
      onRetryPressed: () => logic.loadDetail(),
    );
  }

  Widget _buildBody(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
  ) {
    final rawDetail = state.detailInfo;
    final resolvedDetail =
        rawDetail == null ? null : state.resolveDetail(rawDetail);
    // 路由转场结束前不渲染数据依赖的高成本正文；数据可先在后台就绪。
    final detail = _routeTransitionCompleted ? resolvedDetail : null;
    // 首次真正要渲染正文时启动一次章节入场（快数据：转场结束后播放；
    // 慢数据：数据到达时播放；后续更新不重播）。
    if (detail != null && !_sectionRevealStarted) {
      _sectionRevealStarted = true;
      if (_hadRouteTransition) {
        _sectionRevealController.forward(from: 0);
      } else {
        _sectionRevealController.value = 1;
      }
    }
    final showSpinner = _routeTransitionCompleted &&
        state.isLoadingDetail &&
        detail == null &&
        !state.downloadsLoading &&
        !state.readmeLoading &&
        !state.statisticsLoading;

    final hasReadme =
        _routeTransitionCompleted && _hasReadmeSection(state, resolvedDetail);

    // 懒加载（slivers）：详情内容可能长达数屏（10+ 下载项、截图、README）。
    // 旧实现 `SingleChildScrollView + Column` 会把**整棵**子树在每帧全部绘制，
    // 滚动与路由转场（整页缩放/平移）时光栅线程出现 20–40ms 长帧。
    // SliverList 只构建/布局/绘制视口内的区块，进入详情页的首帧构建与转场光栅
    // 成本随可见内容而非页面总高度增长。
    //
    // README 不再作为外层 SliverList 的单个 child：改由独立的块级 sliver
    // （ReadmeSliverSection）在最后渲染，内部按 chunk 懒构建，避免长文整篇构建。
    final children = <Widget>[
      // 转场中 Header 仍按路由请求快照即时渲染基础信息（名称/图标/描述），
      // 接口详情等转场结束后再原地填充，避免接口数据早到提前改写头部。
      AnimatedSize(
        // 固定时长：运行期在 0→fast 间切换会触发 RenderAnimatedSize 在
        // performLayout 中修改自身的问题；转场期间正文尚未构建，Header 的
        // 少量尺寸变化本身就很轻。
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        alignment: Alignment.topCenter,
        child: _buildHeader(
          context,
          logic,
          state,
          useDetailData: _routeTransitionCompleted,
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      if (detail == null) ...[
        // 加载/转场期间直接按折叠态容量显示应用信息占位，数据到达后原地填充；
        // 真实数据缺字段时由外层 AnimatedSize 平滑收起高度。
        const AppInfoSectionPlaceholder(),
        if (showSpinner)
          const Padding(
            padding: EdgeInsets.only(
              top: AppSpacing.sm,
              bottom: AppSpacing.lg,
            ),
            child: Center(
              child: AppLoading(size: AppLoadingSize.small),
            ),
          ),
      ] else
        ..._buildSections(context, logic, state, detail),
    ];

    return CustomScrollView(
      slivers: [
        SliverPadding(
          // 有 README 时底部间距交给 README sliver 的 padding 收尾，避免
          // 两段 SliverPadding 叠加多出 16。
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            hasReadme ? 0 : AppSpacing.lg,
          ),
          sliver: SliverList(
            delegate: SliverChildListDelegate(children),
          ),
        ),
        if (hasReadme && resolvedDetail != null)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            sliver: ReadmeSliverSection(
              info: resolvedDetail,
              loading: state.readmeLoading,
              onLinkTap: state.readmeLoading
                  ? null
                  : (url) => logic.openBrowser(url),
            ),
          ),
      ],
    );
  }

  /// README 区块显示条件：加载中、正文非空或截图非空；顺序固定在列表最后。
  bool _hasReadmeSection(DetailState state, IDetailInfo? detail) {
    if (detail == null) return false;
    return state.readmeLoading ||
        (detail.readme?.isNotEmpty ?? false) ||
        (detail.screenshots?.isNotEmpty ?? false);
  }

  Widget _buildHeader(
    BuildContext context,
    DetailLogic logic,
    DetailState state, {
    required bool useDetailData,
  }) {
    // 转场未结束时只渲染路由请求快照（基础信息），接口数据到达后也不提前
    // 改写头部内容；转场结束后再切换到归一化后的真实详情数据。
    final icon = useDetailData ? state.displayIcon : state.requestIcon;
    final name = useDetailData ? state.displayName : state.requestName;
    final description =
        useDetailData ? state.displayDescription : state.requestDescription;
    final version = useDetailData ? state.displayVersion : null;
    final installInfo = useDetailData ? state.installInfo : null;
    final packageName =
        useDetailData ? installInfo?.packageName : state.requestPackageName;

    return AppCard(
      padding: AppSpacing.allLG,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      border: Border(
        top: border(context),
        left: border(context),
        right: border(context),
      ),
      borderRadius: AppRadius.allLG,
      child: Builder(builder: (context) {
        return Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 图标（已安装：点按启动应用 / 长按打开系统应用详情；未安装无交互）
                _buildHeaderIcon(
                  context,
                  icon,
                  packageName,
                ),
                const SizedBox(width: AppSpacing.lg),
                // 名称 + 版本 + 描述
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name.isEmpty ? '未知应用' : name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      // 仅已安装显示真实版本（当前版本 + 有新版本时右上角 v最新 角标）；未安装不显示版本
                      if (installInfo != null)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xs),
                          child: VersionBadge(
                            latestVersion: version,
                            installedVersion: installInfo.versionName,
                          ),
                        ),
                      // Header 描述始终显示（有效描述经状态层回退 request/旧值）。
                      // 不再用 README 去重隐藏描述：vivo / F-Droid 等渠道的
                      // readme 与 description 同源（或 README 以描述开头），
                      // 去重会导致进入后描述直接消失成空白。
                      if (description.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.lg),
                        _HeaderDescription(
                          data: description,
                          onLinkTap: (url) => logic.openBrowser(url),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (useDetailData) _buildLibraryAction(context, logic, state),
          ],
        );
      }),
    );
  }

  /// GStore 详情页的入库动作：仅 gstore 渠道展示，放在头部卡片内。
  Widget _buildLibraryAction(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
  ) {
    final request = state.request;
    if (request == null) return const SizedBox.shrink();
    final code = request.channelCode ?? request.channel.code;
    if (code != 'gstore' || !state.libraryChecked) {
      return const SizedBox.shrink();
    }
    if (state.libraryAdded) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed:
              state.libraryBusy ? null : () => unawaited(logic.addToLibrary()),
          icon: state.libraryBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: AppLoading(size: AppLoadingSize.small),
                )
              : const Icon(TablerIcons.circle_plus_filled),
          label: Text(state.libraryBusy ? '加入中…' : '加入渠道并入库'),
        ),
      ),
    );
  }

  /// 头部图标：已安装应用点按启动 / 长按进入系统应用详情；未安装点按旋转徽章。
  Widget _buildHeaderIcon(
    BuildContext context,
    String icon,
    String? installedPackageName,
  ) {
    final hasIcon = icon.isNotEmpty;
    final packageName = (installedPackageName != null &&
            installedPackageName.isNotEmpty)
        ? installedPackageName
        : null;
    final fallbackChild = hasIcon
        ? AppIcon(
            url: icon,
            width: AppSpacing.xxxl * 2,
            height: AppSpacing.xxxl * 2,
            borderRadius: 0,
          )
        : Container(
            width: AppSpacing.xxxl * 2,
            height: AppSpacing.xxxl * 2,
            color: Theme.of(context).colorScheme.surfaceRaised,
            child: Icon(
              TablerIcons.apps_filled,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          );

    final badge = BrandBadge3D(
      semanticLabel: hasIcon ? null : '应用图标',
      textureProvider: hasIcon ? _headerIconProvider(icon) : null,
      textureIcon: hasIcon ? null : TablerIcons.apps_filled,
      textureIconColor: hasIcon
          ? null
          : Theme.of(context).colorScheme.onSurfaceVariant,
      fallbackChild: fallbackChild,
      size: AppSpacing.xxxl * 2,
      autoRotate: false,
      spinOnAppear: true,
      tapToSpin: true,
      tapSpinDuration: const Duration(milliseconds: 1300),
      padding: 0,
      onTap: packageName == null
          ? null
          : () => unawaited(_launchInstalledApp(packageName)),
    );

    final iconWidget = Hero(
      tag: icon,
      child: ClipRRect(
        borderRadius: AppRadius.allMD,
        child: badge,
      ),
    );
    if (packageName == null) {
      return iconWidget;
    }
    return GestureDetector(
      onLongPress: () => InstalledApps.openSettings(packageName),
      child: iconWidget,
    );
  }

  /// 将详情页图标地址解析为 [ImageProvider]：本地路径用 [FileImage]，
  /// 其余按网络 URL 交给 [CachedNetworkImageProvider]。
  ImageProvider _headerIconProvider(String icon) {
    if (icon.startsWith('/') || icon.startsWith('file://')) {
      String path = icon;
      if (icon.startsWith('file://')) {
        try {
          path = Uri.parse(icon).toFilePath();
        } catch (_) {
          path = icon.substring(7);
        }
        if (path.isEmpty) {
          path = icon.substring(7);
        }
      }
      return FileImage(File(path));
    }
    return CachedNetworkImageProvider(icon);
  }

  /// 启动已安装应用；失败时提示。
  Future<void> _launchInstalledApp(String packageName) async {
    final ok = await InstalledApps.startApp(packageName);
    if (ok != true) {
      AppDialogs.showError('应用启动失败');
    }
  }

  /// FAB 进度浮标：按 DownloadStatusEnum 状态机渲染（下载中禁用、终态可点）。
  Widget _buildFab(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
  ) {
    DetailPage.debugProgressBuildCount++;
    final data = state.currentDownload;
    if (data == null) return const SizedBox();

    switch (data.status) {
      // 下载中 / 连接中 / 排队中：禁用进度环
      case DownloadStatusEnum.downloading:
      case DownloadStatusEnum.connecting:
      case DownloadStatusEnum.queued:
        final total = data.total;
        final count = data.received;
        // 防止除零错误
        final hasTotal = total > 0;
        final percent =
            hasTotal ? ((count / total) * 100).toInt().clamp(0, 100) : 0;
        return FloatingActionButton(
          onPressed: null,
          child: Stack(
            alignment: AlignmentDirectional.center,
            children: [
              const AppLoading(size: AppLoadingSize.medium),
              Text(
                hasTotal ? "$percent" : "...",
                style: Theme.of(context).textTheme.labelSmall,
              )
            ],
          ),
        );

      // 已下载完成：可点击安装
      case DownloadStatusEnum.completed:
        return FloatingActionButton.extended(
          onPressed: () => logic.installCurrentTask(data),
          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
          foregroundColor: Theme.of(context).colorScheme.onPrimaryContainer,
          icon: const Icon(TablerIcons.device_mobile_down),
          label: Text(
            '安装',
            style: Theme.of(context).textTheme.labelLarge,
          ),
        );

      // 下载失败：可点击重试（断点续传）
      case DownloadStatusEnum.failed:
        return FloatingActionButton.extended(
          onPressed: () => logic.retryCurrentTask(data),
          backgroundColor: Theme.of(context).colorScheme.tertiaryContainer,
          foregroundColor: Theme.of(context).colorScheme.onTertiaryContainer,
          icon: const Icon(TablerIcons.refresh),
          label: Text(
            '重试',
            style: Theme.of(context).textTheme.labelLarge,
          ),
        );

      // 下载暂停：可点击继续
      case DownloadStatusEnum.paused:
        return FloatingActionButton.extended(
          onPressed: () => logic.resumeCurrentTask(data),
          backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
          foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
          icon: const Icon(TablerIcons.player_play),
          label: Text(
            '继续',
            style: Theme.of(context).textTheme.labelLarge,
          ),
        );

      // 已取消：无操作可做
      case DownloadStatusEnum.cancelled:
        return const SizedBox();
    }
  }

  List<Widget> _buildSections(
    BuildContext context,
    DetailLogic logic,
    DetailState state,
    IDetailInfo detail,
  ) {
    final sections = <Widget>[];
    var revealOrder = 0;
    Widget reveal(Widget child, {Key? key}) {
      return _SectionReveal(
        key: key,
        animation: _sectionRevealController,
        order: revealOrder++,
        child: child,
      );
    }

    // 应用信息卡（包名/版本/开发者/渠道基础信息与统计展开区）始终显示，
    // 全空时内部自隐藏——不依赖渠道 statistics 声明（localdb 渠道 apiList 为空时无 statistics section）。
    // 外层 AnimatedSize：占位态 → 真实数据（或缺失字段收起）时平滑过渡高度。
    sections.add(
      reveal(
        AnimatedSize(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          alignment: Alignment.topCenter,
          child: AppInfoSection(
            info: detail,
            fallback: DetailInfoFallback(
              packageName: state.displayPackageName,
              version: state.displayVersion,
              developer: state.displayDeveloper,
              channelId: state.displayChannelId,
              projectUrl: state.displayProjectUrl,
            ),
          ),
        ),
      ),
    );

    // 区块渲染顺序：固定为「基础区块（sections 中非下载/README，按到达顺序）→
    // downloads → readme」——下载永远在 README 前，加载中/加载后位置一致，永不跳动。
    // （README 304 命中近瞬时先完成 append 时，不再把下载挤到下方）
    // 下载以独立字段（downloadsLoading）兜底：加载中即使 sections 尚未声明也要
    // 渲染骨架，完成且空则不渲染——避免"加载完成后区块才凭空出现"的闪烁。
    // README 作为独立 sliver 追加在列表 sliver 之后（见 _buildBody），不在此列表内。
    // List 而非 Set：基础区块显式过滤下载/README 后各区块单实例，顺序由固定拼装保证。
    final sectionTypes = <DetailSection>[
      ...detail.sections.where(
          (s) => s != DetailSection.downloads && s != DetailSection.readme),
      if (state.downloadsLoading || detail.downloads.isNotEmpty)
        DetailSection.downloads,
    ];

    for (var sectionType in sectionTypes) {
      switch (sectionType) {
        case DetailSection.version:
          // 版本信息已移入应用信息卡，不再单独渲染
          break;
        case DetailSection.statistics:
        case DetailSection.rating:
          // 统计已并入 AppInfoSection 展开区，不再单独渲染
          break;
        case DetailSection.screenshots:
          // 截图已统一内嵌详细介绍卡（ReadmeSliverSection 复用 _ScreenshotGallery），
          // 不再单独渲染独立截图卡片
          break;
        case DetailSection.readme:
          // README 由 _buildBody 以独立块级 sliver（ReadmeSliverSection）渲染在末尾
          break;
        case DetailSection.downloads:
          // 加载中 → 骨架占位；完成非空 → 列表；完成空 → 不进入此分支
          sections.add(
            reveal(
              key: const ValueKey('detail-downloads-section'),
              state.downloadsLoading
                  ? DownloadsSection(info: detail, loading: true)
                  : DownloadsSection(
                      info: detail,
                      onDownloadTap: (download) =>
                          logic.startDownload(download),
                      onLongPress: (download) {
                        AppDialogs.showDialog(
                          title: '下载二维码',
                          content: buildQrDialogContent(detail, download),
                          confirmText: '关闭',
                          cancelText: null,
                        );
                      },
                    ),
            ),
          );
          break;
        case DetailSection.developer:
          sections.add(reveal(DeveloperSection(info: detail)));
          break;
        case DetailSection.changelog:
          sections.add(reveal(ChangelogSection(info: detail)));
          break;
        case DetailSection.permissions:
          sections.add(reveal(PermissionsSection(info: detail)));
          break;
      }
    }

    return sections;
  }
}

BorderSide border(BuildContext context) => AppBorders.sideOf(
      context,
      color: Theme.of(context)
          .colorScheme
          .primary
          .withAlpha(AppColors.alphaMedium),
    );

/// Header 描述：默认最多 3 行，超出后收起并提供「展开/收起」，避免长描述
/// 在数据填充时把 Header 撑高造成内容跳动；缺失/短描述不显示按钮。
class _HeaderDescription extends StatefulWidget {
  const _HeaderDescription({
    required this.data,
    required this.onLinkTap,
  });

  final String data;
  final void Function(String url) onLinkTap;

  @override
  State<_HeaderDescription> createState() => _HeaderDescriptionState();
}

class _HeaderDescriptionState extends State<_HeaderDescription> {
  static const int _collapsedLines = 3;
  bool _expanded = false;

  bool _exceedsCollapsedLines(
    BuildContext context,
    String plain,
    TextStyle? style,
    double maxWidth,
  ) {
    final text = plain.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return false;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: _collapsedLines,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: maxWidth);
    final exceeded = painter.didExceedMaxLines;
    painter.dispose();
    return exceeded;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final plain = html_parser.parseFragment(widget.data).text ?? widget.data;
    return LayoutBuilder(
      builder: (context, constraints) {
        final bodyStyle = theme.textTheme.bodyLarge?.copyWith(height: 1.5);
        final bodyFontSize = bodyStyle?.fontSize ?? AppTypography.sizeMD;
        final codeFontSize =
            theme.textTheme.bodySmall?.fontSize ?? AppTypography.sizeXS;
        final collapsible = _exceedsCollapsedLines(
          context,
          plain,
          bodyStyle,
          constraints.maxWidth,
        );
        final collapsed = collapsible && !_expanded;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Html(
              data: widget.data,
              style: {
                'body': Style(
                  margin: Margins.zero,
                  padding: HtmlPaddings.zero,
                  color: scheme.onSurface,
                  fontSize: FontSize(bodyFontSize),
                  lineHeight: const LineHeight(1.5),
                  maxLines: collapsed ? _collapsedLines : null,
                  textOverflow:
                      collapsed ? TextOverflow.ellipsis : TextOverflow.clip,
                ),
                'p': Style(
                  margin: Margins.zero,
                  lineHeight: const LineHeight(1.5),
                ),
                'a': Style(
                  color: scheme.primary,
                  textDecoration: TextDecoration.underline,
                  fontWeight: AppTypography.weightMedium,
                ),
                'strong': Style(
                  fontWeight: AppTypography.weightSemiBold,
                ),
                'em': Style(
                  fontStyle: FontStyle.italic,
                ),
                'code': Style(
                  backgroundColor:
                      scheme.primaryContainer.withAlpha(AppColors.alphaLowest),
                  color: scheme.primary,
                  padding: HtmlPaddings.symmetric(horizontal: 4, vertical: 2),
                  fontFamily: 'monospace',
                  fontSize: FontSize(codeFontSize),
                ),
              },
              shrinkWrap: true,
              onLinkTap: (url, _, __) {
                if (url != null) widget.onLinkTap(url);
              },
            ),
            if (collapsible)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(_expanded ? '收起' : '展开'),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 详情页正文区块的轻量入场：淡入 + 上移 10dp，由页面共享的
/// [AnimationController] 统一驱动，按 [order] 做小幅错峰（每节为总时长的
/// 8%，约 26ms；最多错峰 90ms，所有区块在总时长内完成）。
///
/// - 只在整个页面首次渲染正文时播放一次；数据后续更新不重播；
/// - 滚动后才懒挂载的后续区块在共享进度已为 1 时直接静态展示，不会在滚动中
///   突然播放动画；
/// - 用固定 10dp 位移而不是按区块高度的百分比，避免长下载列表大幅平移；
/// - 动画完成后直接返回 child，不保留 `Opacity` 合成层。
class _SectionReveal extends StatelessWidget {
  const _SectionReveal({
    super.key,
    required this.animation,
    required this.order,
    required this.child,
  });

  final Animation<double> animation;
  final int order;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double delay = (order * 0.08).clamp(0.0, 0.28).toDouble();
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (BuildContext context, Widget? child) {
        final double progress =
            ((animation.value - delay) / (1.0 - delay)).clamp(0.0, 1.0);
        if (progress >= 1.0) return child!;
        final double t = AppMotion.standard.transform(progress);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1.0 - t) * 10),
            child: child,
          ),
        );
      },
    );
  }
}
