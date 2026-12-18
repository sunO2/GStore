import 'package:flutter/foundation.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/AppDetailRequest.dart';
import 'package:gstore/core/model/IDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:installed_apps/app_info.dart';

/// 详情页可变状态（Riverpod 版）。
///
/// 取代 GetX 时代的 `Rx` 字段：每个字段是「私有 backing + 同名
/// getter/setter」，setter 在值变化时自动 [notifyListeners]。channel 经
/// [IDetailChannel.bind] 注入后仍可直接改写（`state.foo = x`，一次字段
/// 一次通知）。
///
/// 与旧响应式语义的等价保证：
/// - setter 用 `==` 判重（同一值赋值不重复通知，等价旧 Rx 的 value 赋值）；
/// - 下载进度等「同实例原地更新」场景（DownloadTask 被下载服务原地改动、
///   引用不变）需强制发通知 —— 用 [refresh]（等价旧 Rx 的 refresh）。
class DetailState extends ChangeNotifier {
  /// 请求参数（基础信息）
  AppDetailRequest? request;

  /// 应用详情信息
  IDetailInfo? _detailInfo;
  IDetailInfo? get detailInfo => _detailInfo;
  set detailInfo(IDetailInfo? v) {
    if (_detailInfo == v) return;
    _detailInfo = v;
    if (v != null) _rememberNonEmptyFields(v);
    notifyListeners();
  }

  // 最近一次「非空」详情字段快照：接口刷新/切换版本返回缺失字段时保留之前的值，
  // 避免 Header / 应用信息区从有内容变成空白。
  String? _lastName;
  String? _lastIcon;
  String? _lastDescription;
  String? _lastVersion;
  String? _lastPackageName;
  String? _lastDeveloper;
  String? _lastChannelId;
  String? _lastProjectUrl;
  Map<String, dynamic> _stableExtra = const {};
  List<AppLabel> _lastLabels = const [];
  List<DownloadInfo> _lastDownloads = const [];
  List<DetailSection> _lastSections = const [];
  String? _lastReadme;
  List<ScreenshotInfo>? _lastScreenshots;
  String? _lastChangelog;
  List<String>? _lastPermissions;
  List<StatTag> _lastStatTags = const [];
  StatisticsInfo? _lastStatistics;

  static String? _nonEmpty(String? value) {
    if (value == null) return null;
    return value.trim().isEmpty ? null : value;
  }

  /// 描述字段校验：appId / packageName 常被错误接口填进 description，
  /// 这类值不是描述文本，视为缺失，避免 Header 把包名当描述显示或覆盖旧描述。
  static String? _validDescription(
    String? value, {
    String? appId,
    String? packageName,
  }) {
    final text = _nonEmpty(value);
    if (text == null) return null;
    final trimmed = text.trim();
    if (appId != null && trimmed == appId.trim()) return null;
    if (packageName != null &&
        packageName.trim().isNotEmpty &&
        trimmed == packageName.trim()) {
      return null;
    }
    return text;
  }

  /// 与 `isDescriptionDuplicated` 同口径：description 与 readme 完全相同，
  /// 或 readme 以 description 开头，视为同源重复内容。
  static bool _isDescriptionDuplicated(String description, String? readme) {
    final d = description.trim();
    final r = readme?.trim() ?? '';
    if (d.isEmpty || r.isEmpty) return false;
    return d == r || r.startsWith(d);
  }

  static bool _isEmptyExtraValue(dynamic value) {
    if (value == null) return true;
    if (value is String) return value.trim().isEmpty;
    if (value is Map) return value.isEmpty;
    if (value is List) return value.isEmpty;
    return false;
  }

  /// 合并 extra：新值非空才覆盖；空字符串/空集合视为「本次未提供」，保留旧值。
  /// 嵌套 Map 递归合并，避免某次详情刷新丢掉子字段（如 apiData）。
  static Map<String, dynamic> _mergeExtra(
    Map<String, dynamic> previous,
    Map<String, dynamic> incoming,
  ) {
    final result = Map<String, dynamic>.from(previous);
    incoming.forEach((key, value) {
      if (_isEmptyExtraValue(value)) return;
      if (value is Map && result[key] is Map) {
        result[key] = _mergeExtra(
          Map<String, dynamic>.from(result[key] as Map),
          Map<String, dynamic>.from(value),
        );
      } else {
        result[key] = value;
      }
    });
    return result;
  }

  void _rememberNonEmptyFields(IDetailInfo v) {
    final extra = v.extra;
    _stableExtra = _mergeExtra(_stableExtra, extra);
    _lastName = _nonEmpty(v.name) ?? _lastName;
    _lastIcon = _nonEmpty(v.icon) ?? _lastIcon;
    final readmeForDedup = _nonEmpty(v.readme) ??
        _nonEmpty(extra['readme']?.toString()) ??
        _nonEmpty(_stableExtra['readme']?.toString()) ??
        _nonEmpty(_lastReadme);
    final descCandidate = _validDescription(
      v.description,
      appId: v.appId,
      packageName: v.packageName.isNotEmpty
          ? v.packageName
          : extra['packageName']?.toString(),
    );
    if (descCandidate != null &&
        !_isDescriptionDuplicated(descCandidate, readmeForDedup)) {
      _lastDescription = descCandidate;
    }
    _lastVersion = _nonEmpty(v.version) ??
        _nonEmpty(extra['version']?.toString()) ??
        _nonEmpty(_stableExtra['version']?.toString()) ??
        _lastVersion;
    _lastPackageName = _nonEmpty(v.packageName) ??
        _nonEmpty(extra['packageName']?.toString()) ??
        _nonEmpty(_stableExtra['packageName']?.toString()) ??
        _lastPackageName;
    _lastDeveloper = _nonEmpty(v.developer) ??
        _nonEmpty(extra['developer']?.toString()) ??
        _nonEmpty(_stableExtra['developer']?.toString()) ??
        _lastDeveloper;
    _lastChannelId = _nonEmpty(v.channelId) ??
        _nonEmpty(extra['channelId']?.toString()) ??
        _nonEmpty(_stableExtra['channelId']?.toString()) ??
        _lastChannelId;
    _lastProjectUrl = _nonEmpty(v.projectUrl) ??
        _nonEmpty(extra['projectUrl']?.toString()) ??
        _nonEmpty(_stableExtra['projectUrl']?.toString()) ??
        _lastProjectUrl;

    final validLabels = [
      for (final label in v.labels)
        if (label.label.trim().isNotEmpty && label.value.trim().isNotEmpty)
          label,
    ];
    if (validLabels.isNotEmpty) _lastLabels = validLabels;

    final readme = readmeForDedup ?? _nonEmpty(_lastReadme);
    if (readme != null) _lastReadme = readme;

    if (v.downloads.isNotEmpty) _lastDownloads = v.downloads;
    if (v.sections.isNotEmpty) _lastSections = v.sections;
    if (v.screenshots?.isNotEmpty ?? false) {
      _lastScreenshots = v.screenshots;
    }
    final changelog = _nonEmpty(v.changelog) ??
        _nonEmpty(extra['changelog']?.toString()) ??
        _nonEmpty(_stableExtra['changelog']?.toString());
    if (changelog != null) _lastChangelog = changelog;
    if (v.permissions?.isNotEmpty ?? false) _lastPermissions = v.permissions;

    final tags = v.buildStatTags();
    if (tags.isNotEmpty) _lastStatTags = tags;
    final stats = v.statistics;
    if (stats != null && !stats.isEmpty) _lastStatistics = stats;
  }

  /// 是否正在加载（改为 false，避免显示大块 loading）
  bool _isLoading = false;
  bool get isLoading => _isLoading;
  set isLoading(bool v) {
    if (_isLoading == v) return;
    _isLoading = v;
    notifyListeners();
  }

  /// 错误信息
  String _errorMessage = '';
  String get errorMessage => _errorMessage;
  set errorMessage(String v) {
    if (_errorMessage == v) return;
    _errorMessage = v;
    notifyListeners();
  }

  /// 已安装的应用信息
  AppInfo? _installInfo;
  AppInfo? get installInfo => _installInfo;
  set installInfo(AppInfo? v) {
    if (_installInfo == v) return;
    _installInfo = v;
    notifyListeners();
  }

  /// 是否正在加载详情（基础信息已显示）
  bool _isLoadingDetail = false;
  bool get isLoadingDetail => _isLoadingDetail;
  set isLoadingDetail(bool v) {
    if (_isLoadingDetail == v) return;
    _isLoadingDetail = v;
    notifyListeners();
  }

  /// 下载进度专用可监听对象（与整页状态解耦）。
  ///
  /// 下载服务每 ~500ms 原地更新同一 [DownloadTask] 实例。进度若走
  /// [notifyListeners]，根节点 `ref.watch(detailStateProvider)` 会整页重建——
  /// 详情页上下滑动时约 2 次/秒的整页重建即卡顿来源。进度只驱动 FAB，因此
  /// 单独用一个 [ValueNotifier] 承载：页面根节点不监听它，只有 FAB 的
  /// `ValueListenableBuilder` 监听。
  ///
  /// 用「修订号」而非 DownloadTask 值：下载服务原地更新同一实例时 `==` 不变，
  /// [ValueNotifier] 的判重会吞掉通知，故每次进度回调递增修订号强制通知。
  final ValueNotifier<int> downloadProgressRevision = ValueNotifier<int>(0);

  bool _disposed = false;

  /// 当前下载任务（用于 FAB 进度显示）。
  ///
  /// 赋值只递增 [downloadProgressRevision] 通知进度监听者，**不**触发
  /// [notifyListeners]——进度变化不重建整页（详情页滑动卡顿修复）。
  DownloadTask? _currentDownload;
  DownloadTask? get currentDownload => _currentDownload;
  set currentDownload(DownloadTask? v) {
    if (_disposed) return;
    _currentDownload = v;
    downloadProgressRevision.value++;
  }

  /// 下载列表（分块加载独立注入，null=未就绪/失败降级）
  List<DownloadInfo>? _downloads;
  List<DownloadInfo>? get downloads => _downloads;
  set downloads(List<DownloadInfo>? v) {
    if (_downloads == v) return;
    _downloads = v;
    notifyListeners();
  }

  /// README 内容（分块加载独立注入，null=未就绪/失败降级）
  String? _readme;
  String? get readme => _readme;
  set readme(String? v) {
    if (_readme == v) return;
    _readme = v;
    notifyListeners();
  }

  /// 下载列表区块加载中
  bool _downloadsLoading = false;
  bool get downloadsLoading => _downloadsLoading;
  set downloadsLoading(bool v) {
    if (_downloadsLoading == v) return;
    _downloadsLoading = v;
    notifyListeners();
  }

  /// README 区块加载中
  bool _readmeLoading = false;
  bool get readmeLoading => _readmeLoading;
  set readmeLoading(bool v) {
    if (_readmeLoading == v) return;
    _readmeLoading = v;
    notifyListeners();
  }

  /// 统计区块加载中
  bool _statisticsLoading = false;
  bool get statisticsLoading => _statisticsLoading;
  set statisticsLoading(bool v) {
    if (_statisticsLoading == v) return;
    _statisticsLoading = v;
    notifyListeners();
  }

  /// 更多按钮忙碌态（慢操作如切版本/切 UA 进行中，AppBar actions 响应式渲染）
  bool _actionBusy = false;
  bool get actionBusy => _actionBusy;
  set actionBusy(bool v) {
    if (_actionBusy == v) return;
    _actionBusy = v;
    notifyListeners();
  }

  /// 忙碌态描述文案（如「正在切换版本…」，空串用默认提示）
  String _actionBusyLabel = '';
  String get actionBusyLabel => _actionBusyLabel;
  set actionBusyLabel(String v) {
    if (_actionBusyLabel == v) return;
    _actionBusyLabel = v;
    notifyListeners();
  }

  /// 入库状态是否已从 core 读取完成（避免按钮闪烁）。
  bool _libraryChecked = false;
  bool get libraryChecked => _libraryChecked;
  set libraryChecked(bool v) {
    if (_libraryChecked == v) return;
    _libraryChecked = v;
    notifyListeners();
  }

  /// 当前应用是否已在库中（added_apps 成员关系）。
  bool _libraryAdded = false;
  bool get libraryAdded => _libraryAdded;
  set libraryAdded(bool v) {
    if (_libraryAdded == v) return;
    _libraryAdded = v;
    notifyListeners();
  }

  /// 正在执行「加入渠道并入库」。
  bool _libraryBusy = false;
  bool get libraryBusy => _libraryBusy;
  set libraryBusy(bool v) {
    if (_libraryBusy == v) return;
    _libraryBusy = v;
    notifyListeners();
  }

  /// 路由请求快照（转场期间 Header / AppBar 只消费这些字段，避免接口详情
  /// 早到时在转场动画中改写头部内容）。
  String get requestName => _nonEmpty(request?.name) ?? '';

  String get requestIcon => _nonEmpty(request?.icon) ?? '';

  String get requestDescription =>
      _validDescription(
        request?.description,
        appId: request?.appId,
        packageName: request?.packageName,
      ) ??
      '';

  String? get requestPackageName => _nonEmpty(request?.packageName);

  /// 获取当前显示的名称（详情非空 > 上次详情非空 > 请求参数）
  String get displayName =>
      _nonEmpty(detailInfo?.name) ?? _lastName ?? _nonEmpty(request?.name) ?? '';

  /// 获取当前显示的图标（详情非空 > 上次详情非空 > 请求参数）
  String get displayIcon =>
      _nonEmpty(detailInfo?.icon) ?? _lastIcon ?? _nonEmpty(request?.icon) ?? '';

  /// 获取当前显示的描述：
  /// 详情描述有效且不与 README 重复/同源时采用；重复时保留 Header 原有首次/
  /// 上一次有效描述（request 或旧详情），不把 README 内容重复塞进 Header。
  String get displayDescription {
    final current = detailInfo;
    final currentDesc = _validDescription(
      current?.description,
      appId: current?.appId,
      packageName: current?.packageName.isNotEmpty == true
          ? current?.packageName
          : current?.extra['packageName']?.toString(),
    );
    final readmeForDedup = _nonEmpty(current?.readme) ??
        _nonEmpty(current?.extra['readme']?.toString()) ??
        _nonEmpty(_stableExtra['readme']?.toString()) ??
        _nonEmpty(_lastReadme);
    if (currentDesc != null &&
        !_isDescriptionDuplicated(currentDesc, readmeForDedup)) {
      return currentDesc;
    }
    if (_lastDescription != null) return _lastDescription!;
    return _validDescription(
          request?.description,
          appId: request?.appId,
          packageName: request?.packageName,
        ) ??
        '';
  }

  /// 获取当前显示的版本（详情/extra 非空 > 上次详情非空）
  String? get displayVersion =>
      _nonEmpty(detailInfo?.version) ??
      _nonEmpty(detailInfo?.extra['version']?.toString()) ??
      _lastVersion;

  /// 应用信息区归一化字段（详情 > extra > 上次详情非空 > 请求兜底）。
  String get displayPackageName =>
      _nonEmpty(detailInfo?.packageName) ??
      _nonEmpty(detailInfo?.extra['packageName']?.toString()) ??
      _lastPackageName ??
      _nonEmpty(request?.packageName) ??
      '';

  String? get displayDeveloper =>
      _nonEmpty(detailInfo?.developer) ??
      _nonEmpty(detailInfo?.extra['developer']?.toString()) ??
      _lastDeveloper;

  String get displayChannelId =>
      _nonEmpty(detailInfo?.channelId) ??
      _nonEmpty(detailInfo?.extra['channelId']?.toString()) ??
      _lastChannelId ??
      _nonEmpty(request?.channelCode) ??
      request?.channel.code ??
      '';

  String? get displayProjectUrl =>
      _nonEmpty(detailInfo?.projectUrl) ??
      _nonEmpty(detailInfo?.extra['projectUrl']?.toString()) ??
      _nonEmpty(_stableExtra['projectUrl']?.toString()) ??
      _lastProjectUrl;

  /// 将当前详情包装为「已被历史非空值兜底」的展示视图：
  /// Header/应用信息/README/开发者等 UI 统一消费它，空字符串不再覆盖旧数据。
  IDetailInfo resolveDetail(IDetailInfo inner) =>
      _ResolvedDetailInfo(inner, this);

  /// 是否有详情信息
  bool get hasDetailInfo => detailInfo != null;

  /// 是否已安装
  bool get isInstalled => installInfo != null;

  /// 释放：随详情页 `autoDispose` 一起销毁进度通知器。
  ///
  /// 幂等：`ChangeNotifierProvider` 自身与 `ref.onDispose(state.dispose)` 都会
  /// 触发本方法，重复调用不得二次 dispose 进度通知器。
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    downloadProgressRevision.dispose();
    super.dispose();
  }
}

/// [DetailState.resolveDetail] 返回的展示视图：字段读取统一走非空兜底，
/// extra 使用跨刷新合并后的稳定映射；其余数据（下载/README/截图等）在当前
/// 详情缺失时回退到最近一次非空快照。
class _ResolvedDetailInfo implements IDetailInfo {
  _ResolvedDetailInfo(this.inner, this.state);

  final IDetailInfo inner;
  final DetailState state;

  @override
  String get appId => DetailState._nonEmpty(inner.appId) ??
      DetailState._nonEmpty(state.request?.appId) ??
      '';
  @override
  String get packageName => state.displayPackageName;
  @override
  String get appName => state.displayName;
  @override
  String get name => state.displayName;
  @override
  String get icon => state.displayIcon;
  @override
  String get description => state.displayDescription;
  @override
  String get channelId => state.displayChannelId;
  @override
  ChannelType get channelType => inner.channelType;
  @override
  String? get version => state.displayVersion;
  @override
  String? get developer => state.displayDeveloper;
  @override
  String? get projectUrl => state.displayProjectUrl;

  @override
  List<DownloadInfo> get downloads => inner.downloads.isNotEmpty
      ? inner.downloads
      : (state.downloads?.isNotEmpty ?? false
          ? state.downloads!
          : state._lastDownloads);
  @override
  List<DetailSection> get sections =>
      inner.sections.isNotEmpty ? inner.sections : state._lastSections;
  @override
  Map<String, dynamic> get extra => state._stableExtra;
  @override
  List<AppLabel> get labels {
    final valid = [
      for (final label in inner.labels)
        if (label.label.trim().isNotEmpty && label.value.trim().isNotEmpty)
          label,
    ];
    return valid.isNotEmpty ? valid : state._lastLabels;
  }

  @override
  String? get readme => DetailState._nonEmpty(inner.readme) ??
      DetailState._nonEmpty(state.readme) ??
      state._lastReadme;
  @override
  List<ScreenshotInfo>? get screenshots =>
      (inner.screenshots?.isNotEmpty ?? false)
          ? inner.screenshots
          : state._lastScreenshots;
  @override
  String? get changelog => DetailState._nonEmpty(inner.changelog) ??
      DetailState._nonEmpty(state._stableExtra['changelog']?.toString()) ??
      state._lastChangelog;
  @override
  List<String>? get permissions => (inner.permissions?.isNotEmpty ?? false)
      ? inner.permissions
      : state._lastPermissions;
  @override
  StatisticsInfo? get statistics {
    final stats = inner.statistics;
    return (stats != null && !stats.isEmpty) ? stats : state._lastStatistics;
  }

  @override
  List<StatTag> buildStatTags() {
    final tags = inner.buildStatTags();
    return tags.isNotEmpty ? tags : state._lastStatTags;
  }

  @override
  bool get isValid => inner.isValid;
}
