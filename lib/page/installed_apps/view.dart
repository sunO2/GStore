
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/compent/pressable_scale.dart';
import 'package:gstore/core/service/apk_source_service.dart';
import 'package:gstore/page/installed_apps/sdk_analysis_page.dart';
import 'package:installed_apps/installed_apps.dart';
import 'package:installed_apps/app_info.dart' as installed;

/// 已安装应用管理页
/// 支持：查看已安装应用、卸载、清理数据/缓存、强制停止
/// 系统应用管理操作需要 Shizuku 授权
class InstalledAppsPage extends StatefulWidget {
  const InstalledAppsPage({super.key});

  @override
  State<InstalledAppsPage> createState() => _InstalledAppsPageState();
}

class _InstalledAppsPageState extends State<InstalledAppsPage> {
  List<installed.AppInfo> _apps = [];
  bool _loading = true;
  String _searchKeyword = '';

  /// Shizuku 是否可用
  bool _shizukuAvailable = false;

  /// install 模块是否在线（随模块上下线实时更新；下线时整页未启用占位）
  bool _moduleOnline = false;

  /// install 模块上下线事件订阅（dispose 取消，防泄漏）
  StreamSubscription<ModuleEvent>? _moduleSub;

  /// 安装管理器（按类型从注册表取；模块下线 → null）
  InstallManager? get _installManager =>
      ModuleManager.instance.get<InstallManager>();

  @override
  void initState() {
    super.initState();
    _moduleOnline = ModuleManager.instance.isModuleEnabled('install');
    _moduleSub = ModuleManager.instance.watchModule('install').listen((_) {
      if (!mounted) return;
      setState(() {
        _moduleOnline = ModuleManager.instance.isModuleEnabled('install');
      });
      // 重新上线后补一次初始化（离线期间跳过了 Shizuku 检测/应用加载）
      if (_moduleOnline) _init();
    });
    _init();
  }

  @override
  void dispose() {
    _moduleSub?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    // 模块下线（注册表无服务）→ 跳过 Shizuku 检测与应用加载，显示未启用占位
    final manager = _installManager;
    if (manager == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    // 检测 Shizuku 状态
    await manager.checkShizuku();
    if (mounted) {
      setState(() => _shizukuAvailable = manager.isShizukuAvailable);
    }
    await _loadApps();
  }

  Future<void> _loadApps() async {
    setState(() => _loading = true);
    try {
      // 第二个参数 withIcon=true 获取应用图标
      final apps = await InstalledApps.getInstalledApps(true, true);
      if (mounted) {
        setState(() {
          _apps = apps;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('获取已安装应用失败: $e')),
        );
      }
    }
  }

  List<installed.AppInfo> get _filteredApps {
    if (_searchKeyword.isEmpty) return _apps;
    final kw = _searchKeyword.toLowerCase();
    return _apps
        .where((a) =>
            a.name.toLowerCase().contains(kw) ||
            a.packageName.toLowerCase().contains(kw))
        .toList();
  }

  /// 请求 Shizuku 授权
  Future<bool> _ensureShizuku() async {
    final manager = _installManager;
    if (manager == null) {
      _showMessage('安装模块未启用');
      return false;
    }
    // 每次请求前都刷新状态，避免陈旧标记误判"未运行"
    await _refreshShizukuState();
    if (manager.isShizukuAvailable) return true;

    if (!manager.isBinderRunning) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Shizuku 未运行，请先在 Shizuku 应用中启动')),
        );
      }
      return false;
    }

    final granted = await manager.requestPermission();
    if (mounted) {
      setState(() => _shizukuAvailable = manager.isShizukuAvailable);
    }
    return granted;
  }

  /// 重新检测 Shizuku 状态并刷新显示标记
  /// 每次操作前调用，避免依赖首检后陈旧的 _checked 标记
  Future<void> _refreshShizukuState() async {
    final manager = _installManager;
    if (manager == null) return;
    await manager.checkShizuku();
    if (mounted) {
      setState(() => _shizukuAvailable = manager.isShizukuAvailable);
    }
  }

  /// 卸载应用
  Future<void> _uninstallApp(installed.AppInfo app) async {
    final manager = _installManager;
    if (manager == null) {
      _showMessage('安装模块未启用');
      return;
    }
    final confirmed = await _confirmDialog(
      '卸载应用',
      '确定要卸载 ${app.name} 吗？',
      confirmText: '卸载',
      isDestructive: true,
    );
    if (confirmed != true) return;

    // 有 Shizuku 时静默卸载，否则/失败时跳系统卸载界面
    await _refreshShizukuState();
    if (manager.isShizukuAvailable) {
      final ok = await manager.managePackage(app.packageName, 'uninstall');
      if (ok) {
        appLog.info('InstalledApps: 静默卸载成功', data: {
          'package': app.packageName,
        });
        _showMessage('已卸载 ${app.name}');
        await _loadApps();
      } else {
        appLog.error('InstalledApps: 静默卸载失败，回退系统卸载界面', data: {
          'package': app.packageName,
        });
        _showMessage('静默卸载失败，将打开系统卸载界面');
        await manager.openUninstallInSystem(app.packageName);
      }
    } else {
      appLog.info('InstalledApps: Shizuku 不可用，打开系统卸载界面', data: {
        'package': app.packageName,
      });
      final ok = await manager.openUninstallInSystem(app.packageName);
      if (!ok) {
        _showMessage('无法打开系统卸载界面');
      }
    }
    await _refreshShizukuState();
  }

  /// 清理应用数据
  /// 有 Shizuku 时静默清理，否则/失败时跳系统应用详情页由用户手动操作
  Future<void> _clearData(installed.AppInfo app) async {
    final manager = _installManager;
    if (manager == null) {
      _showMessage('安装模块未启用');
      return;
    }
    await _refreshShizukuState();
    if (manager.isShizukuAvailable) {
      final confirmed = await _confirmDialog(
        '清理数据',
        '确定要清除 ${app.name} 的所有数据吗？\n这相当于恢复出厂设置（会删除登录状态、本地数据等）。',
        confirmText: '清理',
        isDestructive: true,
      );
      if (confirmed != true) return;
      final ok = await manager.clearAppData(app.packageName);
      if (ok) {
        appLog.info('InstalledApps: 清理数据成功', data: {
          'package': app.packageName,
        });
        _showMessage('已清理 ${app.name} 的数据');
      } else {
        // Shizuku 清理失败，回退系统应用详情页，用户手动点"清除数据"
        appLog.error('InstalledApps: 清理数据失败，回退系统应用详情', data: {
          'package': app.packageName,
        });
        _showMessage('清理数据失败，已打开应用详情，请在系统中手动清除数据');
        await manager.openAppDetailsInSystem(app.packageName);
      }
    } else {
      // 跳系统应用详情页，用户手动点"清除数据"
      appLog.info('InstalledApps: Shizuku 不可用，打开系统应用详情', data: {
        'package': app.packageName,
      });
      _showMessage('已打开 ${app.name} 的应用详情，请在系统中手动清除数据');
      await manager.openAppDetailsInSystem(app.packageName);
    }
    await _refreshShizukuState();
  }

  /// 清理应用缓存
  /// 有 Shizuku 时静默清理，否则/失败时跳系统应用详情页由用户手动操作
  Future<void> _clearCache(installed.AppInfo app) async {
    final manager = _installManager;
    if (manager == null) {
      _showMessage('安装模块未启用');
      return;
    }
    await _refreshShizukuState();
    if (manager.isShizukuAvailable) {
      final ok = await manager.clearAppCache(app.packageName);
      if (ok) {
        appLog.info('InstalledApps: 清理缓存成功', data: {
          'package': app.packageName,
        });
        _showMessage('已清理 ${app.name} 的缓存');
        await _refreshShizukuState();
        return;
      }
      // Shizuku 清理失败，回退系统详情页
      appLog.error('InstalledApps: 清理缓存失败，回退系统应用详情', data: {
        'package': app.packageName,
      });
    } else {
      appLog.info('InstalledApps: Shizuku 不可用，打开系统应用详情', data: {
        'package': app.packageName,
      });
    }
    _showMessage('已打开 ${app.name} 的应用详情，请在系统中手动清除缓存');
    await manager.openAppDetailsInSystem(app.packageName);
    await _refreshShizukuState();
  }

  /// 强制停止应用
  /// 有 Shizuku 时静默停止，否则/失败时跳系统应用详情页（系统详情页含"强制停止"按钮）
  Future<void> _forceStop(installed.AppInfo app) async {
    final manager = _installManager;
    if (manager == null) {
      _showMessage('安装模块未启用');
      return;
    }
    await _refreshShizukuState();
    if (manager.isShizukuAvailable) {
      final ok = await manager.forceStopApp(app.packageName);
      if (ok) {
        appLog.info('InstalledApps: 强制停止成功', data: {
          'package': app.packageName,
        });
        _showMessage('已强制停止 ${app.name}');
      } else {
        // Shizuku 停止失败，回退系统应用详情页，用户手动点"强制停止"
        appLog.error('InstalledApps: 强制停止失败，回退系统应用详情', data: {
          'package': app.packageName,
        });
        _showMessage('强制停止失败，已打开应用详情，请在系统中手动停止');
        await manager.openAppDetailsInSystem(app.packageName);
      }
    } else {
      appLog.info('InstalledApps: Shizuku 不可用，打开系统应用详情', data: {
        'package': app.packageName,
      });
      _showMessage('已打开 ${app.name} 的应用详情，请在系统中手动停止');
      await manager.openAppDetailsInSystem(app.packageName);
    }
    await _refreshShizukuState();
  }

  /// 分析应用内嵌的第三方 SDK（原生 .so / DEX 类名 / Manifest 组件）
  /// 跳转独立分析页（LibChecker 式分组展示），替代原对话框方案
  Future<void> _analyzeSdk(installed.AppInfo app) async {
    // 优先取全部 APK 源路径（base + split，split 分发时 .so 在 split 包里），
    // 失败回退单一 sourceDir。
    final sourceDirs =
        await ApkSourceService.instance.getSourceDirs(app.packageName);
    String? sourceDir;
    if (sourceDirs.isNotEmpty) {
      sourceDir = sourceDirs.first;
    } else {
      sourceDir = await ApkSourceService.instance.getSourceDir(app.packageName);
    }
    if (sourceDir == null || !mounted) {
      _showMessage('无法获取 ${app.name} 的 APK 路径');
      return;
    }
    final sdkSourceDir = sourceDir;
    appLog.info('InstalledApps: 应用分析开始', data: {
      'package': app.packageName,
      'sourceDirs': sourceDirs,
    });
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SdkAnalysisPage(
          app: app,
          sourceDir: sdkSourceDir,
          sourceDirs: sourceDirs.isNotEmpty ? sourceDirs : null,
        ),
      ),
    );
  }

  Future<bool?> _confirmDialog(
    String title,
    String content, {
    String confirmText = '确定',
    bool isDestructive = false,
  }) {
    return AppDialogs.showDialog(
      title: title,
      content: content,
      confirmText: confirmText,
      cancelText: '取消',
      isDangerous: isDestructive,
    );
  }

  void _showMessage(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('已安装应用'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(TablerIcons.refresh),
            onPressed: _moduleOnline ? _loadApps : null,
          ),
        ],
      ),
      // install 模块下线 → 整页未启用占位（不渲染功能内容）
      body: _moduleOnline ? _buildBody(context) : _buildModuleOffline(context),
    );
  }

  /// install 模块下线占位
  Widget _buildModuleOffline(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              TablerIcons.brand_android,
              size: AppTypography.iconXXXL,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '安装模块未启用',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '请在「模块管理」中启用安装模块',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    return Column(
        children: [
          // Shizuku 状态提示
          if (!_shizukuAvailable)
            Container(
              width: double.infinity,
              margin: AppSpacing.onlyHorizontalMD,
              child: Card(
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: ListTile(
                  dense: true,
                  leading: const Icon(TablerIcons.shield, size: AppTypography.iconMD),
                  title: const Text('Shizuku 未授权'),
                  subtitle: const Text('卸载/清理功能需要 Shizuku 授权'),
                  trailing: TextButton(
                    onPressed: _ensureShizuku,
                    child: const Text('去授权'),
                  ),
                ),
              ),
            )
          else
            Container(
              width: double.infinity,
              margin: AppSpacing.onlyHorizontalMD,
              child: Card(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: ListTile(
                  dense: true,
                  leading: Icon(
                    TablerIcons.shield_filled,
                    size: AppTypography.iconMD,
                    color: Theme.of(context).statusColors.success,
                  ),
                  title: const Text('Shizuku 已授权'),
                  subtitle: const Text('可卸载应用、清理数据/缓存'),
                ),
              ),
            ),
          const SizedBox(height: AppSpacing.sm),

          // 搜索框
          Padding(
            padding: AppSpacing.onlyHorizontalMD,
            child: TextField(
              onChanged: (v) => setState(() => _searchKeyword = v),
              decoration: InputDecoration(
                hintText: '搜索已安装应用...',
                prefixIcon: const Icon(TablerIcons.search, size: 20),
                isDense: true,
                filled: true,
                fillColor: Theme.of(context).colorScheme.inputFill,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  borderSide: BorderSide.none,
                ),
                contentPadding: AppSpacing.onlyHorizontalMD,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),

          // 应用列表
          Expanded(
            child: _loading
                ? const Center(child: AppLoading(size: AppLoadingSize.medium))
                : _filteredApps.isEmpty
                    ? const Center(child: Text('未找到已安装应用'))
                    : ListView.builder(
                        padding: AppSpacing.onlyHorizontalMD,
                        itemCount: _filteredApps.length,
                        itemBuilder: (context, index) {
                          final app = _filteredApps[index];
                          return _buildAppTile(context, app);
                        },
                      ),
          ),
        ],
      );
  }

  Widget _buildAppTile(BuildContext context, installed.AppInfo app) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColors = theme.statusColors;
    // 外层 PressableScale 仅做按压反馈（保留 PopupMenuButton 等原交互）
    return PressableScale(
      child: Card(
      margin: EdgeInsets.only(bottom: AppSpacing.sm),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: AppBorders.sideOf(
          context,
          color: scheme.outlineVariant,
        ),
      ),
      child: ListTile(
        // 点击条目 → 进入应用分析页（与菜单「应用分析」同一入口）
        onTap: () => _analyzeSdk(app),
        leading: app.icon != null && app.icon!.isNotEmpty
            ? ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: Image.memory(app.icon!, width: 40, height: 40),
              )
            : CircleAvatar(
                radius: 20,
                child: Icon(TablerIcons.brand_android, size: AppTypography.iconMD),
              ),
        title: Text(
          app.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontWeight: AppTypography.weightMedium,
              ),
        ),
        subtitle: Text(
          '${app.packageName}\n版本: ${app.versionName}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
        ),
        isThreeLine: true,
        trailing: PopupMenuButton<String>(
          icon: const Icon(TablerIcons.dots_vertical, size: AppTypography.iconSM),
          onSelected: (value) {
            switch (value) {
              case 'uninstall':
                _uninstallApp(app);
                break;
              case 'clear_data':
                _clearData(app);
                break;
              case 'clear_cache':
                _clearCache(app);
                break;
              case 'force_stop':
                _forceStop(app);
                break;
              case 'sdk_analysis':
                _analyzeSdk(app);
                break;
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem(
              value: 'uninstall',
              child: Row(
                children: [
                  Icon(TablerIcons.trash, color: scheme.error, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  const Text('卸载应用'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'clear_data',
              child: Row(
                children: [
                  Icon(TablerIcons.reload, color: statusColors.warning, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  const Text('清理数据'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'clear_cache',
              child: Row(
                children: [
                  Icon(TablerIcons.clear_all, color: statusColors.info, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  const Text('清理缓存'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'force_stop',
              child: Row(
                children: [
                  Icon(TablerIcons.player_stop, color: scheme.secondary, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  const Text('强制停止'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'sdk_analysis',
              child: Row(
                children: [
                  Icon(TablerIcons.cpu, color: scheme.tertiary, size: 18),
                  const SizedBox(width: AppSpacing.sm),
                  const Text('应用分析'),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
