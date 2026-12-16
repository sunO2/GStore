/// 实时连接页（Todo 21，纯展示 / 触发层）。
///
/// 展示 `conn.list` 的活动连接（分页 + 域名 / 出站筛选），并支持单条
/// `conn.close` 与全部 `conn.close_all`。连接表、容量截断、排序与关闭动作全部在
/// Rust 侧（`API.md` §2.10）；Dart 只做「拉取 → 展示 → 触发」。
///
/// **只读契约**：经窄接口 [ProxyConnectionsFacade] 消费冻结的 `conn.*`，不改动
/// 冻结的 [ProxyFacade]。
///
/// 门面与事件流均经构造函数注入，测试无需原生模块（[facade] 默认适配
/// [ProxyModule]，[events] 默认取 [ProxyModule.instance] 的事件流）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/core/utils/unit.dart';

import 'proxy_connections_facade.dart';
import 'proxy_page_visibility.dart';

/// 单次 `conn.list` 拉取上限（契约默认 256；分页由「加载更多」推进）。
const int _pageLimit = 256;

/// 域名 / 出站搜索输入防抖（避免每个按键都请求整页连接表）。
const Duration _filterDebounceDuration = Duration(milliseconds: 280);

/// `proxy.conn` 事件合并防抖（事件风暴只刷新一次）。
const Duration _eventDebounceDuration = Duration(milliseconds: 250);

/// 实时连接页。
class ProxyConnectionsPage extends StatefulWidget {
  const ProxyConnectionsPage({
    super.key,
    this.facade,
    this.events,
    this.initialLive = true,
  });

  /// 连接页门面（测试可注入假实现；为空时用生产适配器）。
  final ProxyConnectionsFacade? facade;

  /// 类型化代理事件流（测试可注入；为空时用 [ProxyModule.instance]）。
  final Stream<ProxyEvent>? events;

  /// 是否监听 `proxy.conn` 事件自动刷新（测试可关闭）。
  final bool initialLive;

  @override
  State<ProxyConnectionsPage> createState() => _ProxyConnectionsPageState();
}

class _ProxyConnectionsPageState extends State<ProxyConnectionsPage>
    with ProxyPageVisibilityMixin<ProxyConnectionsPage> {
  late final ProxyConnectionsFacade _facade;
  late final Stream<ProxyEvent> _events;

  StreamSubscription<ProxyEvent>? _eventSub;
  Timer? _eventDebounce;
  Timer? _filterDebounce;

  final TextEditingController _domainController = TextEditingController();
  final TextEditingController _outboundController = TextEditingController();

  bool _live = true;
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _closingAll = false;

  /// 单飞（in-flight）守卫与 latest-pending 重置刷新队列。
  bool _inFlight = false;
  bool _pendingReset = false;
  bool _pendingResetSilent = true;
  bool _pendingResetEventDriven = true;

  /// 拉取代次：过期响应直接丢弃，保证并发事件不乱序覆盖。
  int _requestSeq = 0;

  /// 事件序号：仅用于判断某次事件是否已被主动刷新覆盖（去重）。
  int _eventSeq = 0;
  int _handledEventSeq = 0;
  bool _absorbEvents = false;

  List<ConnInfo> _connections = const <ConnInfo>[];
  int _count = 0;
  int _capacity = 0;
  bool _hasMore = false;
  String? _error;

  String _domainQuery = '';
  String _outboundQuery = '';

  @override
  void initState() {
    super.initState();
    _facade = widget.facade ?? ProxyModuleConnectionsFacade();
    _events = widget.events ?? ProxyModule.instance.events;
    _live = widget.initialLive;
    if (_live) {
      _eventSub = _events.listen(_onEvent);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _eventDebounce?.cancel();
    _eventDebounce = null;
    _filterDebounce?.cancel();
    _filterDebounce = null;
    _eventSub?.cancel();
    _eventSub = null;
    _domainController.dispose();
    _outboundController.dispose();
    super.dispose();
  }

  @override
  void onPageVisibilityChanged(bool visible) {
    if (!visible) {
      _eventDebounce?.cancel();
      _eventDebounce = null;
      return;
    }
    if (_live) {
      // 恢复前台 / 从覆盖页返回：静默补一次刷新。
      unawaited(_fetch(reset: true, silent: true));
    }
  }

  /// `proxy.conn`（开 / 闭）→ 防抖合并后拉取刷新（拉取为准）。
  void _onEvent(ProxyEvent event) {
    if (!mounted || !_live) return;
    if (event is! ProxyConnEvent) return;
    if (!isPageVisible) return;
    _eventSeq++;
    if (_absorbEvents) {
      // 单条 / 全部断开后的主动刷新吸收同源事件，避免重复请求。
      _handledEventSeq = _eventSeq;
      return;
    }
    _eventDebounce?.cancel();
    _eventDebounce = Timer(_eventDebounceDuration, () {
      _eventDebounce = null;
      if (!mounted || !_live || !isPageVisible) return;
      if (_eventSeq <= _handledEventSeq) return;
      unawaited(_fetch(reset: true, silent: true, eventDriven: true));
    });
  }

  // ==================== 加载 ====================

  /// 首屏 / 手动刷新 / 筛选变化：列表非空时保留旧列表 + 轻量刷新态。
  Future<void> _load() => _fetch(reset: true);

  /// 「加载更多」：按已加载条数作 offset 追加下一页。
  Future<void> _loadMore() => _fetch(reset: false, silent: true);

  Future<void> _fetch({
    required bool reset,
    bool silent = false,
    bool eventDriven = false,
  }) async {
    if (!mounted) return;
    if (!reset) {
      if (_loadingMore || !_hasMore || _inFlight) return;
      setState(() => _loadingMore = true);
      await _runLoadMore();
      return;
    }
    if (_inFlight) {
      _pendingResetSilent = _pendingReset
          ? (_pendingResetSilent && silent)
          : silent;
      _pendingResetEventDriven = _pendingReset
          ? (_pendingResetEventDriven && eventDriven)
          : eventDriven;
      _pendingReset = true;
      // 旧筛选/旧快照的在途响应丢弃。
      _requestSeq++;
      return;
    }
    await _runReset(silent: silent);
  }

  Future<void> _runReset({required bool silent}) async {
    _inFlight = true;
    final seq = ++_requestSeq;
    final eventSeqAtStart = _eventSeq;
    if (!silent) {
      if (_connections.isEmpty) {
        setState(() {
          _loading = true;
          _refreshing = false;
          _error = null;
        });
      } else {
        setState(() {
          _refreshing = true;
          _error = null;
        });
      }
    }
    try {
      final page = await _facade.connList(
        ConnListRequest(
          offset: 0,
          limit: _pageLimit,
          domain: _domainQuery.isEmpty ? null : _domainQuery,
          outbound: _outboundQuery.isEmpty ? null : _outboundQuery,
        ),
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _connections = List<ConnInfo>.of(page.connections);
        _count = page.count;
        _capacity = page.capacity;
        _hasMore = page.hasMore;
        _loading = false;
        _refreshing = false;
        _loadingMore = false;
        _error = null;
        if (eventSeqAtStart > _handledEventSeq) {
          _handledEventSeq = eventSeqAtStart;
        }
      });
    } on ProxyModuleException catch (error) {
      if (!mounted || seq != _requestSeq) return;
      if (silent) {
        _clearTransientLoading();
        return;
      }
      setState(() {
        _error = error.message;
        _loading = false;
        _refreshing = false;
      });
    } catch (error) {
      if (!mounted || seq != _requestSeq) return;
      if (silent) {
        _clearTransientLoading();
        return;
      }
      setState(() {
        _error = '连接列表加载失败：$error';
        _loading = false;
        _refreshing = false;
      });
    } finally {
      _inFlight = false;
      _drainPending();
    }
  }

  Future<void> _runLoadMore() async {
    _inFlight = true;
    final seq = ++_requestSeq;
    try {
      final page = await _facade.connList(
        ConnListRequest(
          offset: _connections.length,
          limit: _pageLimit,
          domain: _domainQuery.isEmpty ? null : _domainQuery,
          outbound: _outboundQuery.isEmpty ? null : _outboundQuery,
        ),
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _connections = <ConnInfo>[..._connections, ...page.connections];
        _count = page.count;
        _capacity = page.capacity;
        _hasMore = page.hasMore;
        _loadingMore = false;
        _error = null;
      });
    } on ProxyModuleException catch (_) {
      if (!mounted || seq != _requestSeq) return;
      // 静默失败：保留现有列表，仅复位加载状态。
    } catch (_) {
      if (!mounted || seq != _requestSeq) return;
    } finally {
      _inFlight = false;
      if (mounted && _loadingMore) {
        setState(() => _loadingMore = false);
      }
      _drainPending();
    }
  }

  void _clearTransientLoading() {
    if (!mounted) return;
    if (_loading || _refreshing || _loadingMore) {
      setState(() {
        _loading = false;
        _refreshing = false;
        _loadingMore = false;
      });
    }
  }

  void _drainPending() {
    if (!mounted || _inFlight) return;
    if (!_pendingReset) return;
    final silent = _pendingResetSilent;
    final eventDriven = _pendingResetEventDriven;
    _pendingReset = false;
    _pendingResetSilent = true;
    _pendingResetEventDriven = true;
    if (eventDriven && _eventSeq <= _handledEventSeq) return;
    unawaited(_fetch(reset: true, silent: silent, eventDriven: eventDriven));
  }

  /// 筛选输入防抖：停顿后才转发 `conn.list`。
  void _onFilterInputChanged(String _) {
    _filterDebounce?.cancel();
    _filterDebounce = Timer(_filterDebounceDuration, () {
      _filterDebounce = null;
      _applyFilters();
    });
  }

  /// 筛选变化：转发到 `conn.list`（域名子串 / 出站精确由 Rust 侧执行）。
  void _applyFilters() {
    _filterDebounce?.cancel();
    _filterDebounce = null;
    final domain = _domainController.text.trim();
    final outbound = _outboundController.text.trim();
    if (domain == _domainQuery && outbound == _outboundQuery) return;
    _domainQuery = domain;
    _outboundQuery = outbound;
    unawaited(_load());
  }

  /// 断开操作后的主动刷新：吸收此次操作触发的同源事件，避免重复刷新。
  Future<void> _reloadAfterMutation() async {
    _eventDebounce?.cancel();
    _eventDebounce = null;
    _handledEventSeq = _eventSeq;
    _absorbEvents = true;
    try {
      await _fetch(reset: true);
    } finally {
      _absorbEvents = false;
      _handledEventSeq = _eventSeq;
      _eventDebounce?.cancel();
      _eventDebounce = null;
    }
  }

  // ==================== 断开 ====================

  Future<void> _openConnectionDetail(ConnInfo conn) async {
    final detailFacade = _facade is ProxyConnectionsDetailFacade
        ? _facade as ProxyConnectionsDetailFacade
        : null;
    if (detailFacade == null) return;
    await AppSheet.showCustom<void>(
      context: context,
      builder: (BuildContext sheetContext) =>
          _ConnectionDetailSheet(id: conn.id, facade: detailFacade),
    );
  }

  Future<void> _closeOne(ConnInfo conn) async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '断开连接',
      message: conn.domain.isEmpty
          ? '确定断开 ${conn.dst} 吗？'
          : '确定断开 ${conn.domain} 吗？',
      confirmText: '断开',
      isDangerous: true,
      icon: const Icon(TablerIcons.plug_connected),
    );
    if (ok != true || !mounted) return;
    try {
      await _facade.connClose(conn.id);
      if (!mounted) return;
      AppDialogs.showSuccess('已断开连接');
      await _reloadAfterMutation();
    } on ProxyModuleException catch (error) {
      if (!mounted) return;
      AppDialogs.showError(error.message, title: '断开失败');
    } catch (error) {
      if (!mounted) return;
      AppDialogs.showError('断开失败：$error');
    }
  }

  Future<void> _closeAll() async {
    if (_closingAll || _connections.isEmpty) return;
    final ok = await AppDialogs.showConfirmSheet(
      title: '断开全部连接',
      message: '将断开当前全部活动连接，且无法撤销。确定继续吗？',
      confirmText: '全部断开',
      isDangerous: true,
      icon: const Icon(TablerIcons.plug_off),
    );
    if (ok != true || !mounted) return;
    setState(() => _closingAll = true);
    try {
      final result = await _facade.connCloseAll();
      if (!mounted) return;
      setState(() => _closingAll = false);
      AppDialogs.showSuccess('已断开 ${result.closed} 个连接');
      await _reloadAfterMutation();
    } on ProxyModuleException catch (error) {
      if (!mounted) return;
      setState(() => _closingAll = false);
      AppDialogs.showError(error.message, title: '断开失败');
    } catch (error) {
      if (!mounted) return;
      setState(() => _closingAll = false);
      AppDialogs.showError('断开失败：$error');
    }
  }

  // ==================== 渲染 ====================

  bool get _hasActiveFilters =>
      _domainQuery.isNotEmpty || _outboundQuery.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('活动连接'),
        actions: [
          IconButton(
            key: const Key('connections_refresh'),
            tooltip: '刷新',
            icon: const Icon(TablerIcons.refresh),
            onPressed: (_loading || _refreshing) ? null : _load,
          ),
          IconButton(
            key: const Key('connections_close_all'),
            tooltip: '全部断开',
            icon: const Icon(TablerIcons.plug_off),
            onPressed: (_closingAll || _connections.isEmpty) ? null : _closeAll,
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _connections.isEmpty && _error == null) {
      return const Center(child: AppLoading(size: AppLoadingSize.medium));
    }
    final error = _error;
    if (error != null) {
      return _ErrorState(message: error, onRetry: _load);
    }
    final hasConnections = _connections.isNotEmpty;
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildSummary(context),
                  const SizedBox(height: AppSpacing.md),
                  _buildSearchBar(context),
                  const SizedBox(height: AppSpacing.md),
                  if (!hasConnections)
                    _EmptyState(hasFilters: _hasActiveFilters),
                ],
              ),
            ),
          ),
          if (hasConnections)
            SliverPadding(
              padding: AppSpacing.onlyHorizontalLG,
              sliver: SliverList.builder(
                itemCount: _connections.length,
                itemBuilder: (context, index) {
                  final conn = _connections[index];
                  return _ConnectionCard(
                    key: ValueKey<String>('conn_row_${conn.id}'),
                    conn: conn,
                    onClose: () => _closeOne(conn),
                    onTap: _facade is ProxyConnectionsDetailFacade
                        ? () => _openConnectionDetail(conn)
                        : null,
                  );
                },
              ),
            ),
          if (hasConnections && _hasMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  0,
                ),
                child: Center(
                  child: _loadingMore
                      ? const AppLoading(size: AppLoadingSize.small)
                      : OutlinedButton(
                          key: const Key('connections_load_more'),
                          onPressed: _loadMore,
                          child: const Text('加载更多'),
                        ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
        ],
      ),
    );
  }

  Widget _buildSummary(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final capacitySuffix = _capacity > 0 ? ' · 容量 $_capacity' : '';
    return Row(
      children: [
        ColoredAliIcon(
          icon: TablerIcons.plug_connected,
          size: AppTypography.iconLG,
          color: scheme.primary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            '共 $_count 个活动连接 · 已加载 ${_connections.length}$capacitySuffix',
            key: const Key('connections_summary'),
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        if (_refreshing)
          const Padding(
            key: Key('connections_refreshing'),
            padding: EdgeInsets.only(left: AppSpacing.sm),
            child: AppLoading(size: AppLoadingSize.small),
          ),
      ],
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const Key('connections_domain_search'),
            controller: _domainController,
            onChanged: _onFilterInputChanged,
            decoration: const InputDecoration(
              isDense: true,
              hintText: '域名子串',
              prefixIcon: Icon(TablerIcons.search),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: TextField(
            key: const Key('connections_outbound_search'),
            controller: _outboundController,
            onChanged: _onFilterInputChanged,
            decoration: const InputDecoration(
              isDense: true,
              hintText: '出站（精确）',
              prefixIcon: Icon(TablerIcons.arrows_split),
            ),
          ),
        ),
      ],
    );
  }
}

/// 单条连接卡片：域名 / 出站 / 网络 / 目标 / 字节 + 单条断开按钮。
class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard({
    super.key,
    required this.conn,
    required this.onClose,
    this.onTap,
  });

  final ConnInfo conn;
  final VoidCallback onClose;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final domain = conn.domain.isEmpty ? '(未知域名)' : conn.domain;
    final total = conn.uploadBytes + conn.downloadBytes;
    final meta = <String>[
      if (conn.outbound.isNotEmpty) conn.outbound,
      if (conn.network.isNotEmpty) conn.network,
      if (conn.dst.isNotEmpty) conn.dst,
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: ListTile(
        onTap: onTap,
        leading: ColoredAliIcon(
          icon: TablerIcons.arrows_exchange,
          size: AppTypography.iconMD,
          color: scheme.primary,
        ),
        title: Text(
          domain,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyLarge,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (meta.isNotEmpty)
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '↑ ${byteSize(conn.uploadBytes)} · ↓ ${byteSize(conn.downloadBytes)}'
              ' · 共 ${byteSize(total)}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        trailing: IconButton(
          key: Key('conn_close_${conn.id}'),
          tooltip: '断开',
          icon: Icon(TablerIcons.plug_off, color: scheme.error),
          onPressed: onClose,
        ),
      ),
    );
  }
}

/// 单连接详情底部弹层：`conn.detail`（notes / 关闭信息 / 离线 IP 归属）。
class _ConnectionDetailSheet extends StatefulWidget {
  const _ConnectionDetailSheet({required this.id, required this.facade});

  final String id;
  final ProxyConnectionsDetailFacade facade;

  @override
  State<_ConnectionDetailSheet> createState() => _ConnectionDetailSheetState();
}

class _ConnectionDetailSheetState extends State<_ConnectionDetailSheet> {
  ConnDetailResult? _detail;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final detail = await widget.facade.connDetail(widget.id);
      if (!mounted) return;
      setState(() => _detail = detail);
    } on ProxyModuleException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final detail = _detail;
    final conn = detail?.connection;
    return AppSheetScaffold(
      title: '连接详情',
      subtitle: conn == null
          ? widget.id
          : (conn.domain.isEmpty ? conn.dst : conn.domain),
      icon: const Icon(TablerIcons.arrows_exchange),
      content: detail == null
          ? (_error != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(_error!, style: TextStyle(color: scheme.error)),
                      const SizedBox(height: AppSpacing.md),
                      OutlinedButton(onPressed: _load, child: const Text('重试')),
                    ],
                  )
                : const Padding(
                    padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                    child: Center(
                      child: AppLoading(size: AppLoadingSize.medium),
                    ),
                  ))
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _detailRow(context, 'ID', conn!.id),
                _detailRow(context, '目标', conn.dst),
                _detailRow(context, '出站', conn.outbound),
                _detailRow(
                  context,
                  '规则',
                  '${conn.rule} ${conn.rulePayload}'.trim(),
                ),
                _detailRow(
                  context,
                  '流量',
                  '↑ ${byteSize(conn.uploadBytes)} · ↓ ${byteSize(conn.downloadBytes)}',
                ),
                if (detail.ipInfo != null)
                  _detailRow(context, 'IP 归属', detail.ipInfo!.label),
                _detailRow(
                  context,
                  '状态',
                  detail.closed ? '已关闭 ${detail.end ?? ''}'.trim() : '活动',
                ),
                if (detail.notes.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.md),
                  Text('连接追踪', style: theme.textTheme.titleSmall),
                  const SizedBox(height: AppSpacing.xs),
                  for (final note in detail.notes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                      child: SelectableText(
                        '· $note',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }

  Widget _detailRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

/// 空态：无连接 / 筛选无匹配。
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.hasFilters});

  final bool hasFilters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: AppSpacing.allXXL,
      child: Column(
        children: [
          Icon(
            hasFilters ? TablerIcons.filter_off : TablerIcons.plug_off,
            size: AppTypography.iconXXXL,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            hasFilters ? '无匹配连接' : '暂无活动连接',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            hasFilters ? '当前筛选条件没有匹配的活动连接。' : '代理引擎当前没有活动连接。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 错误态：模块不可用 / 加载失败 → 显式失败 + 重试。
class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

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
            Icon(
              TablerIcons.alert_circle,
              size: AppTypography.iconXXXL,
              color: scheme.error,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('活动连接不可用', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              key: const Key('connections_retry'),
              onPressed: onRetry,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
