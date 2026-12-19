import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/download/download_file_opener.dart';
import 'package:gstore/core/download/download_link_utils.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:gstore/page/download/widgets/download_app_icon.dart';
import 'package:gstore/page/download/widgets/download_file_type_icon.dart';

/// 打开「下载详情」弹层（FluxDown 风格：进度环 + 统计网格 + 分段条 + 存储信息）。
///
/// 数据全部来自现有 [DownloadTask]，并订阅 [downloadManagerProvider] 实时刷新。
Future<void> showDownloadDetailSheet(
  BuildContext context,
  DownloadTask initial,
) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (_) => _DownloadDetailSheet(initial: initial),
  );
}

class _DownloadDetailSheet extends ConsumerStatefulWidget {
  const _DownloadDetailSheet({required this.initial});

  /// 打开弹层时的任务快照；实时值从 provider 中按 id / fileName 重新取。
  final DownloadTask initial;

  @override
  ConsumerState<_DownloadDetailSheet> createState() =>
      _DownloadDetailSheetState();
}

class _DownloadDetailSheetState extends ConsumerState<_DownloadDetailSheet> {
  bool _busy = false;
  bool _copyRetrying = false;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(downloadManagerProvider);
    final task = _findTask(state.latestGroups, widget.initial);
    final scheme = Theme.of(context).colorScheme;

    if (task == null) {
      return AppSheetScaffold(
        title: '下载详情',
        icon: const Icon(TablerIcons.file_download),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
        content: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                TablerIcons.trash,
                size: AppTypography.iconXXXL,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                '下载任务已删除',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: AppTypography.weightSemiBold,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '该下载记录已不存在，无法继续查看或操作。',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    final notifier = ref.read(downloadManagerProvider.notifier);
    final missing = isCompletedFileMissing(task, state.missingFileIds);
    final info = state.cachedAppInfo(task.appId);
    final channel = inferChannelLabel(task.url);
    final statusLabel = downloadStatusLabel(task, missing: missing);
    final statusColor = missing
        ? scheme.error
        : _statusColorFor(task.status, scheme);
    final statusIcon = missing
        ? TablerIcons.trash
        : _statusIconFor(task.status);
    final stats = _buildStats(task, channel);
    final banner = _buildBanner(context, task, missing);

    return AppSheetScaffold(
      title: '下载详情',
      icon: const Icon(TablerIcons.file_download),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(
            context,
            task,
            info: info,
            statusLabel: statusLabel,
            statusColor: statusColor,
            statusIcon: statusIcon,
            missing: missing,
          ),
          const SizedBox(height: AppSpacing.lg),
          _ProgressSection(
            task: task,
            statusLabel: statusLabel,
            color: statusColor,
            missing: missing,
            segments: task.segments ?? const <SegmentInfo>[],
          ),
          if (banner != null) ...[
            const SizedBox(height: AppSpacing.lg),
            banner,
          ],
          const SizedBox(height: AppSpacing.lg),
          _buildActions(context, notifier, task, missing),
          _buildCopySection(context, task),
          const SizedBox(height: AppSpacing.xl),
          _sectionTitle(context, '基本信息'),
          _StatsGrid(items: stats),
          const SizedBox(height: AppSpacing.xl),
          _sectionTitle(context, '存储与来源'),
          _PathRow(label: '保存路径', value: task.filePath, copyTooltip: '复制保存路径'),
          _PathRow(label: '下载链接', value: task.url, copyTooltip: '复制链接'),
          if (task.headers.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xl),
            _RequestHeadersSection(headers: task.headers),
          ],
        ],
      ),
    );
  }

  /// 任务身份：优先 id；id 缺失时用 appId + version + fileName 兜底。
  static bool _sameTask(DownloadTask a, DownloadTask b) {
    if (a.id != null && b.id != null) return a.id == b.id;
    return a.appId == b.appId &&
        a.version == b.version &&
        a.fileName == b.fileName;
  }

  static DownloadTask? _findTask(
    List<List<DownloadTask>> groups,
    DownloadTask initial,
  ) {
    for (final group in groups) {
      for (final item in group) {
        if (_sameTask(item, initial)) return item;
      }
    }
    return null;
  }

  Widget _buildHeader(
    BuildContext context,
    DownloadTask task, {
    required AppInfo? info,
    required String statusLabel,
    required Color statusColor,
    required IconData statusIcon,
    required bool missing,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final displayName = _displayName(task);
    final version = task.version.trim();
    final sizeText = task.total > 0 ? formatBytes(task.total) : '大小未知';
    final subtitle = [if (version.isNotEmpty) version, sizeText].join(' · ');
    final isGenericFile =
        task.kind.trim() == 'file' || task.appId.trim().isEmpty;
    const iconSize = AppSpacing.massive + AppSpacing.sm;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isGenericFile)
              DownloadFileTypeIcon(
                fileName: task.fileName,
                filePath: task.filePath,
                size: iconSize,
                completed: task.status == DownloadStatusEnum.completed,
              )
            else
              DownloadAppIcon(
                appId: task.appId,
                appName: displayName,
                iconUrl: info?.icon,
                size: iconSize,
              ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: AppTypography.weightSemiBold,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _StatusPill(
              label: statusLabel,
              color: statusColor,
              icon: statusIcon,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              TablerIcons.file,
              size: AppTypography.iconSM,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                task.fileName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (missing) ...[
              const SizedBox(width: AppSpacing.sm),
              Icon(
                TablerIcons.alert_triangle,
                size: AppTypography.iconSM,
                color: scheme.error,
              ),
            ],
          ],
        ),
      ],
    );
  }

  static String _displayName(DownloadTask task) {
    final name = task.appName.trim();
    if (name.isNotEmpty) return name;
    final fileName = task.fileName.trim();
    if (fileName.isNotEmpty) return fileName;
    return '未知应用';
  }

  static List<(String, String)> _buildStats(
    DownloadTask task,
    String? channel,
  ) {
    final items = <(String, String)>[];
    void add(String label, String value) => items.add((label, value));

    final hasTotal = task.total > 0;
    final sizeText = hasTotal ? formatBytes(task.total) : '大小未知';
    final appId = task.appId.trim();
    final source = channel?.trim();
    final queueReason = task.queueReason?.trim();
    final failKind = task.failKind?.trim();
    final expectedSha = task.expectedSha256?.trim();
    final actualSha = task.actualSha256?.trim();

    switch (task.status) {
      case DownloadStatusEnum.downloading:
      case DownloadStatusEnum.connecting:
        add('文件大小', sizeText);
        add('已下载', formatBytes(task.received));
        if (task.speedBps > 0) {
          add('下载速度', formatSpeed(task.speedBps));
        }
        if ((task.etaSec ?? 0) > 0) {
          add('剩余时间', formatEta(task.etaSec!));
        }
        if (source != null && source.isNotEmpty) add('来源渠道', source);
        final segments = task.segments;
        if (segments != null && segments.isNotEmpty) {
          add('分段数', '${segments.length} 段');
        }
        add('创建时间', formatDateTime(task.createdAt));
        if (appId.isNotEmpty) add('应用标识', appId);
        break;
      case DownloadStatusEnum.queued:
        add('文件大小', sizeText);
        add(
          '排队原因',
          queueReason != null && queueReason.isNotEmpty ? queueReason : '等待调度',
        );
        if (source != null && source.isNotEmpty) add('来源渠道', source);
        add('创建时间', formatDateTime(task.createdAt));
        if (appId.isNotEmpty) add('应用标识', appId);
        break;
      case DownloadStatusEnum.paused:
      case DownloadStatusEnum.cancelled:
        add('文件大小', sizeText);
        add('已下载', formatBytes(task.received));
        add(
          task.status == DownloadStatusEnum.paused ? '暂停说明' : '取消说明',
          queueReason != null && queueReason.isNotEmpty
              ? queueReason
              : downloadStatusLabel(task),
        );
        if (task.lastStartedAt > 0) {
          add(
            '最后开始时间',
            formatDateTime(
              DateTime.fromMillisecondsSinceEpoch(task.lastStartedAt),
            ),
          );
        } else {
          add('创建时间', formatDateTime(task.createdAt));
        }
        if (source != null && source.isNotEmpty) add('来源渠道', source);
        if (appId.isNotEmpty) add('应用标识', appId);
        break;
      case DownloadStatusEnum.failed:
        add('文件大小', sizeText);
        if (failKind != null && failKind.isNotEmpty) {
          add('失败分类', failKind);
        }
        add('重试次数', '${task.retries} 次');
        add('最后更新时间', formatDateTime(task.updatedAt));
        if (source != null && source.isNotEmpty) add('来源渠道', source);
        if (appId.isNotEmpty) add('应用标识', appId);
        break;
      case DownloadStatusEnum.completed:
        add('文件大小', sizeText);
        add('完成时间', formatDateTime(task.updatedAt));
        if (source != null && source.isNotEmpty) add('来源渠道', source);
        add('自动安装', task.installAfterDownload ? '开启' : '关闭');
        final checksumSummary = _checksumSummary(expectedSha, actualSha);
        if (checksumSummary != null) add('校验信息', checksumSummary);
        add('创建时间', formatDateTime(task.createdAt));
        if (appId.isNotEmpty) add('应用标识', appId);
        break;
    }
    add('文件类型', downloadFileKindLabel(classifyDownloadFile(task.fileName)));
    final resourceId = task.resourceId.trim();
    if (resourceId.isNotEmpty) add('资源标识', resourceId);
    return items;
  }

  static String? _checksumSummary(String? expected, String? actual) {
    final hasExpected = expected != null && expected.isNotEmpty;
    final hasActual = actual != null && actual.isNotEmpty;
    if (!hasExpected && !hasActual) return null;
    if (hasExpected && hasActual) {
      final matched = expected.toLowerCase() == actual.toLowerCase();
      if (matched) {
        return '校验通过（期望 SHA-256 与已校验一致） · '
            '${_shortDigest(expected)}';
      }
      return '校验不一致（期望 SHA-256 与已校验不同） · '
          '${_shortDigest(expected)}';
    }
    if (hasExpected) return '待校验 · 期望 SHA-256 ${_shortDigest(expected)}';
    return '已校验 · 实际 ${_shortDigest(actual!)}';
  }

  static String _shortDigest(String digest) {
    final value = digest.trim();
    if (value.length <= 12) return value;
    return '${value.substring(0, 12)}…';
  }

  Widget? _buildBanner(BuildContext context, DownloadTask task, bool missing) {
    if (missing) {
      return const _NoticeBanner(
        icon: TablerIcons.trash,
        title: '文件已被删除',
        message: '下载的文件已不存在，可点击下方「重新下载」重新获取。',
      );
    }
    if (task.status != DownloadStatusEnum.failed) return null;
    final error = task.error?.trim() ?? '';
    final hasError = error.isNotEmpty;
    final failKind = task.failKind?.trim();
    return _NoticeBanner(
      icon: TablerIcons.alert_triangle,
      title: '下载失败',
      message: hasError ? error : '下载失败，未返回错误信息',
      selectable: hasError,
      copyTooltip: hasError ? '复制错误信息' : null,
      onCopy: hasError ? () => _copyText(context, error, '错误信息') : null,
      meta: failKind != null && failKind.isNotEmpty ? '失败类型：$failKind' : null,
    );
  }

  Future<void> _copyText(
    BuildContext context,
    String text,
    String label,
  ) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted || !context.mounted) return;
    AppDialogs.showSuccess('已复制$label', context: context);
  }

  Widget _buildActions(
    BuildContext context,
    DownloadManagerNotifier notifier,
    DownloadTask task,
    bool missing,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final disabled = _busy;

    final primary = _buildPrimaryAction(
      context,
      notifier,
      task,
      missing,
      disabled,
    );

    final secondary = <Widget>[];
    final isActive =
        task.status == DownloadStatusEnum.downloading ||
        task.status == DownloadStatusEnum.connecting;
    if (!missing && isActive) {
      secondary.add(
        TextButton.icon(
          onPressed: disabled
              ? null
              : () =>
                    unawaited(_runAction(() => notifier.cancelDownload(task))),
          icon: Icon(
            TablerIcons.circle_x,
            size: AppTypography.iconSM,
            color: disabled ? scheme.onSurfaceVariant : scheme.error,
          ),
          label: Text(
            '取消',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: disabled ? scheme.onSurfaceVariant : scheme.error,
            ),
          ),
        ),
      );
    }
    if (!missing) {
      secondary.add(
        TextButton.icon(
          onPressed: disabled
              ? null
              : () =>
                    unawaited(_runAction(() => notifier.restartDownload(task))),
          icon: const Icon(TablerIcons.refresh, size: AppTypography.iconSM),
          label: const Text('重新下载'),
        ),
      );
    }
    if (!missing && task.status == DownloadStatusEnum.completed) {
      secondary.add(
        TextButton.icon(
          key: const Key('download_detail_share'),
          onPressed: disabled ? null : () => unawaited(_shareFile(task)),
          icon: const Icon(TablerIcons.share, size: AppTypography.iconSM),
          label: const Text('分享'),
        ),
      );
    }
    secondary.add(
      TextButton.icon(
        onPressed: disabled ? null : () => unawaited(_confirmDelete(task)),
        icon: Icon(
          TablerIcons.trash,
          size: AppTypography.iconSM,
          color: disabled ? scheme.onSurfaceVariant : scheme.error,
        ),
        label: Text(
          '删除',
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: disabled ? scheme.onSurfaceVariant : scheme.error,
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (primary != null) primary,
        if (secondary.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: secondary,
          ),
        ],
      ],
    );
  }

  Widget? _buildPrimaryAction(
    BuildContext context,
    DownloadManagerNotifier notifier,
    DownloadTask task,
    bool missing,
    bool disabled,
  ) {
    final scheme = Theme.of(context).colorScheme;

    Widget button({
      required String label,
      required IconData icon,
      required VoidCallback onPressed,
      Color? backgroundColor,
      Color? foregroundColor,
    }) {
      final fg = foregroundColor ?? scheme.onPrimary;
      return FilledButton.icon(
        onPressed: disabled ? null : onPressed,
        icon: _busy
            ? AppLoading(
                size: AppLoadingSize.small,
                color: disabled ? scheme.onSurfaceVariant : fg,
              )
            : Icon(icon, size: AppTypography.iconSM),
        label: Text(label),
        style: FilledButton.styleFrom(
          backgroundColor: backgroundColor,
          foregroundColor: foregroundColor,
          minimumSize: const Size.fromHeight(44),
          shape: const StadiumBorder(),
        ),
      );
    }

    if (missing) {
      return button(
        label: '重新下载',
        icon: TablerIcons.file_download,
        onPressed: () =>
            unawaited(_runAction(() => notifier.restartDownload(task))),
      );
    }

    switch (task.status) {
      case DownloadStatusEnum.downloading:
      case DownloadStatusEnum.connecting:
        return button(
          label: '暂停',
          icon: TablerIcons.player_pause,
          onPressed: () =>
              unawaited(_runAction(() => notifier.pauseDownload(task))),
        );
      case DownloadStatusEnum.queued:
        return button(
          label: '取消排队',
          icon: TablerIcons.circle_x,
          backgroundColor: scheme.error,
          foregroundColor: scheme.onError,
          onPressed: () =>
              unawaited(_runAction(() => notifier.cancelDownload(task))),
        );
      case DownloadStatusEnum.paused:
      case DownloadStatusEnum.cancelled:
        return button(
          label: '继续',
          icon: TablerIcons.player_play,
          onPressed: () =>
              unawaited(_runAction(() => notifier.resumeDownload(task))),
        );
      case DownloadStatusEnum.failed:
        return button(
          label: '重试',
          icon: TablerIcons.refresh,
          onPressed: () =>
              unawaited(_runAction(() => notifier.retryDownload(task))),
        );
      case DownloadStatusEnum.completed:
        if (task.isApk) {
          return button(
            label: '安装',
            icon: TablerIcons.device_mobile_down,
            onPressed: () =>
                unawaited(_runAction(() => notifier.installApp(task))),
          );
        }
        return button(
          label: '打开文件',
          icon: TablerIcons.file_text,
          onPressed: () => unawaited(_openFile(task)),
        );
    }
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        AppDialogs.showError('操作失败：$e', context: context);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openFile(DownloadTask task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final opened = await DownloadFileOpener.openFile(task.filePath);
      if (!opened && mounted) {
        AppDialogs.showError('不支持打开该文件：${task.fileName}', context: context);
      }
    } catch (e) {
      if (mounted) {
        AppDialogs.showError('打开文件失败：$e', context: context);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _shareFile(DownloadTask task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final shared = await DownloadFileOpener.shareFile(
        task.filePath,
        title: _displayName(task),
      );
      if (!shared && mounted) {
        AppDialogs.showError('分享文件失败：${task.fileName}', context: context);
      }
    } catch (e) {
      if (mounted) {
        AppDialogs.showError('分享文件失败：$e', context: context);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 自定义文件夹副本状态区：监听复制服务，仅在当前任务存在副本记录时展示。
  Widget _buildCopySection(BuildContext context, DownloadTask task) {
    final taskId = task.id;
    if (taskId == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: ManualDownloadCopyService.instance,
      builder: (context, _) {
        final service = ManualDownloadCopyService.instance;
        final record = service.recordFor(taskId) ?? service.records[taskId];
        if (record == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.lg),
          child: _CopyStatusSection(
            record: record,
            busy: _copyRetrying,
            onRetry: () => unawaited(_retryCopy(taskId)),
          ),
        );
      },
    );
  }

  Future<void> _retryCopy(int taskId) async {
    if (_copyRetrying) return;
    setState(() => _copyRetrying = true);
    try {
      final ok = await ManualDownloadCopyService.instance.retryCopy(taskId);
      if (!mounted) return;
      if (ok) {
        AppDialogs.showSuccess('已复制到自定义文件夹', context: context);
      } else {
        AppDialogs.showError('重试复制失败，请稍后再试', context: context);
      }
    } catch (e) {
      if (mounted) {
        AppDialogs.showError('重试复制失败：$e', context: context);
      }
    } finally {
      if (mounted) {
        setState(() => _copyRetrying = false);
      }
    }
  }

  Future<void> _confirmDelete(DownloadTask task) async {
    if (_busy) return;
    final choice = await AppSheet.show<String>(
      context: context,
      title: '删除下载',
      icon: const Icon(TablerIcons.trash),
      iconColor: Theme.of(context).colorScheme.error,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DeleteOptionTile(
            label: '仅删除记录',
            description: '保留已下载的文件，仅移除下载记录',
            icon: TablerIcons.file_text,
            onTap: () => Navigator.of(context).pop('record'),
          ),
          const SizedBox(height: AppSpacing.sm),
          _DeleteOptionTile(
            label: '删除文件和记录',
            description: '同时删除本地文件与下载记录，不可恢复',
            icon: TablerIcons.trash,
            dangerous: true,
            onTap: () => Navigator.of(context).pop('files'),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '提示：自定义文件夹中的副本不会被删除。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;

    final deleteFile = choice == 'files';
    setState(() => _busy = true);
    try {
      await ref
          .read(downloadManagerProvider.notifier)
          .deleteDownload(task, deleteFile: deleteFile);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        AppDialogs.showError('删除失败：$e', context: context);
      }
    }
  }

  Widget _sectionTitle(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: AppTypography.weightSemiBold,
        ),
      ),
    );
  }
}

Color _statusColorFor(DownloadStatusEnum status, ColorScheme scheme) {
  switch (status) {
    case DownloadStatusEnum.downloading:
    case DownloadStatusEnum.connecting:
      return scheme.primary;
    case DownloadStatusEnum.queued:
      return scheme.secondary;
    case DownloadStatusEnum.completed:
      return scheme.tertiary;
    case DownloadStatusEnum.failed:
      return scheme.error;
    case DownloadStatusEnum.paused:
      return scheme.onSurfaceVariant;
    case DownloadStatusEnum.cancelled:
      return scheme.outline;
  }
}

IconData _statusIconFor(DownloadStatusEnum status) {
  switch (status) {
    case DownloadStatusEnum.downloading:
      return TablerIcons.download;
    case DownloadStatusEnum.connecting:
      return TablerIcons.wifi;
    case DownloadStatusEnum.queued:
      return TablerIcons.hourglass;
    case DownloadStatusEnum.completed:
      return TablerIcons.circle_check;
    case DownloadStatusEnum.failed:
      return TablerIcons.alert_triangle;
    case DownloadStatusEnum.paused:
      return TablerIcons.player_pause;
    case DownloadStatusEnum.cancelled:
      return TablerIcons.ban;
  }
}

/// 大号进度环（展开动画随进度变化）。
class _ProgressRing extends StatelessWidget {
  const _ProgressRing({
    super.key,
    required this.progress,
    required this.color,
    required this.child,
  });

  final double progress;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: AppSpacing.massive * 3,
      height: AppSpacing.massive * 3,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: progress),
        duration: AppMotion.medium,
        curve: AppMotion.standard,
        builder: (context, value, _) {
          return CustomPaint(
            painter: _RingPainter(progress: value, color: color),
            child: Center(child: child),
          );
        },
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  static const double _outerStroke = 4;
  static const double _innerStroke = 9;
  static const double _ringGap = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxRadius = math.min(size.width, size.height) / 2;

    // 第一层：完整圆环（底/轨道层，使用状态色的浅色版本）。
    final outerRadius = maxRadius - _outerStroke / 2;
    canvas.drawCircle(
      center,
      outerRadius,
      Paint()
        ..color = color.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = _outerStroke,
    );

    // 第二层：进度弧（内圈，带圆角端点）。
    if (progress <= 0) return;
    final innerRadius =
        outerRadius - _outerStroke / 2 - _ringGap - _innerStroke / 2;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: innerRadius),
      -math.pi / 2,
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = _innerStroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.color != color;
  }
}

/// 信息小胶囊（速度 / 剩余时间 / 删除警示）。
class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.text, this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tint = color ?? scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allCircle,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: AppTypography.iconXS, color: tint),
          const SizedBox(width: AppSpacing.xs),
          Text(text, style: theme.textTheme.bodySmall?.copyWith(color: tint)),
        ],
      ),
    );
  }
}

/// 状态徽标（同下载列表风格：图标 + 文本 + 浅色底）。
class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.color,
    required this.icon,
  });

  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs / 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppRadius.allCircle,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: AppTypography.iconXS, color: color),
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: AppTypography.weightSemiBold,
            ),
          ),
        ],
      ),
    );
  }
}

/// 独立错误 / 缺失提示块（非统计网格项）。
class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.icon,
    required this.title,
    required this.message,
    this.selectable = false,
    this.onCopy,
    this.copyTooltip,
    this.meta,
  });

  final IconData icon;
  final String title;
  final String message;
  final bool selectable;
  final VoidCallback? onCopy;
  final String? copyTooltip;
  final String? meta;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = scheme.onErrorContainer;
    final messageStyle = theme.textTheme.bodySmall?.copyWith(
      color: foreground,
      height: AppTypography.heightRelaxed,
    );

    return Container(
      padding: AppSpacing.allMD,
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: AppRadius.allMD,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: AppTypography.iconMD, color: scheme.error),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: foreground,
                    fontWeight: AppTypography.weightSemiBold,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                if (selectable)
                  SelectableText(message, style: messageStyle)
                else
                  Text(message, style: messageStyle),
                if (meta != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    meta!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: foreground,
                      fontWeight: AppTypography.weightMedium,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (onCopy != null) ...[
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              tooltip: copyTooltip,
              visualDensity: VisualDensity.compact,
              icon: Icon(
                TablerIcons.copy,
                size: AppTypography.iconSM,
                color: foreground,
              ),
              onPressed: onCopy,
            ),
          ],
        ],
      ),
    );
  }
}

/// 自定义文件夹副本状态区：目标文件夹 + 复制状态 + 失败重试。
class _CopyStatusSection extends StatelessWidget {
  const _CopyStatusSection({
    required this.record,
    required this.busy,
    required this.onRetry,
  });

  final ManualCopyRecord record;
  final bool busy;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final (
      String statusLabel,
      IconData statusIcon,
      Color statusColor,
    ) = switch (record.status) {
      ManualCopyStatus.pending => (
        '等待复制',
        TablerIcons.hourglass,
        scheme.onSurfaceVariant,
      ),
      ManualCopyStatus.copying => ('复制中', TablerIcons.refresh, scheme.primary),
      ManualCopyStatus.completed => (
        '已复制',
        TablerIcons.circle_check,
        scheme.tertiary,
      ),
      ManualCopyStatus.failed => (
        '复制失败',
        TablerIcons.alert_triangle,
        scheme.error,
      ),
    };

    final copiedName = record.copiedName?.trim() ?? '';
    final error = record.error?.trim() ?? '';
    final note = switch (record.status) {
      ManualCopyStatus.pending ||
      ManualCopyStatus.copying => '下载完成后会自动复制到所选文件夹，应用内副本继续保留用于管理与安装。',
      ManualCopyStatus.completed => '应用内副本继续保留；删除应用内文件或下载记录不会删除自定义文件夹中的副本。',
      ManualCopyStatus.failed => '重试将重新复制到所选文件夹；删除应用内文件不会删除自定义文件夹中的副本。',
    };

    return Container(
      padding: AppSpacing.allMD,
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allMD,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                TablerIcons.folder_symlink,
                size: AppTypography.iconMD,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '自定义文件夹副本',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: AppTypography.weightSemiBold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _StatusPill(
                label: statusLabel,
                color: statusColor,
                icon: statusIcon,
              ),
              if (record.status == ManualCopyStatus.completed &&
                  copiedName.isNotEmpty)
                Text(
                  copiedName,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '目标文件夹',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: AppTypography.heightTight,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            record.destination.displayLabel,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurface,
              fontWeight: AppTypography.weightMedium,
            ),
          ),
          if (record.status == ManualCopyStatus.failed && error.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Text(
            note,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: AppTypography.heightRelaxed,
            ),
          ),
          if (record.status == ManualCopyStatus.failed) ...[
            const SizedBox(height: AppSpacing.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('download_detail_copy_retry'),
                onPressed: busy ? null : onRetry,
                icon: busy
                    ? const AppLoading(size: AppLoadingSize.small)
                    : const Icon(
                        TablerIcons.refresh,
                        size: AppTypography.iconSM,
                      ),
                label: const Text('重试复制'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DeleteOptionTile extends StatelessWidget {
  const _DeleteOptionTile({
    required this.label,
    required this.description,
    required this.icon,
    required this.onTap,
    this.dangerous = false,
  });

  final String label;
  final String description;
  final IconData icon;
  final VoidCallback onTap;
  final bool dangerous;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = dangerous ? scheme.error : scheme.onSurface;
    return Material(
      color: dangerous
          ? scheme.errorContainer.withValues(alpha: 0.45)
          : scheme.surfaceRaised,
      borderRadius: AppRadius.allMD,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.allMD,
        child: Padding(
          padding: AppSpacing.allMD,
          child: Row(
            children: [
              Icon(icon, size: AppTypography.iconMD, color: foreground),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: foreground,
                        fontWeight: AppTypography.weightSemiBold,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs / 2),
                    Text(
                      description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: dangerous
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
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

/// 两列统计网格（不使用 IntrinsicHeight）。
class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.items});

  final List<(String, String)> items;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < items.length; i += 2)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _StatTile(item: items[i])),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: i + 1 < items.length
                      ? _StatTile(item: items[i + 1])
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.item});

  final (String, String) item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allMD,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            item.$1,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: AppTypography.heightTight,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            item.$2,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurface,
              fontWeight: AppTypography.weightMedium,
              height: AppTypography.heightTight,
            ),
          ),
        ],
      ),
    );
  }
}

/// 分段摘要：共 N 段 · 已完成 X 段。
class _SegmentSummary extends StatelessWidget {
  const _SegmentSummary({required this.segments, required this.tint});

  final List<SegmentInfo> segments;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final done = segments.where((segment) {
      final length = segment.endByte - segment.startByte + 1;
      return length > 0 && segment.received >= length;
    }).length;
    final totals = _SegmentTotals.of(segments);

    return Row(
      children: [
        Icon(
          TablerIcons.layout_columns,
          size: AppTypography.iconSM,
          color: tint,
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            '共 ${segments.length} 段 · 已完成 $done 段',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          '${totals.percent}%',
          style: theme.textTheme.labelMedium?.copyWith(
            color: tint,
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
      ],
    );
  }
}

/// 分段总量的汇总（按字节区间加权，而不是按段数平均）。
class _SegmentTotals {
  const _SegmentTotals({required this.received, required this.total});

  final int received;
  final int total;

  int get percent =>
      total > 0 ? (received * 100 / total).round().clamp(0, 100) : 0;
  double get progress => total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;

  static _SegmentTotals of(List<SegmentInfo> segments) {
    var received = 0;
    var total = 0;
    for (final segment in segments) {
      final length = segment.endByte - segment.startByte + 1;
      if (length <= 0) continue;
      total += length;
      received += segment.received.clamp(0, length);
    }
    return _SegmentTotals(received: received, total: total);
  }
}

/// 进度区域：2+ 段时 Tab 切换「环形进度 / 分段进度」；0/1 段直接展示环形进度。
///
/// 内容高度自适应（无固定高度），分段宫格超限时内部滚动。
class _ProgressSection extends StatefulWidget {
  const _ProgressSection({
    required this.task,
    required this.statusLabel,
    required this.color,
    required this.missing,
    required this.segments,
  });

  final DownloadTask task;
  final String statusLabel;
  final Color color;
  final bool missing;
  final List<SegmentInfo> segments;

  @override
  State<_ProgressSection> createState() => _ProgressSectionState();
}

class _ProgressSectionState extends State<_ProgressSection>
    with SingleTickerProviderStateMixin {
  static const double _maxGridHeight = 220;

  late final TabController _tabController = TabController(
    length: 2,
    vsync: this,
  );
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _tabController.addListener(_onTabChanged);
  }

  void _onTabChanged() {
    final next = _tabController.index;
    if (next != _selectedIndex && mounted) {
      setState(() => _selectedIndex = next);
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showTabs = widget.segments.length >= 2;

    final body = showTabs
        ? AnimatedSize(
            duration: AppMotion.fast,
            curve: AppMotion.standard,
            alignment: Alignment.topCenter,
            child: _selectedIndex == 0
                ? _buildRingTab(context)
                : _buildSegmentTab(context),
          )
        : _buildRingTab(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTabs) ...[
          TabBar(
            controller: _tabController,
            dividerHeight: 0,
            indicatorSize: TabBarIndicatorSize.tab,
            indicator: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: AppRadius.allCircle,
            ),
            labelColor: scheme.onPrimaryContainer,
            unselectedLabelColor: scheme.onSurfaceVariant,
            labelStyle: theme.textTheme.labelMedium?.copyWith(
              fontWeight: AppTypography.weightSemiBold,
            ),
            unselectedLabelStyle: theme.textTheme.labelMedium,
            tabs: const [
              Tab(text: '环形进度', height: 36),
              Tab(text: '分段进度', height: 36),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        body,
      ],
    );
  }

  Widget _buildRingTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final task = widget.task;
    final hasTotal = task.total > 0;
    final progress = hasTotal
        ? (task.received / task.total).clamp(0.0, 1.0)
        : 0.0;
    final percent = (progress * 100).round();
    final active =
        task.status == DownloadStatusEnum.downloading ||
        task.status == DownloadStatusEnum.connecting;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ProgressRing(
          key: const Key('download_detail_ring'),
          progress: progress,
          color: widget.color,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.sm),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    hasTotal ? '$percent%' : widget.statusLabel,
                    maxLines: 1,
                    style: theme.textTheme.displaySmall?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: AppTypography.weightBold,
                      height: AppTypography.heightTight,
                    ),
                  ),
                  if (hasTotal)
                    Text(
                      widget.statusLabel,
                      maxLines: 1,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        if (hasTotal)
          Text(
            '${formatBytes(task.received)} / ${formatBytes(task.total)}',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurface,
              fontWeight: AppTypography.weightMedium,
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: [
            if (active && task.speedBps > 0)
              _InfoPill(
                icon: TablerIcons.gauge,
                text: formatSpeed(task.speedBps),
                color: scheme.primary,
              ),
            if (active && (task.etaSec ?? 0) > 0)
              _InfoPill(
                icon: TablerIcons.clock,
                text: formatDuration(task.etaSec!),
              ),
            if (widget.missing)
              _InfoPill(
                icon: TablerIcons.trash,
                text: '文件缺失',
                color: scheme.error,
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSegmentTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final segments = widget.segments;

    if (segments.isEmpty) {
      return Center(
        child: Text(
          '暂无分段信息',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final extraScale = (textScale - 1.0).clamp(0.0, 2.0);
    final extent = (46 + extraScale * 16).clamp(46.0, 78.0);
    final rows = (segments.length / 4).ceil();
    final contentHeight = rows * extent + math.max(0, rows - 1) * AppSpacing.xs;
    final gridHeight = math.min(contentHeight, _maxGridHeight);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SegmentSummary(segments: segments, tint: widget.color),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: gridHeight,
          child: GridView.builder(
            key: const Key('download_detail_segments'),
            padding: EdgeInsets.zero,
            physics: contentHeight > _maxGridHeight
                ? const AlwaysScrollableScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              crossAxisSpacing: AppSpacing.sm,
              mainAxisSpacing: AppSpacing.xs,
              mainAxisExtent: extent,
            ),
            itemCount: segments.length,
            itemBuilder: (context, index) =>
                _SegmentCell(segment: segments[index], tint: widget.color),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '颜色越深 = 该段完成度越高',
          style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
        ),
      ],
    );
  }
}

/// 单个分段色条：颜色随该段完成度由浅入深。
class _SegmentCell extends StatelessWidget {
  const _SegmentCell({required this.segment, required this.tint});

  final SegmentInfo segment;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final length = segment.endByte - segment.startByte + 1;
    final safeLength = math.max<int>(0, length);
    final received = segment.received.clamp(0, safeLength);
    final fill = safeLength > 0 ? (received / safeLength).clamp(0.0, 1.0) : 0.0;
    final percent = (fill * 100).round();
    final light = Color.lerp(scheme.surfaceRaised, tint, 0.18)!;
    final color = Color.lerp(light, tint, fill)!;
    final number = segment.index + 1;
    final description =
        '段 #$number · 字节 ${segment.startByte}–${segment.endByte} · '
        '已下载 ${formatBytes(received)} / ${formatBytes(safeLength)}'
        ' · $percent%';

    return Tooltip(
      message: description,
      child: Semantics(
        label: description,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '#$number',
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '$percent%',
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: tint,
                      fontWeight: AppTypography.weightSemiBold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Container(
              height: 12,
              decoration: BoxDecoration(
                color: color,
                borderRadius: AppRadius.allCircle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PathRow extends StatefulWidget {
  const _PathRow({
    required this.label,
    required this.value,
    required this.copyTooltip,
  });

  final String label;
  final String value;
  final String copyTooltip;

  @override
  State<_PathRow> createState() => _PathRowState();
}

class _PathRowState extends State<_PathRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final value = widget.value;
    final hasValue = value.trim().isNotEmpty;
    final display = hasValue ? value : '—';
    final style = theme.textTheme.bodySmall?.copyWith(
      color: hasValue ? scheme.onSurface : scheme.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppSpacing.massive + AppSpacing.lg,
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                widget.label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final painter = TextPainter(
                  text: TextSpan(text: display, style: style),
                  maxLines: 2,
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(maxWidth: constraints.maxWidth);
                final overflows = painter.didExceedMaxLines;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      display,
                      maxLines: _expanded ? null : 2,
                      overflow: _expanded
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      style: style,
                    ),
                    if (overflows || _expanded)
                      TextButton(
                        onPressed: () => setState(() => _expanded = !_expanded),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                        ),
                        child: Text(_expanded ? '收起' : '展开'),
                      ),
                  ],
                );
              },
            ),
          ),
          if (hasValue)
            IconButton(
              tooltip: widget.copyTooltip,
              visualDensity: VisualDensity.compact,
              icon: Icon(
                TablerIcons.copy,
                size: AppTypography.iconSM,
                color: scheme.primary,
              ),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: value));
                if (!context.mounted) return;
                AppDialogs.showSuccess('已复制${widget.label}', context: context);
              },
            ),
        ],
      ),
    );
  }
}

/// 请求头区块：默认折叠、显示数量、敏感字段默认脱敏并可显式显示/隐藏。
class _RequestHeadersSection extends StatefulWidget {
  const _RequestHeadersSection({required this.headers});

  final Map<String, String> headers;

  @override
  State<_RequestHeadersSection> createState() => _RequestHeadersSectionState();
}

class _RequestHeadersSectionState extends State<_RequestHeadersSection> {
  static const String _maskedValue = '••••••••';
  static const List<String> _commonOrder = [
    'host',
    'connection',
    'accept',
    'accept-encoding',
    'accept-language',
    'user-agent',
    'referer',
    'origin',
    'content-type',
    'content-length',
    'range',
    'cookie',
    'authorization',
  ];

  bool _expanded = false;
  bool _revealSensitive = false;

  static bool _isSensitiveKey(String key) {
    final normalized = key.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    return normalized.contains('authorization') ||
        normalized.contains('cookie') ||
        normalized.contains('token') ||
        normalized.contains('secret') ||
        normalized.contains('password') ||
        normalized.contains('passwd') ||
        normalized.contains('api-key') ||
        normalized.contains('apikey');
  }

  List<MapEntry<String, String>> _sortedEntries() {
    final entries = widget.headers.entries.toList();
    int rank(String key) {
      final index = _commonOrder.indexOf(key.trim().toLowerCase());
      return index < 0 ? _commonOrder.length : index;
    }

    entries.sort((a, b) {
      final rankCompare = rank(a.key).compareTo(rank(b.key));
      if (rankCompare != 0) return rankCompare;
      return a.key.toLowerCase().compareTo(b.key.toLowerCase());
    });
    return entries;
  }

  String _displayText({required bool revealSensitive}) {
    return _sortedEntries()
        .map((entry) {
          final sensitive = _isSensitiveKey(entry.key);
          final value = sensitive && !revealSensitive
              ? _maskedValue
              : entry.value;
          return '${entry.key}: $value';
        })
        .join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = _sortedEntries();
    final hasSensitive = entries.any((entry) => _isSensitiveKey(entry.key));
    final displayText = _displayText(revealSensitive: _revealSensitive);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const Key('download_detail_headers_toggle'),
          onTap: () => setState(() => _expanded = !_expanded),
          borderRadius: AppRadius.allSM,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Text(
                        '请求头',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: AppTypography.weightSemiBold,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Text(
                        '${entries.length} 项',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  _expanded ? TablerIcons.chevron_up : TablerIcons.chevron_down,
                  size: AppTypography.iconMD,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: AppSpacing.sm),
          Container(
            padding: AppSpacing.allMD,
            decoration: BoxDecoration(
              color: scheme.surfaceRaised,
              borderRadius: AppRadius.allMD,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (hasSensitive)
                      Expanded(
                        child: Text(
                          _revealSensitive ? '敏感信息已显示' : '敏感信息已隐藏',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (hasSensitive)
                      TextButton.icon(
                        key: const Key('download_detail_headers_reveal'),
                        onPressed: () => setState(
                          () => _revealSensitive = !_revealSensitive,
                        ),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                          ),
                        ),
                        icon: Icon(
                          _revealSensitive
                              ? TablerIcons.eye_off
                              : TablerIcons.eye,
                          size: AppTypography.iconSM,
                        ),
                        label: Text(_revealSensitive ? '隐藏敏感信息' : '显示敏感信息'),
                      ),
                    IconButton(
                      tooltip: '复制请求头',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        TablerIcons.copy,
                        size: AppTypography.iconSM,
                        color: scheme.primary,
                      ),
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: displayText),
                        );
                        if (!context.mounted) return;
                        AppDialogs.showSuccess('已复制请求头', context: context);
                      },
                    ),
                  ],
                ),
                SelectableText(
                  displayText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: AppTypography.heightRelaxed,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
