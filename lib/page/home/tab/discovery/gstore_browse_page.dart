import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/catalog/catalog_facade.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/model/AppDetailRequest.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;

import 'logic.dart';
import 'gstore_catalog_update.dart';
import 'widgets/gstore_app_row.dart';
import 'widgets/gstore_update_action.dart';

/// GStore 目录浏览页：分页浏览本地 catalog，搜索 + 加入/移除。
///
/// - 列表：[CatalogFacade.listPage] 分页（每页 [_pageSize]，滚动到底加载更多）。
/// - 搜索：[CatalogFacade.search]（一次性返回，无分页）。
/// - 加入：`ChannelManager.addAppByCode('gstore', summary)` 写 `channel_apps`，
///   随后 [AddedAppsFacade.addMembership] 写 `added_apps` 成员关系（首页可见）。
/// - 已加入：[AddedAppsFacade.list] 批量判定；移除走确认弹层 +
///   `ChannelManager.removeAppByCode` + [AddedAppsFacade.remove]。
/// - 加入成功后复用发现页的标签选择（[DiscoveryNotifier.showTagPickerForApp]）。
class GStoreBrowsePage extends StatefulWidget {
  const GStoreBrowsePage({super.key, this.discovery});

  /// 发现页 notifier（用于复用入库标签选择；为 null 时跳过标签流程）。
  final DiscoveryNotifier? discovery;

  /// gstore 渠道 code（Rust core 注册的可写渠道）。
  static const String channelCode = 'gstore';

  @override
  State<GStoreBrowsePage> createState() => _GStoreBrowsePageState();
}

class _GStoreBrowsePageState extends State<GStoreBrowsePage> {
  static const int _pageSize = 25;
  static const double _loadMoreThreshold = 240;

  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;

  final List<AppSummary> _apps = [];
  final Set<String> _addedIds = {};
  final Set<String> _busyIds = {};
  final Set<String> _confirmingIds = {};

  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _loadMoreError;
  String _keyword = '';

  /// 当前 catalog 目录版本（`repoStatus().currentVersion`）。
  String? _version;

  /// 检查更新进行中（下载 + 物化 + 重载）。
  bool _updating = false;

  /// 递增请求序号：搜索/重载/分页响应竞态时丢弃过期结果。
  int _requestSeq = 0;

  /// 递增已加入状态读取序号：丢弃过期的批量读取响应。
  int _addedSeq = 0;

  bool get _hasMore => _apps.length < _total;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_refreshStatus());
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    if (_loading ||
        _loadingMore ||
        _keyword.isNotEmpty ||
        _loadMoreError != null ||
        !_hasMore) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold) {
      unawaited(_loadMore());
    }
  }

  /// 读取当前目录版本并刷新 AppBar 副标题；失败保持原值（不打扰用户）。
  Future<void> _refreshStatus() async {
    try {
      final status = await CatalogFacade.instance.repoStatus();
      if (!mounted) return;
      setState(() => _version = status.currentVersion);
    } catch (e) {
      appLog.warning('GStore: 读取目录版本失败', data: {'error': '$e'});
    }
  }

  /// 检查更新：解析目录地址 → 下载 → 物化 → 刷新版本与列表。
  ///
  /// 地址解析失败（含 GitHub release 无 asset / 网络错误）时提示并终止；
  /// `repoDownload` 校验失败会抛错，因此不会物化。
  Future<void> _checkUpdate() async {
    if (_updating) return;
    final urls = await CatalogUrlSetting.resolveDownloadCandidates();
    if (!mounted) return;
    if (urls.isEmpty) {
      AppDialogs.showError('检查更新失败：无法解析目录地址');
      return;
    }

    setState(() => _updating = true);
    try {
      rust.CatalogRepoDownload? download;
      Object? lastError;
      for (final url in urls) {
        try {
          download = await CatalogFacade.instance.repoDownload(url: url);
          break;
        } catch (e) {
          lastError = e;
          appLog.warning(
            'GStore: 目录下载失败，尝试备用地址',
            data: {'url': url, 'error': '$e'},
          );
        }
      }
      if (download == null) {
        throw lastError ?? StateError('目录下载失败');
      }
      await CatalogFacade.instance.repoMaterialize();
      BadgeService.instance.clearBadge(BadgeKey.dbUpdate);
      if (!mounted) return;
      await _refreshStatus();
      if (!mounted) return;
      await _load(reset: true);
      if (!mounted) return;
      final version = download.version ?? _version;
      AppDialogs.showSuccess(version == null ? '目录已更新' : '目录已更新到 $version');
    } catch (e) {
      if (mounted) AppDialogs.showError('检查更新失败：$e');
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  /// 加载一页目录数据。
  ///
  /// [reset] 为 true 时进入首屏/重置 loading 并重新从 offset 0 拉取；
  /// 为 false 时仅进入底部加载更多状态，不触发全屏 loading。
  Future<void> _load({required bool reset}) async {
    if (!mounted) return;
    final seq = ++_requestSeq;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
        _loadMoreError = null;
        _loadingMore = false;
      } else {
        _loadingMore = true;
        _loadMoreError = null;
      }
    });
    try {
      final page = await CatalogFacade.instance.listPage(
        offset: reset ? 0 : _apps.length,
        limit: _pageSize,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        if (reset) {
          _apps
            ..clear()
            ..addAll(page.apps);
        } else {
          _apps.addAll(page.apps);
        }
        _total = page.total;
        _loading = false;
        _loadingMore = false;
      });
      await _loadAdded();
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        if (reset) {
          _loading = false;
          _error = '加载失败：$e';
        } else {
          _loadingMore = false;
          _loadMoreError = '加载失败：$e';
        }
      });
    }
  }

  Future<void> _loadMore({bool retry = false}) async {
    if (!mounted ||
        _loading ||
        _loadingMore ||
        _keyword.isNotEmpty ||
        !_hasMore) {
      return;
    }
    if (_loadMoreError != null && !retry) return;
    await _load(reset: false);
  }

  Future<void> _runSearch(String keyword) async {
    if (!mounted) return;
    final seq = ++_requestSeq;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _loadMoreError = null;
    });
    try {
      final results = await CatalogFacade.instance.search(keyword);
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _apps
          ..clear()
          ..addAll(results);
        _total = results.length;
        _loading = false;
      });
      await _loadAdded();
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = '搜索失败：$e';
      });
    }
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    final keyword = value.trim();
    if (_keyword != keyword) {
      setState(() => _keyword = keyword);
    }
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _applyKeyword(keyword);
    });
  }

  void _applyKeyword(String keyword) {
    if (keyword.isEmpty) {
      unawaited(_load(reset: true));
    } else {
      unawaited(_runSearch(keyword));
    }
  }

  void _onSearchSubmitted(String value) {
    _debounce?.cancel();
    FocusScope.of(context).unfocus();
    final keyword = value.trim();
    if (_keyword != keyword) {
      setState(() => _keyword = keyword);
    }
    _applyKeyword(keyword);
  }

  void _clearSearch() {
    _debounce?.cancel();
    _searchController.clear();
    if (_keyword.isNotEmpty) {
      setState(() => _keyword = '');
    }
    unawaited(_load(reset: true));
  }

  void _retry() {
    _debounce?.cancel();
    if (_keyword.isEmpty) {
      unawaited(_load(reset: true));
    } else {
      unawaited(_runSearch(_keyword));
    }
  }

  /// 批量读取全部已加入行并同步本渠道的「已加入」集合（单次 list，避免 N+1）。
  ///
  /// 失败时保留当前 [_addedIds] 并记录日志；通过 [_addedSeq] 丢弃过期响应。
  Future<void> _loadAdded() async {
    final seq = ++_addedSeq;
    try {
      final rows = await AddedAppsFacade.instance.list();
      if (!mounted || seq != _addedSeq) return;
      final added = <String>{
        for (final row in rows)
          if (row.channelId == GStoreBrowsePage.channelCode) row.appId,
      };
      setState(() {
        _addedIds
          ..clear()
          ..addAll(added);
      });
    } catch (e) {
      appLog.warning('GStore: 批量读取已加入应用失败', data: {'error': '$e'});
    }
  }

  /// 打开应用详情；返回后刷新「已加入」状态（详情页可能完成入库）。
  Future<void> _openDetail(AppSummary app) async {
    await context.push(
      AppRoute.appDetail,
      extra: AppDetailRequest(
        appId: app.appId,
        name: app.name,
        packageName: app.packageName,
        icon: app.icon,
        description: app.des,
        channel: ChannelType.gstore,
        channelCode: GStoreBrowsePage.channelCode,
      ),
    );
    if (!mounted) return;
    await _loadAdded();
  }

  Future<void> _add(AppSummary app) async {
    if (_busyIds.contains(app.appId)) return;
    setState(() => _busyIds.add(app.appId));
    try {
      final result = await ChannelManager.instance.addAppByCode(
        GStoreBrowsePage.channelCode,
        app,
      );
      if (!mounted) return;
      if (!result.success) {
        AppDialogs.showError('加入 GStore 失败：${result.error ?? '未知错误'}');
        return;
      }
      await AddedAppsFacade.instance.addMembership(
        GStoreBrowsePage.channelCode,
        app.appId,
      );
      await AddedAppsFacade.instance.notifyAppsChanged();
      if (!mounted) return;
      _addedSeq++;
      setState(() => _addedIds.add(app.appId));
      AppDialogs.showSuccess('已加入 GStore：${app.name}');
      final discovery = widget.discovery;
      if (discovery != null) {
        unawaited(
          discovery.showTagPickerForApp(
            context,
            GStoreBrowsePage.channelCode,
            app,
          ),
        );
      }
    } catch (e) {
      if (mounted) AppDialogs.showError('加入 GStore 失败：$e');
    } finally {
      if (mounted) setState(() => _busyIds.remove(app.appId));
    }
  }

  Future<void> _remove(AppSummary app) async {
    if (_busyIds.contains(app.appId) || _confirmingIds.contains(app.appId)) {
      return;
    }
    _confirmingIds.add(app.appId);
    final bool confirmed;
    try {
      confirmed =
          await AppDialogs.showConfirmSheet(
            title: '移出 GStore',
            message: '将「${app.name}」从首页移出？',
            confirmText: '移出',
            isDangerous: true,
          ) ==
          true;
    } finally {
      _confirmingIds.remove(app.appId);
    }
    if (!confirmed || !mounted || _busyIds.contains(app.appId)) return;
    setState(() => _busyIds.add(app.appId));
    try {
      await ChannelManager.instance.removeAppByCode(
        GStoreBrowsePage.channelCode,
        app.appId,
      );
      await AddedAppsFacade.instance.remove(
        GStoreBrowsePage.channelCode,
        app.appId,
      );
      await AddedAppsFacade.instance.notifyAppsChanged();
      if (!mounted) return;
      _addedSeq++;
      setState(() => _addedIds.remove(app.appId));
    } catch (e) {
      if (mounted) AppDialogs.showError('移出 GStore 失败：$e');
    } finally {
      if (mounted) setState(() => _busyIds.remove(app.appId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: GStoreTitle(version: _version),
        actions: [
          GStoreUpdateAction(
            updating: _updating,
            onPressed: () => unawaited(_checkUpdate()),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: AppSpacing.allLG,
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              onSubmitted: _onSearchSubmitted,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索目录应用...',
                prefixIcon: const Icon(TablerIcons.search),
                suffixIcon: _keyword.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        icon: const Icon(TablerIcons.x),
                        onPressed: _clearSearch,
                      ),
                border: const OutlineInputBorder(
                  borderRadius: AppRadius.allCircle,
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest,
                contentPadding: AppSpacing.allMD,
              ),
            ),
          ),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _apps.isEmpty) {
      return const Center(child: AppLoading(size: AppLoadingSize.medium));
    }
    final error = _error;
    if (error != null) {
      return ErrorState(
        message: error,
        retryLabel: '重试',
        onRetryPressed: _retry,
      );
    }
    if (_apps.isEmpty) {
      return EmptyState(
        message: _keyword.isEmpty ? '本地目录暂无应用' : '没有找到匹配的应用',
        icon: TablerIcons.database_off,
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: AppSpacing.horizontalLG_bottomLG,
      itemCount: _apps.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= _apps.length) {
          return _buildListFooter();
        }
        final app = _apps[index];
        return GStoreAppRow(
          key: ValueKey(app.appId),
          app: app,
          isAdded: _addedIds.contains(app.appId),
          isBusy: _busyIds.contains(app.appId),
          onAdd: () => unawaited(_add(app)),
          onRemove: () => unawaited(_remove(app)),
          onTap: () => unawaited(_openDetail(app)),
        );
      },
    );
  }

  Widget _buildListFooter() {
    if (_loadingMore) {
      return const Padding(
        padding: AppSpacing.allLG,
        child: Center(child: AppLoading(size: AppLoadingSize.small)),
      );
    }
    final loadMoreError = _loadMoreError;
    if (loadMoreError != null) {
      return Padding(
        padding: AppSpacing.onlyVerticalSM,
        child: Center(
          child: Tooltip(
            message: loadMoreError,
            child: TextButton.icon(
              onPressed: () => unawaited(_loadMore(retry: true)),
              icon: const Icon(TablerIcons.refresh, size: AppTypography.iconSM),
              label: const Text('加载更多失败，点击重试'),
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
