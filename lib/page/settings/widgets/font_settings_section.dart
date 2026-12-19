// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_font_manager.dart';
import 'package:gstore/core/theme/app_theme_config.dart';

/// 主题设置页「字体」选项卡片。
///
/// 以紧凑列表展示系统默认字体 + [AppFontCatalog.options] 中的在线开源西文字体，
/// 支持按需下载（带进度/失败重试）、应用已下载字体以及删除本地已下载字体。
/// 状态监听 [AppFontManager]；当前选中项由传入的 [config] 决定。
class FontSettingsSection extends StatefulWidget {
  const FontSettingsSection({
    super.key,
    required this.config,
    required this.onSelectFont,
  });

  /// 当前主题配置（读取 `fontId` 判断选中项）。
  final AppThemeConfig config;

  /// 应用字体（持久化 + 切换全局字体），通常绑定 `ThemeNotifier.setFontId`。
  final Future<void> Function(String fontId) onSelectFont;

  @override
  State<FontSettingsSection> createState() => _FontSettingsSectionState();
}

class _FontSettingsSectionState extends State<FontSettingsSection> {
  /// 本地在途下载集合：补足 manager 通知前的即时禁用态，避免重复触发。
  final Set<String> _downloadingIds = <String>{};

  /// 本地在途删除集合，避免重复确认/删除。
  final Set<String> _deletingIds = <String>{};

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppFontManager.instance,
      builder: (context, _) {
        final manager = AppFontManager.instance;
        final currentFontId = AppFontCatalog.byId(widget.config.fontId).id;
        return Card(
          // 页面 ListView 统一 padding，卡片自身 margin 归零。
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < AppFontCatalog.options.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _buildFontOption(
                  context,
                  manager,
                  AppFontCatalog.options[i],
                  isSelected: AppFontCatalog.options[i].id == currentFontId,
                ),
              ],
              const Divider(height: 1),
              ListTile(
                key: const ValueKey<String>('theme_font_license_info'),
                leading: Icon(
                  TablerIcons.info_circle,
                  size: AppTypography.iconMD,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                title: const Text('字体许可与来源'),
                trailing: Icon(
                  TablerIcons.chevron_right,
                  size: AppTypography.iconMD,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                onTap: () => _showLicenseInfo(context),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFontOption(
    BuildContext context,
    AppFontManager manager,
    AppFontOption option, {
    required bool isSelected,
  }) {
    final theme = Theme.of(context);
    final isSystem = option.id == AppFontCatalog.systemFontId;
    final installed = isSystem || manager.isInstalled(option.id);
    final downloading =
        !installed &&
        (_downloadingIds.contains(option.id) ||
            manager.isDownloading(option.id));
    final progress = manager.downloadProgress(option.id);
    final error = manager.downloadError(option.id);
    final deleting = _deletingIds.contains(option.id);
    final previewFamily = installed ? option.family : null;

    VoidCallback? onTap;
    if (!downloading) {
      if (installed) {
        onTap = isSelected ? null : () => _applyFont(option);
      } else if (option.downloadable) {
        onTap = () => _downloadFont(option);
      }
    }

    final foreground = AppSelectionStyle.foregroundColor(
      context,
      selected: isSelected,
      fallback: theme.colorScheme.onSurface,
    );

    return AppSelectionStyle.wrapRow(
      context: context,
      selected: isSelected,
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          key: ValueKey<String>('theme_font_item_${option.id}'),
          selected: isSelected,
          title: Text(
            option.displayName,
            style: theme.textTheme.titleMedium?.copyWith(
              fontFamily: previewFamily,
              fontWeight: AppTypography.weightSemiBold,
              color: foreground,
            ),
          ),
          subtitle: _buildSubtitle(
            context,
            option,
            isSelected: isSelected,
            downloading: downloading,
            progress: progress,
            error: error,
          ),
          trailing: _buildTrailing(
            context,
            option,
            isSelected: isSelected,
            installed: installed,
            downloading: downloading,
            hasError: error != null && error.isNotEmpty,
            deleting: deleting,
          ),
          onTap: onTap,
        ),
      ),
    );
  }

  Widget _buildSubtitle(
    BuildContext context,
    AppFontOption option, {
    required bool isSelected,
    required bool downloading,
    required double? progress,
    required String? error,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final metaColor = isSelected ? scheme.primary : scheme.onSurfaceVariant;
    final isSystem = option.id == AppFontCatalog.systemFontId;
    final meta = isSystem
        ? '使用设备系统字体，无需下载'
        : '${option.licenseName} · ${_formatFontSize(option.sizeBytes)}';
    final normalized = progress?.clamp(0.0, 1.0).toDouble();
    final percent = normalized == null ? null : (normalized * 100).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          meta,
          style: theme.textTheme.bodySmall?.copyWith(
            color: metaColor,
            fontWeight: isSelected
                ? AppTypography.weightSemiBold
                : AppTypography.weightRegular,
          ),
        ),
        if (downloading) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: AppRadius.allXS,
                  child: LinearProgressIndicator(
                    key: ValueKey<String>('theme_font_progress_${option.id}'),
                    value: normalized,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                percent == null ? '下载中…' : '下载中 $percent%',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
        if (!downloading && error != null && error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              '下载失败：$error',
              key: ValueKey<String>('theme_font_error_${option.id}'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
      ],
    );
  }

  Widget? _buildTrailing(
    BuildContext context,
    AppFontOption option, {
    required bool isSelected,
    required bool installed,
    required bool downloading,
    required bool hasError,
    required bool deleting,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isSystem = option.id == AppFontCatalog.systemFontId;

    if (downloading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.sm),
        child: AppLoading(size: AppLoadingSize.small),
      );
    }

    if (!installed) {
      return IconButton(
        key: ValueKey<String>('theme_font_download_${option.id}'),
        tooltip: hasError ? '重试' : '下载',
        onPressed: option.downloadable ? () => _downloadFont(option) : null,
        icon: Icon(
          hasError ? TablerIcons.refresh : TablerIcons.download,
          size: AppTypography.iconMD,
        ),
      );
    }

    if (isSystem) {
      if (isSelected) return null;
      return TextButton(
        key: ValueKey<String>('theme_font_use_${option.id}'),
        onPressed: () => _applyFont(option),
        child: const Text('使用'),
      );
    }

    final deleteButton = IconButton(
      key: ValueKey<String>('theme_font_delete_${option.id}'),
      tooltip: '删除字体',
      onPressed: deleting ? null : () => _confirmDelete(option),
      icon: Icon(
        TablerIcons.trash,
        size: AppTypography.iconMD,
        color: isSelected ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isSelected)
          TextButton(
            key: ValueKey<String>('theme_font_use_${option.id}'),
            onPressed: () => _applyFont(option),
            child: const Text('使用'),
          ),
        deleteButton,
      ],
    );
  }

  Future<void> _applyFont(AppFontOption option) async {
    try {
      await widget.onSelectFont(option.id);
      if (!mounted) return;
      AppDialogs.showSuccess('已切换为 ${option.displayName}', context: context);
    } catch (error) {
      if (!mounted) return;
      AppDialogs.showError('切换字体失败：${_friendlyError(error)}', context: context);
    }
  }

  Future<void> _downloadFont(AppFontOption option) async {
    final manager = AppFontManager.instance;
    if (_downloadingIds.contains(option.id) ||
        manager.isDownloading(option.id)) {
      return;
    }
    setState(() => _downloadingIds.add(option.id));

    var success = false;
    String? failureMessage;
    try {
      success = await manager.downloadFont(option.id);
    } catch (error) {
      failureMessage = _friendlyError(error);
    }

    if (!mounted) return;

    if (success) {
      // 下载成功后 manager 应已标记 installed；移除本地加载态再应用字体，
      // 避免应用期间条目停留在「下载中」。
      setState(() => _downloadingIds.remove(option.id));
      try {
        await widget.onSelectFont(option.id);
      } catch (error) {
        if (!mounted) return;
        AppDialogs.showError(
          '字体已下载，但应用失败：${_friendlyError(error)}',
          context: context,
        );
        return;
      }
      if (!mounted) return;
      AppDialogs.showSuccess('已下载并应用 ${option.displayName}', context: context);
      return;
    }

    setState(() => _downloadingIds.remove(option.id));
    final reason =
        failureMessage ?? manager.downloadError(option.id) ?? '请检查网络后重试';
    AppDialogs.showError('字体下载失败：$reason', context: context);
  }

  Future<void> _confirmDelete(AppFontOption option) async {
    if (option.id == AppFontCatalog.systemFontId ||
        _deletingIds.contains(option.id)) {
      return;
    }
    final isCurrent = AppFontCatalog.byId(widget.config.fontId).id == option.id;
    final confirmed = await AppDialogs.showConfirmSheet(
      context: context,
      title: '删除已下载字体？',
      message: isCurrent
          ? '「${option.displayName}」正在使用中，删除后将切回系统默认字体。'
          : '删除后需重新下载才能使用「${option.displayName}」。',
      confirmText: '删除',
      isDangerous: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deletingIds.add(option.id));
    try {
      final manager = AppFontManager.instance;
      await manager.deleteFont(option.id);
      final deleteError = manager.downloadError(option.id);
      if (deleteError != null && deleteError.isNotEmpty) {
        if (!mounted) return;
        setState(() => _deletingIds.remove(option.id));
        AppDialogs.showError('删除字体失败：$deleteError', context: context);
        return;
      }
      if (isCurrent) {
        await widget.onSelectFont(AppFontCatalog.systemFontId);
      }
      if (!mounted) return;
      setState(() => _deletingIds.remove(option.id));
      AppDialogs.showSuccess('已删除 ${option.displayName}', context: context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _deletingIds.remove(option.id));
      AppDialogs.showError('删除字体失败：${_friendlyError(error)}', context: context);
    }
  }

  Future<void> _showLicenseInfo(BuildContext context) async {
    final onlineFonts = AppFontCatalog.options
        .where((option) => option.downloadable)
        .toList(growable: false);
    final theme = Theme.of(context);
    await AppDialogs.showAlertSheet(
      context: context,
      title: '字体许可与来源',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '以下在线字体来自公开开源字体仓库，许可证按字体标注（Ubuntu Font Licence 1.0 / SIL OFL 1.1）；'
            '下载自动使用配置的 GitHub 代理前缀，字体按需下载到应用私有目录，不会增加安装包体积；中文由系统字体回退显示。',
            style: theme.textTheme.bodySmall,
          ),
          for (final option in onlineFonts) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              option.displayName,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text('许可证：${option.licenseName}', style: theme.textTheme.bodySmall),
            if (option.licenseUrl != null && option.licenseUrl!.isNotEmpty)
              Text(
                option.licenseUrl!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _formatFontSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '无需下载';
    const kb = 1024;
    const mb = 1024 * kb;
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  String _friendlyError(Object error) {
    final text = error.toString();
    return text.replaceFirst(RegExp(r'^Exception:\s*'), '');
  }
}
