import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_animation.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/routers.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/core/utils/unit.dart';

import 'proxy_app_identity.dart';
import 'proxy_capture_bridge.dart';
import 'proxy_capture_ca_gate.dart';
import 'proxy_capture_debug_bridge.dart';
import 'proxy_capture_detail_page.dart';
import 'proxy_capture_settings_page.dart';
import 'proxy_page_visibility.dart';
import 'proxy_requests_export.dart';
import 'proxy_requests_facade.dart';
import 'proxy_requests_model.dart';
import 'proxy_requests_paging.dart';
import 'proxy_requests_widgets.dart';

/// 实时兜底轮询周期（脏信号为主、此定时器仅兜底）。
const Duration _fallbackInterval = Duration(seconds: 2);

/// 搜索/筛选文本输入防抖（避免每个按键都做全量投影或后端重拉）。
const Duration _searchDebounceDuration = Duration(milliseconds: 220);

/// `proxy.request` 脏事件合并防抖（事件风暴只补拉一次）。
const Duration _eventDebounceDuration = Duration(milliseconds: 200);

/// 时间范围选项（`sinceMs` 由当前时间回推）。
class _RangeOption {
  const _RangeOption(this.label, this.rangeMs);

  final String label;
  final int rangeMs;
}

const List<_RangeOption> _rangeOptions = <_RangeOption>[
  _RangeOption('全部', 0),
  _RangeOption('5 分钟', 5 * 60 * 1000),
  _RangeOption('1 小时', 60 * 60 * 1000),
  _RangeOption('24 小时', 24 * 60 * 60 * 1000),
];

/// 网络类型筛选项（`null` = 全部；保留既有能力）。
const List<String?> _networkOptions = <String?>[null, 'tcp', 'udp'];

/// 协议筛选项（`null` = 全部；对应 `CaptureRecord.protocol`）。
const List<String?> _protocolOptions = <String?>[null, 'h1', 'h2', 'ws'];

/// HTTP 状态段筛选项（`null` = 全部；对应 `statusCode ~/ 100`）。
const List<int?> _statusOptions = <int?>[null, 1, 2, 3, 4, 5];

/// 方法筛选项（`null` = 全部；大小写不敏感精确匹配）。
const List<String?> _methodOptions = <String?>[
  null,
  'GET',
  'POST',
  'PUT',
  'DELETE',
  'PATCH',
  'HEAD',
  'OPTIONS',
];

/// 导出另存的测试接缝：调用系统保存对话框并返回落地路径（取消 → `null`）。
///
/// 生产默认走 [defaultProxyRequestsSaveFile]，测试注入假实现断言「保存被调用」。
typedef ProxyRequestsSaveFile = Future<String?> Function({
  required String fileName,
  required Uint8List bytes,
  required List<String> allowedExtensions,
});

/// 读取 Rust 侧已生成导出文件字节的测试接缝。
typedef ProxyRequestsReadFile = Future<Uint8List> Function(String path);

/// 一次导出的落地目标（Rust 产物路径 → 另存文件名 / 扩展名）。
class _ExportTarget {
  const _ExportTarget({
    required this.path,
    required this.fileName,
    required this.allowedExtensions,
  });

  final String path;
  final String fileName;
  final List<String> allowedExtensions;
}

/// 一次全量请求拉取结果（跨页累计 + 去重）。
class _RequestsLoad {
  const _RequestsLoad({
    required this.records,
    required this.last,
    required this.hasMore,
  });

  final List<RequestRecord> records;
  final RequestPage? last;
  final bool hasMore;
}

/// 一次全量抓包拉取结果；失败不抛出，由调用方降级。
class _CapturesLoad {
  const _CapturesLoad({
    required this.records,
    required this.last,
    required this.hasMore,
    required this.failed,
  });

  final List<CaptureRecord> records;
  final CapturePage? last;
  final bool hasMore;
  final bool failed;
}

/// 导出格式选项行（统一弹层内容；避免 [ListTile] 对 Material 祖先的依赖）。
class _ExportOption extends StatelessWidget {
  const _ExportOption({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.allMD,
      child: Padding(
        // 左右内边距由弹层内容卡片统一提供，此处只给舒适的行高。
        padding: AppSpacing.onlyVerticalMD,
        child: Row(
          children: [
            ColoredAliIcon(
              icon: icon,
              size: AppTypography.iconMD,
              color: scheme.primary,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              TablerIcons.chevron_right,
              size: AppTypography.iconMD,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// 列表优先的「请求域名 / IP」页（Todo 22 重做）。
///
/// **数据叠加语义（硬性）**：
/// * 行以 `requests.get` 的**流记录为骨架**，按
///   `CaptureRecord.requestRecordId == RequestRecord.recordId` 叠加
///   `captures.get` 的 HTTP 详情；
/// * 一个流可叠加**多条** capture（keep-alive / h2 mux），行摘要取**最新一条**
///   （`recordId` 最大）；
/// * 无 capture 的流显示「未解密」（仅流级字段）；
/// * 孤儿 capture（`requestRecordId == 0`）与未能匹配到当前骨架窗口的 capture
///   **自成一行（capture 驱动），不得丢弃**；
/// * `captures.get` 与 `requests.get` **各自独立分页**（各自取 `limit`），join
///   只在展示层，**不在 Dart 落盘**。
///
/// 保留既有能力：搜索 / 筛选、分组分析（Top / 趋势 / DNS 质量 / 出站 / 规则）、
/// 导出、清空、实时拉取、行点击详情。
///
/// 门面与事件流均经构造函数注入，测试无需原生模块（[facade] 默认适配
/// [ProxyModule]，[events] 默认取 [ProxyModule.instance] 的事件流）。
class ProxyRequestsPage extends StatefulWidget {
  const ProxyRequestsPage({
    super.key,
    this.facade,
    this.events,
    this.initialLive = true,
    this.saveFile,
    this.readFile,
    this.captureDetailFacade,
    this.captureDeleteFacade,
    this.captureActionBinder,
    this.initialDomain,
    this.captureSettingsBuilder,
  });

  /// 收集页门面（测试可注入假实现；为空时用生产适配器）。
  final ProxyRequestsFacade? facade;

  /// 类型化代理事件流（测试可注入；为空时用 [ProxyModule.instance]）。
  final Stream<ProxyEvent>? events;

  /// 初始是否开启实时（脏信号 + 2s 兜底）。
  final bool initialLive;

  /// 导出另存接缝（测试注入；为空时走 [FilePicker.platform.saveFile]）。
  final ProxyRequestsSaveFile? saveFile;

  /// 导出文件读取接缝（测试注入；为空时读本地文件）。
  final ProxyRequestsReadFile? readFile;

  /// 全屏抓包详情页（[ProxyCaptureDetailPage]）的拉取门面注入缝。
  ///
  /// `null` = 详情页使用生产适配器（[ProxyModuleCaptureDetailFacade]）。
  /// 测试注入假实现即可断言「跳转携带正确 `recordId`」而无需原生模块。
  final ProxyCaptureDetailFacade? captureDetailFacade;

  /// 全屏详情页（[ProxyCaptureDetailPage]）的删除门面注入缝。
  ///
  /// `null` = 详情页使用生产适配器（[ProxyModuleCaptureDeleteFacade]）。
  /// 测试注入假实现即可断言「删除携带正确 `recordId`」而无需原生模块。
  final ProxyCaptureDeleteFacade? captureDeleteFacade;

  /// 全屏详情页动作桥注入缝（复制 cURL / 保存到请求调试 / 创建改写规则）。
  ///
  /// `null` = 使用生产装配 [productionCaptureActionBinder]（仅在首次点击抓包行
  /// 时惰性构建，避免页面初始化即触碰请求调试 store）。
  final CaptureDetailActionBinder? captureActionBinder;

  /// 初始域名筛选（下钻接缝）：非空时预填搜索框并按该域名本地过滤。
  final String? initialDomain;

  /// 抓包设置页构建接缝（测试注入；为空时打开生产 [ProxyCaptureSettingsPage]）。
  final WidgetBuilder? captureSettingsBuilder;

  @override
  State<ProxyRequestsPage> createState() => _ProxyRequestsPageState();
}

class _ProxyRequestsPageState extends State<ProxyRequestsPage>
    with ProxyPageVisibilityMixin<ProxyRequestsPage> {
  late final ProxyRequestsFacade _facade;
  late final Stream<ProxyEvent> _events;
  late final ProxyRequestsSaveFile _saveFile;
  late final ProxyRequestsReadFile _readFile;

  /// CA 门控接缝：门面实现 [ProxyCaptureCaGate] 时启用（生产恒启用）。
  ProxyCaptureCaGate? _caGate;

  /// 列表单条删除门面（`captures.delete`）：详情页与长按菜单共用。
  late final ProxyCaptureDeleteFacade _deleteFacade;

  /// 详情页动作绑定（首次点击抓包行时构建；优先注入缝，否则生产装配）。
  late final CaptureDetailActionBinder _captureActionBinder =
      widget.captureActionBinder ?? productionCaptureActionBinder();

  StreamSubscription<ProxyEvent>? _eventSub;
  Timer? _fallbackTimer;
  Timer? _eventDebounce;
  Timer? _searchDebounce;
  Timer? _appFilterDebounce;
  Timer? _outboundFilterDebounce;

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _filterAppController = TextEditingController();
  final TextEditingController _filterOutboundController =
      TextEditingController();

  bool _live = true;
  bool _loading = true;
  bool _pullInFlight = false;
  bool _pendingReload = false;
  bool _pendingReloadSilent = true;
  bool _pendingPoll = false;

  /// 拉取代次：筛选变化 / 新全量重载排队时递增，旧响应落地前比对丢弃。
  int _generation = 0;
  bool _exporting = false;
  bool _loadingMore = false;

  /// 投影缓存：数据（requests/captures）未变时不重复 join；筛选/排序未变时
  /// 不重复过滤/排序。所有变更点显式失效。
  List<ProxyRequestRow>? _allRowsCache;
  List<ProxyRequestRow>? _visibleRowsCache;

  /// 跨页累计的请求骨架 / 抓包详情（按 `recordId` 去重）。
  List<RequestRecord> _requests = <RequestRecord>[];
  List<CaptureRecord> _captures = <CaptureRecord>[];

  /// 最近一页的元数据（`retained` / `nextCursor` / `firstCursor`）。
  RequestPage? _requestsPage;
  CapturePage? _capturesPage;

  /// 是否仍有更“新”的页可拉（游标前向分页的续页标志）。
  bool _requestsHasMore = false;
  bool _capturesHasMore = false;

  String? _error;

  /// `captures.get` 拉取失败 → 列表降级为仅流级信息（不视为致命错误）。
  bool _capturesDegraded = false;

  /// 抓包总开关（`capture.config`）；`null` = 尚未读取到（best-effort）。
  bool? _captureEnabled;
  CaptureConfig? _captureConfig;
  bool _captureBusy = false;

  // ---- 本地筛选状态 ----
  String _searchQuery = '';
  String _appQuery = '';
  String _outboundQuery = '';
  String? _network;
  String? _protocol;
  int? _statusClass;
  String? _method;
  bool _errorsOnly = false;
  int _rangeMs = 0;

  /// 列表排序方式（默认沿用后端顺序）。
  ProxyRequestsSortMode _sortMode = ProxyRequestsSortMode.order;

  /// 分析区是否展开（默认折叠）。
  bool _analysisExpanded = false;

  @override
  void initState() {
    super.initState();
    _facade = widget.facade ?? ProxyModuleRequestsFacade();
    _caGate = _facade is ProxyCaptureCaGate
        ? _facade as ProxyCaptureCaGate
        : null;
    _deleteFacade =
        widget.captureDeleteFacade ?? ProxyModuleCaptureDeleteFacade();
    _events = widget.events ?? ProxyModule.instance.events;
    _saveFile = widget.saveFile ?? defaultProxyRequestsSaveFile;
    _readFile = widget.readFile ?? defaultProxyRequestsReadFile;
    _live = widget.initialLive;
    final initialDomain = widget.initialDomain?.trim() ?? '';
    if (initialDomain.isNotEmpty) {
      _searchController.text = initialDomain;
      _searchQuery = initialDomain.toLowerCase();
    }
    _eventSub = _events.listen(_onEvent);
    if (_live && isPageVisible) _startFallback();
    unawaited(_load());
    unawaited(_ensureAppIdentities());
  }

  @override
  void dispose() {
    _stopFallback();
    _eventDebounce?.cancel();
    _eventDebounce = null;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _appFilterDebounce?.cancel();
    _appFilterDebounce = null;
    _outboundFilterDebounce?.cancel();
    _outboundFilterDebounce = null;
    _eventSub?.cancel();
    _eventSub = null;
    _searchController.dispose();
    _filterAppController.dispose();
    _filterOutboundController.dispose();
    super.dispose();
  }

  @override
  void onPageVisibilityChanged(bool visible) {
    if (!visible) {
      _stopFallback();
      _eventDebounce?.cancel();
      _eventDebounce = null;
      return;
    }
    if (_live) {
      _startFallback();
      // 回到前台 / 详情页返回：静默补一次。
      unawaited(_poll());
    }
  }

  // ==================== 实时 ====================

  /// 脏信号（`proxy.request`）→ 防抖合并后增量拉取（**拉取为准**）。
  ///
  /// 实时关闭 / 页面不可见 / 被详情页覆盖时忽略；[dispose] 取消订阅与定时器。
  void _onEvent(ProxyEvent event) {
    if (event is! ProxyRequestEvent) return;
    if (!_shouldPoll) return;
    _eventDebounce?.cancel();
    _eventDebounce = Timer(_eventDebounceDuration, () {
      _eventDebounce = null;
      if (!_shouldPoll) return;
      unawaited(_poll());
    });
  }

  /// 是否应当拉取：页面存活、前台、实时开启，且当前路由仍在前台
  /// （push 详情页后请求页仍挂载，不加 `isCurrent` 会在后台每 2 秒重建一次）。
  bool get _shouldPoll => mounted && isPageVisible && _live;

  void _startFallback() {
    _fallbackTimer?.cancel();
    _fallbackTimer = Timer.periodic(_fallbackInterval, (_) {
      if (_shouldPoll) unawaited(_poll());
    });
  }

  void _stopFallback() {
    _fallbackTimer?.cancel();
    _fallbackTimer = null;
  }

  void _toggleLive() {
    setState(() => _live = !_live);
    if (_live) {
      if (isPageVisible) {
        _startFallback();
        unawaited(_poll());
      }
    } else {
      _stopFallback();
      _eventDebounce?.cancel();
      _eventDebounce = null;
    }
  }

  // ==================== 加载 ====================

  /// 手动 / 首屏加载：整页 loading。
  Future<void> _load() => _reload(silent: false);

  /// 预加载已安装应用身份（惰性、缓存、失败静默）。
  ///
  /// 完成后刷新一次，使列表 / 详情用人类可读的应用名 + 图标替换包名；
  /// 加载失败（非 Android / 插件缺失 / 测试环境）时不改变任何现有展示。
  Future<void> _ensureAppIdentities() async {
    await ProxyAppIdentityResolver.instance.ensureLoaded();
    if (mounted) {
      setState(_invalidateVisibleCache);
    }
  }

  /// 全量重载：清空累计、从 `cursor = 0` 起前向翻页到耗尽（有界），
  /// 按 `recordId` 去重后落地。筛选变化 / 刷新 / 首屏走此路径。
  Future<void> _reload({required bool silent}) async {
    if (!mounted) return;
    if (_pullInFlight) {
      // 不静默丢弃：标记 latest pending 全量重载，并在当前拉取结束后补跑。
      _pendingReloadSilent = _pendingReload
          ? (_pendingReloadSilent && silent)
          : silent;
      _pendingReload = true;
      _pendingPoll = false;
      // 旧筛选/旧数据上的在途响应必须丢弃。
      _generation++;
      return;
    }
    _pullInFlight = true;
    final generation = ++_generation;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      // requests / captures / capture.config 并行拉取；请求与抓包仍各自独立
      // 分页、按 recordId 去重。
      final results = await Future.wait<Object?>([
        _fetchAllRequests(),
        _fetchAllCaptures(),
        _readCaptureConfig(),
      ]);
      if (!mounted || generation != _generation) return;
      final requestsResult = results[0] as _RequestsLoad;
      final capturesResult = results[1] as _CapturesLoad;
      final config = results[2] as CaptureConfig?;
      setState(() {
        _requests = requestsResult.records;
        _requestsPage = requestsResult.last;
        _requestsHasMore = requestsResult.hasMore;
        if (!capturesResult.failed) {
          _captures = capturesResult.records;
          _capturesPage = capturesResult.last;
          _capturesHasMore = capturesResult.hasMore;
          _capturesDegraded = false;
        } else {
          _capturesDegraded = true;
        }
        if (config != null) {
          _captureConfig = config;
          _captureEnabled = config.enabled;
        }
        _loading = false;
        _error = null;
        _invalidateDataCache();
      });
    } on ProxyModuleException catch (error) {
      if (!mounted || generation != _generation) return;
      if (silent) {
        if (_loading) setState(() => _loading = false);
        return;
      }
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      if (silent) {
        if (_loading) setState(() => _loading = false);
        return;
      }
      setState(() {
        _error = '请求列表加载失败：$error';
        _loading = false;
      });
    } finally {
      _pullInFlight = false;
      _drainPendingPulls();
    }
  }

  /// 前向游标全量翻页拉取 requests（有界），按 recordId 去重。
  Future<_RequestsLoad> _fetchAllRequests() async {
    final loaded = <RequestRecord>[];
    RequestPage? last;
    int? cursor;
    var hasMore = false;
    var pages = 0;
    do {
      final page = await _facade.requestsGet(_buildRequest(cursor: cursor));
      last = page;
      loaded.addAll(page.records);
      if (page.records.isNotEmpty) {
        cursor = page.records.last.recordId;
      }
      hasMore =
          page.records.length >= kProxyRequestsPageLimit &&
          cursor != null &&
          cursor < page.nextCursor;
    } while (hasMore && ++pages < kProxyRequestsMaxAutoPages);

    return _RequestsLoad(
      records: mergeById<RequestRecord>(
        const <RequestRecord>[],
        loaded,
        (record) => record.recordId,
      ),
      last: last,
      hasMore: hasMore,
    );
  }

  /// 前向游标全量翻页拉取 captures（有界）；失败返回 `failed` 供降级展示。
  Future<_CapturesLoad> _fetchAllCaptures() async {
    try {
      final loaded = <CaptureRecord>[];
      CapturePage? last;
      int? cursor;
      var hasMore = false;
      var pages = 0;
      do {
        final page = await _facade.capturesGet(
          _buildCapturesRequest(cursor: cursor),
        );
        last = page;
        loaded.addAll(page.records);
        if (page.records.isNotEmpty) {
          cursor = page.records.last.recordId;
        }
        hasMore =
            page.records.length >= kProxyCapturesPageLimit &&
            cursor != null &&
            cursor < page.nextCursor;
      } while (hasMore && ++pages < kProxyRequestsMaxAutoPages);
      return _CapturesLoad(
        records: mergeById<CaptureRecord>(
          const <CaptureRecord>[],
          loaded,
          (capture) => capture.recordId,
        ),
        last: last,
        hasMore: hasMore,
        failed: false,
      );
    } catch (_) {
      return const _CapturesLoad(
        records: <CaptureRecord>[],
        last: null,
        hasMore: false,
        failed: true,
      );
    }
  }

  /// 在途拉取结束后消费 latest-pending 队列：全量重载优先于增量轮询。
  void _drainPendingPulls() {
    if (!mounted || _pullInFlight) return;
    if (_pendingReload) {
      final silent = _pendingReloadSilent;
      _pendingReload = false;
      _pendingReloadSilent = true;
      _pendingPoll = false;
      unawaited(_reload(silent: silent));
      return;
    }
    if (_pendingPoll) {
      _pendingPoll = false;
      if (_shouldPoll) unawaited(_poll());
    }
  }

  /// 增量拉取：以当前累计的最后一条 `recordId` 为游标，只取更新的页并合并去重。
  /// 实时脏信号 / 兜底轮询 / 「加载更多」走此路径。
  Future<void> _poll() async {
    if (!mounted) return;
    if (_pullInFlight) {
      // 在途期间收到事件：不丢失，结束后尾随补拉一次。
      _pendingPoll = true;
      return;
    }
    _pullInFlight = true;
    final generation = ++_generation;
    try {
      final reqCursor = _requests.isEmpty ? null : _requests.last.recordId;
      final page = await _facade.requestsGet(_buildRequest(cursor: reqCursor));
      if (!mounted || generation != _generation) return;
      final merged = mergeById(
        _requests,
        page.records,
        (record) => record.recordId,
      );
      final mergedCursor = merged.isEmpty ? null : merged.last.recordId;
      // 没有新行、保留计数未变、且没有待清除的错误 → 不重建。兜底轮询每
      // 2 秒跑一次，空闲时无条件 setState 会让整页（含 _allRows 投影 +
      // 排序）空转。
      final unchanged =
          merged.length == _requests.length &&
          page.retained == _requestsPage?.retained &&
          _error == null;
      if (!unchanged) {
        setState(() {
          _requests = merged;
          _requestsPage = page;
          _requestsHasMore =
              page.records.length >= kProxyRequestsPageLimit &&
              mergedCursor != null &&
              mergedCursor < page.nextCursor;
          // 首次整页加载失败后，若后续实时 / 兜底拉取成功，必须清除错误态，
          // 否则列表永久冻结在「请求列表不可用」。
          _error = null;
          _invalidateDataCache();
        });
      }
      await _pollCaptures(generation: generation);
    } on ProxyModuleException catch (_) {
      // 静默：保留现有数据。
    } catch (_) {
      // 静默：保留现有数据。
    } finally {
      _pullInFlight = false;
      _drainPendingPulls();
    }
  }

  Future<void> _pollCaptures({required int generation}) async {
    final capCursor = _captures.isEmpty ? null : _captures.last.recordId;
    try {
      final page = await _facade.capturesGet(
        _buildCapturesRequest(cursor: capCursor),
      );
      if (!mounted || generation != _generation) return;
      final merged = mergeById(
        _captures,
        page.records,
        (capture) => capture.recordId,
      );
      // 同上：无新行、保留计数未变且未处于降级态时不重建。
      final unchanged =
          merged.length == _captures.length &&
          page.retained == _capturesPage?.retained &&
          !_capturesDegraded;
      if (unchanged) return;
      setState(() {
        _captures = merged;
        _capturesPage = page;
        _capturesDegraded = false;
        _invalidateDataCache();
      });
    } catch (_) {
      if (!mounted || generation != _generation || _capturesDegraded) return;
      setState(() => _capturesDegraded = true);
    }
  }

  /// 手动加载下一页（仅在前向游标仍有更“新”记录时出现）。
  Future<void> _loadMore() async {
    if (_loadingMore || _pullInFlight) return;
    setState(() => _loadingMore = true);
    try {
      await _poll();
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  /// 读取抓包配置（best-effort；失败返回 `null`）。
  Future<CaptureConfig?> _readCaptureConfig() async {
    try {
      return await _facade.captureConfigGet();
    } catch (_) {
      return null;
    }
  }

  Future<void> _fetchCaptureConfig() async {
    final config = await _readCaptureConfig();
    if (!mounted || config == null) return;
    setState(() {
      _captureConfig = config;
      _captureEnabled = config.enabled;
    });
  }

  RequestGetRequest _buildRequest({int? cursor}) {
    return RequestGetRequest(
      cursor: cursor,
      limit: kProxyRequestsPageLimit,
      filter: _buildRequestsFilter(),
    );
  }

  RequestsFilter? _buildRequestsFilter() {
    final sinceMs = _rangeMs > 0
        ? DateTime.now().millisecondsSinceEpoch - _rangeMs
        : null;
    if (_outboundQuery.isEmpty && sinceMs == null && _network == null) {
      return null;
    }
    return RequestsFilter(
      network: _network,
      outbound: _outboundQuery.isEmpty ? null : _outboundQuery,
      sinceMs: sinceMs,
    );
  }

  CapturesGetRequest _buildCapturesRequest({int? cursor}) {
    return CapturesGetRequest(
      cursor: cursor,
      limit: kProxyCapturesPageLimit,
      filter: _buildCapturesFilter(),
    );
  }

  CapturesFilter? _buildCapturesFilter() {
    if (_protocol == null && _method == null && _statusClass == null) {
      return null;
    }
    return CapturesFilter(
      protocol: _protocol,
      method: _method,
      statusClass: _statusClass,
    );
  }

  Future<void> _confirmReset() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清空请求记录',
      message: '将清空全部请求记录与抓包内容（含已解密内容），且无法撤销。确定继续吗？',
      confirmText: '清空',
      isDangerous: true,
      icon: const Icon(TablerIcons.trash),
    );
    if (ok != true || !mounted) return;
    try {
      // 先清抓包（含已解密行），再清请求骨架；两者都成功后才提示并刷新。
      await _facade.capturesReset();
      await _facade.requestsReset();
      if (!mounted) return;
      AppDialogs.showSuccess('已清空请求记录');
      await _load();
    } on ProxyModuleException catch (error) {
      if (!mounted) return;
      AppDialogs.showError(error.message, title: '清空失败');
    } catch (error) {
      if (!mounted) return;
      AppDialogs.showError('清空失败：$error');
    }
  }

  // ==================== 抓包开关（迷你） ====================

  /// CA 拦截弹层「去设置」：打开抓包设置页（可进入「证书管理」）。
  ///
  /// 返回后重新读取 `capture.config.get`，同步用户可能修改过的抓包配置。
  Future<void> _openCaptureSettings() async {
    final builder = widget.captureSettingsBuilder;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (context) =>
            builder?.call(context) ?? const ProxyCaptureSettingsPage(),
      ),
    );
    if (!mounted) return;
    await _fetchCaptureConfig();
  }

  /// 列表页「抓包」迷你开关：开启前复用首页 CA 门控（无根证书则拦截并引导）。
  Future<void> _toggleCapture() async {
    if (_captureBusy) return;
    final current = _captureEnabled ?? false;
    final next = !current;
    // 门控 await 之前即加锁，防止连点重复弹门控/重复下发。
    setState(() => _captureBusy = true);
    try {
      if (next) {
        final gate = _caGate;
        if (gate != null) {
          final result = await ensureCaptureCaGate(
            captureCaGet: gate.captureCaGet,
            onOpenCaptureSettings: () => unawaited(_openCaptureSettings()),
          );
          if (!mounted) return;
          if (!result.allowed) {
            setState(() => _captureBusy = false);
            return;
          }
        }
      }
      if (!mounted) return;
      setState(() => _captureEnabled = next);
      final config = (_captureConfig ?? const CaptureConfig()).copyWith(
        enabled: next,
      );
      final applied = await _facade.captureConfigSet(config);
      if (!mounted) return;
      setState(() {
        _captureConfig = applied;
        _captureEnabled = applied.enabled;
        _captureBusy = false;
      });
      AppDialogs.showSuccess(next ? '已开启抓包' : '已关闭抓包');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _captureEnabled = current;
        _captureBusy = false;
      });
      AppDialogs.showError(
        error is ProxyModuleException ? error.message : '抓包开关下发失败：$error',
        title: '操作失败',
      );
    }
  }

  // ==================== 导出 ====================

  /// 「导出」入口：统一 [AppSheet] 选择 CSV / JSON / 两者。
  ///
  /// 选择后调用 `requests.export` 拿到 Rust 侧生成的文件路径与字节，再经
  /// [ProxyRequestsSaveFile] 另存。用户取消（弹层返回 `null` 或 `saveFile`
  /// 返回 `null`）**不报错、不提示失败**；成功提示包含行数；失败走
  /// [AppDialogs.showError] 且不崩溃。
  Future<void> _export() async {
    if (_exporting) return;
    final format = await AppDialogs.showContentSheet<String>(
      title: '导出请求记录',
      icon: const Icon(TablerIcons.file_download),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ExportOption(
            key: const Key('requests_export_csv'),
            icon: TablerIcons.file_description,
            title: 'CSV',
            subtitle: '适合电子表格 / 数据分析',
            onTap: () => AppDialogs.popSheet<String>('csv'),
          ),
          _ExportOption(
            key: const Key('requests_export_json'),
            icon: TablerIcons.braces,
            title: 'JSON',
            subtitle: '适合程序化处理',
            onTap: () => AppDialogs.popSheet<String>('json'),
          ),
          _ExportOption(
            key: const Key('requests_export_both'),
            icon: TablerIcons.files,
            title: 'CSV + JSON',
            subtitle: '同时导出两种格式',
            onTap: () => AppDialogs.popSheet<String>('both'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => AppDialogs.popSheet<String>(null),
          child: const Text('取消'),
        ),
      ],
    );
    if (format == null || !mounted) return;
    await _runExport(format);
  }

  /// 执行导出：`requestsExport` → 读字节 → 另存。
  Future<void> _runExport(String format) async {
    setState(() => _exporting = true);
    RequestExportResult result;
    try {
      result = await _facade.requestsExport(
        RequestExportRequest(format: format, filter: _buildRequestsFilter()),
      );
    } on ProxyModuleException catch (error) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppDialogs.showError(error.message, title: '导出失败');
      return;
    } catch (error) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppDialogs.showError('导出失败：$error', title: '导出失败');
      return;
    }
    if (!mounted) return;

    final timestamp = proxyExportTimestamp(DateTime.now());
    final targets = <_ExportTarget>[
      if (result.csvPath != null && result.csvPath!.isNotEmpty)
        _ExportTarget(
          path: result.csvPath!,
          fileName: 'gstore_requests_$timestamp.csv',
          allowedExtensions: const <String>['csv'],
        ),
      if (result.jsonPath != null && result.jsonPath!.isNotEmpty)
        _ExportTarget(
          path: result.jsonPath!,
          fileName: 'gstore_requests_$timestamp.json',
          allowedExtensions: const <String>['json'],
        ),
    ];
    if (targets.isEmpty) {
      setState(() => _exporting = false);
      AppDialogs.showError('未生成可导出的文件', title: '导出失败');
      return;
    }

    try {
      var saved = 0;
      for (final target in targets) {
        final bytes = await _readFile(target.path);
        final outputPath = await _saveFile(
          fileName: target.fileName,
          bytes: bytes,
          allowedExtensions: target.allowedExtensions,
        );
        // 取消（返回 null / 空路径）：静默停止，不报错、不提示失败。
        if (outputPath == null || outputPath.isEmpty) {
          if (mounted) setState(() => _exporting = false);
          return;
        }
        saved++;
      }
      if (!mounted) return;
      setState(() => _exporting = false);
      final suffix = saved > 1 ? '（CSV + JSON）' : '';
      AppDialogs.showSuccess('已导出 ${result.rows} 条请求记录$suffix', title: '导出成功');
    } catch (error) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppDialogs.showError('导出失败：$error', title: '导出失败');
    }
  }

  // ==================== 数据叠加（展示层 join，不落盘） ====================

  /// 骨架行 + 孤儿 capture 行（未套用筛选、未截断）；数据未变时复用缓存。
  List<ProxyRequestRow> _allRows() {
    return _allRowsCache ??= buildProxyRequestRows(
      requests: _requests,
      captures: _captures,
    );
  }

  /// 当前窗口经本地筛选后的行（同时转发后端可支持的过滤字段）。
  List<ProxyRequestRow> _visibleRows(List<ProxyRequestRow> allRows) {
    final cached = _visibleRowsCache;
    if (cached != null) return cached;
    final rows = visibleProxyRequestRows(
      allRows: allRows,
      searchQuery: _searchQuery,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      protocol: _protocol,
      statusClass: _statusClass,
      method: _method,
      errorsOnly: _errorsOnly,
      network: _network,
      appQuery: _appQuery,
      outboundQuery: _outboundQuery,
      rangeMs: _rangeMs,
      sortMode: _sortMode,
    );
    _visibleRowsCache = rows;
    return rows;
  }

  void _invalidateDataCache() {
    _allRowsCache = null;
    _visibleRowsCache = null;
  }

  void _invalidateVisibleCache() {
    _visibleRowsCache = null;
  }

  bool get _hasActiveFilters =>
      _network != null ||
      _protocol != null ||
      _statusClass != null ||
      _method != null ||
      _errorsOnly ||
      _appQuery.isNotEmpty ||
      _outboundQuery.isNotEmpty ||
      _rangeMs > 0;

  /// 任一筛选变化：本地重算 + best-effort 后端重拉（转发可支持的字段）。
  void _onFilterChanged() {
    setState(_invalidateVisibleCache);
    unawaited(_reload(silent: true));
  }

  /// 搜索输入防抖：连续输入只在停顿后更新一次查询并重算可见行。
  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    final query = value.trim().toLowerCase();
    _searchDebounce = Timer(_searchDebounceDuration, () {
      _searchDebounce = null;
      if (!mounted || query == _searchQuery) return;
      setState(() {
        _searchQuery = query;
        _invalidateVisibleCache();
      });
    });
  }

  /// 应用筛选文本输入防抖（本地筛选，不触发后端重拉）。
  void _onAppFilterChanged(String value) {
    _appFilterDebounce?.cancel();
    final query = value.trim().toLowerCase();
    _appFilterDebounce = Timer(_searchDebounceDuration, () {
      _appFilterDebounce = null;
      if (!mounted || query == _appQuery) return;
      setState(() {
        _appQuery = query;
        _invalidateVisibleCache();
      });
    });
  }

  /// 出站筛选文本输入防抖（本地筛选 + 后端可支持下重拉）。
  void _onOutboundFilterChanged(String value) {
    _outboundFilterDebounce?.cancel();
    final query = value.trim().toLowerCase();
    _outboundFilterDebounce = Timer(_searchDebounceDuration, () {
      _outboundFilterDebounce = null;
      if (!mounted || query == _outboundQuery) return;
      _outboundQuery = query;
      _onFilterChanged();
    });
  }

  void _resetFilters() {
    _appFilterDebounce?.cancel();
    _appFilterDebounce = null;
    _outboundFilterDebounce?.cancel();
    _outboundFilterDebounce = null;
    _filterAppController.clear();
    _filterOutboundController.clear();
    setState(() {
      _network = null;
      _protocol = null;
      _statusClass = null;
      _method = null;
      _errorsOnly = false;
      _appQuery = '';
      _outboundQuery = '';
      _rangeMs = 0;
      _invalidateVisibleCache();
    });
  }

  // ==================== 排序 / 长按操作 ====================

  Future<void> _openSort() async {
    final selected = await AppDialogs.showContentSheet<ProxyRequestsSortMode>(
      title: '排序方式',
      icon: const Icon(TablerIcons.arrows_sort),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final mode in ProxyRequestsSortMode.values)
            _ExportOption(
              key: Key('requests_sort_${mode.name}'),
              icon: mode.icon,
              title: mode.label,
              subtitle: mode == _sortMode ? '当前' : '',
              onTap: () => AppDialogs.popSheet<ProxyRequestsSortMode>(mode),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => AppDialogs.popSheet<ProxyRequestsSortMode>(null),
          child: const Text('取消'),
        ),
      ],
    );
    if (selected == null || !mounted) return;
    setState(() {
      _sortMode = selected;
      _invalidateVisibleCache();
    });
  }

  /// 长按行：复制域名 / URL、分享文本、删除该抓包记录。
  Future<void> _onRowLongPress(ProxyRequestRow row) async {
    final capture = row.capture;
    final action = await AppDialogs.showContentSheet<String>(
      title: row.host.isEmpty ? '记录操作' : row.host,
      icon: const Icon(TablerIcons.dots_vertical),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ExportOption(
            key: const Key('row_action_copy_host'),
            icon: TablerIcons.copy,
            title: '复制域名',
            subtitle: row.host.isEmpty ? '（无域名）' : row.host,
            onTap: () => AppDialogs.popSheet<String>('copy_host'),
          ),
          if (capture != null && capture.url.isNotEmpty)
            _ExportOption(
              key: const Key('row_action_copy_url'),
              icon: TablerIcons.link,
              title: '复制 URL',
              subtitle: capture.url,
              onTap: () => AppDialogs.popSheet<String>('copy_url'),
            ),
          _ExportOption(
            key: const Key('row_action_share'),
            icon: TablerIcons.share,
            title: '分享',
            subtitle: '复制可分享的文本摘要',
            onTap: () => AppDialogs.popSheet<String>('share'),
          ),
          if (capture != null)
            _ExportOption(
              key: const Key('row_action_delete'),
              icon: TablerIcons.trash,
              title: '删除该记录',
              subtitle: '仅删除这一条抓包记录',
              onTap: () => AppDialogs.popSheet<String>('delete'),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => AppDialogs.popSheet<String>(null),
          child: const Text('关闭'),
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'copy_host':
        await _copyToClipboard(row.host, '已复制域名');
      case 'copy_url':
        await _copyToClipboard(capture?.url ?? '', '已复制 URL');
      case 'share':
        await _copyToClipboard(proxyRequestShareText(row), '已复制分享文本');
      case 'delete':
        if (capture != null) await _deleteCapture(capture);
    }
  }

  Future<void> _copyToClipboard(String text, String successMessage) async {
    if (text.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      AppDialogs.showSuccess(successMessage);
    } catch (_) {
      if (!mounted) return;
      AppDialogs.showError('复制失败');
    }
  }

  /// 单条删除（`captures.delete`）：危险确认 → 乐观移除 → 重载刷新计数。
  Future<void> _deleteCapture(CaptureRecord capture) async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除该记录',
      message: '将删除这一条抓包记录，无法撤销。确定继续吗？',
      confirmText: '删除',
      isDangerous: true,
      icon: const Icon(TablerIcons.trash),
    );
    if (ok != true || !mounted) return;
    try {
      await _deleteFacade.delete(capture.recordId);
      if (!mounted) return;
      setState(() {
        _captures = _captures
            .where((item) => item.recordId != capture.recordId)
            .toList();
        _invalidateDataCache();
      });
      AppDialogs.showSuccess('已删除该记录');
      await _reload(silent: true);
    } on ProxyModuleException catch (error) {
      if (!mounted) return;
      AppDialogs.showError(error.message, title: '删除失败');
    } catch (error) {
      if (!mounted) return;
      AppDialogs.showError('删除失败：$error', title: '删除失败');
    }
  }

  // ==================== 筛选弹层 ====================

  Future<void> _openFilters() async {
    await AppSheet.show<void>(
      context: context,
      title: '筛选',
      icon: const Icon(TablerIcons.filter),
      content: StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          void sync(VoidCallback change) {
            setState(() {
              change();
              _invalidateVisibleCache();
            });
            setSheetState(() {});
            unawaited(_reload(silent: true));
          }

          void reset() {
            _resetFilters();
            setSheetState(() {});
            unawaited(_reload(silent: true));
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  key: const Key('requests_filter_reset'),
                  onPressed: reset,
                  child: const Text('重置'),
                ),
              ),
              _FilterSection(
                title: '协议',
                child: _FilterChips<String?>(
                  keyPrefix: 'requests_filter_protocol',
                  options: _protocolOptions,
                  selected: _protocol,
                  labelOf: (value) => value ?? '全部',
                  onSelected: (value) => sync(() => _protocol = value),
                ),
              ),
              _FilterSection(
                title: '状态段',
                child: _FilterChips<int?>(
                  keyPrefix: 'requests_filter_status',
                  options: _statusOptions,
                  selected: _statusClass,
                  labelOf: (value) => value == null ? '全部' : '${value}xx',
                  onSelected: (value) => sync(() => _statusClass = value),
                ),
              ),
              _FilterSection(
                title: '方法',
                child: _FilterChips<String?>(
                  keyPrefix: 'requests_filter_method',
                  options: _methodOptions,
                  selected: _method,
                  labelOf: (value) => value ?? '全部',
                  onSelected: (value) => sync(() => _method = value),
                ),
              ),
              _FilterSection(
                title: '网络',
                child: _FilterChips<String?>(
                  keyPrefix: 'requests_filter_network',
                  options: _networkOptions,
                  selected: _network,
                  labelOf: (value) => value ?? '全部',
                  onSelected: (value) => sync(() => _network = value),
                ),
              ),
              _FilterSection(
                title: '应用',
                child: TextField(
                  key: const Key('requests_filter_app'),
                  controller: _filterAppController,
                  onChanged: _onAppFilterChanged,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '包名 / 应用名 / UID 子串',
                    prefixIcon: Icon(TablerIcons.apps),
                  ),
                ),
              ),
              _FilterSection(
                title: '出站',
                child: TextField(
                  key: const Key('requests_filter_outbound'),
                  controller: _filterOutboundController,
                  onChanged: _onOutboundFilterChanged,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '出站子串',
                    prefixIcon: Icon(TablerIcons.arrows_split),
                  ),
                ),
              ),
              _FilterSection(
                title: '时间范围',
                child: _FilterChips<int>(
                  keyPrefix: 'requests_filter_range',
                  options: _rangeOptions
                      .map((option) => option.rangeMs)
                      .toList(),
                  selected: _rangeMs,
                  labelOf: (value) => _rangeOptions
                      .firstWhere((option) => option.rangeMs == value)
                      .label,
                  onSelected: (value) => sync(() => _rangeMs = value),
                ),
              ),
              FilterChip(
                key: const Key('requests_filter_errors_only'),
                label: const Text('仅错误'),
                avatar: const Icon(TablerIcons.alert_triangle),
                selected: _errorsOnly,
                onSelected: (value) => sync(() => _errorsOnly = value),
              ),
            ],
          );
        },
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }

  // ==================== 渲染 ====================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('请求域名 / IP'),
        actions: [
          IconButton(
            key: const Key('requests_sort'),
            tooltip: '排序',
            icon: const Icon(TablerIcons.arrows_sort),
            onPressed: _openSort,
          ),
          IconButton(
            key: const Key('requests_export'),
            tooltip: '导出',
            icon: const Icon(TablerIcons.file_download),
            onPressed: _exporting ? null : _export,
          ),
          IconButton(
            key: const Key('requests_refresh'),
            tooltip: '刷新',
            icon: const Icon(TablerIcons.refresh),
            onPressed: _loading ? null : () => _load(),
          ),
          IconButton(
            key: const Key('requests_reset'),
            tooltip: '清空记录',
            icon: const Icon(TablerIcons.trash),
            onPressed: _requestsPage == null ? null : _confirmReset,
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _requestsPage == null) {
      return const Center(child: AppLoading(size: AppLoadingSize.medium));
    }
    // 一次 build 只做一次请求/capture 的 join 投影：原先在 chips 计数与
    // 内容 slivers 里各算一次 _allRows()，每次重建都是 2~3 次 O(n+m)。
    final allRows = _allRows();
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _buildTopChips(context, allRows.length)),
          SliverToBoxAdapter(child: _buildSearchBar(context)),
          SliverToBoxAdapter(child: _buildAnalysis(context)),
          ..._buildContentSlivers(context, allRows),
        ],
      ),
    );
  }

  /// 顶部一行 chips：抓包开关迷你 / 实时 / `共 N 条`。
  Widget _buildTopChips(BuildContext context, int totalRows) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabled = _captureEnabled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilterChip(
            key: const Key('requests_capture_toggle'),
            avatar: Icon(
              TablerIcons.shield_lock,
              size: AppTypography.iconSM,
              color: enabled == true ? scheme.primary : scheme.onSurfaceVariant,
            ),
            label: Text(enabled == true ? '抓包中' : '抓包'),
            selected: enabled == true,
            onSelected: _captureBusy ? null : (_) => _toggleCapture(),
          ),
          FilterChip(
            key: const Key('requests_live_toggle'),
            avatar: Icon(
              TablerIcons.bolt,
              size: AppTypography.iconSM,
              color: _live ? scheme.primary : scheme.onSurfaceVariant,
            ),
            label: const Text('实时'),
            selected: _live,
            onSelected: (_) => _toggleLive(),
          ),
          Container(
            key: const Key('requests_count_chip'),
            padding: AppSpacing.horizontalSM_verticalXS,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: AppRadius.allMD,
            ),
            child: Text(
              '共 $totalRows 条',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Container(
            key: const Key('requests_retained_chip'),
            padding: AppSpacing.horizontalSM_verticalXS,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: AppRadius.allMD,
            ),
            child: Text(
              '保留 请求 ${_requestsPage?.retained ?? 0} · '
              '抓包 ${_capturesPage?.retained ?? 0}',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 搜索框（域名 / IP / 方法 / 路径）+ 筛选入口。
  Widget _buildSearchBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: AppSpacing.onlyHorizontalLG,
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('requests_search'),
              controller: _searchController,
              onChanged: _onSearchChanged,
              decoration: const InputDecoration(
                isDense: true,
                hintText: '域名 / IP / 方法 / 路径',
                prefixIcon: Icon(TablerIcons.search),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          IconButton(
            key: const Key('requests_filter_open'),
            tooltip: '筛选',
            icon: const Icon(TablerIcons.filter),
            color: _hasActiveFilters ? scheme.primary : scheme.onSurfaceVariant,
            onPressed: _openFilters,
          ),
        ],
      ),
    );
  }

  /// 分析区：折叠到列表上方「分析」可展开区（Top / 趋势 / DNS 质量 + 概览）。
  Widget _buildAnalysis(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final records = _requests;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              key: const Key('requests_analysis_toggle'),
              onTap: () =>
                  setState(() => _analysisExpanded = !_analysisExpanded),
              child: Padding(
                padding: AppSpacing.horizontalMD_verticalSM,
                child: Row(
                  children: [
                    Icon(
                      TablerIcons.chart_line,
                      size: AppTypography.iconMD,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text('分析', style: theme.textTheme.titleSmall),
                    ),
                    AnimatedRotation(
                      turns: _analysisExpanded ? 0.5 : 0.0,
                      duration: AppAnimation.fast,
                      curve: AppAnimation.curve,
                      child: Icon(
                        _analysisExpanded
                            ? TablerIcons.chevron_up
                            : TablerIcons.chevron_down,
                        size: AppTypography.iconLG,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: AppAnimation.medium,
              curve: AppAnimation.curve,
              alignment: Alignment.topCenter,
              child: _analysisExpanded
                  ? Padding(
                      padding: AppSpacing.allMD,
                      child: _buildAnalysisCards(records),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAnalysisCards(List<RequestRecord> records) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final page = _requestsPage;
    final totalBytes = records.fold<int>(
      0,
      (sum, record) => sum + record.uploadBytes + record.downloadBytes,
    );
    final active = records
        .where((record) => record.closeReason == 'open')
        .length;
    final unknownDomains = records
        .where((record) => !record.domainKnown)
        .length;
    final unknownRatio = records.isEmpty
        ? 0
        : ((unknownDomains / records.length) * 100).round();
    final known = records.where((record) => record.domainKnown).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpacing.xl,
          runSpacing: AppSpacing.md,
          children: [
            ProxyRequestsOverviewMetric(
              icon: TablerIcons.arrow_up,
              label: '总量',
              value: byteSize(totalBytes),
            ),
            ProxyRequestsOverviewMetric(
              icon: TablerIcons.arrows_up_down,
              label: '请求数',
              value: '${records.length}',
            ),
            ProxyRequestsOverviewMetric(
              icon: TablerIcons.bolt,
              label: '活跃',
              value: '$active',
            ),
            ProxyRequestsOverviewMetric(
              icon: TablerIcons.server,
              label: '未知域名',
              value: '$unknownRatio%',
              sub: '$unknownDomains / ${records.length}',
            ),
          ],
        ),
        if (page != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '保留 ${page.retained}/${page.capacity} · '
            '淘汰 ${page.evicted} · 丢弃 ${page.dropped}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        ProxyRequestsGroupCard(
          key: const Key('requests_group_apps'),
          title: 'Top 应用',
          icon: TablerIcons.apps,
          rows: proxyGroupTop(records, proxyAppLabelForRequest),
        ),
        ProxyRequestsGroupCard(
          key: const Key('requests_group_domains'),
          title: 'Top 域名',
          icon: TablerIcons.server,
          rows: proxyGroupTop(
            records,
            (record) => record.domain.isEmpty ? '(未知域名)' : record.domain,
          ),
        ),
        ProxyRequestsGroupCard(
          key: const Key('requests_group_ips'),
          title: 'Top IP',
          icon: TablerIcons.network,
          rows: proxyGroupTop(
            records,
            (record) => record.dstIp.isEmpty ? '(未知 IP)' : record.dstIp,
          ),
        ),
        ProxyRequestsTrendCard(
          key: const Key('requests_group_trend'),
          counts: proxyTrendBuckets(records),
        ),
        ProxyRequestsDnsQualityCard(
          key: const Key('requests_group_dns'),
          known: known,
          total: records.length,
        ),
        ProxyRequestsGroupCard(
          key: const Key('requests_group_outbound'),
          title: '出站分布',
          icon: TablerIcons.arrows_split,
          rows: proxyGroupTop(
            records,
            (record) => record.outbound.isEmpty ? '未匹配' : record.outbound,
          ),
        ),
        ProxyRequestsGroupCard(
          key: const Key('requests_group_rules'),
          title: '规则分布',
          icon: TablerIcons.list_check,
          rows: proxyGroupTop(
            records,
            (record) => record.rule.isEmpty ? '未匹配规则' : record.rule,
          ),
        ),
      ],
    );
  }

  List<Widget> _buildContentSlivers(
    BuildContext context,
    List<ProxyRequestRow> allRows,
  ) {
    final error = _error;
    if (error != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: ProxyRequestsEmptyState(
            icon: TablerIcons.alert_circle,
            title: '请求列表不可用',
            message: error,
            actionLabel: '重试',
            onAction: _load,
          ),
        ),
      ];
    }
    final rows = _visibleRows(allRows);
    if (rows.isEmpty) {
      final hasAny = allRows.isNotEmpty;
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: ProxyRequestsEmptyState(
            icon: hasAny ? TablerIcons.filter_off : TablerIcons.history_off,
            title: hasAny ? '无匹配请求' : '暂无请求记录',
            message: hasAny ? '当前筛选条件没有匹配的请求。' : '代理引擎尚未采集到请求。',
          ),
        ),
      ];
    }
    return [
      if (_capturesDegraded)
        const SliverToBoxAdapter(child: ProxyRequestsDegradedNotice()),
      SliverToBoxAdapter(child: _buildListHeader(context, rows.length)),
      SliverPadding(
        padding: AppSpacing.onlyHorizontalLG,
        sliver: SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) {
            final row = rows[index];
            return ProxyRequestsRowCard(
              key: ValueKey(row.rowKey),
              row: row,
              onTap: () => _openRow(row),
              onLongPress: () => _onRowLongPress(row),
            );
          },
        ),
      ),
      if (_requestsHasMore || _capturesHasMore)
        SliverToBoxAdapter(child: _buildLoadMore(context)),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xxl)),
    ];
  }

  Widget _buildLoadMore(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        0,
      ),
      child: Center(
        child: OutlinedButton.icon(
          key: const Key('requests_load_more'),
          onPressed: _loadingMore ? null : _loadMore,
          icon: _loadingMore
              ? const AppLoading(size: AppLoadingSize.small)
              : const Icon(TablerIcons.chevron_down),
          label: const Text('加载更多'),
        ),
      ),
    );
  }

  Widget _buildListHeader(BuildContext context, int count) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          ColoredAliIcon(
            icon: TablerIcons.history,
            size: AppTypography.iconLG,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text('实时请求', style: theme.textTheme.titleSmall)),
          Text(
            '$count',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openRow(ProxyRequestRow row) async {
    // 有 HTTP 详情（capture）→ 进入独立全屏详情页（「逐条 HTTP 请求详情」）。
    final capture = row.capture;
    if (capture != null) {
      await _openCaptureDetail(capture, row.request);
      // 详情页可能删除/修改了记录：push 返回（含删除成功后的 pop）即刷新列表。
      if (mounted) await _load();
      return;
    }
    // 无 capture（未解密）→ 保留既有流级 AppSheet 详情。
    final request = row.request;
    if (request == null) return;
    await _showDetail(request);
  }

  /// 打开全屏抓包详情页 [ProxyCaptureDetailPage]。
  ///
  /// `recordId` 取该行摘要 capture 的 `recordId`；骨架行把对应 [RequestRecord]
  /// 作为 `flow` 传入（元数据段 / 未解密兜底）。动作回调经
  /// [CaptureDetailActionBinder] 绑定；注入缝为空时惰性构建生产装配，避免页面
  /// 初始化即触碰请求调试 store。
  Future<void> _openCaptureDetail(
    CaptureRecord capture,
    RequestRecord? flow,
  ) async {
    final binder = _captureActionBinder;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProxyCaptureDetailPage(
          recordId: capture.recordId,
          flow: flow,
          facade: widget.captureDetailFacade,
          deleteFacade: _deleteFacade,
          onCopyCurl: binder.onCopyCurl,
          onSaveToDebug: binder.onSaveToDebug,
          onCreateRewriteRule: binder.onCreateRewriteRule,
          onUseAsRewriteResponse: binder.onUseAsRewriteResponse,
          onResendToDebug: (detail) => unawaited(_resendToRequestDebug(detail)),
        ),
      ),
    );
  }

  /// 「重发到请求调试」：复用抓包落库桥保存请求，再跳转「请求调试」工作台。
  ///
  /// 保存为尽力而为（失败已由 [CaptureDetailActionBinder] 经 `showError`
  /// 提示，不抛异常）；随后经 [appRouter] 落到默认「集合」分区，便于用户查看 /
  /// 重发。
  Future<void> _resendToRequestDebug(CaptureDetail detail) async {
    await _captureActionBinder.saveToDebug(detail);
    if (!mounted) return;
    appRouter.go(AppRoute.requestDebug);
  }

  Future<void> _showDetail(RequestRecord record) async {
    await AppDialogs.showContentSheet<void>(
      title: record.domain.isEmpty ? '请求详情' : record.domain,
      subtitle: proxyFormatDateTime(record.openTsMs),
      icon: const Icon(TablerIcons.arrows_up_down),
      content: ProxyRequestsRequestDetail(record: record),
      actions: [
        TextButton(
          onPressed: () => AppDialogs.popSheet<void>(null),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 筛选弹层的一个小节（标题 + 内容）。
class _FilterSection extends StatelessWidget {
  const _FilterSection({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: AppSpacing.onlyBottomMD,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          child,
        ],
      ),
    );
  }
}

/// 一组可单选筛选项（`null` = 全部）。key 形如 `<prefix>_<value>`。
class _FilterChips<T> extends StatelessWidget {
  const _FilterChips({
    required this.keyPrefix,
    required this.options,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final String keyPrefix;
  final List<T> options;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        for (final option in options)
          ChoiceChip(
            key: Key('${keyPrefix}_${option ?? 'all'}'),
            label: Text(labelOf(option)),
            selected: option == selected,
            onSelected: (_) => onSelected(option),
          ),
      ],
    );
  }
}
