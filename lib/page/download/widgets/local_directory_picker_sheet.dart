// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:path/path.dart' as p;

/// 打开 FluxDown 式本地目录选择器（统一底部弹层）。
///
/// 返回经 `prepareDirectory` 真实写探针校验后的 canonical 绝对路径；
/// 取消/关闭返回 null。
Future<String?> showLocalDirectoryPickerSheet(
  BuildContext context, {
  String? initialPath,
  DownloadStoragePlatform? platform,
}) {
  return AppSheet.showCustom<String>(
    context: context,
    builder: (_) => LocalDirectoryPickerSheet(
      initialPath: initialPath,
      platform: platform,
    ),
  );
}

/// FluxDown 式本地目录选择器。
///
/// - 首屏展示存储位置（存储卷 + 应用专属外部目录/公共 Download 快捷入口）；
/// - 进入目录后展示面包屑、子目录列表、空态/加载/错误重试；
/// - 导航前 `inspectPath` 拦截系统保护目录与未授权目录；
/// - 新建文件夹走统一 [AppSheet] 输入弹层；
/// - 选择目录时 `prepareDirectory` 写探针，成功后返回 canonical 路径。
class LocalDirectoryPickerSheet extends StatefulWidget {
  const LocalDirectoryPickerSheet({
    super.key,
    this.initialPath,
    this.platform,
  });

  /// 可选初始路径；为空时展示存储位置首屏。
  final String? initialPath;

  /// 测试可注入的平台实现；为空时使用 [DownloadStoragePlatform.instance]。
  final DownloadStoragePlatform? platform;

  @override
  State<LocalDirectoryPickerSheet> createState() =>
      _LocalDirectoryPickerSheetState();
}

class _LocalDirectoryPickerSheetState extends State<LocalDirectoryPickerSheet>
    with WidgetsBindingObserver {
  late final DownloadStoragePlatform _platform;

  StorageLayout? _layout;
  bool _layoutLoading = true;
  String? _layoutError;

  /// 当前浏览目录；null 表示首屏「存储位置」。
  String? _currentPath;

  /// 当前浏览边界（卷根或快捷入口根），面包屑不越出该根。
  String? _rootPath;

  StoragePathInspection? _inspection;
  List<StorageDirectoryEntry> _entries = const <StorageDirectoryEntry>[];
  bool _loadingDirectory = false;
  String? _directoryError;
  String? _notice;
  String? _blockedNotice;

  bool _permissionRequired = false;
  bool _requestingPermission = false;
  bool _selecting = false;
  bool _creatingFolder = false;

  Timer? _permissionTimer;
  int _navSeq = 0;

  @override
  void initState() {
    super.initState();
    _platform = widget.platform ?? DownloadStoragePlatform.instance;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _permissionTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    unawaited(_handleResumed());
  }

  Future<void> _loadInitial() async {
    try {
      final layout = await _platform.getLayout();
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _layoutLoading = false;
        _layoutError = null;
      });
      final initial = widget.initialPath?.trim() ?? '';
      if (initial.isNotEmpty) {
        await _openPath(initial, rootPath: _rootForPath(initial, layout));
      }
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _layoutLoading = false;
        _layoutError = _storageMessage(e);
      });
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 读取存储布局失败 - $e');
      if (!mounted) return;
      setState(() {
        _layoutLoading = false;
        _layoutError = _storageMessage(e);
      });
    }
  }

  Future<void> _reloadLayout() async {
    if (!mounted) return;
    setState(() {
      _layoutLoading = true;
      _layoutError = null;
    });
    try {
      final layout = await _platform.getLayout();
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _layoutLoading = false;
        _layoutError = null;
      });
      final initial = widget.initialPath?.trim() ?? '';
      if (initial.isNotEmpty && _currentPath == null) {
        await _openPath(initial, rootPath: _rootForPath(initial, layout));
      }
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _layoutLoading = false;
        _layoutError = _storageMessage(e);
      });
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 重试读取存储布局失败 - $e');
      if (!mounted) return;
      setState(() {
        _layoutLoading = false;
        _layoutError = _storageMessage(e);
      });
    }
  }

  String _rootForPath(String path, StorageLayout? layout) {
    final normalized = p.posix.normalize(path.trim());
    String? best;
    if (layout != null) {
      for (final volume in layout.volumes) {
        final root = p.posix.normalize(volume.path.trim());
        if (root.isEmpty) continue;
        if (_isWithin(root, normalized) && (best == null || root.length > best.length)) {
          best = root;
        }
      }
      final primary = layout.primaryRoot.trim();
      if (primary.isNotEmpty) {
        final root = p.posix.normalize(primary);
        if (_isWithin(root, normalized) && (best == null || root.length > best.length)) {
          best = root;
        }
      }
    }
    return best ?? normalized;
  }

  Future<void> _handleResumed() async {
    await _refreshLayoutAndCurrent();
    if (!mounted) return;
    if (_layout?.hasSharedStorageAccess == true || _currentPath == null) {
      _permissionTimer?.cancel();
      _permissionTimer = null;
      return;
    }
    _permissionTimer?.cancel();
    _permissionTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      unawaited(_refreshLayoutAndCurrent());
    });
  }

  Future<void> _refreshLayoutAndCurrent() async {
    try {
      final layout = await _platform.getLayout();
      if (!mounted) return;
      setState(() {
        _layout = layout;
        _layoutError = null;
        _layoutLoading = false;
        if (layout.hasSharedStorageAccess) {
          _permissionTimer?.cancel();
          _permissionTimer = null;
        }
      });
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _layoutError = _storageMessage(e);
        _layoutLoading = false;
      });
      return;
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 刷新存储布局失败 - $e');
      if (!mounted) return;
      setState(() {
        _layoutError = _storageMessage(e);
        _layoutLoading = false;
      });
      return;
    }
    final current = _currentPath;
    if (!mounted || current == null) return;
    await _openPath(current, rootPath: _rootPath);
  }

  Future<void> _openLocation(String path, {required String rootPath}) async {
    if (_loadingDirectory) return;
    await _openPath(path, rootPath: rootPath);
  }

  Future<void> _openPath(String rawPath, {String? rootPath}) async {
    final seq = ++_navSeq;
    if (mounted) {
      setState(() {
        _loadingDirectory = true;
        _directoryError = null;
        _blockedNotice = null;
        _notice = null;
      });
    }

    try {
      final inspection = await _platform.inspectPath(rawPath);
      if (!mounted || seq != _navSeq) return;

      if (inspection.protectedPath) {
        setState(() {
          _loadingDirectory = false;
          _blockedNotice = 'Android/data、Android/obb 等系统保护目录不可选择';
        });
        return;
      }

      var resolvedInspection = inspection;
      var targetPath = inspection.normalizedPath.trim().isNotEmpty
          ? inspection.normalizedPath.trim()
          : rawPath;
      String? notice;

      if (!inspection.exists) {
        final nearest = await _findNearestExistingDirectory(targetPath);
        if (!mounted || seq != _navSeq) return;
        if (nearest == null) {
          setState(() {
            _loadingDirectory = false;
            _directoryError = '目录不存在：$rawPath';
          });
          return;
        }
        final nearestInspection = await _platform.inspectPath(nearest.path);
        if (!mounted || seq != _navSeq) return;
        if (nearestInspection.protectedPath) {
          setState(() {
            _loadingDirectory = false;
            _blockedNotice = 'Android/data、Android/obb 等系统保护目录不可选择';
          });
          return;
        }
        notice = '目录不存在，已打开最近存在的上级目录';
        targetPath = nearestInspection.normalizedPath.trim().isNotEmpty
            ? nearestInspection.normalizedPath.trim()
            : nearest.path;
        resolvedInspection = nearestInspection;
        rootPath ??= _rootForPath(targetPath, _layout);
      } else if (!inspection.isDirectory) {
        setState(() {
          _loadingDirectory = false;
          _directoryError = '目标不是文件夹';
        });
        return;
      }

      final permissionBlocked =
          resolvedInspection.requiresPermission && !resolvedInspection.hasPermission;
      final effectiveRoot = rootPath != null && rootPath.trim().isNotEmpty
          ? rootPath
          : (_rootPath ?? targetPath);
      final normalizedRoot = p.posix.normalize(effectiveRoot);
      final normalizedTarget = p.posix.normalize(targetPath);
      final root = _isWithin(normalizedRoot, normalizedTarget)
          ? normalizedRoot
          : normalizedTarget;

      if (permissionBlocked) {
        setState(() {
          _currentPath = targetPath;
          _rootPath = root;
          _inspection = resolvedInspection;
          _entries = const <StorageDirectoryEntry>[];
          _loadingDirectory = false;
          _directoryError = null;
          _permissionRequired = true;
          _notice = notice;
        });
        return;
      }

      List<StorageDirectoryEntry> entries;
      try {
        entries = await _platform.listDirectories(targetPath);
      } on LocalStorageException catch (e) {
        if (!mounted || seq != _navSeq) return;
        if (e.code == 'permission_required') {
          setState(() {
            _currentPath = targetPath;
            _rootPath = root;
            _inspection = resolvedInspection;
            _entries = const <StorageDirectoryEntry>[];
            _loadingDirectory = false;
            _directoryError = null;
            _permissionRequired = true;
            _notice = notice;
          });
          return;
        }
        setState(() {
          _currentPath = targetPath;
          _rootPath = root;
          _inspection = resolvedInspection;
          _entries = const <StorageDirectoryEntry>[];
          _loadingDirectory = false;
          _permissionRequired = false;
          _directoryError = _storageMessage(e);
          _notice = notice;
        });
        return;
      }

      if (!mounted || seq != _navSeq) return;
      setState(() {
        _currentPath = targetPath;
        _rootPath = root;
        _inspection = resolvedInspection;
        _entries = List<StorageDirectoryEntry>.unmodifiable(entries);
        _loadingDirectory = false;
        _directoryError = null;
        _permissionRequired = false;
        _notice = notice;
      });
    } on LocalStorageException catch (e) {
      if (!mounted || seq != _navSeq) return;
      setState(() {
        _loadingDirectory = false;
        _directoryError = _storageMessage(e);
      });
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 打开目录失败 - $rawPath: $e');
      if (!mounted || seq != _navSeq) return;
      setState(() {
        _loadingDirectory = false;
        _directoryError = _storageMessage(e);
      });
    }
  }

  Future<({String name, String path})?> _findNearestExistingDirectory(
    String start,
  ) async {
    var current = p.posix.normalize(start);
    for (var i = 0; i < 64; i++) {
      final parent = p.posix.dirname(current);
      if (parent == current) break;
      current = parent;
      try {
        final inspection = await _platform.inspectPath(current);
        if (inspection.exists &&
            inspection.isDirectory &&
            !inspection.protectedPath) {
          final normalized = inspection.normalizedPath.trim().isNotEmpty
              ? inspection.normalizedPath.trim()
              : current;
          return (name: p.posix.basename(normalized), path: normalized);
        }
      } catch (_) {
        // 继续向上查找最近可用的已存在目录
      }
    }
    return null;
  }

  Future<void> _requestPermission() async {
    if (_requestingPermission) return;
    setState(() => _requestingPermission = true);
    try {
      final alreadyGranted = await _platform.requestSharedStorageAccess();
      if (!mounted) return;
      await _refreshLayoutAndCurrent();
      if (!mounted) return;
      final grantedNow = _layout?.hasSharedStorageAccess ?? false;
      if (alreadyGranted || grantedNow) {
        _permissionTimer?.cancel();
        _permissionTimer = null;
      } else {
        _permissionTimer?.cancel();
        _permissionTimer = Timer(const Duration(milliseconds: 400), () {
          if (!mounted) return;
          unawaited(_refreshLayoutAndCurrent());
        });
      }
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      AppDialogs.showError(_storageMessage(e), context: context);
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 请求存储权限失败 - $e');
      if (!mounted) return;
      AppDialogs.showError('请求存储权限失败：${_storageMessage(e)}', context: context);
    } finally {
      if (mounted) setState(() => _requestingPermission = false);
    }
  }

  bool get _permissionBlocked {
    if (_permissionRequired) return true;
    final inspection = _inspection;
    return inspection != null &&
        inspection.requiresPermission &&
        !inspection.hasPermission;
  }

  bool get _isProtectedCurrent => _inspection?.protectedPath ?? false;

  bool get _canSelect {
    if (_currentPath == null) return false;
    if (_loadingDirectory ||
        _selecting ||
        _creatingFolder ||
        _directoryError != null) {
      return false;
    }
    if (_permissionBlocked || _isProtectedCurrent) return false;
    return true;
  }

  bool get _canModifyCurrent {
    if (_currentPath == null) return false;
    if (_loadingDirectory ||
        _selecting ||
        _creatingFolder ||
        _directoryError != null) {
      return false;
    }
    if (_permissionBlocked || _isProtectedCurrent) return false;
    return true;
  }

  Future<void> _selectCurrent() async {
    final path = _currentPath;
    if (path == null || _selecting || !_canSelect) return;
    setState(() => _selecting = true);
    try {
      final canonical = (await _platform.prepareDirectory(path)).trim();
      if (!mounted) return;
      Navigator.of(context).pop<String>(canonical.isEmpty ? path : canonical);
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _selecting = false;
        if (e.code == 'permission_required') {
          _permissionRequired = true;
        } else if (e.code == 'protected_path') {
          _blockedNotice = 'Android/data、Android/obb 等系统保护目录不可选择';
        }
      });
      if (e.code == 'permission_required') {
        unawaited(_refreshLayoutAndCurrent());
      }
      AppDialogs.showError(_storageMessage(e), context: context);
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 校验选择目录失败 - $path: $e');
      if (!mounted) return;
      setState(() => _selecting = false);
      AppDialogs.showError('无法选择该目录：${_storageMessage(e)}', context: context);
    }
  }

  Future<void> _createNewFolder() async {
    final parent = _currentPath;
    if (parent == null || _creatingFolder || !_canModifyCurrent) return;
    final name = await AppSheet.showCustom<String>(
      context: context,
      builder: (_) => const _NewFolderNameSheet(),
    );
    if (!mounted || name == null) return;
    setState(() => _creatingFolder = true);
    try {
      final created = (await _platform.createDirectory(parent, name)).trim();
      if (!mounted) return;
      setState(() => _creatingFolder = false);
      if (created.isEmpty) {
        AppDialogs.showError('创建文件夹失败：返回路径为空', context: context);
        return;
      }
      await _openPath(created, rootPath: _rootPath);
    } on LocalStorageException catch (e) {
      if (!mounted) return;
      setState(() {
        _creatingFolder = false;
        if (e.code == 'permission_required') {
          _permissionRequired = true;
        } else if (e.code == 'protected_path') {
          _blockedNotice = 'Android/data、Android/obb 等系统保护目录不可选择';
        }
      });
      if (e.code == 'permission_required') {
        unawaited(_refreshLayoutAndCurrent());
      }
      AppDialogs.showError(_storageMessage(e), context: context);
    } catch (e) {
      debugPrint('LocalDirectoryPickerSheet: 新建文件夹失败 - $parent/$name: $e');
      if (!mounted) return;
      setState(() => _creatingFolder = false);
      AppDialogs.showError('新建文件夹失败：${_storageMessage(e)}', context: context);
    }
  }

  void _goUp() {
    if (_loadingDirectory) return;
    final current = _currentPath;
    if (current == null) return;
    final root = _rootPath;
    if (root == null ||
        p.posix.normalize(current) == p.posix.normalize(root)) {
      setState(() {
        _navSeq++;
        _currentPath = null;
        _rootPath = null;
        _inspection = null;
        _entries = const <StorageDirectoryEntry>[];
        _directoryError = null;
        _notice = null;
        _blockedNotice = null;
        _permissionRequired = false;
        _loadingDirectory = false;
      });
      return;
    }
    final parent = p.posix.dirname(current);
    if (parent == current || !_isWithin(root, parent)) {
      setState(() {
        _navSeq++;
        _currentPath = null;
        _rootPath = null;
        _inspection = null;
        _entries = const <StorageDirectoryEntry>[];
        _directoryError = null;
        _notice = null;
        _blockedNotice = null;
        _permissionRequired = false;
        _loadingDirectory = false;
      });
      return;
    }
    unawaited(_openPath(parent, rootPath: root));
  }

  void _retry() {
    if (_layoutError != null || _layout == null) {
      unawaited(_reloadLayout());
      return;
    }
    final current = _currentPath;
    if (current != null) {
      unawaited(_openPath(current, rootPath: _rootPath));
      return;
    }
    final initial = widget.initialPath?.trim() ?? '';
    if (initial.isNotEmpty && _directoryError != null) {
      unawaited(_openPath(initial, rootPath: _rootForPath(initial, _layout)));
      return;
    }
    unawaited(_refreshLayoutAndCurrent());
  }

  String _locationLabel(String path, {String? fallback}) {
    final layout = _layout;
    final normalized = p.posix.normalize(path);
    if (layout != null) {
      for (final volume in layout.volumes) {
        final root = p.posix.normalize(volume.path.trim());
        if (root.isNotEmpty && root == normalized) {
          final label = volume.label.trim();
          if (label.isNotEmpty) return label;
          if (root == p.posix.normalize(layout.primaryRoot.trim())) {
            return '内部存储';
          }
          return volume.removable ? 'SD 卡' : '存储卷';
        }
      }
      final appExternal = layout.appExternalDownloadsDir?.trim() ?? '';
      if (appExternal.isNotEmpty &&
          p.posix.normalize(appExternal) == normalized) {
        return '应用专属外部目录';
      }
      final publicDownloads = layout.publicDownloadsDir.trim();
      if (publicDownloads.isNotEmpty &&
          p.posix.normalize(publicDownloads) == normalized) {
        return '公共 Download 目录';
      }
    }
    if (fallback != null && fallback.trim().isNotEmpty) return fallback.trim();
    final base = p.posix.basename(normalized);
    return base.isEmpty ? normalized : base;
  }

  List<({String label, String path})> _breadcrumbs() {
    final current = _currentPath;
    final root = _rootPath;
    if (current == null || root == null) return const [];
    final normalizedRoot = p.posix.normalize(root);
    final normalizedCurrent = p.posix.normalize(current);
    final rootLabel = _locationLabel(normalizedRoot);
    if (normalizedCurrent == normalizedRoot) {
      return [(label: rootLabel, path: normalizedRoot)];
    }
    if (!_isWithin(normalizedRoot, normalizedCurrent)) {
      return [
        (label: rootLabel, path: normalizedRoot),
        (label: _locationLabel(normalizedCurrent), path: normalizedCurrent),
      ];
    }
    final crumbs = <({String label, String path})>[
      (label: rootLabel, path: normalizedRoot),
    ];
    final relative = normalizedRoot == '/'
        ? normalizedCurrent.substring(1)
        : normalizedCurrent.substring(normalizedRoot.length + 1);
    var accumulated = normalizedRoot;
    for (final segment in relative.split('/')) {
      if (segment.isEmpty) continue;
      accumulated = accumulated == '/'
          ? '/$segment'
          : '$accumulated/$segment';
      crumbs.add((label: segment, path: accumulated));
    }
    return crumbs;
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentPath;
    final subtitle = current == null
        ? '选择外部存储位置或目录'
        : _locationLabel(current, fallback: current);
    final Widget body;
    if (current == null) {
      body = _buildLocations(context);
    } else {
      body = _buildDirectory(context);
    }
    return PopScope<Object?>(
      canPop: current == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _currentPath != null) {
          _goUp();
        }
      },
      child: AppSheetScaffold(
        key: const Key('local_directory_picker_sheet'),
        title: '选择下载目录',
        subtitle: subtitle,
        icon: const Icon(TablerIcons.folder),
        actions: [
          TextButton(
            key: const Key('local_directory_picker_cancel'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('local_directory_picker_select'),
            onPressed: _canSelect ? _selectCurrent : null,
            child: const Text('选择此文件夹'),
          ),
        ],
        content: body,
      ),
    );
  }

  Widget _buildLocations(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_layoutLoading && _layout == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoading(size: AppLoadingSize.medium),
            const SizedBox(height: AppSpacing.md),
            Text(
              '正在读取存储位置…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (_layoutError != null && _layout == null) {
      return _buildErrorView(
        context,
        message: '读取存储位置失败：$_layoutError',
      );
    }

    final layout = _layout;
    if (layout == null) {
      return _buildErrorView(context, message: '无法读取存储位置');
    }

    final volumes = <StorageVolume>[...layout.volumes];
    if (volumes.isEmpty && layout.primaryRoot.trim().isNotEmpty) {
      volumes.add(
        StorageVolume(
          label: '内部存储',
          path: layout.primaryRoot.trim(),
          removable: false,
        ),
      );
    }
    final appExternal = layout.appExternalDownloadsDir?.trim() ?? '';
    final publicDownloads = layout.publicDownloadsDir.trim();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_blockedNotice != null) ...[
          _buildBanner(
            context,
            message: _blockedNotice!,
            isError: true,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_directoryError != null) ...[
          _buildBanner(
            context,
            message: _directoryError!,
            isError: true,
            action: TextButton(
              key: const Key('local_directory_picker_retry'),
              onPressed: _retry,
              child: const Text('重试'),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Text(
          '存储位置',
          style: theme.textTheme.titleSmall?.copyWith(
            color: scheme.primary,
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (var i = 0; i < volumes.length; i++) ...[
          _buildLocationTile(
            context,
            key: Key('local_directory_picker_location_$i'),
            label: _volumeLabel(layout, volumes[i]),
            path: volumes[i].path,
            icon: volumes[i].removable
                ? TablerIcons.device_sd_card
                : TablerIcons.home,
            onTap: () => _openLocation(
              volumes[i].path,
              rootPath: volumes[i].path,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (appExternal.isNotEmpty) ...[
          _buildLocationTile(
            context,
            key: const Key('local_directory_picker_location_app_external'),
            label: '应用专属外部目录',
            path: appExternal,
            icon: TablerIcons.folder,
            onTap: () => _openLocation(appExternal, rootPath: appExternal),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (publicDownloads.isNotEmpty)
          _buildLocationTile(
            context,
            key: const Key('local_directory_picker_location_public_downloads'),
            label: '公共 Download 目录',
            path: publicDownloads,
            icon: TablerIcons.download,
            onTap: () =>
                _openLocation(publicDownloads, rootPath: publicDownloads),
          ),
      ],
    );
  }

  String _volumeLabel(StorageLayout layout, StorageVolume volume) {
    final label = volume.label.trim();
    if (label.isNotEmpty) return label;
    if (p.posix.normalize(volume.path.trim()) ==
        p.posix.normalize(layout.primaryRoot.trim())) {
      return '内部存储';
    }
    return volume.removable ? 'SD 卡' : '存储卷';
  }

  Widget _buildLocationTile(
    BuildContext context, {
    required Key key,
    required String label,
    required String path,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      key: key,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: AppTypography.iconLG, color: scheme.primary),
      title: Text(label, style: theme.textTheme.bodyLarge),
      subtitle: Text(
        path,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Icon(
        TablerIcons.chevron_right,
        size: AppTypography.iconSM,
        color: scheme.onSurfaceVariant,
      ),
      onTap: _loadingDirectory ? null : onTap,
    );
  }

  Widget _buildDirectory(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = _currentPath!;
    final crumbs = _breadcrumbs();
    final permissionBlocked = _permissionBlocked;

    final content = <Widget>[
      Row(
        children: [
          IconButton(
            key: const Key('local_directory_picker_back'),
            tooltip: '返回上一级',
            onPressed: _loadingDirectory ? null : _goUp,
            icon: const Icon(TablerIcons.arrow_left),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < crumbs.length; i++) ...[
                    if (i > 0)
                      Icon(
                        TablerIcons.chevron_right,
                        size: AppTypography.iconXS,
                        color: scheme.onSurfaceVariant,
                      ),
                    TextButton(
                      key: Key('local_directory_picker_breadcrumb_$i'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xs,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _loadingDirectory
                          ? null
                          : () => _openPath(
                                crumbs[i].path,
                                rootPath: _rootPath,
                              ),
                      child: Text(crumbs[i].label),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.only(left: AppSpacing.sm),
        child: Text(
          current,
          key: const Key('local_directory_picker_current_path'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
      if (_notice != null) ...[
        const SizedBox(height: AppSpacing.sm),
        _buildBanner(context, message: _notice!, isError: false),
      ],
      if (_blockedNotice != null) ...[
        const SizedBox(height: AppSpacing.sm),
        _buildBanner(context, message: _blockedNotice!, isError: true),
      ],
      if (permissionBlocked) ...[
        const SizedBox(height: AppSpacing.md),
        _buildPermissionBanner(context),
      ],
      const SizedBox(height: AppSpacing.sm),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const Key('local_directory_picker_new_folder'),
          onPressed: _canModifyCurrent ? _createNewFolder : null,
          icon: const Icon(TablerIcons.folder_plus, size: AppTypography.iconMD),
          label: Text(_creatingFolder ? '创建中…' : '新建文件夹'),
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
    ];

    if (_directoryError != null) {
      content.add(
        _buildErrorView(
          context,
          message: _directoryError!,
          compact: true,
        ),
      );
    } else if (_loadingDirectory) {
      content.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppLoading(size: AppLoadingSize.medium),
              const SizedBox(height: AppSpacing.md),
              Text(
                '正在读取目录…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    } else if (permissionBlocked) {
      content.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: Text(
            '授予存储权限后即可查看并选择此目录',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    } else if (_entries.isEmpty) {
      content.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                TablerIcons.folder_open,
                size: AppTypography.iconXXL,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '此目录下没有子文件夹',
                key: const Key('local_directory_picker_empty'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      for (final entry in _entries) {
        content.add(
          ListTile(
            key: Key('local_directory_picker_entry_${entry.name}'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              TablerIcons.folder,
              size: AppTypography.iconLG,
              color: scheme.primary,
            ),
            title: Text(entry.name, style: theme.textTheme.bodyLarge),
            trailing: Icon(
              TablerIcons.chevron_right,
              size: AppTypography.iconSM,
              color: scheme.onSurfaceVariant,
            ),
            onTap: _loadingDirectory || _creatingFolder
                ? null
                : () => _openPath(entry.path, rootPath: _rootPath),
          ),
        );
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: content,
    );
  }

  Widget _buildPermissionBanner(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final requiresAllFiles = _layout?.requiresAllFilesAccess ?? true;
    return Container(
      key: const Key('local_directory_picker_permission_banner'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: AppRadius.allMD,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                TablerIcons.shield_lock,
                size: AppTypography.iconMD,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  requiresAllFiles
                      ? '访问公共外部目录需要「所有文件访问」权限'
                      : '访问公共外部目录需要存储权限',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonal(
              key: const Key('local_directory_picker_permission_button'),
              onPressed: _requestingPermission ? null : _requestPermission,
              child: Text(
                _requestingPermission
                    ? '正在请求…'
                    : (requiresAllFiles ? '授予所有文件访问权限' : '授予存储权限'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBanner(
    BuildContext context, {
    required String message,
    required bool isError,
    Widget? action,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final background = isError
        ? scheme.errorContainer
        : scheme.surfaceContainerHighest;
    final foreground = isError ? scheme.onErrorContainer : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: AppRadius.allMD,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            isError ? TablerIcons.alert_triangle : TablerIcons.info_circle_filled,
            size: AppTypography.iconMD,
            color: foreground,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: foreground),
            ),
          ),
          if (action != null) action,
        ],
      ),
    );
  }

  Widget _buildErrorView(
    BuildContext context, {
    required String message,
    bool compact = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: compact ? AppSpacing.lg : AppSpacing.xxl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            TablerIcons.alert_triangle,
            size: compact ? AppTypography.iconXL : AppTypography.iconXXL,
            color: scheme.error,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton(
            key: const Key('local_directory_picker_retry'),
            onPressed: _retry,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

bool _isWithin(String root, String path) {
  final r = p.posix.normalize(root);
  final x = p.posix.normalize(path);
  if (r == '/') return x.startsWith('/');
  return x == r || x.startsWith('$r/');
}

String _storageMessage(Object error) {
  if (error is LocalStorageException) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
    return _storageMessageForCode(error.code);
  }
  return error.toString();
}

String _storageMessageForCode(String code) {
  switch (code) {
    case 'invalid_path':
      return '路径无效';
    case 'not_absolute':
      return '必须是绝对路径';
    case 'protected_path':
      return '系统保护目录不可选择';
    case 'permission_required':
      return '需要授予存储权限';
    case 'not_writable':
      return '目录不可写';
    case 'not_found':
      return '目录不存在';
    case 'not_directory':
      return '目标不是文件夹';
    case 'already_exists':
      return '文件夹已存在';
    case 'invalid_name':
      return '文件夹名称无效';
    case 'io_error':
      return '读写目录失败';
    case 'timeout':
      return '操作超时，请重试';
    case 'no_activity':
      return '无法打开系统权限设置';
    case 'unsupported':
      return '当前平台不支持此操作';
    default:
      return '存储操作失败（$code）';
  }
}

/// 新建文件夹名称输入弹层（统一 [AppSheetScaffold]）。
class _NewFolderNameSheet extends StatefulWidget {
  const _NewFolderNameSheet();

  @override
  State<_NewFolderNameSheet> createState() => _NewFolderNameSheetState();
}

class _NewFolderNameSheetState extends State<_NewFolderNameSheet> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '文件夹名称不能为空');
      return;
    }
    if (raw == '.' || raw == '..') {
      setState(() => _error = '文件夹名称不能是 . 或 ..');
      return;
    }
    if (raw.contains('/') || raw.contains('\\') || raw.contains('\x00')) {
      setState(() => _error = '文件夹名称不能包含 /、\\ 或空字符');
      return;
    }
    final hasControl = raw.codeUnits.any(
      (unit) => unit < 0x20 || (unit >= 0x7f && unit <= 0x9f),
    );
    if (hasControl) {
      setState(() => _error = '文件夹名称不能包含控制字符');
      return;
    }
    Navigator.of(context).pop<String>(raw);
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '新建文件夹',
      icon: const Icon(TablerIcons.folder_plus),
      content: TextField(
        key: const Key('local_directory_picker_new_folder_field'),
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: '文件夹名称',
          hintText: '例如 GStore',
          errorText: _error,
        ),
      ),
      actions: [
        TextButton(
          key: const Key('local_directory_picker_new_folder_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('local_directory_picker_new_folder_confirm'),
          onPressed: _submit,
          child: const Text('创建'),
        ),
      ],
    );
  }
}
