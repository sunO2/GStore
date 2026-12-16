import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/catalog/catalog_facade.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/event/app_event.dart';
import 'package:gstore/core/event/live_refresh.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/script/rust_script_lane.dart';

import 'add_app_search_sheet.dart';
import 'discovery_channels.dart';
import 'discovery_data_source.dart';
import 'discovery_queries.dart';
import 'search_channel.dart';
import 'state.dart';
import 'widgets/tag_picker_dialog.dart';

/// 发现页控制器（Riverpod AutoDisposeNotifier）。
///
/// 数据源：ChannelManager（渠道管理器，经 ModuleManager 注册表取用），逐渠道
/// 加载应用列表；IAggregateService 提供已添加索引（入库状态/批量添加）。
/// 订阅 appsChangedStream 响应增删入库变化。catalog 归 Rust core，不再有 Dart
/// 数据库重建事件可订阅。
/// UI 提示统一走 AppDialogs（纯 Flutter），不再依赖 GetX 全局。
class DiscoveryNotifier extends AutoDisposeNotifier<DiscoveryState> {
  StreamSubscription? _appsSubscription;
  final List<StreamSubscription> _disposables = [];

  /// 渠道/目录变化（Rust 上行）的防抖订阅：一串事件只重跑一次加载。
  LiveRefreshSubscription? _liveRefresh;

  /// 本轮事件串里是否出现过 `channel.changed`（决定是否刷新渠道包缓存）。
  bool _laneRefreshPending = false;

  /// 是否已释放（async 回调后写 state 前检查）
  bool _disposed = false;

  /// 聚合服务（aggregate 模块下线返回 null → 页面降级）
  IAggregateService? get _aggregator =>
      ModuleManager.instance.get<IAggregateService>();

  /// 渠道管理器（channel 模块下线时为 null，消费点软降级）
  ChannelManager? get _channelManager =>
      ModuleManager.instance.get<ChannelManager>();

  // 搜索控制器
  final searchController = TextEditingController();

  // 防抖定时器
  Timer? _debounceTimer;

  // 选中的搜索渠道
  ChannelType? _selectedSearchChannel;

  // 渠道 code 列表缓存与版本（供 getDisplayApps 记忆化共用）
  List<String>? _sortedChannelCodesCache;
  int _channelCodesVersion = 0;

  // 显示应用列表记忆化缓存
  List<(AppSummary, String)>? _displayAppsCache;
  Map<String, List<AppSummary>>? _displayAppsCacheChannelApps;
  Map<String, Set<String>>? _displayAppsCacheAddedAppsIndex;
  String? _displayAppsCacheSelectedChannel;
  DisplayMode? _displayAppsCacheDisplayMode;
  String? _displayAppsCacheSearchKeyword;
  int _displayAppsCacheCodesVersion = -1;

  // loadData 请求代次保护（旧请求不得覆盖新结果）
  int _loadGeneration = 0;
  Future<void>? _latestLoadFuture;

  // 批量添加防重入
  bool _batchAddInFlight = false;

  // 预置分类缓存（避免每次添加标签都请求 CatalogFacade）
  List<String>? _cachedPresetTags;

  // 搜索弹层记忆的选中渠道缓存（避免每次点“+”都等待配置读取）
  List<String>? _cachedSelectedChannels;

  @override
  DiscoveryState build() {
    _invalidateChannelCodesCache();
    ref.onDispose(_dispose);
    // 首帧初始化（onReady 语义）：订阅变化源 + 加载数据
    Future.microtask(() {
      if (_disposed) return;
      _subscribeAndLoad();
    });
    return const DiscoveryState();
  }

  void _dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _liveRefresh?.dispose();
    _liveRefresh = null;
    searchController.dispose();
    _appsSubscription?.cancel();
    for (final sub in _disposables) {
      sub.cancel();
    }
    _disposables.clear();
  }

  Future<void> _subscribeAndLoad() async {
    // 渠道/目录变化（Rust 上行 channel.changed / catalog.changed）→ 防抖重跑
    // 加载；`channel.changed` 还会刷新已安装渠道包缓存（RustScriptChannelLane）。
    _liveRefresh = LiveRefreshSubscription(
      onEvent: _noteLiveEvent,
      onRefresh: _onLiveRefresh,
    );
    // 监听已添加应用变化（aggregate 模块下线时跳过订阅）
    final aggregator = _aggregator;
    if (aggregator != null) {
      _appsSubscription = aggregator.appsChangedStream.listen((_) {
        if (_disposed) return;
        _updateAddedAppsIndex();
      });
    }

    await loadData();
  }

  /// 渠道 code 缓存失效（数据/渠道注册/刷新变化后调用）。
  void _invalidateChannelCodesCache() {
    _sortedChannelCodesCache = null;
    _channelCodesVersion++;
    _displayAppsCache = null;
  }

  /// 记录本轮事件串里出现过的变更类型（`channel.changed` → 需刷新渠道包缓存）。
  void _noteLiveEvent(AppEvent event) {
    if (event.type == AppEventTypes.channelChanged) {
      _laneRefreshPending = true;
    }
  }

  /// 渠道/目录变化 → 防抖后重跑加载（复用 [loadData] 的既有 loading 态）。
  void _onLiveRefresh() {
    if (_disposed) return;
    unawaited(_runLiveRefresh());
  }

  /// 防抖触发的实际刷新：`channel.changed` 先刷新渠道包缓存，再重跑 [loadData]。
  Future<void> _runLiveRefresh() async {
    if (_laneRefreshPending) {
      _laneRefreshPending = false;
      try {
        await RustScriptChannelLane.instance.refresh();
      } catch (e) {
        appLog.error('DiscoveryNotifier: 刷新 Rust 脚本通道失败 - $e');
      }
      if (_disposed) return;
      _invalidateChannelCodesCache();
    }
    await loadData(showLoading: false);
  }

  /// 获取渠道列表（用于UI显示）
  List<ChannelInfo> get channelList => _channelManager?.allChannelInfo ?? [];

  /// 获取已排序的渠道 code 列表（用于筛选标签）
  ///
  /// code = 枚举渠道 type.code（如 'vivo'）/ 脚本渠道 channelKey（如 'js_pingan'），
  /// 天然唯一。已加载数据的渠道 + 动态脚本渠道（未加载也占位，保证导入后切到
  /// 发现页可见）+ 其余已注册启用渠道，合并去重后按 code 排序。
  /// ChannelManager 构造私有 → 单例即 ModuleManager 绑定实例，直接取用
  List<String> get sortedChannelCodes {
    final cached = _sortedChannelCodesCache;
    if (cached != null) return cached;
    final result = buildSortedDiscoveryChannelCodes(
      loadedCodes: state.channelApps.keys,
      manager: _channelManager,
    );
    _sortedChannelCodesCache = result;
    return result;
  }

  /// 获取当前显示的应用列表（扁平化，用于 Grid）
  /// 返回 (AppSummary, 渠道 code) 对，确保每个应用都有正确的渠道信息
  List<(AppSummary, String)> getDisplayApps() {
    final current = state;
    final cached = _displayAppsCache;
    if (cached != null &&
        identical(_displayAppsCacheChannelApps, current.channelApps) &&
        identical(_displayAppsCacheAddedAppsIndex, current.addedAppsIndex) &&
        _displayAppsCacheSelectedChannel == current.selectedChannel &&
        _displayAppsCacheDisplayMode == current.displayMode &&
        _displayAppsCacheSearchKeyword == current.searchKeyword &&
        _displayAppsCacheCodesVersion == _channelCodesVersion) {
      return cached;
    }
    final codes = current.selectedChannel == null
        ? sortedChannelCodes
        : [current.selectedChannel!];
    final result = buildDiscoveryDisplayApps(
      codes: codes,
      channelApps: current.channelApps,
      displayMode: current.displayMode,
      searchKeyword: current.searchKeyword,
      isAdded: isAppAdded,
    );
    _displayAppsCache = result;
    _displayAppsCacheChannelApps = current.channelApps;
    _displayAppsCacheAddedAppsIndex = current.addedAppsIndex;
    _displayAppsCacheSelectedChannel = current.selectedChannel;
    _displayAppsCacheDisplayMode = current.displayMode;
    _displayAppsCacheSearchKeyword = current.searchKeyword;
    _displayAppsCacheCodesVersion = _channelCodesVersion;
    return result;
  }

  /// 判断应用是否正在执行添加/移除操作（防重入）。
  bool isAppPending(String code, String appId) {
    return state.pendingApps.contains('$code:$appId');
  }

  /// 获取应用的渠道 code
  String? getChannelForApp(String appId) {
    for (var entry in state.channelApps.entries) {
      if (entry.value.any((app) => app.appId == appId)) {
        return entry.key;
      }
    }
    return null;
  }

  /// 获取渠道应用统计
  int getChannelAppCount(String? code) {
    if (code == null) {
      return getTotalAppCount();
    }
    return state.channelApps[code]?.length ?? 0;
  }

  /// 获取渠道已添加应用数
  int getChannelAddedCount(String? code) {
    if (code == null) {
      return getAddedAppCount();
    }
    final apps = state.channelApps[code] ?? [];
    return apps.where((app) => isAppAdded(code, app.appId)).length;
  }

  /// 计算响应式 Grid 列数
  int calculateCrossAxisCount(BuildContext context) {
    return calculateDiscoveryCrossAxisCount(MediaQuery.sizeOf(context).width);
  }

  /// 更新 Grid 列数
  void updateCrossAxisCount(BuildContext context) {
    state = state.copyWith(crossAxisCount: calculateCrossAxisCount(context));
  }

  /// 进入/退出多选模式
  void toggleMultiSelectMode() {
    state = state.copyWith(
      isMultiSelectMode: !state.isMultiSelectMode,
      selectedApps: !state.isMultiSelectMode ? const {} : state.selectedApps,
    );
  }

  /// 切换应用选择状态
  void toggleAppSelection(String channelCode, String appId) {
    final key = '$channelCode:$appId';
    final selected = Set<String>.of(state.selectedApps);
    if (!selected.add(key)) {
      selected.remove(key);
    }
    state = state.copyWith(selectedApps: selected);
  }

  /// 全选当前视图
  void selectAllInView() {
    final appsWithChannel = getDisplayApps();
    state = state.copyWith(
      selectedApps: {
        for (var (app, code) in appsWithChannel) '$code:${app.appId}',
      },
    );
  }

  /// 取消全选
  void deselectAll() {
    state = state.copyWith(selectedApps: const {});
  }

  /// 批量添加选中的应用
  Future<void> batchAddSelected() async {
    if (_disposed) return;
    if (_batchAddInFlight) return;
    final selected = List<String>.from(state.selectedApps);
    if (selected.isEmpty) return;

    _batchAddInFlight = true;
    final pendingKeys = <String>{};
    try {
      // 预构建 code:appId -> AppSummary 索引，避免逐个 key 嵌套扫描。
      final appLookup = <String, AppSummary>{};
      state.channelApps.forEach((code, apps) {
        for (final app in apps) {
          appLookup['$code:${app.appId}'] = app;
        }
      });

      final alreadyPending = state.pendingApps;
      final keysToProcess = <String>[];
      for (final key in selected) {
        if (alreadyPending.contains(key)) continue;
        pendingKeys.add(key);
        keysToProcess.add(key);
      }
      if (pendingKeys.isNotEmpty && !_disposed) {
        state = state.copyWith(
          pendingApps: {...state.pendingApps, ...pendingKeys},
        );
      }

      int successCount = 0;
      int failCount = 0;

      for (final key in keysToProcess) {
        if (_disposed) break;
        final parts = key.split(':');
        if (parts.length != 2) continue;

        final channelCode = parts[0];
        final appId = parts[1];
        final appInfo = appLookup[key];
        if (appInfo == null) continue;

        final channelInstance = _channelManager?.getChannelByCode(channelCode);
        // Rust lane code 无 Dart 渠道实例；聚合层用原始 appId 落库，仍可入库。
        final isLane = channelInstance == null && _isRustLaneCode(channelCode);
        final facadeEligible =
            channelInstance == null &&
            (_channelManager?.facadeEligible(channelCode) ?? false);
        if (channelInstance != null || isLane || facadeEligible) {
          try {
            // 批量添加不逐个弹标签选择框（避免噪声），如需分类可单独添加后手动打标。
            // 走 AddedAppsFacade：Rust `LibraryService` 一次调用写渠道元数据
            // （channel_apps）+ 入库标记（added_apps），Dart 不再补写元数据。
            await AddedAppsFacade.instance.toggle(
              channelCode,
              appInfo.appId,
              appInfo: appInfo,
            );
            successCount++;
          } catch (e) {
            failCount++;
            appLog.error('添加应用失败: $appId - $e');
          }
        }
      }

      // 通知其余 UI（首页）刷新：flag on 刷新 core 投影，flag off 走旧广播流
      if (!_disposed) {
        try {
          await AddedAppsFacade.instance.notifyAppsChanged();
        } catch (e) {
          appLog.error('DiscoveryNotifier: 批量添加通知失败 - $e');
        }
      }

      // 刷新数据
      if (!_disposed) {
        await _updateAddedAppsIndex();
      }

      if (_disposed) return;
      // 清空选择并退出多选
      state = state.copyWith(selectedApps: const {}, isMultiSelectMode: false);

      // 显示结果
      if (failCount == 0) {
        AppDialogs.showSuccess(
          '成功: $successCount, 失败: $failCount',
          title: '批量添加完成',
        );
      } else {
        AppDialogs.showWarning(
          '成功: $successCount, 失败: $failCount',
          title: '批量添加完成',
        );
      }
    } catch (e) {
      appLog.error('DiscoveryNotifier: 批量添加失败 - $e');
      if (!_disposed) {
        AppDialogs.showError('$e', title: '批量添加完成');
      }
    } finally {
      _batchAddInFlight = false;
      if (!_disposed && pendingKeys.isNotEmpty) {
        final pending = Set<String>.of(state.pendingApps)
          ..removeAll(pendingKeys);
        state = state.copyWith(pendingApps: pending);
      }
    }
  }

  /// 加载更多指定渠道的应用
  Future<void> loadMoreChannel(String code) async {
    if (_disposed) return;
    if (state.channelLoadingMore[code] == true) return;

    state = state.copyWith(
      channelLoadingMore: {...state.channelLoadingMore, code: true},
    );

    try {
      final currentPage = state.channelPages[code] ?? 1;
      // flag on 时 ChannelManager 走 Rust facade；flag off 时回落到旧 IChannel。
      final result = await _channelManager?.getAllAppsByCode(
        code,
        forceRefresh: true,
      );
      if (_disposed) return;
      if (result != null && result.success && result.data != null) {
        _invalidateChannelCodesCache();
        state = state.copyWith(
          channelApps: {...state.channelApps, code: result.data!},
          channelPages: {...state.channelPages, code: currentPage + 1},
        );
      }
    } catch (e) {
      appLog.error('DiscoveryNotifier: 加载更多 $code 失败 - $e');
    } finally {
      if (!_disposed) {
        state = state.copyWith(
          channelLoadingMore: {...state.channelLoadingMore, code: false},
        );
      }
    }
  }

  /// 加载数据
  Future<void> loadData({bool showLoading = true}) async {
    if (_disposed) return;
    final generation = ++_loadGeneration;
    final run = _runLoadData(generation, showLoading);
    _latestLoadFuture = run;
    await run;
    // 若本次请求已被更新的 loadData 取代，等待最新一代完成，避免调用方在
    // 新结果落地前就继续执行；旧请求本身仍不会覆盖新结果。
    while (!_disposed && _loadGeneration != generation) {
      final targetGeneration = _loadGeneration;
      final latest = _latestLoadFuture;
      if (latest == null) break;
      await latest;
      if (_disposed || _loadGeneration == targetGeneration) break;
    }
  }

  Future<void> _runLoadData(int generation, bool showLoading) async {
    _invalidateChannelCodesCache();
    if (showLoading) {
      state = state.copyWith(isLoading: true, errorMessage: '');
    } else if (state.errorMessage.isNotEmpty) {
      // 静默刷新成功前先清掉旧错误，避免刷新后仍停留在错误态。
      state = state.copyWith(errorMessage: '');
    }

    try {
      // 并发加载所有渠道的应用和已添加索引
      await Future.wait([
        _loadAllChannelApps(generation),
        _updateAddedAppsIndex(loadGeneration: generation),
      ]);
    } catch (e) {
      if (_disposed || generation != _loadGeneration) return;
      state = state.copyWith(errorMessage: '加载数据失败: $e');
      appLog.error('DiscoveryNotifier: 加载失败 - $e');
    } finally {
      if (!_disposed && generation == _loadGeneration) {
        state = state.copyWith(isLoading: false);
      }
    }
  }

  /// 加载所有渠道的应用
  ///
  /// 遍历 dynamicChannels（脚本渠道全量，key 索引）+ enabledChannels 去重；
  /// 每个渠道独立槽位（键 = channelCode：枚举 type.code / 脚本 channelKey），
  /// 多个脚本渠道互不合并、后注册不覆盖先注册（重启后重新注册数据不丢失）。
  Future<void> _loadAllChannelApps(int generation) async {
    final manager = _channelManager;
    if (manager == null) return;
    final updated = await loadDiscoveryChannelApps(
      manager: manager,
      current: state.channelApps,
      onChannelLoaded: (code, apps) {
        if (_disposed || generation != _loadGeneration) return;
        _invalidateChannelCodesCache();
        state = state.copyWith(channelApps: {...state.channelApps, code: apps});
      },
    );
    if (_disposed || generation != _loadGeneration) return;
    _invalidateChannelCodesCache();
    state = state.copyWith(channelApps: updated);
  }

  /// 更新已添加应用索引
  ///
  /// 读路径与写路径同源：经 [AddedAppsFacade] 读取（flag on 读 Rust core 投影、
  /// flag off 回落旧 backend）。此前这里直读旧 [IAggregateService]，flag on 时
  /// 写入落 core、读却读旧 Dart 库 → 角标永远不亮（用户报告「选择后没有已入库
  /// 角标」，且再次点击报「已从首页移除」，所有渠道均如此）。
  Future<void> _updateAddedAppsIndex({int? loadGeneration}) async {
    if (loadGeneration != null &&
        (_disposed || loadGeneration != _loadGeneration)) {
      return;
    }
    final List<AddedAppInfo> apps;
    try {
      apps = await AddedAppsFacade.instance.list();
    } catch (e) {
      // 后端不可用（模块下线/DB 未就绪）时保留上一次索引，等价旧「取不到服务跳过」
      appLog.error('DiscoveryNotifier: 读取已入库索引失败 - $e');
      return;
    }
    if (_disposed) return;
    if (loadGeneration != null && loadGeneration != _loadGeneration) return;
    // 与旧 getAddedAppsIndex() 同形：channelId -> Set<appId>，供角标/筛选消费。
    final index = <String, Set<String>>{};
    for (final app in apps) {
      index.putIfAbsent(app.channelId, () => <String>{}).add(app.appId);
    }
    state = state.copyWith(addedAppsIndex: index);
  }

  /// 切换渠道筛选
  void selectChannel(String? code) {
    state = state.copyWith(
      selectedChannel: code,
      clearSelectedChannel: code == null,
    );
  }

  /// 切换显示模式
  void setDisplayMode(DisplayMode mode) {
    state = state.copyWith(displayMode: mode);
  }

  /// 搜索
  void setSearchKeyword(String keyword) {
    state = state.copyWith(searchKeyword: keyword);
  }

  /// 显示渠道搜索对话框
  void showChannelSearchDialog(BuildContext context) {
    final availableChannels = _channelManager?.enabledChannels ?? [];

    AppSheet.show<void>(
      context: context,
      title: '选择搜索渠道',
      content: availableChannels.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Text('没有可用的渠道'),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: availableChannels.map((channel) {
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(discoveryChannelTypeIcon(channel.info.type)),
                  title: Text(channel.info.name),
                  subtitle: Text(channel.info.description),
                  onTap: () {
                    Navigator.of(context).pop();
                    _openChannelSearch(context, channel);
                  },
                );
              }).toList(),
            ),
    );
  }

  /// 打开渠道搜索页面
  void _openChannelSearch(BuildContext context, dynamic channel) {
    // 获取渠道的搜索组件
    final searchWidget = channel.getAddAppWidget(
      context,
      (app) => toggleApp(context, channelCode(channel), app),
    );

    if (searchWidget != null) {
      // 渠道提供了搜索组件：统一底部弹层承载（固定高度内自滚动）
      AppSheet.show<void>(
        context: context,
        title: channel.info.name,
        maxHeightFactor: 0.88,
        scrollable: false,
        contentPadding: EdgeInsets.zero,
        contentCard: false,
        content: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.62,
          child: searchWidget,
        ),
      );
    } else {
      // 渠道不提供搜索组件，显示提示
      AppDialogs.showInfo('${channel.info.name} 不支持搜索功能', title: '提示');
    }
  }

  /// 检查应用是否已添加
  bool isAppAdded(String code, String appId) {
    // 聚合层迁移后 channelId 存真实 channelCode（枚举 type.code / 脚本 channelKey），
    // addedAppsIndex 键与 code 直接一致，无需 'custom' 回退。
    return state.addedAppsIndex[code]?.contains(appId) ?? false;
  }

  /// 添加/移除应用（添加到聚合管理器，用于首页显示）
  ///
  /// Rust 脚本通道（`js_*`）在 flag on 时不在 Dart 渠道注册表里，故不能要求
  /// [ChannelManager.getChannelByCode] 命中——否则点卡片「入库」会静默 no-op
  /// （用户报告「无法入库」）。聚合层 [IAggregateService] 对无渠道实例的 code
  /// 用原始 appId 落库，因此 lane code 直接走聚合即可。
  Future<void> toggleApp(
    BuildContext context,
    String code,
    AppSummary appInfo,
  ) async {
    if (!_canWriteCode(code)) return;
    final key = '$code:${appInfo.appId}';
    if (_disposed || state.pendingApps.contains(key)) return;
    state = state.copyWith(pendingApps: {...state.pendingApps, key});

    try {
      // 走 AddedAppsFacade：Rust `LibraryService.toggle` 写渠道元数据
      // （channel_apps，js lane 由脚本 driver 承接）+ 入库标记（added_apps）。
      // Dart 不再自己补写元数据；canonical id 由 Rust 按 driver 计算。
      final added = await AddedAppsFacade.instance.toggle(
        code,
        appInfo.appId,
        appInfo: appInfo,
      );
      if (_disposed) return;

      // 重新加载该渠道的应用列表
      await _refreshChannelApps(code);
      if (_disposed) return;

      // 通知其余 UI（首页）刷新：flag on 刷新 core 投影，flag off 走旧广播流
      await AddedAppsFacade.instance.notifyAppsChanged();
      if (_disposed) return;

      // 刷新已添加应用索引（更新入库状态图标）
      await _updateAddedAppsIndex();
      if (_disposed || !context.mounted) return;
      if (added) {
        AppDialogs.showSuccess('已添加到首页：${appInfo.name}');
      } else {
        AppDialogs.showInfo('已从首页移除：${appInfo.name}', title: '移除');
      }

      // 添加成功后才弹标签选择框（fire-and-forget，不阻塞切换流程）
      if (added) {
        unawaited(showTagPickerForApp(context, code, appInfo));
      }
    } catch (e) {
      if (!_disposed) {
        AppDialogs.showError('操作失败：$e');
      }
    } finally {
      if (!_disposed) {
        final pending = Set<String>.of(state.pendingApps)..remove(key);
        state = state.copyWith(pendingApps: pending);
      }
    }
  }

  /// 本地库预置分类加载失败/为空时的内置回退列表
  static const List<String> _fallbackPresetTags = [
    '工具',
    '游戏',
    '社交',
    '影音',
    '阅读',
    '效率',
    '系统',
  ];

  /// 应用添加成功后弹出可选分类标签对话框
  ///
  /// 读取当前标签 -> 加载预置分类（本地库 AppCategory.description，失败回退内置列表）
  /// -> 展示对话框 -> 用户确认后整体保存（替换语义）。
  Future<void> showTagPickerForApp(
    BuildContext context,
    String code,
    AppSummary appInfo,
  ) async {
    // 关键：标签 key 必须与聚合库一致——addApp 落库用的是 canonicalAppId 规范化后的 appId
    // （如 GitHub 收录后为真实包名），原始 appId（如 owner/repo）作 key 会匹配不到聚合库
    final manager = _channelManager;
    final channelInstance = manager?.getChannelByCode(code);
    final isLane = channelInstance == null && _isRustLaneCode(code);
    // 门面可用的枚举渠道（github/vivo/fdroid）即使没有 Dart 实例也可规范化。
    final facadeEligible = manager?.facadeEligible(code) ?? false;
    if (channelInstance == null && !isLane && !facadeEligible) return;
    // lane code 不在 core channel 注册表里：直接用原始 appId（与聚合层一致），
    // 避免对 js_* 发起注定 not_found 的门面调用。
    final canonicalId = isLane
        ? appInfo.appId
        : (manager != null
              ? await manager.canonicalAppIdByCode(code, appInfo)
              : appInfo.appId);
    if (_disposed) return;

    // 读取当前标签（用规范化 appId）；读路径与写路径同源：走 AddedAppsFacade
    // （flag on 读 Rust core / flag off 回落旧 backend），不再直读旧聚合服务。
    final currentTags = await AddedAppsFacade.instance.tags(code, canonicalId);
    if (_disposed) return;

    // 加载预置分类：走 CatalogFacade（flag on 读 Rust core / flag off 回落旧
    // backend），不再直读旧 apps.db。成功/回退结果缓存，避免每次添加都请求。
    List<String> presetTags;
    final cachedPresetTags = _cachedPresetTags;
    if (cachedPresetTags != null) {
      presetTags = cachedPresetTags;
    } else {
      var loaded = <String>[];
      try {
        final categories = await CatalogFacade.instance.categories();
        loaded = categories
            .map((c) => c.description.trim())
            .where((d) => d.isNotEmpty)
            .toList();
      } catch (e) {
        appLog.error('DiscoveryNotifier: 加载预置分类失败，使用内置列表 - $e');
      }
      if (loaded.isEmpty) {
        loaded = List<String>.of(_fallbackPresetTags);
      }
      presetTags = List<String>.unmodifiable(loaded);
      _cachedPresetTags = presetTags;
    }
    if (_disposed || !context.mounted) return;

    // 弹出标签选择对话框
    final result = await showTagPickerDialog(
      context,
      presetTags: presetTags,
      currentTags: currentTags,
    );
    if (result == null) return; // 取消，不保存

    try {
      // 保存标签（用规范化 appId，与聚合库 key 一致）；走 facade 分流
      await AddedAppsFacade.instance.setTags(code, canonicalId, result);
      // 标签变化 → 通知其余 UI（首页）刷新（与旧 setTags 的 _notifyAppsChanged 同义）
      await AddedAppsFacade.instance.notifyAppsChanged();
    } catch (e) {
      appLog.error('DiscoveryNotifier: 保存标签失败 - $e');
      if (!_disposed) {
        AppDialogs.showError('保存标签失败：$e');
      }
    }
  }

  /// Whether a discovery row for [code] can be written to the library.
  ///
  /// A Dart channel instance is the legacy path; Rust script-lane codes and
  /// facade-eligible builtins without a Dart instance (e.g. `gstore`, whose
  /// driver lives only in the Rust core) still write through `AddedAppsFacade`.
  bool _canWriteCode(String code) {
    final manager = _channelManager;
    if (manager == null) return false;
    if (manager.getChannelByCode(code) != null) return true;
    if (_isRustLaneCode(code)) return true;
    return manager.facadeEligible(code);
  }

  /// Whether [code] names an installed Rust-lane pack (`js_*`) this process owns.
  ///
  /// The lane pack is deliberately NOT a Dart channels-domain channel, so a lane
  /// code never resolves through [ChannelManager]; every "入库"/refresh path must
  /// recognise it here instead of requiring a Dart channel instance.
  bool _isRustLaneCode(String code) {
    final lane = RustScriptChannelLane.instance;
    return lane.enabled && lane.packFor(code) != null;
  }

  /// 保存搜索结果到渠道数据库（不直接入库首页）
  /// 用户需在渠道应用列表中选择"入库"才会加入首页
  ///
  /// 返回类型化结果而非 `bool`：
  /// - Rust 脚本通道（`js_*`）：经 [RustScriptChannelLane.addApp]（FRB
  ///   `ScriptApi.addApp`）把 [AppSummary] 映射成 `ChannelAppInfo` 后写入脚本域
  ///   的 `channel_apps` 行；调用失败（例如未知 key 的 typed `pack_not_found`）
  ///   → 带真实错误信息的 [SearchSaveFailed]（writeFailed），绝不静默 `false`。
  /// - Dart 渠道：走 [IChannel.addApp]（逐字节不变）。
  Future<SearchSaveOutcome> saveSearchToChannel(
    String code,
    AppSummary app,
  ) async {
    final rustLane = RustScriptChannelLane.instance;
    if (rustLane.enabled && rustLane.packFor(code) != null) {
      return _saveSearchToRustLane(code, app);
    }
    final manager = _channelManager;
    if (manager == null) {
      return const SearchSaveFailed(
        SearchSaveFailed.channelUnavailable,
        '渠道不可用或未注册',
      );
    }
    try {
      // 经 ChannelManager 门面路由：flag on 时写 Rust core 的 `channel_apps`
      // （core 拥有 channel 域后，Dart 渠道 addApp 会被 LegacyWriteGuard 拒绝），
      // flag off 回落 Dart IChannel.addApp（各渠道内部处理保存逻辑）。
      final result = await manager.addAppByCode(code, app);
      if (!result.success) {
        appLog.error('DiscoveryNotifier: $code 保存搜索结果失败 - ${result.error}');
        return SearchSaveFailed(
          SearchSaveFailed.writeFailed,
          result.error ?? '保存失败',
        );
      }

      // 刷新该渠道的应用列表（让保存的应用出现在渠道视图中）
      await _refreshChannelApps(code);
      // 刷新已添加应用索引（搜索入库后更新状态）
      await _updateAddedAppsIndex();
      return const SearchSaved();
    } catch (e) {
      appLog.error('DiscoveryNotifier: 保存搜索结果失败 - $e');
      return SearchSaveFailed(SearchSaveFailed.writeFailed, e.toString());
    }
  }

  /// 保存搜索结果到 Rust 脚本通道包（`js_*`）。
  ///
  /// 经 [RustScriptChannelLane.addApp]（FRB `ScriptApi.addApp`）写入**脚本域**的
  /// `channel_apps` 行——与 [RustScriptChannelLane.storedApps] 读取的行同一张表，
  /// 因此 `js_*` 通道包无需注册为 channel 域的渠道。成功后按 Dart 路径同一语义
  /// 刷新渠道列表（[_refreshChannelApps]）与已添加索引（[_updateAddedAppsIndex]）
  /// 并返回成功。写入失败（未知 key 的 typed `pack_not_found`、非法 app 等）→
  /// 返回带真实错误信息的 [SearchSaveFailed]（writeFailed），绝不静默 `false`、
  /// 绝不写入旧 Dart 渠道库。
  Future<SearchSaveOutcome> _saveSearchToRustLane(
    String code,
    AppSummary app,
  ) async {
    try {
      await RustScriptChannelLane.instance.addApp(code, app);
    } catch (e) {
      appLog.error('DiscoveryNotifier: $code 保存搜索结果失败 - $e');
      return SearchSaveFailed(SearchSaveFailed.writeFailed, e.toString());
    }

    // 刷新该渠道的应用列表（与 Dart 路径同一刷新语义：重读通道已保存行）
    await _refreshChannelApps(code);
    // 刷新已添加应用索引（搜索入库后更新状态）
    await _updateAddedAppsIndex();
    return const SearchSaved();
  }

  /// 刷新指定渠道的应用列表
  ///
  /// Rust 脚本通道（flag on 且 code 是通道包）读 Rust `channel_apps` 已保存行
  /// （[RustScriptChannelLane.storedApps]，等价 Dart `IChannel.getAllApps` 的只读
  /// 语义）；其余 code 逐字节沿用 Dart 路径。
  Future<void> _refreshChannelApps(String code) async {
    final rustLane = RustScriptChannelLane.instance;
    if (rustLane.enabled && rustLane.packFor(code) != null) {
      try {
        final apps = await rustLane.storedApps(code);
        if (_disposed) return;
        _invalidateChannelCodesCache();
        state = state.copyWith(channelApps: {...state.channelApps, code: apps});
      } catch (e) {
        appLog.error('DiscoveryNotifier: 刷新 Rust 脚本渠道应用失败 - $e');
      }
      return;
    }
    final manager = _channelManager;
    if (manager == null) return;
    try {
      final result = await manager.getAllAppsByCode(code, forceRefresh: true);
      if (_disposed) return;
      if (result.success && result.data != null) {
        _invalidateChannelCodesCache();
        state = state.copyWith(
          channelApps: {...state.channelApps, code: result.data!},
        );
      }
    } catch (e) {
      appLog.error('DiscoveryNotifier: 刷新渠道应用失败 - $e');
    }
  }

  /// 从渠道移除应用（同时从首页聚合移除）
  /// 返回是否成功；[showSnack] 为 false 时静默（批量操作场景）
  Future<bool> removeFromChannel(
    String code,
    String appId, {
    bool showSnack = true,
    bool notifyLibrary = true,
  }) async {
    if (!_canWriteCode(code)) return false;
    final rustLane = RustScriptChannelLane.instance;
    final isRustScript = _isRustLaneCode(code);

    try {
      if (isRustScript) {
        // js_* 由 Rust 脚本通道拥有：直接删 channel_apps 行（脚本 driver 的
        // remove_app 与 addApp 写的是同一张表）。它没有 Dart IChannel 实例，
        // 不能走 manager.getChannelByCode / removeAppByCode 的 Dart 分支。
        await rustLane.removeApp(code, appId);
      } else {
        // 经 ChannelManager 门面路由：flag on 走 core，flag off 回落 Dart IChannel。
        final result = await _channelManager!.removeAppByCode(code, appId);
        if (!result.success) {
          appLog.error('DiscoveryNotifier: $code 移除应用失败 - ${result.error}');
          if (showSnack && !_disposed) {
            AppDialogs.showError('${result.error ?? '未知错误'}', title: '移除失败');
          }
          return false;
        }
      }

      // 若已添加到首页，同步移除——读/写同源经 facade（flag on core / flag off
      // 旧 backend）；不再直读旧聚合服务，避免 flag on 时「删了但索引仍在」。
      var wasAdded = false;
      wasAdded = await AddedAppsFacade.instance.isAdded(code, appId);
      if (wasAdded) {
        await AddedAppsFacade.instance.remove(code, appId);
      }

      // 刷新渠道列表
      await _refreshChannelApps(code);

      // 原先已入库：通知其余 UI 并刷新已添加索引（更新首页/角标）。
      // 批量移除时由调用方在循环结束后统一通知/刷新，避免 N 次重复请求。
      if (wasAdded && notifyLibrary && !_disposed) {
        try {
          await AddedAppsFacade.instance.notifyAppsChanged();
        } catch (e) {
          appLog.error('DiscoveryNotifier: 移除后通知失败 - $e');
        }
        if (!_disposed) {
          await _updateAddedAppsIndex();
        }
      }

      if (showSnack && !_disposed) {
        AppDialogs.showSuccess('已从${getChannelName(code)}移除', title: '已移除');
      }
      return true;
    } catch (e) {
      appLog.error('DiscoveryNotifier: 移除渠道应用失败 - $e');
      if (showSnack && !_disposed) {
        AppDialogs.showError('$e', title: '移除失败');
      }
      return false;
    }
  }

  /// 显示应用操作弹层（长按触发，统一底部 sheet 风格）
  /// 单应用操作：添加到首页/移除首页、从渠道删除、批量管理
  void showAppActions(BuildContext context, String code, AppSummary app) {
    final isAdded = isAppAdded(code, app.appId);
    final theme = Theme.of(context);

    AppSheet.show<void>(
      context: context,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 应用信息头
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Row(
              children: [
                AppIcon(url: app.icon, width: 40, height: 40),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        '${getChannelName(code)} · '
                        '${isAdded ? '已在首页' : '未添加到首页'}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // 添加到首页 / 从首页移除
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              isAdded ? TablerIcons.circle_minus : TablerIcons.circle_plus,
              color: theme.colorScheme.primary,
            ),
            title: Text(isAdded ? '从首页移除' : '添加到首页'),
            onTap: () {
              Navigator.of(context).pop();
              toggleApp(context, code, app);
            },
          ),
          // 从渠道删除（危险操作：统一走 AppDialogs 确认 sheet）
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(TablerIcons.trash, color: theme.colorScheme.error),
            title: Text(
              '从渠道删除',
              style: TextStyle(color: theme.colorScheme.error),
            ),
            onTap: () {
              Navigator.of(context).pop();
              AppDialogs.showConfirmSheet(
                title: '移除应用',
                message: '确定从${getChannelName(code)}移除 ${app.name} 吗？',
                confirmText: '移除',
                cancelText: '取消',
                isDangerous: true,
                onConfirm: () => removeFromChannel(code, app.appId),
              );
            },
          ),
          // 批量管理
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              TablerIcons.list_check,
              color: theme.colorScheme.secondary,
            ),
            title: const Text('批量管理'),
            onTap: () {
              Navigator.of(context).pop();
              toggleMultiSelectMode();
              toggleAppSelection(code, app.appId);
            },
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
      ),
    );
  }

  /// 批量添加（添加渠道的所有应用）
  Future<void> addAllFromChannel(String code) async {
    final apps = state.channelApps[code] ?? [];
    if (apps.isEmpty) return;
    if (!_canWriteCode(code)) return;

    try {
      // 逐应用走 facade（facade 无批量等价方法）；Rust `LibraryService` 每次
      // 调用同时写渠道元数据与入库标记，Dart 不再补写 channel_apps。
      for (final app in apps) {
        await AddedAppsFacade.instance.add(code, app.appId, appInfo: app);
      }
      await AddedAppsFacade.instance.notifyAppsChanged();
      if (!_disposed) {
        AppDialogs.showSuccess('已添加 ${apps.length} 个应用', title: '批量添加');
      }
    } catch (e) {
      if (!_disposed) {
        AppDialogs.showError('$e', title: '操作失败');
      }
    }
  }

  /// 清空渠道的所有已添加应用
  Future<void> clearChannel(String code) async {
    final channelInstance = _channelManager?.getChannelByCode(code);
    if (channelInstance == null) return;

    try {
      // 走 facade 分流：flag on 清 Rust core / flag off 回落旧 backend
      await AddedAppsFacade.instance.clearChannel(code);
      await AddedAppsFacade.instance.notifyAppsChanged();
      if (!_disposed) {
        AppDialogs.showInfo('已清空 $code 渠道的所有应用', title: '已清空');
      }
    } catch (e) {
      if (!_disposed) {
        AppDialogs.showError('$e', title: '操作失败');
      }
    }
  }

  /// 获取筛选后的应用列表
  Map<String, List<AppSummary>> getFilteredApps() {
    return buildDiscoveryFilteredApps(
      channelApps: state.channelApps,
      selectedChannel: state.selectedChannel,
      displayMode: state.displayMode,
      searchKeyword: state.searchKeyword,
      isAdded: isAppAdded,
    );
  }

  /// 获取渠道图标
  IconData getChannelIcon(String code) {
    return discoveryChannelIconForCode(code);
  }

  /// 获取应用总数
  int getTotalAppCount() {
    return state.channelApps.values.fold(0, (sum, apps) => sum + apps.length);
  }

  /// 获取已添加应用总数
  int getAddedAppCount() {
    return state.addedAppsIndex.values.fold(0, (sum, ids) => sum + ids.length);
  }

  /// 显示添加应用的 Bottom Sheet
  /// 直接弹出搜索框 + 渠道多选（默认 F-Droid，记忆上次选中）
  void showAddAppSheet(BuildContext context) {
    if (_channelManager == null) return;

    // 可搜索渠道 = Dart 渠道（枚举/脚本渠道）+ Rust 脚本通道包，按 code 去重。
    final searchableChannels = searchChannelOptions();
    if (searchableChannels.isEmpty) {
      AppDialogs.showInfo('当前没有可用的搜索渠道', title: '提示');
      return;
    }

    void openSheet(List<String> saved) {
      if (_disposed || !context.mounted) return;
      AppSheet.showCustom<void>(
        context: context,
        builder: (sheetContext) => DiscoveryAddAppSearchSheet(
          channels: searchableChannels,
          initialSelectedCodes: saved,
          onSearch: searchChannelApps,
          onSaveToChannel: saveSearchToChannel,
          onSelectionChanged: _saveSelectedChannelCodes,
        ),
      );
    }

    // 有缓存时立即弹出，不再等待异步配置读取；首次则读取后弹出。
    final cached = _cachedSelectedChannels;
    if (cached != null) {
      openSheet(cached);
    } else {
      _loadSelectedChannelCodes().then(openSheet);
    }
  }

  /// 搜索选择器可选渠道（Dart 渠道 + Rust 脚本通道包），按 code 去重并排序。
  ///
  /// Rust 脚本通道（`CoreFlags.jsChannel == true` 时 `dynamicChannels` 为空）的
  /// 已安装通道包并入，使导入的 `js_*` 渠道在选择器里可选——与渠道列表
  /// （[sortedChannelCodes]）用同一个真相源 [RustScriptChannelLane]。
  /// 展示名取通道包名，缺失回退 code。Dart 渠道与通道包按 code 去重。
  List<SearchChannelOption> searchChannelOptions() {
    return buildDiscoverySearchChannelOptions(_channelManager);
  }

  /// 读取记忆的选中渠道（默认 F-Droid）
  Future<List<String>> _loadSelectedChannelCodes() async {
    List<String> result;
    try {
      final saved = await ConfigService.instance.getT<List<String>>(
        ConfigKeys.selectedChannels,
      );
      result = (saved != null && saved.isNotEmpty) ? saved : const ['fdroid'];
    } catch (e) {
      appLog.error('DiscoveryNotifier: 读取选中渠道失败 - $e');
      result = const ['fdroid'];
    }
    _cachedSelectedChannels = List<String>.unmodifiable(result);
    return _cachedSelectedChannels!;
  }

  /// 保存选中渠道
  Future<void> _saveSelectedChannelCodes(List<String> codes) async {
    _cachedSelectedChannels = List<String>.unmodifiable(codes);
    try {
      await ConfigService.instance.set(
        ConfigKeys.selectedChannels,
        codes,
        source: ConfigChangeSource.user,
      );
    } catch (e) {
      appLog.error('DiscoveryNotifier: 保存选中渠道失败 - $e');
    }
  }

  /// 获取渠道名称
  String getChannelName(String code) {
    return discoveryChannelName(code, manager: _channelManager);
  }

  /// 切换显示模式（简化版本）
  void toggleDisplayMode() {
    switch (state.displayMode) {
      case DisplayMode.all:
        setDisplayMode(DisplayMode.added);
        break;
      case DisplayMode.added:
        setDisplayMode(DisplayMode.notAdded);
        break;
      case DisplayMode.notAdded:
        setDisplayMode(DisplayMode.all);
        break;
    }
  }

  /// 选择搜索渠道
  void selectSearchChannel(ChannelType? channel) {
    _selectedSearchChannel = channel;
  }

  /// 执行搜索
  Future<void> performSearch() async {
    final keyword = searchController.text.trim();
    if (keyword.isEmpty) {
      return;
    }

    // 如果有选中的搜索渠道，只在该渠道搜索
    if (_selectedSearchChannel != null) {
      await _searchInChannel(_selectedSearchChannel!.code, keyword);
    } else {
      // 搜索所有渠道：枚举渠道（enabledChannels）+ 动态脚本渠道（dynamicChannels），
      // 按 channelCode 去重——enabledChannels 中 custom 槽位存最后一个 JS 渠道，
      // dynamicChannels 含全部 JS 渠道（含 custom 槽位那个），去重避免重复搜索。
      final searched = <String>{};
      for (var channel
          in _channelManager?.enabledChannels ?? const <IChannel>[]) {
        final code = channelCode(channel);
        if (searched.add(code)) {
          await _searchInChannel(code, keyword);
        }
      }
      for (var channel
          in _channelManager?.dynamicChannels ?? const <IChannel>[]) {
        final code = channelCode(channel);
        if (searched.add(code)) {
          await _searchInChannel(code, keyword);
        }
      }
      // Rust 脚本通道（flag on 时 dynamicChannels 为空）同样纳入搜索。
      for (final code in RustScriptChannelLane.instance.codes) {
        if (searched.add(code)) {
          await _searchInChannel(code, keyword);
        }
      }
    }
  }

  /// 在指定渠道搜索并把结果写入发现页状态
  Future<void> _searchInChannel(String code, String keyword) async {
    if (_channelManager == null) return;
    try {
      final apps = await searchChannelApps(code, keyword);
      if (_disposed) return;
      _invalidateChannelCodesCache();
      state = state.copyWith(channelApps: {...state.channelApps, code: apps});
    } catch (e) {
      appLog.error('DiscoveryNotifier: 搜索 $code 失败 - $e');
    }
  }

  /// 在单个渠道搜索：Rust 脚本通道包执行脚本入口，其余走 [ChannelManager]。
  ///
  /// 发现页搜索栏（[_searchInChannel]）与搜索选择器（`_AddAppSearchSheet`）共用
  /// 此路由，避免两条搜索路径的 lane 判定分叉。
  ///
  /// Rust 脚本渠道执行脚本自身的搜索入口（等价 JsChannel.searchApps：先跑
  /// searchApps，未实现则跑 getAllApps 本地过滤），**不按已保存行过滤**——新导入
  /// 的包还没有 channel_apps 行，过滤会得到空结果（搜索渠道不显示）。
  Future<List<AppSummary>> searchChannelApps(
    String code,
    String keyword,
  ) async {
    final rustLane = RustScriptChannelLane.instance;
    if (rustLane.enabled && rustLane.packFor(code) != null) {
      return rustLane.searchApps(code, keyword);
    }
    if (_channelManager == null) return const [];
    final result = await _channelManager!.searchAppsByCode(
      code,
      keyword,
      forceRefresh: true,
    );
    if (result.success && result.data != null) return result.data!;
    return const [];
  }

  /// 防抖搜索
  void debounceSearch() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      performSearch();
    });
  }

  /// 显示批量操作菜单
  void showBatchActions(BuildContext context) {
    AppSheet.show<void>(
      context: context,
      title: '批量操作',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(TablerIcons.checks),
            title: const Text('全选当前页面'),
            onTap: () {
              Navigator.of(context).pop();
              _selectAllInCurrentView();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(TablerIcons.circle_plus),
            title: const Text('批量添加已选'),
            onTap: () {
              Navigator.of(context).pop();
              _batchAddSelected();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(TablerIcons.circle_minus),
            title: const Text('批量移除已选'),
            onTap: () {
              Navigator.of(context).pop();
              _batchRemoveSelected();
            },
          ),
        ],
      ),
    );
  }

  /// 全选当前视图
  void _selectAllInCurrentView() {
    AppDialogs.showInfo('批量操作功能开发中', title: '提示');
  }

  /// 批量添加
  void _batchAddSelected() {
    AppDialogs.showInfo('批量操作功能开发中', title: '提示');
  }

  /// 批量移除（从渠道删除选中的应用，供 UI 调用）
  Future<void> batchRemoveSelected() => _batchRemoveSelected();

  /// 批量移除（从渠道删除选中的应用）
  Future<void> _batchRemoveSelected() async {
    if (_disposed) return;
    if (state.selectedApps.isEmpty) return;

    final confirmed = await AppDialogs.showConfirmSheet(
      title: '移除应用',
      message: '确定从渠道移除选中的 ${state.selectedApps.length} 个应用吗？',
      confirmText: '移除',
      cancelText: '取消',
      isDangerous: true,
    );
    if (_disposed || confirmed != true) return;

    int successCount = 0;
    int failCount = 0;
    final keys = List<String>.from(state.selectedApps);

    for (final key in keys) {
      if (_disposed) break;
      final parts = key.split(':');
      if (parts.length != 2) continue;
      final channelCode = parts[0];
      final appId = parts[1];
      if (!_canWriteCode(channelCode)) continue;

      try {
        final ok = await removeFromChannel(
          channelCode,
          appId,
          showSnack: false,
          notifyLibrary: false,
        );
        if (ok) {
          successCount++;
        } else {
          failCount++;
        }
      } catch (e) {
        failCount++;
        appLog.error('DiscoveryNotifier: 批量移除 $channelCode:$appId 失败 - $e');
      }
    }

    if (_disposed) return;
    // 批量完成后再统一通知/刷新索引，避免每个条目重复请求。
    if (successCount > 0) {
      try {
        await AddedAppsFacade.instance.notifyAppsChanged();
      } catch (e) {
        appLog.error('DiscoveryNotifier: 批量移除通知失败 - $e');
      }
      if (!_disposed) {
        await _updateAddedAppsIndex();
      }
    }
    if (_disposed) return;
    // 清空选择并退出多选
    state = state.copyWith(selectedApps: const {}, isMultiSelectMode: false);

    AppDialogs.showInfo('成功: $successCount, 失败: $failCount', title: '移除完成');
  }
}

/// 发现页 provider（页面级 autoDispose：切走销毁，回来重建加载）。
final discoveryProvider =
    NotifierProvider.autoDispose<DiscoveryNotifier, DiscoveryState>(
      DiscoveryNotifier.new,
    );
