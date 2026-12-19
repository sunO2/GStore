
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';

import 'package:gstore/core/core.dart';

import 'logic.dart';
import 'state.dart';

class BackupPage extends StatefulWidget {
  const BackupPage({super.key});

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  // 页面私有逻辑实例（独立于 mine 页的备份卡实例，选项互不共享）
  late final BackupLogic _logic;

  /// WebDAV 模块是否在线（订阅模块上下线事件，驱动卡片显隐）
  bool _webdavModuleOnline = false;
  StreamSubscription<ModuleEvent>? _webdavSub;

  /// backup 模块是否在线（订阅模块上下线事件；下线时整页显示未启用占位）
  bool _backupModuleOnline = false;
  StreamSubscription<ModuleEvent>? _backupSub;

  @override
  void initState() {
    super.initState();
    _logic = BackupLogic();
    _webdavModuleOnline = ModuleManager.instance.isInitialized('webdav');
    _webdavSub = ModuleManager.instance.watchModule('webdav').listen((event) {
      if (!mounted) return;
      setState(() {
        _webdavModuleOnline = event.lifecycle == ModuleLifecycle.registered;
      });
    });

    _backupModuleOnline = ModuleManager.instance.isModuleEnabled('backup');
    _backupSub = ModuleManager.instance.watchModule('backup').listen((_) {
      if (!mounted) return;
      final online = ModuleManager.instance.isModuleEnabled('backup');
      setState(() {
        _backupModuleOnline = online;
      });
      // 重新上线后补一次统计加载（离线期间创建的 BackupLogic 跳过了初始化）
      if (online) _logic.loadStatistics();
    });
  }

  @override
  void dispose() {
    _webdavSub?.cancel();
    _backupSub?.cancel();
    _logic.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final logic = _logic;

    return Scaffold(
      appBar: AppBar(
        title: const Text('数据备份'),
      ),
      // backup 模块下线 → 整页未启用占位（不渲染功能内容）
      body: _backupModuleOnline
          ? ListenableBuilder(
              listenable: logic,
              builder: (context, _) => _buildBody(context, logic),
            )
          : _buildBackupModuleOffline(context),
    );
  }

  /// backup 模块下线占位
  Widget _buildBackupModuleOffline(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              TablerIcons.cloud_off,
              size: AppTypography.iconXXXL,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '备份模块未启用',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '请在「模块管理」中启用备份模块',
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

  Widget _buildBody(
    BuildContext context,
    BackupLogic logic,
  ) {
    final state = logic.state;
    // 显示错误信息（如果有）
    if (state.errorMessage.isNotEmpty) {
      return Center(
        child: Padding(
          padding: AppSpacing.allXL,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                TablerIcons.alert_circle,
                size: AppTypography.iconXXXL,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                '加载失败',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                state.errorMessage,
                style: Theme.of(context).textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: AppSpacing.xl),
              ElevatedButton(
                onPressed: logic.loadStatistics,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: AppSpacing.allLG,
      children: [
        // 统计信息卡片
        _buildStatisticsCard(context, logic),

        const SizedBox(height: AppSpacing.lg),

        // 备份恢复配置区域
        _buildBackupRestoreConfigCard(context, logic),

        const SizedBox(height: AppSpacing.lg),

        // 本地备份
        _buildLocalBackupCard(context, logic),

        // WebDAV 云端备份（模块下线时隐藏，含配置入口）
        if (_webdavModuleOnline) ...[
          const SizedBox(height: AppSpacing.lg),
          _buildWebDavBackupCard(context, logic),
        ],
      ],
    );
  }

  /// 统计信息卡片
  Widget _buildStatisticsCard(
    BuildContext context,
    BackupLogic logic,
  ) {
    final state = logic.state;
    return ListenableBuilder(
      listenable: logic,
      builder: (context, _) {
        final stats = state.statistics;

        if (stats == null) {
          return const Center(
            child: AppLoading(size: AppLoadingSize.medium),
          );
        }

        return AppCard(
          padding: AppSpacing.allLG,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    TablerIcons.chart_bar,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '数据统计',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              _buildStatItem(
                context,
                '总应用数',
                '${stats.totalApps}',
                TablerIcons.apps_filled,
              ),
              _buildStatItem(
                context,
                '已启用',
                '${stats.enabledApps}',
                TablerIcons.circle_check_filled,
              ),
              _buildStatItem(
                context,
                '已禁用',
                '${stats.disabledApps}',
                TablerIcons.ban,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatItem(
    BuildContext context,
    String label,
    String value,
    IconData icon,
  ) {
    return Padding(
      padding: AppSpacing.onlyVerticalSM,
      child: Row(
        children: [
          Icon(icon, size: AppTypography.iconSM),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
          Text(
            value,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
          ),
        ],
      ),
    );
  }

  /// 备份恢复配置卡片
  Widget _buildBackupRestoreConfigCard(
    BuildContext context,
    BackupLogic logic,
  ) {
    return ListenableBuilder(
      listenable: logic,
      builder: (context, _) {
        final state = logic.state;
        final restoreMode = state.restoreMode;

      return AppCard(
        padding: AppSpacing.allLG,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  TablerIcons.settings_cog,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '备份与恢复配置',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),

            // 导出时是否包含应用配置
            SwitchListTile(
              title: const Text('导出时包含应用配置'),
              subtitle: const Text('导出备份时同时导出主题、WebDAV 等应用设置'),
              value: state.includeAppConfig,
              onChanged: (value) => logic.toggleIncludeAppConfig(value),
            ),

            // 导出时是否包含敏感凭据（默认关闭；显式开启需二次确认风险）
            SwitchListTile(
              title: const Text('包含敏感凭据'),
              subtitle: const Text(
                '默认关闭。开启后备份将以明文包含 WebDAV 密码、Agent API Key '
                '及脚本渠道敏感环境变量，请妥善保管备份文件。',
              ),
              secondary: Icon(
                TablerIcons.alert_triangle,
                color: state.includeSecrets
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              value: state.includeSecrets,
              onChanged: (value) => logic.toggleIncludeSecrets(value),
            ),
            if (state.includeSecrets)
              Padding(
                padding: AppSpacing.onlyBottomMD,
                child: Container(
                  padding: AppSpacing.allMD,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.errorContainer,
                    borderRadius: AppRadius.allSM,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        TablerIcons.alert_triangle,
                        size: AppTypography.iconMD,
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '安全警告：备份文件将明文包含敏感凭据。任何获得该文件的人'
                          '都可能读取你的 WebDAV 密码、Agent API Key 与脚本环境变量，'
                          '请仅在可信设备上保存和传输。',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onErrorContainer,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // 导出时是否包含浏览器用户脚本（默认包含）
            SwitchListTile(
              title: const Text('导出时包含用户脚本'),
              subtitle: const Text(
                '浏览器用户脚本会一起备份；脚本较大时导出前会再次确认',
              ),
              value: state.includeUserScripts,
              onChanged: (value) => logic.toggleIncludeUserScripts(value),
            ),

            const Divider(height: 1),

            // 导出内容选项（展开区域）
            ExpansionTile(
              title: const Text('导出内容选项'),
              subtitle: const Text('选择备份中包含哪些应用数据字段'),
              leading: const Icon(TablerIcons.adjustments, size: AppTypography.iconMD),
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              children: [
                SwitchListTile(
                  dense: true,
                  title: const Text('包含图标 URL'),
                  value: state.includeIconUrls,
                  onChanged: (value) => logic.toggleIncludeIconUrls(value),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('包含描述'),
                  value: state.includeDescription,
                  onChanged: (value) => logic.toggleIncludeDescription(value),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('包含分类'),
                  value: state.includeCategory,
                  onChanged: (value) => logic.toggleIncludeCategory(value),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('包含扩展字段 (extra)'),
                  value: state.includeExtra,
                  onChanged: (value) => logic.toggleIncludeExtra(value),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('仅导出已启用的应用'),
                  value: state.enabledOnly,
                  onChanged: (value) => logic.toggleEnabledOnly(value),
                ),
              ],
            ),

            const Divider(height: 1),

            // 导入时是否恢复应用配置
            SwitchListTile(
              title: const Text('导入时恢复应用配置'),
              subtitle: const Text('导入备份时同时恢复主题、WebDAV 等应用设置'),
              value: state.restoreAppConfig,
              onChanged: (value) => logic.toggleRestoreAppConfig(value),
            ),

            const Divider(height: 1),

            // 恢复方式选择
            Padding(
              padding: AppSpacing.onlyTopMD,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '恢复方式',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppSegmentedButton<RestoreMode>(
                    value: restoreMode,
                    segments: const [
                      AppSegment(
                        value: RestoreMode.replace,
                        label: '覆盖',
                        icon: TablerIcons.refresh,
                      ),
                      AppSegment(
                        value: RestoreMode.merge,
                        label: '合并',
                        icon: TablerIcons.git_merge,
                      ),
                      AppSegment(
                        value: RestoreMode.update,
                        label: '更新',
                        icon: TablerIcons.refresh_dot,
                      ),
                    ],
                    onChanged: (RestoreMode newMode) {
                      logic.setRestoreMode(newMode);
                    },
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    _getRestoreModeDescription(restoreMode),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      },
    );
  }

  String _getRestoreModeDescription(RestoreMode mode) {
    switch (mode) {
      case RestoreMode.replace:
        return '覆盖模式：清空所有已添加的应用，然后导入备份中的应用';
      case RestoreMode.merge:
        return '合并模式：只添加不存在的应用，不更新已存在的应用';
      case RestoreMode.update:
        return '更新模式：更新已存在的应用，并添加不存在的应用';
    }
  }

  /// 本地备份卡片
  Widget _buildLocalBackupCard(
    BuildContext context,
    BackupLogic logic,
  ) {
    return ListenableBuilder(
      listenable: logic,
      builder: (context, _) {
        final state = logic.state;
        final isExporting = state.isExporting;
        final isImporting = state.isImporting;

        return AppCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              // 标题栏
              ListTile(
                leading: Icon(
                  TablerIcons.device_mobile,
                  color: Theme.of(context).colorScheme.primary,
                ),
                title: Text(
                  '本地备份',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const Divider(height: 1),

              // 导出到本地
              ListTile(
                leading: const Icon(TablerIcons.device_floppy),
                title: const Text('导出到本地'),
                subtitle: const Text('将备份数据保存到本地文件'),
                trailing: isExporting
                    ? const AppLoading(size: AppLoadingSize.small)
                    : const Icon(TablerIcons.chevron_right),
                onTap: isExporting ? null : () => logic.exportCompressed(context),
              ),
              const Divider(height: 1),

              // 从本地文件恢复
              ListTile(
                leading: const Icon(TablerIcons.folder_open),
                title: const Text('从本地文件恢复'),
                subtitle: const Text('选择本地备份文件进行恢复'),
                trailing: isImporting
                    ? const AppLoading(size: AppLoadingSize.small)
                    : const Icon(TablerIcons.chevron_right),
                onTap: isImporting ? null : () => logic.selectAndImportFile(context),
              ),
            ],
          ),
        );
      },
    );
  }

  /// WebDAV 云端备份卡片
  Widget _buildWebDavBackupCard(
    BuildContext context,
    BackupLogic logic,
  ) {
    return ListenableBuilder(
      listenable: logic,
      builder: (context, _) {
        final state = logic.state;
        final hasConfig = state.hasWebDavConfig;
        final isExporting = state.isUploadingWebDav;
        final isImporting = state.isImporting;
        final status = state.webDavStatus;

        // 根据配置状态决定卡片是否可用
        final isEnabled = hasConfig;

        return Opacity(
          opacity: isEnabled ? 1.0 : 0.5,
          child: AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                // 标题栏
                ListTile(
                  leading: Icon(
                    TablerIcons.cloud,
                    color: isEnabled
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.outlineVariant,
                  ),
                  title: Text(
                    'WebDAV 云端备份',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: isEnabled
                              ? null
                              : Theme.of(context).colorScheme.outlineVariant,
                        ),
                  ),
                  trailing: _buildStatusIndicator(context, status),
                  onTap: () async {
                    final result = await context.push<bool>(AppRoute.webdavConfig);
                    if (result == true) {
                      await logic.checkWebDavConfig();
                    }
                  },
                ),
                const Divider(height: 1),

                // 备份到网盘
                ListTile(
                  leading: const Icon(TablerIcons.cloud_upload),
                  title: const Text('备份到网盘'),
                  subtitle: Text(
                    hasConfig
                        ? '将备份数据上传到 WebDAV 云端'
                        : '请先配置 WebDAV 信息',
                  ),
                  trailing: isExporting
                      ? const AppLoading(size: AppLoadingSize.small)
                      : const Icon(TablerIcons.chevron_right),
                  onTap: isEnabled && !isExporting
                      ? () => logic.uploadToWebDav(context, compressed: true)
                      : null,
                ),
                const Divider(height: 1),

                // 从网盘恢复备份
                ListTile(
                  leading: const Icon(TablerIcons.cloud_download),
                  title: const Text('从网盘恢复备份'),
                  subtitle: Text(
                    hasConfig
                        ? '从 WebDAV 云端下载备份并恢复'
                        : '请先配置 WebDAV 信息',
                  ),
                  trailing: isImporting
                      ? const AppLoading(size: AppLoadingSize.small)
                      : const Icon(TablerIcons.chevron_right),
                  onTap: isEnabled && !isImporting
                      ? () => logic.downloadFromWebDav(context)
                      : null,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 构建状态指示器
  Widget _buildStatusIndicator(
    BuildContext context,
    WebDavConnectionStatus status,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColors = theme.statusColors;
    Color color;
    double size;

    switch (status) {
      case WebDavConnectionStatus.notConfigured:
        color = scheme.outline;
        size = 8;
        break;
      case WebDavConnectionStatus.connected:
        color = statusColors.success;
        size = 8;
        break;
      case WebDavConnectionStatus.failed:
        color = scheme.error;
        size = 8;
        break;
      case WebDavConnectionStatus.testing:
        color = statusColors.info;
        size = 12;
        break;
    }

    if (status == WebDavConnectionStatus.testing) {
      return AppLoading(
        size: AppLoadingSize.small,
        color: statusColors.info,
      );
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}
