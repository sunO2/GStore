import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/core/utils/unit.dart';

import 'proxy_page_visibility.dart';
import 'proxy_requests_page.dart';
import 'proxy_stats_facade.dart';
import 'proxy_stats_helpers.dart';

/// 统计 CSV 另存接缝（测试注入；为空时走 [FilePicker.platform.saveFile]）。
typedef ProxyStatsSaveFile = Future<String?> Function({
  required String fileName,
  required Uint8List bytes,
  required List<String> allowedExtensions,
});

/// 时间范围选项。
class _RangeOption {
  const _RangeOption(this.label, this.rangeMs);

  final String label;
  final int rangeMs;
}

const List<_RangeOption> _rangeOptions = [
  _RangeOption('全部', 0),
  _RangeOption('5 分钟', 5 * 60 * 1000),
  _RangeOption('1 小时', 60 * 60 * 1000),
  _RangeOption('24 小时', 24 * 60 * 60 * 1000),
];

/// 域名列表请求上限。
const int _domainLimit = 200;

/// 总览 Top 域名请求 / 展示条数。
const int _topDomainLimit = 5;

/// 实时刷新周期。
const Duration _liveInterval = Duration(seconds: 2);

/// 域名统计看板（纯展示 / 触发层）。
///
/// * 顶部**流量总览**：拉取 `stats.traffic.get` 展示后端聚合的上/下行总量、
///   速率（`/s`）、活动连接与 Top 域名；**不聚合任何总量**。
/// * 域名列表：拉取 `stats.domain.get`（`sort` / `rangeMs`）并按单行字段展示
///   域名、连接数、上/下行字节、最近时间与出站/规则。
/// * **实时刷新**：开关打开后每 ~2s 重拉 `stats.traffic.get` +
///   `stats.domain.get`；[dispose] 取消定时器。
/// * 重置走 [AppDialogs.showConfirmSheet]（危险操作）后 `stats.domain.reset`。
///
/// 字节等口径由 Rust 计算，Dart 仅用 [byteSize] 格式化单值。
class ProxyStatsPage extends StatefulWidget {
  const ProxyStatsPage({
    super.key,
    this.facade,
    this.onDrilldown,
    this.saveFile,
  });

  /// 统计门面（测试可注入假实现；为空时用生产适配器）。
  final ProxyStatsFacade? facade;

  /// 域名下钻接缝（测试可注入假实现；为空时推入按域名筛选的请求列表页）。
  final void Function(DomainStat stat)? onDrilldown;

  /// CSV 另存接缝（测试可注入；为空时走 [FilePicker.platform.saveFile]）。
  final ProxyStatsSaveFile? saveFile;

  @override
  State<ProxyStatsPage> createState() => _ProxyStatsPageState();
}

class _ProxyStatsPageState extends State<ProxyStatsPage>
    with ProxyPageVisibilityMixin<ProxyStatsPage> {
  late final ProxyStatsFacade _facade;

  bool _loading = true;
  TrafficSnapshot? _traffic;
  String? _trafficError;
  DomainPage? _page;
  String? _domainError;
  ProxyStatSort _sort = ProxyStatSort.bytes;
  bool _ascending = false;
  int _rangeMs = 0;

  bool _exporting = false;

  bool _live = false;
  Timer? _liveTimer;

  LedgerReport? _ledger;
  String? _ledgerError;
  bool _ledgerBusy = false;

  /// 请求序号：每次刷新自增；过期慢响应直接丢弃，避免覆盖更新的数据。
  int _requestSeq = 0;

  /// 是否有刷新在途：用于实时轮询防重入（手动刷新以新序号接替）。
  bool _refreshing = false;

  /// 本地排序缓存（按 page 引用 / 排序列 / 方向复用，避免一次 build 排序两次）。
  List<DomainStat>? _sortedCache;
  DomainPage? _sortedCachePage;
  ProxyStatSort? _sortedCacheSort;
  bool? _sortedCacheAsc;

  @override
  void initState() {
    super.initState();
    _facade = widget.facade ?? ProxyModuleStatsFacade();
    unawaited(_reload());
    unawaited(_loadLedger());
  }

  @override
  void dispose() {
    _liveTimer?.cancel();
    _liveTimer = null;
    _requestSeq++;
    _refreshing = false;
    super.dispose();
  }

  @override
  void onPageVisibilityChanged(bool visible) {
    if (!visible) {
      _stopLiveTimer();
      return;
    }
    if (!_live) return;
    _startLiveTimer();
    unawaited(_reload(skipIfUnchanged: true));
  }

  /// 刷新总览 + 域名：并行拉取、合并为**一次** `setState`；旧数据在刷新期间保留。
  ///
  /// [skipIfUnchanged] 用于实时轮询：关键字段无变化时不重建页面。
  Future<void> _reload({bool skipIfUnchanged = false}) async {
    final seq = ++_requestSeq;
    _refreshing = true;
    final rangeMs = _rangeMs;
    final sort = _sort;
    final trafficFuture = _fetchTraffic();
    final domainFuture = _fetchDomains(rangeMs: rangeMs, sort: sort);
    final traffic = await trafficFuture;
    final domains = await domainFuture;
    if (!mounted || seq != _requestSeq) return;
    _refreshing = false;
    final nextTraffic = traffic.isSuccess ? traffic.value : _traffic;
    final nextTrafficError = traffic.isSuccess ? null : traffic.error;
    final nextPage = domains.isSuccess ? domains.value : _page;
    final nextDomainError = domains.isSuccess ? null : domains.error;
    final unchanged =
        skipIfUnchanged &&
        !_loading &&
        _trafficError == nextTrafficError &&
        _domainError == nextDomainError &&
        _nullableTrafficEqual(_traffic, nextTraffic) &&
        _nullablePageEqual(_page, nextPage);
    if (unchanged) return;
    setState(() {
      if (traffic.isSuccess) {
        _traffic = traffic.value;
        _trafficError = null;
      } else {
        _trafficError = traffic.error;
      }
      if (domains.isSuccess) {
        _page = domains.value;
        _domainError = null;
      } else {
        _domainError = domains.error;
      }
      _loading = false;
    });
  }

  static bool _nullableTrafficEqual(TrafficSnapshot? a, TrafficSnapshot? b) {
    if (a == null || b == null) return a == null && b == null;
    return statsTrafficSnapshotEqual(a, b);
  }

  static bool _nullablePageEqual(DomainPage? a, DomainPage? b) {
    if (a == null || b == null) return a == null && b == null;
    return statsDomainPageEqual(a, b);
  }

  Future<_LoadResult<TrafficSnapshot>> _fetchTraffic() async {
    try {
      final traffic = await _facade.statsTrafficGet(
        const StatsTrafficGetRequest(topDomains: _topDomainLimit),
      );
      return _LoadResult.success(traffic);
    } on ProxyModuleException catch (error) {
      return _LoadResult.failure(error.message);
    } catch (error) {
      return _LoadResult.failure('流量总览加载失败：$error');
    }
  }

  Future<_LoadResult<DomainPage>> _fetchDomains({
    required int rangeMs,
    required ProxyStatSort sort,
  }) async {
    try {
      final page = await _facade.statsDomainGet(
        StatsDomainGetRequest(
          rangeMs: rangeMs == 0 ? null : rangeMs,
          sort: proxyStatsServerSortFor(sort),
          limit: _domainLimit,
        ),
      );
      return _LoadResult.success(page);
    } on ProxyModuleException catch (error) {
      return _LoadResult.failure(error.message);
    } catch (error) {
      return _LoadResult.failure('统计加载失败：$error');
    }
  }

  void _startLiveTimer() {
    _liveTimer?.cancel();
    _liveTimer = null;
    if (!_live || !isPageVisible) return;
    _liveTimer = Timer.periodic(_liveInterval, (_) {
      if (!isPageVisible || _refreshing) return;
      unawaited(_reload(skipIfUnchanged: true));
    });
  }

  void _stopLiveTimer() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  /// 开关实时刷新：打开后每 [_liveInterval] 重拉总览 + 域名。
  void _toggleLive() {
    setState(() => _live = !_live);
    if (_live) {
      _startLiveTimer();
    } else {
      _stopLiveTimer();
    }
  }

  void _onSortSelected(ProxyStatSort sort) {
    setState(() {
      if (_sort == sort) {
        _ascending = !_ascending;
      } else {
        _sort = sort;
        _ascending = false;
      }
    });
    // 本地排序即时生效；服务端排序仅静默刷新（不切整页 loading）。
    unawaited(_reload());
  }

  void _onRangeSelected(_RangeOption option) {
    if (_rangeMs == option.rangeMs) return;
    setState(() => _rangeMs = option.rangeMs);
    // 保留旧数据骨架，静默拉取新时间范围。
    unawaited(_reload());
  }

  /// 本地排序：仅比较**单行**字段（不聚合）；`bytes` 信任后端降序，
  /// 升序时直接反转后端顺序。结果按 page/列/方向缓存。
  List<DomainStat> get _sortedDomains {
    if (_sortedCache != null &&
        identical(_sortedCachePage, _page) &&
        _sortedCacheSort == _sort &&
        _sortedCacheAsc == _ascending) {
      return _sortedCache!;
    }
    final domains = List<DomainStat>.of(_page?.domains ?? const <DomainStat>[]);
    if (domains.isNotEmpty) {
      _sortDomainsInPlace(domains);
    }
    _sortedCache = domains;
    _sortedCachePage = _page;
    _sortedCacheSort = _sort;
    _sortedCacheAsc = _ascending;
    return domains;
  }

  void _sortDomainsInPlace(List<DomainStat> domains) {
    if (_sort == ProxyStatSort.bytes) {
      // bytes 信任后端降序；升序时反转。
      if (_ascending) {
        final reversed = domains.reversed.toList();
        domains
          ..clear()
          ..addAll(reversed);
      }
      return;
    }
    switch (_sort) {
      case ProxyStatSort.bytes:
        break;
      case ProxyStatSort.connections:
        domains.sort((a, b) => a.connections.compareTo(b.connections));
      case ProxyStatSort.upload:
        domains.sort((a, b) => a.uploadBytes.compareTo(b.uploadBytes));
      case ProxyStatSort.download:
        domains.sort((a, b) => a.downloadBytes.compareTo(b.downloadBytes));
      case ProxyStatSort.lastSeen:
        domains.sort((a, b) => a.lastSeenMs.compareTo(b.lastSeenMs));
      case ProxyStatSort.domain:
        domains.sort(
          (a, b) => a.domain.toLowerCase().compareTo(b.domain.toLowerCase()),
        );
      case ProxyStatSort.outbound:
        domains.sort((a, b) {
          final byOutbound = a.outbound.compareTo(b.outbound);
          if (byOutbound != 0) return byOutbound;
          return a.rule.compareTo(b.rule);
        });
    }
    // 本地比较器一律升序；降序在此统一反转（bytes 已信任后端降序并提前返回）。
    if (!_ascending) {
      final reversed = domains.reversed.toList();
      domains
        ..clear()
        ..addAll(reversed);
    }
  }

  Future<void> _confirmReset() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '重置域名统计',
      message: '将清空全部域名聚合数据，且无法撤销。确定继续吗？',
      confirmText: '重置',
      isDangerous: true,
      icon: const Icon(TablerIcons.trash),
    );
    if (ok != true || !mounted) return;
    try {
      final result = await _facade.statsDomainReset();
      if (!mounted) return;
      AppDialogs.showSuccess('已重置 ${result.cleared} 条统计');
      await _reload();
    } on ProxyModuleException catch (error) {
      AppDialogs.showError(error.message, title: '重置失败');
    } catch (error) {
      AppDialogs.showError('重置失败：$error');
    }
  }

  /// 域名下钻：推入按该域名筛选的请求列表页（测试经 [ProxyStatsPage.onDrilldown]）。
  void _openDomainRequests(DomainStat stat) {
    final drilldown = widget.onDrilldown;
    if (drilldown != null) {
      drilldown(stat);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ProxyRequestsPage(initialDomain: stat.domain),
      ),
    );
  }

  Future<void> _copyText(String text, String label) async {
    if (text.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (error) {
      if (!mounted) return;
      AppDialogs.showError('复制失败：$error');
      return;
    }
    if (!mounted) return;
    AppDialogs.showSuccess('已复制$label');
  }

  /// 导出当前页统计为 CSV（经 [ProxyStatsPage.saveFile] 接缝落盘）。
  Future<void> _exportCsv() async {
    if (_exporting) return;
    final domains = _page?.domains ?? const <DomainStat>[];
    if (domains.isEmpty) {
      AppDialogs.showError('暂无统计数据可导出', title: '导出失败');
      return;
    }
    setState(() => _exporting = true);
    final saveFile = widget.saveFile ?? _defaultSaveFile;
    try {
      final bytes = Uint8List.fromList(utf8.encode(buildStatsCsv(domains)));
      final output = await saveFile(
        fileName: 'gstore_stats_${_exportTimestamp()}.csv',
        bytes: bytes,
        allowedExtensions: const <String>['csv'],
      );
      if (!mounted) return;
      setState(() => _exporting = false);
      if (output == null || output.isEmpty) return; // 用户取消：静默
      AppDialogs.showSuccess('已导出 ${domains.length} 条域名统计');
    } catch (error) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppDialogs.showError('导出失败：$error', title: '导出失败');
    }
  }

  static Future<String?> _defaultSaveFile({
    required String fileName,
    required Uint8List bytes,
    required List<String> allowedExtensions,
  }) async {
    final uri = await FilePicker.saveFile(
      dialogTitle: '保存域名统计',
      fileName: fileName,
      bytes: bytes,
    );
    return uri?.toString();
  }

  String _exportTimestamp() {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('流量统计'),
        actions: [
          IconButton(
            key: const Key('stats_export'),
            tooltip: '导出 CSV',
            icon: _exporting
                ? const AppLoading(size: AppLoadingSize.small)
                : const Icon(TablerIcons.file_download),
            onPressed: (_page == null || _exporting) ? null : _exportCsv,
          ),
          IconButton(
            tooltip: '重置统计',
            icon: const Icon(TablerIcons.trash),
            onPressed: _page == null ? null : _confirmReset,
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    // 首屏：总览与表格都还没有数据时展示整页 loading。
    if (_loading && _traffic == null && _page == null) {
      return const Center(child: AppLoading(size: AppLoadingSize.medium));
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildTrafficOverview(context)),
          SliverToBoxAdapter(child: _buildControls(context)),
          ..._buildDomainSlivers(context),
          if (_ledgerFacade != null)
            SliverToBoxAdapter(child: _buildLedgerCard(context)),
        ],
      ),
    );
  }

  ProxyLedgerFacade? get _ledgerFacade {
    final facade = _facade;
    return facade is ProxyLedgerFacade ? facade as ProxyLedgerFacade : null;
  }

  Future<void> _loadLedger() async {
    final ledger = _ledgerFacade;
    if (ledger == null) return;
    setState(() {
      _ledgerBusy = true;
      _ledgerError = null;
    });
    try {
      final report = await ledger.statsLedgerGet(const StatsLedgerGetRequest());
      if (!mounted) return;
      setState(() {
        _ledger = report;
        _ledgerBusy = false;
      });
    } on ProxyModuleException catch (e) {
      if (!mounted) return;
      setState(() {
        _ledgerError = e.message;
        _ledgerBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ledgerError = '$e';
        _ledgerBusy = false;
      });
    }
  }

  Future<void> _clearLedger() async {
    final ledger = _ledgerFacade;
    if (ledger == null) return;
    final ok = await AppDialogs.showConfirmSheet(
      title: '清空流量账本',
      message: '将清空持久保存的 62 天流量账本（按主机/应用/策略/接口），确定继续吗？',
      confirmText: '清空',
      isDangerous: true,
      icon: const Icon(TablerIcons.trash),
    );
    if (ok != true || !mounted) return;
    try {
      await ledger.statsLedgerClear();
      if (!mounted) return;
      AppDialogs.showSuccess('流量账本已清空');
      await _loadLedger();
    } on ProxyModuleException catch (e) {
      if (!mounted) return;
      AppDialogs.showError(e.message, title: '清空失败');
    } catch (e) {
      if (!mounted) return;
      AppDialogs.showError('清空失败：$e');
    }
  }

  Widget _buildLedgerCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = _ledger;
    return Padding(
      padding: AppSpacing.allLG,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: AppSpacing.allMD,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ColoredAliIcon(
                    icon: TablerIcons.history,
                    size: AppTypography.iconMD,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '持久流量账本（62 天）',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  IconButton(
                    key: const Key('stats_ledger_refresh'),
                    tooltip: '刷新账本',
                    onPressed: _ledgerBusy ? null : _loadLedger,
                    icon: const Icon(TablerIcons.refresh),
                  ),
                  IconButton(
                    key: const Key('stats_ledger_clear'),
                    tooltip: '清空账本',
                    onPressed: _ledgerBusy ? null : _clearLedger,
                    icon: Icon(TablerIcons.trash, color: scheme.error),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              if (_ledgerError != null)
                Text(
                  _ledgerError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                )
              else if (_ledgerBusy && report == null)
                const Center(child: AppLoading(size: AppLoadingSize.small))
              else if (report == null || report.rows.isEmpty)
                Text(
                  '暂无账本数据',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else ...[
                Text(
                  '${report.from} ~ ${report.to} · 按 ${report.by} · ↑ ${byteSize(report.upload)} · ↓ ${byteSize(report.download)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                for (final row in report.rows.take(20))
                  Padding(
                    padding: AppSpacing.onlyVerticalXS,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            row.name.isEmpty ? '(未知)' : row.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        Text(
                          '↑ ${byteSize(row.upload)} · ↓ ${byteSize(row.download)}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 流量总览（`stats.traffic.get`）：总量 / 速率 / 活动连接 / Top 域名。
  Widget _buildTrafficOverview(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final traffic = _traffic;
    final error = _trafficError;

    return Padding(
      padding: const EdgeInsets.only(
        left: AppSpacing.lg,
        right: AppSpacing.lg,
        top: AppSpacing.lg,
      ),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: AppSpacing.allMD,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ColoredAliIcon(
                    icon: TablerIcons.database,
                    size: AppTypography.iconMD,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text('流量总览', style: theme.textTheme.titleSmall),
                  const Spacer(),
                  FilterChip(
                    key: const Key('stats_live_toggle'),
                    label: const Text('实时'),
                    selected: _live,
                    onSelected: (_) => _toggleLive(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              if (error != null)
                _OverviewError(message: error, onRetry: _reload)
              else if (traffic == null)
                const Padding(
                  padding: AppSpacing.topBottomSM,
                  child: Center(child: AppLoading(size: AppLoadingSize.small)),
                )
              else
                _TrafficOverviewBody(traffic: traffic),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControls(BuildContext context) {
    final theme = Theme.of(context);
    final domains = _sortedDomains;
    return Padding(
      padding: AppSpacing.allLG,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              for (final option in _rangeOptions)
                ChoiceChip(
                  key: Key('stats_range_${option.rangeMs}'),
                  label: Text(option.label),
                  selected: _rangeMs == option.rangeMs,
                  onSelected: (_) => _onRangeSelected(option),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Text('排序', style: theme.textTheme.labelMedium),
              const SizedBox(width: AppSpacing.xs),
              Icon(
                _ascending ? TablerIcons.arrow_up : TablerIcons.arrow_down,
                size: AppTypography.iconSM,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                _ascending ? '升序' : '降序',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              ColoredAliIcon(
                icon: TablerIcons.database,
                size: AppTypography.iconSM,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                '${domains.length} 个域名',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              for (final sort in ProxyStatSort.values)
                ChoiceChip(
                  key: Key('stats_sort_${sort.name}'),
                  label: Text(sort.label),
                  selected: _sort == sort,
                  onSelected: (_) => _onSortSelected(sort),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 域名列表（含空态 / 错误态）。
  List<Widget> _buildDomainSlivers(BuildContext context) {
    final error = _domainError;
    if (error != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyState(
            icon: TablerIcons.alert_circle,
            title: '统计不可用',
            message: error,
            actionLabel: '重试',
            onAction: _reload,
          ),
        ),
      ];
    }
    final domains = _sortedDomains;
    if (domains.isEmpty) {
      return const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyState(
            icon: TablerIcons.database,
            title: '暂无域名统计',
            message: '当前时间范围内没有可展示的域名记录。',
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: AppSpacing.onlyHorizontalLG,
        sliver: SliverList.builder(
          itemCount: domains.length,
          itemBuilder: (context, index) => _DomainStatCard(
            key: ValueKey('stat_row_${domains[index].domain}'),
            stat: domains[index],
            onOpen: () => _openDomainRequests(domains[index]),
            onCopyDomain: () => _copyText(domains[index].domain, '域名'),
            onCopyOutbound: () => _copyText(domains[index].outbound, '出站'),
          ),
        ),
      ),
    ];
  }
}

/// 单次拉取结果（成功值或用户可读错误文案）。
class _LoadResult<T> {
  const _LoadResult.success(this.value) : error = null;

  const _LoadResult.failure(this.error) : value = null;

  final T? value;
  final String? error;

  bool get isSuccess => error == null;
}

/// 总览指标区（后端聚合值，仅展示，不计算）。
class _TrafficOverviewBody extends StatelessWidget {
  const _TrafficOverviewBody({required this.traffic});

  final TrafficSnapshot traffic;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final top = traffic.topDomains.take(_topDomainLimit).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.xl,
          runSpacing: AppSpacing.md,
          children: [
            _OverviewMetric(
              icon: TablerIcons.arrow_up,
              label: '上传',
              value: byteSize(traffic.uploadBytes),
              sub: '${byteSize(traffic.upBps)}/s',
            ),
            _OverviewMetric(
              icon: TablerIcons.arrow_down,
              label: '下载',
              value: byteSize(traffic.downloadBytes),
              sub: '${byteSize(traffic.downBps)}/s',
            ),
            _OverviewMetric(
              icon: TablerIcons.arrows_up_down,
              label: '活动连接',
              value: '${traffic.activeConns}',
            ),
            _OverviewMetric(
              icon: TablerIcons.server,
              label: '域名',
              value: '${traffic.domainCount}',
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'Top 域名',
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        if (top.isEmpty)
          Text(
            '暂无 Top 域名',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          for (final domain in top) _TopDomainRow(stat: domain),
      ],
    );
  }
}

/// 单个总览指标（图标 + 标签 + 值 + 可选副值）。
class _OverviewMetric extends StatelessWidget {
  const _OverviewMetric({
    required this.icon,
    required this.label,
    required this.value,
    this.sub,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: AppTypography.iconXS, color: scheme.primary),
            const SizedBox(width: AppSpacing.xs),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(value, style: theme.textTheme.titleSmall),
        if (sub != null)
          Text(
            sub!,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// Top 域名紧凑行（上/下行分别展示后端字段，不做求和）。
class _TopDomainRow extends StatelessWidget {
  const _TopDomainRow({required this.stat});

  final DomainStat stat;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: AppSpacing.onlyVerticalXS,
      child: Row(
        children: [
          Expanded(
            child: Text(
              stat.domain.isEmpty ? '(未知域名)' : stat.domain,
              style: theme.textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Icon(
            TablerIcons.arrow_up,
            size: AppTypography.iconXXS,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(byteSize(stat.uploadBytes), style: theme.textTheme.labelSmall),
          const SizedBox(width: AppSpacing.sm),
          Icon(
            TablerIcons.arrow_down,
            size: AppTypography.iconXXS,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(byteSize(stat.downloadBytes), style: theme.textTheme.labelSmall),
        ],
      ),
    );
  }
}

/// 总览内联错误（不遮挡域名表格）。
class _OverviewError extends StatelessWidget {
  const _OverviewError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Icon(
          TablerIcons.alert_circle,
          size: AppTypography.iconSM,
          color: scheme.error,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        TextButton(onPressed: onRetry, child: const Text('重试')),
      ],
    );
  }
}

class _DomainStatCard extends StatelessWidget {
  const _DomainStatCard({
    super.key,
    required this.stat,
    required this.onOpen,
    required this.onCopyDomain,
    required this.onCopyOutbound,
  });

  final DomainStat stat;
  final VoidCallback onOpen;
  final VoidCallback onCopyDomain;
  final VoidCallback onCopyOutbound;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: AppSpacing.onlyVerticalXS,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: AppSpacing.allMD,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      stat.domain.isEmpty ? '(未知域名)' : stat.domain,
                      style: theme.textTheme.titleSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!stat.domainKnown)
                    Container(
                      padding: AppSpacing.horizontalSM_verticalXS,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: AppRadius.allMD,
                      ),
                      child: Text(
                        '未知',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  _copyButton(
                    context,
                    key: Key('stat_copy_domain_${stat.domain}'),
                    tooltip: '复制域名',
                    onPressed: onCopyDomain,
                  ),
                  _copyButton(
                    context,
                    key: Key('stat_copy_outbound_${stat.domain}'),
                    tooltip: '复制出站',
                    onPressed: onCopyOutbound,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                _strategyText(stat),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.lg,
                runSpacing: AppSpacing.xs,
                children: [
                  _metric(
                    context,
                    TablerIcons.arrows_up_down,
                    '${stat.connections} 连接',
                  ),
                  _metric(
                    context,
                    TablerIcons.arrow_up,
                    byteSize(stat.uploadBytes),
                  ),
                  _metric(
                    context,
                    TablerIcons.arrow_down,
                    byteSize(stat.downloadBytes),
                  ),
                  _metric(
                    context,
                    TablerIcons.clock,
                    _formatSeen(stat.lastSeenMs),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _copyButton(
    BuildContext context, {
    required Key key,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      key: key,
      tooltip: tooltip,
      iconSize: AppTypography.iconSM,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
      icon: Icon(
        TablerIcons.copy,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
  }

  String _strategyText(DomainStat stat) {
    final parts = <String>[
      if (stat.outbound.isNotEmpty) stat.outbound,
      if (stat.rule.isNotEmpty) stat.rule,
      if (stat.rulePayload.isNotEmpty) stat.rulePayload,
    ];
    return parts.isEmpty ? '未匹配规则' : parts.join(' · ');
  }

  Widget _metric(BuildContext context, IconData icon, String value) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: AppTypography.iconXS,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(width: AppSpacing.xs),
        Text(value, style: theme.textTheme.labelMedium),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ColoredAliIcon(
              icon: TablerIcons.database,
              size: AppTypography.iconXXXL,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: AppSpacing.lg),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

String _formatSeen(int tsMs) {
  if (tsMs <= 0) return '—';
  final time = DateTime.fromMillisecondsSinceEpoch(tsMs).toLocal();
  return '${time.month.toString().padLeft(2, '0')}-'
      '${time.day.toString().padLeft(2, '0')} '
      '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}';
}
