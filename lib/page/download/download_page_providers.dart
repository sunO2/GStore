import 'dart:io';

import 'package:flutter/foundation.dart'
    show compute, debugPrint, listEquals, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/catalog/catalog_facade.dart';
import 'package:gstore/core/download/download_module_unavailable_exception.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';

import 'download_status_utils.dart';

/// 目录门面（catalog 归 Rust core：`CatalogFacade` 恒走 `FrbCatalogBackend`）。
///
/// 下载面板的应用信息（图标/名称）读路径与写路径同源，不再直读旧 `apps.db`。
final downloadCatalogFacadeProvider = Provider<CatalogFacade>((ref) {
  return CatalogFacade.instance;
});

const Object _stateUnset = Object();

/// 下载管理页聚合状态（不可变）。
class DownloadPageState {
  /// 当前筛选类型
  final DownloadFilter filter;

  /// 筛选后的下载分组数据（按应用分组，view 直接消费）
  final List<List<DownloadTask>> groups;

  /// 原始分组数据（用于筛选切换时重放）
  final List<List<DownloadTask>> latestGroups;

  /// 已标记为"已完成但磁盘文件已被外部删除"的任务 id 集合
  /// （如经缓存管理页删除下载文件后，install 按钮/已完成徽标不应继续显示）。
  final Set<int> missingFileIds;

  /// 应用信息缓存（appId → AppInfo?；避免列表滚动时重复查询数据库）
  final Map<String, AppInfo?> appInfoCache;

  /// 是否正在加载（首次加载骨架/loading 用）
  final bool isLoading;

  /// 是否至少完成过一次加载（手工构造状态默认 `true`，Provider 初始 `false`）
  final bool hasLoaded;

  /// 最近一次加载失败的错误信息；成功加载后清空。
  final String? errorMessage;

  /// 批量操作（暂停全部/重试全部/清理/清空等）是否进行中。
  final bool batchBusy;

  /// 派生缓存：整页概览（英雄卡消费）。
  final DownloadOverview? overviewCache;

  /// 派生缓存：筛选计数。
  final Map<DownloadFilter, int>? filterCountsCache;

  /// 派生缓存：按分组 key 的聚合摘要。
  final Map<String, DownloadGroupSummary>? groupSummariesCache;

  /// 派生缓存：筛选后分组的 key 顺序。
  final List<String> orderedGroupKeys;

  /// 派生缓存：筛选后分组 key → 任务列表。
  final Map<String, List<DownloadTask>> groupsByKey;

  const DownloadPageState({
    this.filter = DownloadFilter.all,
    this.groups = const [],
    this.latestGroups = const [],
    this.missingFileIds = const {},
    this.appInfoCache = const {},
    this.isLoading = false,
    this.hasLoaded = true,
    this.errorMessage,
    this.batchBusy = false,
    this.overviewCache,
    this.filterCountsCache,
    this.groupSummariesCache,
    this.orderedGroupKeys = const [],
    this.groupsByKey = const {},
  });

  DownloadPageState copyWith({
    DownloadFilter? filter,
    List<List<DownloadTask>>? groups,
    List<List<DownloadTask>>? latestGroups,
    Set<int>? missingFileIds,
    Map<String, AppInfo?>? appInfoCache,
    bool? isLoading,
    bool? hasLoaded,
    Object? errorMessage = _stateUnset,
    bool? batchBusy,
    Object? overviewCache = _stateUnset,
    Object? filterCountsCache = _stateUnset,
    Object? groupSummariesCache = _stateUnset,
    List<String>? orderedGroupKeys,
    Map<String, List<DownloadTask>>? groupsByKey,
  }) {
    return DownloadPageState(
      filter: filter ?? this.filter,
      groups: groups ?? this.groups,
      latestGroups: latestGroups ?? this.latestGroups,
      missingFileIds: missingFileIds ?? this.missingFileIds,
      appInfoCache: appInfoCache ?? this.appInfoCache,
      isLoading: isLoading ?? this.isLoading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      errorMessage: identical(errorMessage, _stateUnset)
          ? this.errorMessage
          : errorMessage as String?,
      batchBusy: batchBusy ?? this.batchBusy,
      overviewCache: identical(overviewCache, _stateUnset)
          ? this.overviewCache
          : overviewCache as DownloadOverview?,
      filterCountsCache: identical(filterCountsCache, _stateUnset)
          ? this.filterCountsCache
          : filterCountsCache as Map<DownloadFilter, int>?,
      groupSummariesCache: identical(groupSummariesCache, _stateUnset)
          ? this.groupSummariesCache
          : groupSummariesCache as Map<String, DownloadGroupSummary>?,
      orderedGroupKeys: orderedGroupKeys ?? this.orderedGroupKeys,
      groupsByKey: groupsByKey ?? this.groupsByKey,
    );
  }

  /// 同步读取缓存中的应用信息（缓存未命中返回 null，view 显示默认图标）
  AppInfo? cachedAppInfo(String appId) => appInfoCache[appId];

  /// 分组 key 列表（缓存缺失时从 [groups] 回退计算）。
  List<String> get effectiveGroupKeys {
    if (orderedGroupKeys.isNotEmpty) return orderedGroupKeys;
    final keys = <String>[];
    for (final group in groups) {
      if (group.isNotEmpty) keys.add(downloadGroupKey(group.first));
    }
    return keys;
  }

  /// 按分组 key 取筛选后的任务列表（缓存缺失时回退扫描 [groups]）。
  List<DownloadTask> groupFor(String key) {
    final cached = groupsByKey[key];
    if (cached != null) return cached;
    for (final group in groups) {
      if (group.isNotEmpty && downloadGroupKey(group.first) == key) {
        return group;
      }
    }
    return const <DownloadTask>[];
  }

  /// 整页概览（缓存缺失时从原始分组回退计算）。
  DownloadOverview get effectiveOverview {
    final cached = overviewCache;
    if (cached != null) return cached;
    final source = latestGroups.isNotEmpty ? latestGroups : groups;
    return summarizeOverview(source);
  }

  /// 筛选计数（缓存缺失时从原始分组回退计算）。
  Map<DownloadFilter, int> get effectiveFilterCounts {
    final cached = filterCountsCache;
    if (cached != null) return cached;
    final source = latestGroups.isNotEmpty ? latestGroups : groups;
    return computeFilterCounts(source);
  }

  /// 分组聚合摘要（缓存缺失时从 [groupFor] 回退计算）。
  DownloadGroupSummary groupSummaryFor(String key) {
    final cached = groupSummariesCache?[key];
    if (cached != null) return cached;
    return summarizeGroup(groupFor(key), missingFileIds);
  }
}

/// 下载管理页控制器（Riverpod 版，替代原 GetxController）。
///
/// 职责：加载/分组/筛选下载任务、订阅 service.watch(id) 实时状态、
/// 已完成文件存在性核对、CRUD（删除/清理/批量操作）、应用信息预取缓存。
class DownloadManagerNotifier extends Notifier<DownloadPageState> {
  final CatalogFacade? catalogFacade;

  DownloadManagerNotifier({this.catalogFacade});

  /// 单一「列表级」watch 订阅（service.watchAll()）。
  ///
  /// 历史（操作卡顿根因）：曾对每个任务各建一条 `service.watch(id)` 订阅。内核的
  /// `watchAll` 是**每条订阅一个** 500 ms 轮询线程，且每次轮询都跑一遍全量
  /// `reconcile()` + `list_core()`（见 `rust/gstore_host/src/bridge.rs`
  /// `DownloadApi::watch_all` 与 `download_host.rs` `refresh_and_list`）。
  /// N 个任务 → N 条线程、N 份全量 sweep；而 `watch(id)` 只是 `watchAll()` 的
  /// 按 id 过滤，于是每条线程都把全部变更行回灌 UI isolate → 每 tick 有
  /// N×变更数 次事件，每次都整体替换 `state` → 列表反复重建 → 卡顿。
  /// 现改为**一条** `watchAll()` 订阅，事件按任务扇出进 state；重试/复活类动作
  /// 按需重建这一条订阅（拿到全新的内核 watch 状态，见 [_resetWatchSubscription]）。
  StreamSubscription<DownloadTask>? _watchSub;

  /// watch 关闭/出错后的延迟重载（debounce，防 onDone 风暴）
  Timer? _reloadTimer;

  IDownloadService? _service;

  /// loadTasks 合并：进行中再来的请求只标记一次待跑，避免 watch 首帧 + 动作刷新
  /// 叠加成重载风暴。
  bool _loadInFlight = false;
  bool _reloadPending = false;
  bool _reloadPendingForce = false;

  /// `_refreshMissingFiles` 上次扫描的「已完成任务签名」；未变化则跳过整轮扫描。
  String? _missingScanKey;

  /// 应用信息并发加载中 Future（同一 appId 并发调用共享同一次查询）。
  final Map<String, Future<({AppInfo? info, bool cacheable})>> _appInfoLoading =
      {};

  /// 已销毁标记：异步任务完成后不得再写 state。
  bool _disposed = false;

  /// 任务 id → (分组下标, 组内下标) 位置索引，供 `_onTaskUpdate` O(1) 定位。
  Map<int, (int, int)> _taskPositions = {};

  /// appInfoCache 上限（超出时淘汰最早写入项）。
  static const int _maxAppInfoCache = 200;

  /// 批量动作受控并发度。
  static const int _batchConcurrency = 4;

  /// 应用信息预取受控并发度。
  static const int _appInfoConcurrency = 4;

  @override
  DownloadPageState build() {
    // 打开下载页也是「该把全局 watcher 拉起来」的触发点：它会经 watchAll()
    // 装配通知与自动安装，而不必在冷启动的模块注册阶段就加载下载内核。
    DownloadTaskWatcher.instance.start(RustDownloadService.instance);
    // 启动「完成后复制到自定义文件夹」服务：幂等；测试/无平台通道环境下
    // 失败只记录日志，不影响下载页初始化。
    try {
      unawaited(
        ManualDownloadCopyService.instance
            .start(RustDownloadService.instance)
            .catchError((Object error, StackTrace stackTrace) {
          debugPrint('下载面板: 启动自定义文件夹复制服务失败 - $error');
        }),
      );
    } catch (error) {
      debugPrint('下载面板: 启动自定义文件夹复制服务失败 - $error');
    }
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _reloadTimer?.cancel();
      _reloadTimer = null;
      _watchSub?.cancel();
      _watchSub = null;
    });
    return const DownloadPageState(hasLoaded: false);
  }

  /// 页面挂载后加载任务（view initState 调用，等价原 onReady）。
  Future<void> load() async {
    _service = ModuleManager.instance.get<IDownloadService>();
    // 页面每次挂载都强制重扫「已完成文件是否存在」：缓存管理页等外部删除后
    // 回到本页要能立刻显示「已删除」；其后的调用再按签名跳过重复扫描。
    _missingScanKey = null;
    await loadTasks(force: true);
  }

  /// 应用筛选条件到分组列表（未变化时复用原组列表引用）。
  List<List<DownloadTask>> _applyFilter(
    List<List<DownloadTask>> groups,
    DownloadFilter filter,
  ) {
    if (filter == DownloadFilter.all) return groups;

    final out = <List<DownloadTask>>[];
    for (final group in groups) {
      if (group.isEmpty) continue;
      var allMatch = true;
      final filtered = <DownloadTask>[];
      for (final item in group) {
        if (matchesFilter(item, filter)) {
          filtered.add(item);
        } else {
          allMatch = false;
        }
      }
      if (filtered.isEmpty) continue;
      out.add(allMatch ? group : filtered);
    }
    return out;
  }

  /// 任务列表的数据源统一走服务接口。
  ///
  /// 必须走接口而不是直接读 Floor：Rust 内核的任务写在模块自己的库里，
  /// 直接读 Floor 会导致「切了内核但面板看不到任务」。下载内核只有一个
  /// （`IDownloadService` → `RustDownloadService`）；服务缺失是**类型化失败**，
  /// 绝不静默回落到 Dart Floor。
  Future<List<DownloadTask>> _allTasks() async {
    final svc = _service ?? ModuleManager.instance.get<IDownloadService>();
    if (svc == null) {
      throw DownloadModuleUnavailableException();
    }
    return svc.listTasks();
  }

  String _formatLoadError(Object error) {
    if (error is DownloadModuleUnavailableException) {
      return error.userMessage;
    }
    return '下载列表加载失败：$error';
  }

  /// 从新管线仓库加载全部任务并重建分组。
  ///
  /// [force] 用于下拉刷新/重试；已加载后普通刷新不会重复进入 loading 状态。
  Future<void> loadTasks({bool force = false}) async {
    if (_disposed) return;
    // 合并并发加载：watch 首帧、动作后刷新、debounce 重载可能同时到达；进行中
    // 只记一次待跑，避免叠加成重载风暴。
    if (_loadInFlight) {
      _reloadPending = true;
      _reloadPendingForce = _reloadPendingForce || force;
      return;
    }
    _loadInFlight = true;
    final firstLoad = !state.hasLoaded;
    if (firstLoad && !state.isLoading) {
      _publish(state.copyWith(isLoading: true, errorMessage: null));
    }
    try {
      List<DownloadTask> tasks;
      try {
        tasks = await _allTasks();
      } catch (e) {
        debugPrint('下载列表加载失败: $e');
        if (!_disposed) {
          _publish(
            state.copyWith(
              isLoading: false,
              errorMessage: _formatLoadError(e),
            ),
          );
        }
        return;
      }
      if (_disposed) return;
      // 按创建时间倒序（与原 DAO createTime DESC 一致）
      tasks.sort(_compareTasksForDisplay);
      final grouped = <String, List<DownloadTask>>{};
      for (final item in tasks) {
        final key = downloadGroupKey(item);
        (grouped[key] ??= <DownloadTask>[]).add(item);
      }
      final rawLatest = grouped.values.toList(growable: false);
      final previousLatest = state.latestGroups;
      final base = state.copyWith(
        isLoading: false,
        hasLoaded: true,
        errorMessage: null,
      );
      _publish(_composeDataState(base, latestGroups: rawLatest));
      if (!identical(previousLatest, state.latestGroups)) {
        _rebuildTaskPositions(state.latestGroups);
      }
      _ensureWatchSubscription();
      // 预取应用信息（异步，不阻塞 UI）
      unawaited(_prefetchAppInfos(state.latestGroups));
      // 异步核对已完成任务的文件是否仍存在（外部删除后更新缺失标记）
      unawaited(_refreshMissingFiles(tasks));
    } finally {
      _loadInFlight = false;
      if (_reloadPending && !_disposed) {
        final pendingForce = _reloadPendingForce;
        _reloadPending = false;
        _reloadPendingForce = false;
        unawaited(loadTasks(force: pendingForce));
      }
    }
  }

  /// 检查已完成任务的主文件是否仍存在；缺失的记入 [missingFileIds]。
  ///
  /// 磁盘扫描（每个已完成任务一次 `File.exists`）在独立 isolate 里批量执行，
  /// 不在 UI isolate 上堆叠回调；且当「已完成任务签名」(id + 路径) 与上次一致
  /// 时整轮跳过，避免每次 loadTasks 都重扫磁盘。
  Future<void> _refreshMissingFiles(List<DownloadTask> tasks) async {
    if (_disposed) return;
    final completed = <DownloadTask>[];
    for (final t in tasks) {
      if (t.id != null && t.status == DownloadStatusEnum.completed) {
        completed.add(t);
      }
    }
    // 变更签名：已完成任务的 (id, filePath) 集合。
    final key =
        (completed.map((t) => '${t.id}:${t.filePath}').toList()..sort()).join('|');
    if (key == _missingScanKey) return;
    _missingScanKey = key;

    if (completed.isEmpty) {
      _setMissingFileIds(const <int>{});
      return;
    }

    final entries =
        completed.map((t) => (t.id!, t.filePath)).toList(growable: false);
    // 磁盘扫描在独立 isolate 批量执行（生产默认），避免 UI isolate 上逐任务
    // File.exists 回调堆叠。测试可注入同步实现，去掉 isolate 调度时序依赖。
    final missing = await DownloadManagerNotifier.scanMissingFiles(entries);
    if (_disposed) return;
    _setMissingFileIds(missing);
  }

  /// 核对单个已完成任务的文件存在性，同步 [missingFileIds]（无变化不发布 state）。
  Future<void> _checkSingleFilePresence(DownloadTask task) async {
    if (_disposed) return;
    final id = task.id;
    if (id == null) return;
    bool exists;
    try {
      exists = await File(task.filePath).exists();
    } catch (_) {
      exists = false;
    }
    if (_disposed) return;
    final prev = state.missingFileIds;
    if (exists) {
      if (!prev.contains(id)) return;
      final next = Set<int>.from(prev)..remove(id);
      _setMissingFileIds(next);
    } else {
      if (prev.contains(id)) return;
      final next = Set<int>.from(prev)..add(id);
      _setMissingFileIds(next);
    }
  }

  /// 更新 missingFileIds 并同步重算受影响的 group summaries。
  void _setMissingFileIds(Set<int> next) {
    if (_disposed) return;
    if (_sameIntSet(state.missingFileIds, next)) return;
    _publish(
      _composeDataState(state, missingFileIds: Set<int>.unmodifiable(next)),
    );
  }

  /// 由原始分组重新计算派生缓存并返回新 state（复用未变化引用）。
  DownloadPageState _composeDataState(
    DownloadPageState base, {
    List<List<DownloadTask>>? latestGroups,
    DownloadFilter? filter,
    Set<int>? missingFileIds,
  }) {
    final nextFilter = filter ?? base.filter;
    final nextMissing = missingFileIds ?? base.missingFileIds;
    final rawLatest = latestGroups ?? base.latestGroups;

    // 1. 复用未变化分组的 List 引用。
    List<List<DownloadTask>> nextLatest;
    if (identical(rawLatest, base.latestGroups) ||
        _sameGroups(rawLatest, base.latestGroups)) {
      nextLatest = base.latestGroups;
    } else {
      final oldByKey = <String, List<DownloadTask>>{};
      for (final group in base.latestGroups) {
        if (group.isNotEmpty) {
          oldByKey[downloadGroupKey(group.first)] = group;
        }
      }
      final out = <List<DownloadTask>>[];
      for (final group in rawLatest) {
        if (group.isEmpty) continue;
        final key = downloadGroupKey(group.first);
        final old = oldByKey[key];
        if (old != null && _sameTaskList(group, old)) {
          out.add(old);
        } else {
          out.add(List<DownloadTask>.of(group));
        }
      }
      nextLatest = _sameGroups(out, base.latestGroups) ? base.latestGroups : out;
    }

    // 2. 筛选后分组（复用未变化组引用与未变化外层列表）。
    final filtered = _applyFilter(nextLatest, nextFilter);
    final nextGroups =
        _sameGroupRefs(filtered, base.groups) ? base.groups : filtered;

    // 3. 筛选后 key 顺序 / groupsByKey 复用（供 view 按 key 构建卡片/读取分组）。
    final nextKeys = <String>[
      for (final group in nextGroups) downloadGroupKey(group.first),
    ];
    final nextOrderedKeys = listEquals(nextKeys, base.orderedGroupKeys)
        ? base.orderedGroupKeys
        : List<String>.of(nextKeys, growable: false);

    var nextGroupsByKey = base.groupsByKey;
    var sameGroupsMap = base.groupsByKey.length == nextKeys.length;
    if (sameGroupsMap) {
      for (var i = 0; i < nextKeys.length; i++) {
        if (!identical(base.groupsByKey[nextKeys[i]], nextGroups[i])) {
          sameGroupsMap = false;
          break;
        }
      }
    }
    if (!sameGroupsMap) {
      nextGroupsByKey = <String, List<DownloadTask>>{
        for (var i = 0; i < nextKeys.length; i++) nextKeys[i]: nextGroups[i],
      };
    }

    // 4. 概览缓存。
    final oldOverview = base.overviewCache;
    final DownloadOverview nextOverview;
    if (identical(nextLatest, base.latestGroups) && oldOverview != null) {
      nextOverview = oldOverview;
    } else {
      final computed = summarizeOverview(nextLatest);
      nextOverview = oldOverview != null && _sameOverview(oldOverview, computed)
          ? oldOverview
          : computed;
    }

    // 5. 筛选计数缓存。
    final oldCounts = base.filterCountsCache;
    final Map<DownloadFilter, int> nextCounts;
    if (identical(nextLatest, base.latestGroups) && oldCounts != null) {
      nextCounts = oldCounts;
    } else {
      final computed = computeFilterCounts(nextLatest);
      nextCounts =
          oldCounts != null && _sameFilterCounts(oldCounts, computed)
              ? oldCounts
              : computed;
    }

    // 6. 分组摘要缓存（逐组复用对象，整体不变时复用 Map；key 来自未筛选分组）。
    final latestKeys = <String>[
      for (final group in nextLatest) downloadGroupKey(group.first),
    ];
    final oldSummaries = base.groupSummariesCache;
    final missingUnchanged = identical(nextMissing, base.missingFileIds) ||
        _sameIntSet(nextMissing, base.missingFileIds);
    final Map<String, DownloadGroupSummary> nextSummaries;
    if (identical(nextLatest, base.latestGroups) &&
        missingUnchanged &&
        oldSummaries != null &&
        oldSummaries.length == latestKeys.length &&
        latestKeys.every((key) => oldSummaries.containsKey(key))) {
      nextSummaries = oldSummaries;
    } else {
      final out = <String, DownloadGroupSummary>{};
      for (var i = 0; i < latestKeys.length; i++) {
        final key = latestKeys[i];
        final computed = summarizeGroup(nextLatest[i], nextMissing);
        final prev = oldSummaries?[key];
        out[key] = prev != null && _sameGroupSummary(prev, computed)
            ? prev
            : computed;
      }
      var reusable = oldSummaries != null && out.length == oldSummaries.length;
      if (reusable) {
        for (final entry in out.entries) {
          if (!identical(oldSummaries[entry.key], entry.value)) {
            reusable = false;
            break;
          }
        }
      }
      nextSummaries = reusable && oldSummaries != null ? oldSummaries : out;
    }

    return base.copyWith(
      filter: nextFilter,
      latestGroups: nextLatest,
      groups: nextGroups,
      missingFileIds: nextMissing,
      overviewCache: nextOverview,
      filterCountsCache: nextCounts,
      groupSummariesCache: nextSummaries,
      orderedGroupKeys: nextOrderedKeys,
      groupsByKey: nextGroupsByKey,
    );
  }

  /// 仅在销毁前发布，且内容完全一致时跳过（避免无变化重建）。
  void _publish(DownloadPageState next) {
    if (_disposed) return;
    if (_samePageState(state, next)) return;
    state = next;
  }

  void _rebuildTaskPositions(List<List<DownloadTask>> groups) {
    final positions = <int, (int, int)>{};
    for (var i = 0; i < groups.length; i++) {
      final group = groups[i];
      for (var j = 0; j < group.length; j++) {
        final id = group[j].id;
        if (id != null) positions[id] = (i, j);
      }
    }
    _taskPositions = positions;
  }

  /// 建立**唯一**的列表级 watch 订阅（`service.watchAll()`）。
  ///
  /// 幂等：已订阅则直接返回。重试/复活类动作需要「全新订阅」以拿到全新的内核
  /// watch 终态闩锁时，先 [_resetWatchSubscription] 再经 [loadTasks] 重建。
  void _ensureWatchSubscription() {
    if (_watchSub != null) return;
    final service = _service ??= ModuleManager.instance.get<IDownloadService>();
    if (service == null) return;
    _watchSub = service.watchAll().listen(
          _onTaskUpdate,
          onError: (_) {
            if (_disposed) return;
            _resetWatchSubscription();
            _scheduleReload();
          },
          onDone: () {
            if (_disposed) return;
            _resetWatchSubscription();
            _scheduleReload();
          },
        );
  }

  /// 取消当前列表级订阅，使下一次 [loadTasks] 重建一条全新的订阅。
  ///
  /// 内核的 watch 变更检测对**每条订阅**按 id 记住「终态只发一次」：一个曾处于
  /// failed/completed 等终态的任务被 retry/restart 复活后，复用的旧订阅永远不会
  /// 再推送它的新进度/完成（见 `rust/gstore_host/src/download_host.rs` 的
  /// `DownloadWatchState`）。因此复活类动作必须换一条全新订阅，否则列表会一直
  /// 停在旧状态。改为单订阅后，重建整条订阅即重置了全部任务的终态闩锁。
  void _resetWatchSubscription() {
    final sub = _watchSub;
    _watchSub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  /// 单个任务状态更新：O(1) 定位并只替换该组，保持其他组/缓存引用不变。
  void _onTaskUpdate(DownloadTask task) {
    if (_disposed) return;
    final id = task.id;
    if (id == null) return;
    final latest = state.latestGroups;
    var pos = _taskPositions[id];
    if (pos == null && latest.isNotEmpty) {
      _rebuildTaskPositions(latest);
      pos = _taskPositions[id];
    }
    if (pos != null) {
      final gi = pos.$1;
      final ti = pos.$2;
      if (gi >= latest.length ||
          ti >= latest[gi].length ||
          latest[gi][ti].id != id) {
        _rebuildTaskPositions(latest);
        pos = _taskPositions[id];
      }
    }
    if (pos == null) {
      // 任务不在现有分组（如新建下载后 watch 先到）：整体重载兜底
      unawaited(loadTasks());
      return;
    }
    final gi = pos.$1;
    final ti = pos.$2;
    final group = latest[gi];
    final existing = group[ti];
    // 内容未变 → 不替换 state（不触发列表重建）。watch 首帧会重放全部
    // 变更行，其中多数与本地一致，跳过它们避免整列表重建。
    if (_sameTask(existing, task)) return;
    final newGroup = List<DownloadTask>.of(group); // 复制内层，避免原地修改
    newGroup[ti] = task;
    final nextLatest = List<List<DownloadTask>>.of(latest);
    nextLatest[gi] = newGroup;
    final keyChanged = downloadGroupKey(existing) != downloadGroupKey(task);
    final Set<int>? nextMissing =
        task.status != DownloadStatusEnum.completed &&
                state.missingFileIds.contains(id)
            ? (Set<int>.from(state.missingFileIds)..remove(id))
            : null;
    _publish(
      _composeDataState(
        state,
        latestGroups: nextLatest,
        missingFileIds: nextMissing,
      ),
    );
    if (keyChanged) _rebuildTaskPositions(state.latestGroups);
    // 状态回到 completed（如重新下载完成）后重新核对文件存在性，
    // 清除旧的"已删除"标记
    if (task.status == DownloadStatusEnum.completed) {
      unawaited(_checkSingleFilePresence(task));
    }
  }

  /// watch 关闭/出错后延迟重载全量任务（防止 onDone 风暴）
  void _scheduleReload() {
    if (_disposed) return;
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 400), () {
      if (_disposed) return;
      _service = ModuleManager.instance.get<IDownloadService>();
      unawaited(loadTasks());
    });
  }

  /// 获取应用信息（带缓存与并发去重；查询失败不永久缓存 null）。
  Future<AppInfo?> getAppInfo(String appId) async {
    final cached = state.appInfoCache;
    if (cached.containsKey(appId)) {
      return cached[appId];
    }
    final CatalogFacade facade =
        catalogFacade ?? ref.read(downloadCatalogFacadeProvider);
    final lookup = await _lookupAppInfo(appId, facade);
    if (lookup.cacheable && !_disposed) {
      _setAppInfoCaches(<String, AppInfo?>{appId: lookup.info});
    }
    return lookup.info;
  }

  Future<({AppInfo? info, bool cacheable})> _lookupAppInfo(
    String appId,
    CatalogFacade facade,
  ) {
    final inflight = _appInfoLoading[appId];
    if (inflight != null) return inflight;
    final completer = Completer<({AppInfo? info, bool cacheable})>();
    final future = completer.future;
    _appInfoLoading[appId] = future;
    () async {
      ({AppInfo? info, bool cacheable}) result;
      try {
        // 读路径与 core 同源：走 CatalogFacade（flag on 读 Rust core / flag off
        // 回落旧 backend），不再直读旧 apps.db。
        final summary = await facade.getApp(appId);
        final info = summary == null
            ? null
            : AppInfo(
                summary.appId,
                summary.name,
                summary.user,
                summary.repositories,
                summary.icon,
                summary.des,
                summary.category,
              );
        result = (info: info, cacheable: true);
      } catch (e) {
        debugPrint('下载面板: 获取应用信息失败 appId=$appId - $e');
        // 查询失败不写入缓存，下次可重试。
        result = (info: null, cacheable: false);
      }
      if (identical(_appInfoLoading[appId], future)) {
        _appInfoLoading.remove(appId);
      }
      if (!completer.isCompleted) completer.complete(result);
    }();
    return future;
  }

  /// 批量更新 appInfoCache（一次 state 发布；超出上限淘汰最早项）。
  void _setAppInfoCaches(Map<String, AppInfo?> updates) {
    if (_disposed || updates.isEmpty) return;
    final current = state.appInfoCache;
    var changed = false;
    for (final entry in updates.entries) {
      if (!current.containsKey(entry.key) ||
          !identical(current[entry.key], entry.value)) {
        changed = true;
        break;
      }
    }
    if (!changed) return;
    final next = <String, AppInfo?>{};
    for (final entry in current.entries) {
      if (!updates.containsKey(entry.key)) next[entry.key] = entry.value;
    }
    for (final entry in updates.entries) {
      next[entry.key] = entry.value;
    }
    while (next.length > _maxAppInfoCache) {
      next.remove(next.keys.first);
    }
    _publish(state.copyWith(appInfoCache: next));
  }

  /// 预取应用信息到缓存（受控并发，仅查询新增 appId，全部完成后一次更新）。
  Future<void> _prefetchAppInfos(List<List<DownloadTask>> groups) async {
    if (_disposed) return;
    final appIds = <String>{};
    for (final group in groups) {
      if (group.isEmpty) continue;
      final appId = group.first.appId;
      if (appId.isEmpty) continue;
      if (state.appInfoCache.containsKey(appId)) continue;
      appIds.add(appId);
    }
    if (appIds.isEmpty) return;
    final CatalogFacade facade =
        catalogFacade ?? ref.read(downloadCatalogFacadeProvider);
    final ids = appIds.toList(growable: false);
    final results = <String, AppInfo?>{};
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        if (_disposed) return;
        final index = nextIndex++;
        if (index >= ids.length) return;
        final appId = ids[index];
        if (state.appInfoCache.containsKey(appId)) continue;
        final lookup = await _lookupAppInfo(appId, facade);
        if (lookup.cacheable) {
          results[appId] = lookup.info;
        }
      }
    }

    final workerCount =
        _appInfoConcurrency < ids.length ? _appInfoConcurrency : ids.length;
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
    if (_disposed || results.isEmpty) return;
    _setAppInfoCaches(results);
  }

  /// 统一包一层变更类服务调用：类型化内核不可用 → 用户可见提示，
  /// 其它错误记录日志并按 [showError] 给出用户可见错误。
  /// 返回是否真正执行成功（失败分支不继续刷新/提示成功）。
  Future<bool> _runServiceAction(
    String label,
    Future<void> Function(IDownloadService service) action, {
    IDownloadService? service,
    bool showError = true,
  }) async {
    final target = service ?? ModuleManager.instance.get<IDownloadService>();
    if (target == null) {
      AppDialogs.showWarning('下载模块未启用');
      return false;
    }
    try {
      await action(target);
      return true;
    } on DownloadModuleUnavailableException catch (e) {
      appLog.error('下载面板: $label 失败 - ${e.userMessage}');
      if (showError) {
        AppDialogs.showError(e.userMessage, title: '下载失败');
      }
      return false;
    } catch (e) {
      appLog.error('下载面板: $label 失败 - $e');
      if (showError) {
        AppDialogs.showError('$label失败：$e', title: '下载失败');
      }
      return false;
    }
  }

  /// 受控并发批量执行任务态服务动作，返回真实成功/失败计数。
  Future<({int success, int failed})> _runTaskBatch(
    List<DownloadTask> tasks,
    Future<bool> Function(DownloadTask task) action,
  ) async {
    if (tasks.isEmpty) return (success: 0, failed: 0);
    var success = 0;
    var failed = 0;
    var nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        if (_disposed) return;
        final index = nextIndex++;
        if (index >= tasks.length) return;
        final ok = await action(tasks[index]);
        if (_disposed) return;
        if (ok) {
          success++;
        } else {
          failed++;
        }
      }
    }

    final workerCount =
        _batchConcurrency < tasks.length ? _batchConcurrency : tasks.length;
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
    return (success: success, failed: failed);
  }

  Future<List<DownloadTask>?> _fetchTasksForBatch(String label) async {
    try {
      return await _allTasks();
    } on DownloadModuleUnavailableException catch (e) {
      AppDialogs.showError(e.userMessage, title: '$label失败');
      return null;
    } catch (e) {
      appLog.error('下载面板: $label 读取任务失败 - $e');
      AppDialogs.showError('$label失败：$e', title: '$label失败');
      return null;
    }
  }

  void _setBatchBusy(bool busy) {
    if (_disposed) return;
    if (state.batchBusy == busy) return;
    _publish(state.copyWith(batchBusy: busy));
  }

  void _showBatchFailure(String action, int success, int failed) {
    AppDialogs.showError(
      '$action完成：成功 $success 个，失败 $failed 个',
      title: success == 0 ? '$action失败' : '部分失败',
    );
  }

  Future<void> _cleanupFiles(List<String> paths) async {
    final nonEmpty =
        paths.where((path) => path.isNotEmpty).toList(growable: false);
    if (nonEmpty.isEmpty) return;
    try {
      await deleteFilesBatch(nonEmpty);
    } catch (e) {
      debugPrint('下载文件清理失败: $e');
    }
  }

  String _taskDisplayName(DownloadTask task) =>
      task.appName.isNotEmpty ? task.appName : task.fileName;

  /// 平台判定接缝：默认读真实平台，测试注入以在非 Android 主机上驱动安装分支。
  ///
  /// 生产始终走 `Platform.isAndroid`；这里只为一处副作用（安装）提供可替身点，
  /// 避免测试必须依赖真机 / 平台通道。
  @visibleForTesting
  static bool Function() isAndroidPlatform = () => Platform.isAndroid;

  /// 磁盘存在性扫描接缝：生产在独立 isolate（[compute]）批量扫描已完成任务文件，
  /// 避免 UI isolate 上逐任务 `File.exists` 回调堆叠；测试注入同步实现以去掉
  /// isolate 调度时序依赖。
  @visibleForTesting
  static Future<Set<int>> Function(List<(int, String)> entries) scanMissingFiles =
      (entries) async {
    try {
      return await compute(_scanMissingFiles, entries);
    } catch (_) {
      // 受限环境 isolate 不可用 → 回落到 UI isolate 单批扫描。
      return _scanMissingFiles(entries);
    }
  };

  /// 下载文件批量删除接缝：生产走后台 isolate（[compute]），不可用时同步回退。
  @visibleForTesting
  static Future<void> Function(List<String> filePaths) deleteFilesBatch =
      _deleteDownloadFilesBatch;

  /// 安装应用（核心安装域优先，回退系统安装）。
  ///
  /// 安装有两条失败通道：`InstallManager.installApk` 返回的 [InstallOutcome]
  /// 结果，以及核心抛出的类型化 [InstallCoreException]（`CORE_E_INSTALL_*`）。
  /// 二者此前都被丢弃 / 未捕获，真机上表现为「点击安装无响应」。这里必须把每条
  /// 失败都转成用户可见提示。
  ///
  /// **诚实契约**：系统安装器 Intent 的"启动"不等于"安装完成"——用户可能取消、
  /// 系统可能因「安装未知应用」权限拒绝、安装器也可能失败。因此 [InstallOutcome.launched]
  /// 只提示「已发起安装，等待系统确认」；真正的终端结果
  /// (installed/denied/failed/timeout) 由 `InstallManager` 的 `install_events`
  /// 订阅或超时截止在到达时提示（见 `_surfaceInstallResult`）。
  ///
  /// 显式点击「安装」意味着"安装/覆盖安装"：即使核心行已是 `installed` 也传
  /// [force] = true，走覆盖安装（Shizuku/系统安装器），不再只提示「已安装」而
  /// 什么都不做（用户需求：点击安装显示已安装，应可覆盖安装）。
  Future<void> installApp(DownloadTask downStatus) async {
    // 安装模块下线 → 注册表取不到服务，降级提示不抛
    final manager = ModuleManager.instance.get<InstallManager>();
    if (manager == null) {
      AppDialogs.showWarning('安装模块未启用');
      return;
    }
    if (!isAndroidPlatform()) {
      AppDialogs.showWarning('当前平台不支持安装 APK');
      return;
    }
    // 非 APK 文件明确提示，绝不静默 no-op（此前该分支直接什么都不做）。
    if (!downStatus.isApk) {
      AppDialogs.showWarning('该文件不是可安装的 APK：${downStatus.fileName}');
      return;
    }

    final name = _taskDisplayName(downStatus);
    try {
      final (outcome, method) =
          await manager.installApk(downStatus.filePath, force: true);
      switch (outcome) {
        case InstallOutcome.installed:
          appLog.info('下载面板: 安装完成 name=$name method=${method.name}');
          AppDialogs.showSuccess('$name 安装完成');
        case InstallOutcome.alreadyInstalled:
          appLog.info('下载面板: 已安装 name=$name method=${method.name}');
          AppDialogs.showSuccess('$name 已安装');
        case InstallOutcome.launched:
          appLog.info('下载面板: 已发起安装 name=$name method=${method.name}');
          AppDialogs.showSuccess('$name 已发起安装，等待系统确认');
        case InstallOutcome.failed:
          appLog.error('下载面板: 安装失败 name=$name method=${method.name}', data: {
            'filePath': downStatus.filePath,
          });
          AppDialogs.showError('$name 安装失败，请检查系统「安装未知应用」权限后重试',
              title: '安装失败');
      }
    } on InstallCoreException catch (e) {
      appLog.error('下载面板: 安装失败 [${e.code}] - ${e.message}', data: {
        'filePath': downStatus.filePath,
      });
      AppDialogs.showError('$name 安装失败：${e.code}', title: '安装失败');
    } catch (e) {
      appLog.error('下载面板: 安装异常 - $e', data: {
        'filePath': downStatus.filePath,
      });
      AppDialogs.showError('$name 安装失败：$e', title: '安装失败');
    }
  }

  /// 恢复下载（断点续传）
  Future<void> resumeDownload(DownloadTask downStatus) async {
    debugPrint(
        'DownloadPanel.action: 继续 id=${downStatus.id} status=${downStatus.status.name}');
    if (!await _runServiceAction(
      '继续',
      (service) => service.resumeTask(downStatus),
    )) {
      return;
    }
    await loadTasks();
  }

  /// 重新下载 / 重试失败任务（交由新 manager 断点续传或强制重下）
  Future<void> retryDownload(DownloadTask downStatus) async {
    debugPrint(
        'DownloadPanel.action: 重试/重新下载 id=${downStatus.id} status=${downStatus.status.name}');
    if (!await _runServiceAction(
      '重试',
      (service) => service.retryTask(downStatus),
    )) {
      return;
    }
    // 复活的终态任务必须换新订阅，否则旧订阅的终态闩锁会吞掉后续进度/完成。
    _resetWatchSubscription();
    await loadTasks();
  }

  /// 重新下载：清空已下分段，从 0 开始（区别于"继续/重试"的续传）
  Future<void> restartDownload(DownloadTask downStatus) async {
    debugPrint(
        'DownloadPanel.action: 重新下载 id=${downStatus.id} status=${downStatus.status.name}');
    if (!await _runServiceAction(
      '重新下载',
      (service) => service.restartTask(downStatus),
    )) {
      return;
    }
    _resetWatchSubscription();
    await loadTasks();
  }

  /// 暂停下载
  Future<void> pauseDownload(DownloadTask downStatus) async {
    debugPrint(
        'DownloadPanel.action: 暂停 id=${downStatus.id} status=${downStatus.status.name}');
    if (!await _runServiceAction(
      '暂停',
      (service) => service.pauseTask(downStatus),
    )) {
      return;
    }
    await loadTasks();
    AppDialogs.showSuccess(
      '已暂停 ${_taskDisplayName(downStatus)} 的下载',
      title: '已暂停',
    );
  }

  /// 取消下载 / 取消排队
  Future<void> cancelDownload(DownloadTask downStatus) async {
    final service = ModuleManager.instance.get<IDownloadService>();
    if (service == null) {
      AppDialogs.showWarning('下载模块未启用');
      return;
    }
    if (!await _runServiceAction(
      '取消',
      (target) => target.cancelTask(downStatus),
      service: service,
    )) {
      return;
    }
    await loadTasks();
    AppDialogs.showSuccess(
      '已取消 ${_taskDisplayName(downStatus)} 的下载',
      title: '已取消',
    );
  }

  /// 手动添加下载（通用文件链接）。
  ///
  /// [replaceExisting] 为 true 时强制以 `conflict='replace'` 提交，用于“已有
  /// 同链接非活动记录，确认覆盖重下”的场景。成功后会切回「全部」筛选并强制
  /// 刷新列表；失败交给上层保持表单并提示。
  Future<DownloadTask?> addManualDownload(
    ManualDownloadRequest request, {
    bool replaceExisting = false,
  }) async {
    final service = _service ?? ModuleManager.instance.get<IDownloadService>();
    if (service == null) {
      AppDialogs.showWarning('下载模块未启用');
      return null;
    }
    _service ??= service;
    final effective = replaceExisting
        ? request.copyWith(conflict: 'replace')
        : request;
    try {
      final task = await service.startManualDownload(effective);
      if (!_disposed) {
        _publish(_composeDataState(state, filter: DownloadFilter.all));
        await loadTasks(force: true);
      }
      return task;
    } on DownloadModuleUnavailableException catch (e) {
      appLog.error('下载面板: 添加下载失败 - ${e.userMessage}');
      AppDialogs.showError('添加下载失败：${e.userMessage}');
      return null;
    } catch (e, st) {
      appLog.error('下载面板: 添加下载失败 - $e', data: {'stack': '$st'});
      AppDialogs.showError('添加下载失败：$e');
      return null;
    }
  }

  /// 暂停所有下载中任务
  Future<void> pauseAll() async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('暂停');
      if (tasks == null) return;
      final downloading = tasks
          .where((t) =>
              t.status == DownloadStatusEnum.downloading ||
              t.status == DownloadStatusEnum.connecting)
          .toList(growable: false);
      if (downloading.isEmpty) {
        if (!_disposed) AppDialogs.showInfo('没有可暂停的下载');
        return;
      }
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      final result = await _runTaskBatch(
        downloading,
        (task) => _runServiceAction(
          '批量暂停',
          (target) => target.pauseTask(task),
          service: service,
          showError: false,
        ),
      );
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess('已暂停 ${result.success} 个下载');
      } else {
        _showBatchFailure('暂停', result.success, result.failed);
      }
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 恢复所有已暂停/已取消任务（镜像 [pauseAll]，供下载页英雄卡使用）。
  ///
  /// 只处理 paused / cancelled（可继续的任务），不改动排队与失败任务的既有语义。
  Future<void> resumeAll() async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('恢复');
      if (tasks == null) return;
      final resumable = tasks
          .where((t) =>
              t.status == DownloadStatusEnum.paused ||
              t.status == DownloadStatusEnum.cancelled)
          .toList(growable: false);
      if (resumable.isEmpty) {
        if (!_disposed) AppDialogs.showInfo('没有可恢复的下载');
        return;
      }
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      final result = await _runTaskBatch(
        resumable,
        (task) => _runServiceAction(
          '批量继续',
          (target) => target.resumeTask(task),
          service: service,
          showError: false,
        ),
      );
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess('已恢复 ${result.success} 个下载');
      } else {
        _showBatchFailure('恢复', result.success, result.failed);
      }
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 取消所有排队任务
  Future<void> cancelAllQueued() async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('取消');
      if (tasks == null) return;
      final queued =
          tasks.where((t) => t.status == DownloadStatusEnum.queued).toList(
                growable: false,
              );
      if (queued.isEmpty) {
        if (!_disposed) AppDialogs.showInfo('没有可取消的排队任务');
        return;
      }
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      final result = await _runTaskBatch(
        queued,
        (task) => _runServiceAction(
          '批量取消',
          (target) => target.cancelTask(task),
          service: service,
          showError: false,
        ),
      );
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess('已取消 ${result.success} 个排队任务');
      } else {
        _showBatchFailure('取消', result.success, result.failed);
      }
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 重试所有失败任务
  Future<void> retryAllFailed() async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('重试');
      if (tasks == null) return;
      final failed =
          tasks.where((t) => t.status == DownloadStatusEnum.failed).toList(
                growable: false,
              );
      if (failed.isEmpty) {
        if (!_disposed) AppDialogs.showInfo('没有可重试的失败任务');
        return;
      }
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      final result = await _runTaskBatch(
        failed,
        (task) => _runServiceAction(
          '批量重试',
          (target) => target.retryTask(task),
          service: service,
          showError: false,
        ),
      );
      // 失败任务属于终态：批量重试成功后统一换新订阅（见 _resetWatchSubscription），
      // 避免旧订阅的终态闩锁吞掉新进度。
      if (result.success > 0) {
        _resetWatchSubscription();
      }
      // 批量重试后必须重载：失败任务在列表里是终态，watch 不会主动刷新它们。
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess('已重试 ${result.success} 个失败任务');
      } else {
        _showBatchFailure('重试', result.success, result.failed);
      }
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 删除单个下载记录。
  ///
  /// 顺序：取消活动任务 → removeTask 成功 → 删除文件（仅 [deleteFile] 为 true）
  /// → 刷新列表。若 remove 失败不会提前删除文件；[deleteFile] 为 false 时绝不触碰磁盘。
  Future<void> deleteDownload(
    DownloadTask downStatus, {
    bool deleteFile = true,
  }) async {
    try {
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        AppDialogs.showWarning('下载模块未启用');
        return;
      }

      // 1. 取消正在下载的任务
      if (downStatus.isActive) {
        if (!await _runServiceAction(
          '删除前取消',
          (target) => target.cancelTask(downStatus),
          service: service,
        )) {
          return;
        }
      }

      // 2. 删除任务记录：**必须走服务接口**
      //    Rust 内核的任务存在模块自己的库里，只删 Floor 是删不掉的（列表会"复活"）。
      //    服务缺失时 _runServiceAction 给出类型化提示，绝不回落 Dart Floor。
      if (!await _runServiceAction(
        '删除记录',
        (target) => target.removeTask(downStatus),
        service: service,
      )) {
        return;
      }

      // 3. remove 成功后才删除已下载文件（后台批量 helper）
      if (deleteFile) {
        await _cleanupFiles(<String>[downStatus.filePath]);
      }

      // 4. 刷新列表
      await loadTasks();

      final name = _taskDisplayName(downStatus);
      if (deleteFile) {
        AppDialogs.showSuccess(
          '已删除 $name 的下载记录',
          title: '已删除',
        );
      } else {
        AppDialogs.showSuccess(
          '已删除 $name 的下载记录，已保留下载文件',
          title: '已删除记录',
        );
      }
    } on DownloadModuleUnavailableException catch (e) {
      AppDialogs.showError(e.userMessage, title: '删除失败');
    } catch (e) {
      AppDialogs.showError(
        '删除下载记录失败: $e',
        title: '删除失败',
      );
    }
  }

  /// 删除指定应用的所有下载记录（取消活动任务、remove 记录、可选删文件）。
  Future<void> deleteDownloadsByAppId(
    String appId, {
    bool deleteFile = true,
  }) async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('删除');
      if (tasks == null) return;
      final targets = tasks
          .where((t) => t.appId == appId)
          .toList(growable: false);
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      if (targets.isEmpty) {
        if (!_disposed) {
          AppDialogs.showSuccess('已删除该应用的所有下载记录', title: '已删除');
        }
        return;
      }
      final removed = <DownloadTask>[];
      final result = await _runTaskBatch(targets, (task) async {
        if (task.isActive) {
          final cancelled = await _runServiceAction(
            '删除前取消',
            (target) => target.cancelTask(task),
            service: service,
            showError: false,
          );
          if (!cancelled) return false;
        }
        final ok = await _runServiceAction(
          '删除记录',
          (target) => target.removeTask(task),
          service: service,
          showError: false,
        );
        if (ok) removed.add(task);
        return ok;
      });
      if (deleteFile) {
        await _cleanupFiles(<String>[
          for (final task in removed) task.filePath,
        ]);
      }
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess('已删除该应用的所有下载记录', title: '已删除');
      } else {
        _showBatchFailure('删除', result.success, result.failed);
      }
    } on DownloadModuleUnavailableException catch (e) {
      AppDialogs.showError(e.userMessage, title: '删除失败');
    } catch (e) {
      AppDialogs.showError(
        '删除下载记录失败: $e',
        title: '删除失败',
      );
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 清理已完成的下载记录。
  ///
  /// 批量 remove 并统计真实成功/失败；remove 成功后再按 [deleteFile] 后台批量删文件。
  Future<void> clearCompleted({bool deleteFile = true}) async {
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('清理');
      if (tasks == null) return;
      final completed = tasks
          .where((t) =>
              t.status == DownloadStatusEnum.completed ||
              t.status == DownloadStatusEnum.failed)
          .toList(growable: false);
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      if (completed.isEmpty) {
        if (!_disposed) {
          AppDialogs.showSuccess('没有需要清理的记录', title: '清理完成');
        }
        return;
      }
      final removed = <DownloadTask>[];
      final result = await _runTaskBatch(completed, (task) async {
        final ok = await _runServiceAction(
          '清理记录',
          (target) => target.removeTask(task),
          service: service,
          showError: false,
        );
        if (ok) removed.add(task);
        return ok;
      });
      if (deleteFile) {
        await _cleanupFiles(<String>[
          for (final task in removed) task.filePath,
        ]);
      }
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess(
          result.success > 0
              ? '已清理 ${result.success} 条已完成记录'
              : '没有需要清理的记录',
          title: '清理完成',
        );
      } else {
        _showBatchFailure('清理', result.success, result.failed);
      }
    } on DownloadModuleUnavailableException catch (e) {
      AppDialogs.showError(e.userMessage, title: '清理失败');
    } catch (e) {
      AppDialogs.showError(
        '清理下载记录失败: $e',
        title: '清理失败',
      );
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 清空所有下载记录（确认后取消活动任务、删除文件与记录，并统计真实结果）。
  Future<void> clearAll() async {
    if (_disposed || state.batchBusy) return;
    // 显示确认弹层（统一底部弹层，文案明确会取消活动任务并删除文件与记录）
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '确认清空',
      message: '确定要清空所有下载记录吗？此操作将取消所有活动下载任务，并删除已下载的文件与记录（自定义文件夹中的副本不会被删除），不可恢复。',
      confirmText: '确认清空',
      cancelText: '取消',
      isDangerous: true,
    );

    if (confirmed != true) return;
    if (_disposed || state.batchBusy) return;
    _setBatchBusy(true);
    try {
      final tasks = await _fetchTasksForBatch('清空');
      if (tasks == null) return;
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        if (!_disposed) AppDialogs.showWarning('下载模块未启用');
        return;
      }
      if (tasks.isEmpty) {
        if (!_disposed) {
          AppDialogs.showSuccess('已清空所有下载记录', title: '清空完成');
        }
        return;
      }
      final removed = <DownloadTask>[];
      final result = await _runTaskBatch(tasks, (task) async {
        if (task.isActive) {
          final cancelled = await _runServiceAction(
            '清空前取消',
            (target) => target.cancelTask(task),
            service: service,
            showError: false,
          );
          if (!cancelled) return false;
        }
        final ok = await _runServiceAction(
          '清空记录',
          (target) => target.removeTask(task),
          service: service,
          showError: false,
        );
        if (ok) removed.add(task);
        return ok;
      });
      await _cleanupFiles(<String>[
        for (final task in removed) task.filePath,
      ]);
      await loadTasks();
      if (_disposed) return;
      if (result.failed == 0) {
        AppDialogs.showSuccess(
          '已清空所有下载记录',
          title: '清空完成',
        );
      } else {
        _showBatchFailure('清空', result.success, result.failed);
      }
    } on DownloadModuleUnavailableException catch (e) {
      AppDialogs.showError(e.userMessage, title: '清空失败');
    } catch (e) {
      AppDialogs.showError(
        '清空下载记录失败: $e',
        title: '清空失败',
      );
    } finally {
      _setBatchBusy(false);
    }
  }

  /// 切换筛选类型（当前筛选相同直接 no-op）
  void setFilter(DownloadFilter filter) {
    if (_disposed || filter == state.filter) return;
    _publish(_composeDataState(state, filter: filter));
  }
}

/// 按「最后一次开始时间」倒序；从未开始过回落到创建时间。
///
/// 方案 B：重试/重新下载会刷新 lastStartedAt 并跨重启保留。
int _compareTasksForDisplay(DownloadTask a, DownloadTask b) {
  final ta = a.lastStartedAt > 0
      ? a.lastStartedAt
      : a.createdAt.millisecondsSinceEpoch;
  final tb = b.lastStartedAt > 0
      ? b.lastStartedAt
      : b.createdAt.millisecondsSinceEpoch;
  return tb.compareTo(ta);
}

/// 批量扫描已完成任务的主文件是否存在，返回缺失文件的 id 集合。
///
/// 顶层函数：供 [compute] 在独立 isolate 中执行，避免 UI isolate 上逐任务
/// `File.exists` 回调堆叠。
Future<Set<int>> _scanMissingFiles(List<(int, String)> entries) async {
  final missing = <int>{};
  for (final (id, path) in entries) {
    try {
      if (!await File(path).exists()) missing.add(id);
    } catch (_) {
      missing.add(id);
    }
  }
  return missing;
}

/// 批量删除下载文件：生产在独立 isolate 执行，不可用时同步回退。
Future<void> _deleteDownloadFilesBatch(List<String> filePaths) async {
  if (filePaths.isEmpty) return;
  try {
    await compute(_deleteDownloadFiles, filePaths);
  } catch (_) {
    // 受限环境 isolate 不可用 → 回落到当前 isolate 单批删除。
    await _deleteDownloadFiles(filePaths);
  }
}

String _baseNameOfPath(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index >= 0 ? normalized.substring(index + 1) : normalized;
}

/// 删除单个任务的主文件、`.temp`、连续 `.part{i}`，并扫描同目录清理不连续的分段文件。
///
/// 顶层函数，供 [compute] 在独立 isolate 执行；单文件失败只记录日志不影响其它任务。
Future<void> _deleteDownloadFiles(List<String> filePaths) async {
  if (filePaths.isEmpty) return;
  final dirBaseNames = <String, Set<String>>{};
  final dirsToScan = <String>{};
  for (final rawPath in filePaths) {
    if (rawPath.isEmpty) continue;
    try {
      final file = File(rawPath);
      if (await file.exists()) {
        await file.delete();
      }
      final temp = File('$rawPath.temp');
      if (await temp.exists()) {
        await temp.delete();
      }
      // 连续分段索引（.part0, .part1, ...）
      var partIndex = 0;
      while (true) {
        final part = File('$rawPath.part$partIndex');
        if (!await part.exists()) break;
        await part.delete();
        partIndex++;
      }
      final parent = file.parent.path;
      dirBaseNames.putIfAbsent(parent, () => <String>{}).add(
            _baseNameOfPath(rawPath),
          );
      // 即使主文件已不存在也扫描目录：清理不连续/孤立的分段文件。
      dirsToScan.add(parent);
    } catch (e) {
      debugPrint('删除下载文件失败 $rawPath: $e');
    }
  }

  // 同目录扫描兜底：清理不连续/间隔的分段 part 文件（每目录只列一次）。
  for (final dirPath in dirsToScan) {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) continue;
      final baseNames = dirBaseNames[dirPath];
      if (baseNames == null || baseNames.isEmpty) continue;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _baseNameOfPath(entity.path);
        var matched = false;
        for (final base in baseNames) {
          final prefix = '$base.part';
          if (name.startsWith(prefix)) {
            final suffix = name.substring(prefix.length);
            if (suffix.isNotEmpty && int.tryParse(suffix) != null) {
              matched = true;
            }
          }
          if (matched) break;
        }
        if (!matched) continue;
        try {
          await entity.delete();
        } catch (e) {
          debugPrint('删除分段文件失败 ${entity.path}: $e');
        }
      }
    } catch (e) {
      debugPrint('扫描分段文件目录失败 $dirPath: $e');
    }
  }
}

bool _sameIntSet(Set<int> a, Set<int> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  return a.containsAll(b);
}

bool _sameGroupRefs(List<List<DownloadTask>> a, List<List<DownloadTask>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i])) return false;
  }
  return true;
}

bool _sameOverview(DownloadOverview a, DownloadOverview b) {
  return a.totalSpeedBps == b.totalSpeedBps &&
      a.active == b.active &&
      a.queued == b.queued &&
      a.completed == b.completed &&
      a.failed == b.failed &&
      a.waiting == b.waiting;
}

bool _sameFilterCounts(Map<DownloadFilter, int> a, Map<DownloadFilter, int> b) {
  for (final filter in DownloadFilter.values) {
    if (a[filter] != b[filter]) return false;
  }
  return true;
}

bool _sameGroupSummary(
  DownloadGroupSummary a,
  DownloadGroupSummary b,
) {
  return a.total == b.total &&
      a.completed == b.completed &&
      a.failed == b.failed &&
      a.deleted == b.deleted &&
      a.active == b.active &&
      a.queued == b.queued &&
      a.waiting == b.waiting &&
      a.receivedBytes == b.receivedBytes &&
      a.totalBytes == b.totalBytes &&
      a.speedBps == b.speedBps &&
      a.etaSec == b.etaSec &&
      a.kind == b.kind;
}

bool _samePageState(DownloadPageState a, DownloadPageState b) {
  return a.filter == b.filter &&
      identical(a.groups, b.groups) &&
      identical(a.latestGroups, b.latestGroups) &&
      _sameIntSet(a.missingFileIds, b.missingFileIds) &&
      identical(a.appInfoCache, b.appInfoCache) &&
      a.isLoading == b.isLoading &&
      a.hasLoaded == b.hasLoaded &&
      a.errorMessage == b.errorMessage &&
      a.batchBusy == b.batchBusy &&
      identical(a.overviewCache, b.overviewCache) &&
      identical(a.filterCountsCache, b.filterCountsCache) &&
      identical(a.groupSummariesCache, b.groupSummariesCache) &&
      identical(a.orderedGroupKeys, b.orderedGroupKeys) &&
      identical(a.groupsByKey, b.groupsByKey);
}

bool _sameHeaders(Map<String, String> a, Map<String, String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) return false;
  }
  return true;
}

/// 两个任务在「列表可见字段」上是否等价（用于避免无变化时重建列表）。
///
/// 刻意忽略 createdAt / updatedAt：它们变化不改变列表外观，若纳入比较会让
/// 内核每 tick 的 updated_at 刷新都触发一次整体重建。
bool _sameTask(DownloadTask a, DownloadTask b) {
  if (identical(a, b)) return true;
  if (a.id != b.id ||
      a.moduleTaskId != b.moduleTaskId ||
      a.appId != b.appId ||
      a.appName != b.appName ||
      a.version != b.version ||
      a.fileName != b.fileName ||
      a.url != b.url ||
      a.filePath != b.filePath ||
      a.total != b.total ||
      a.received != b.received ||
      a.status != b.status ||
      a.speedBps != b.speedBps ||
      a.etaSec != b.etaSec ||
      a.error != b.error ||
      a.installAfterDownload != b.installAfterDownload ||
      a.lastStartedAt != b.lastStartedAt ||
      a.retries != b.retries ||
      a.kind != b.kind ||
      a.resourceId != b.resourceId ||
      a.resourceVersion != b.resourceVersion ||
      a.expectedSha256 != b.expectedSha256 ||
      a.actualSha256 != b.actualSha256 ||
      a.failKind != b.failKind ||
      a.queueReason != b.queueReason ||
      !_sameHeaders(a.headers, b.headers)) {
    return false;
  }
  final sa = a.segments;
  final sb = b.segments;
  if (sa == null || sb == null) return sa == sb;
  if (sa.length != sb.length) return false;
  for (var i = 0; i < sa.length; i++) {
    final x = sa[i];
    final y = sb[i];
    if (x.index != y.index ||
        x.startByte != y.startByte ||
        x.endByte != y.endByte ||
        x.received != y.received) {
      return false;
    }
  }
  return true;
}

bool _sameTaskList(List<DownloadTask> a, List<DownloadTask> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_sameTask(a[i], b[i])) return false;
  }
  return true;
}

/// 两组分组在「列表可见字段」上是否等价。
bool _sameGroups(List<List<DownloadTask>> a, List<List<DownloadTask>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final ga = a[i];
    final gb = b[i];
    if (ga.length != gb.length) return false;
    for (var j = 0; j < ga.length; j++) {
      if (!_sameTask(ga[j], gb[j])) return false;
    }
  }
  return true;
}

final downloadManagerProvider =
    NotifierProvider<DownloadManagerNotifier, DownloadPageState>(
  DownloadManagerNotifier.new,
);
