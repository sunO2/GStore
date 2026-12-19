import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/core/perf/fps_analysis.dart';
import 'package:gstore/core/perf/fps_session.dart';
import 'package:gstore/core/perf/fps_session_recorder.dart';
import 'package:gstore/core/perf/perf_auto_export_settings.dart';
import 'package:gstore/core/perf/perf_export_service.dart';
import 'package:gstore/core/perf/perf_report.dart';
import 'package:gstore/core/perf/perf_report_store.dart';

import 'logic.dart';
import 'perf_common.dart';
import 'state.dart';

/// 性能报告内容部件（Riverpod）。
///
/// 并入 [PerfMonitorPage]「报告」tab：导出当前报告的入口（顶部「导出」按钮，
/// Key 仍为 `perf_export`）、自动导出配置卡与最近报告列表。自动导出服务的
/// start/stop 由 [perfAutoExportServiceProvider] 统一驱动（见 `logic.dart`），
/// 本部件只负责配置与展示，不再依赖自身挂载来启停服务。
///
/// **纯内容部件**：不含 Scaffold / AppBar，返回可滚动内容供页面 tab body 直接复用。
///
/// 全部颜色 / 文字走 [Theme] 令牌，间距 / 圆角走设计令牌（AGENTS.md）。
class PerfReportsPage extends ConsumerWidget {
  const PerfReportsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(perfMonitorProvider);
    return ListView(
      children: [
        _buildExportCard(context, ref, state),
        const SizedBox(height: AppSpacing.md),
        const _AutoExportCard(),
        const SizedBox(height: AppSpacing.md),
        const _FpsSessionCard(),
        const SizedBox(height: AppSpacing.md),
        const _RecentReportsCard(),
        const SizedBox(height: AppSpacing.xxl),
      ],
    );
  }

  /// 导出当前报告卡：原 AppBar 的 `perf_export` 动作迁入 tab 内容顶部。
  Widget _buildExportCard(
    BuildContext context,
    WidgetRef ref,
    PerfPageState state,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: AppSpacing.allLG,
      child: ListTile(
        leading: Icon(
          TablerIcons.download,
          size: AppTypography.iconMD,
          color: scheme.primary,
        ),
        title: const Text('导出当前报告'),
        subtitle: Text(
          'JSON / CSV · 保存后可分享或复制',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        trailing: FilledButton.tonalIcon(
          key: const Key('perf_export'),
          onPressed: () => _exportPerfReport(context, ref, state),
          icon: const Icon(TablerIcons.download, size: AppTypography.iconSM),
          label: const Text('导出'),
        ),
      ),
    );
  }
}

// ==================== 导出报告 ====================

/// 导出动作（分享 / 复制）。
enum _ReportAction { share, copy }

/// 导出当前性能报告：选择 JSON / CSV → 落盘 → 分享或复制。
Future<void> _exportPerfReport(
  BuildContext context,
  WidgetRef ref,
  PerfPageState state,
) async {
  final format = await AppSheet.showCustom<PerfReportFormat>(
    context: context,
    builder: (sheetContext) => AppSheetScaffold(
      title: '导出报告',
      subtitle: '选择导出格式',
      icon: const Icon(TablerIcons.download),
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('perf_export_json'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(TablerIcons.braces),
              title: const Text('JSON'),
              subtitle: const Text('结构化完整报告'),
              onTap: () =>
                  Navigator.of(sheetContext).pop(PerfReportFormat.json),
            ),
            const Divider(height: 1),
            ListTile(
              key: const Key('perf_export_csv'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(TablerIcons.table),
              title: const Text('CSV'),
              subtitle: const Text('扁平指标表格'),
              onTap: () => Navigator.of(sheetContext).pop(PerfReportFormat.csv),
            ),
          ],
        ),
      ),
    ),
  );
  if (format == null || !context.mounted) return;

  final store = ref.read(perfReportStoreProvider);
  final target = await ref.read(perfTargetStoreProvider).load();
  final timestamp = DateTime.now();
  final stats = state.effectiveFrameStats;
  final content = format == PerfReportFormat.json
      ? const JsonEncoder.withIndent('  ').convert(
          buildPerfReportJson(
            timestamp: timestamp,
            cpu: state.cpu,
            memory: state.memory,
            battery: state.battery,
            thermal: state.thermal,
            gpu: state.gpu,
            network: state.network,
            frameStats: stats,
            targetLabel: target?.label,
          ),
        )
      : buildPerfReportCsv(
          timestamp: timestamp,
          cpu: state.cpu,
          memory: state.memory,
          battery: state.battery,
          thermal: state.thermal,
          gpu: state.gpu,
          network: state.network,
          frameStats: stats,
          targetLabel: target?.label,
        );
  if (!context.mounted) return;

  final SavedPerfReport saved;
  try {
    saved = await store.saveReport(
      format: format,
      content: content,
      timestamp: timestamp,
    );
  } catch (error) {
    debugPrint('[PerfMonitor] 保存报告失败: $error');
    if (context.mounted) AppDialogs.showError('保存报告失败，请检查存储权限');
    return;
  }
  if (!context.mounted) return;

  final action = await AppSheet.showCustom<_ReportAction>(
    context: context,
    builder: (sheetContext) => AppSheetScaffold(
      title: '报告已保存',
      subtitle: saved.fileName,
      icon: const Icon(TablerIcons.circle_check),
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('perf_export_share'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(TablerIcons.share),
              title: const Text('分享'),
              onTap: () => Navigator.of(sheetContext).pop(_ReportAction.share),
            ),
            const Divider(height: 1),
            ListTile(
              key: const Key('perf_export_copy'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(TablerIcons.copy),
              title: const Text('复制'),
              onTap: () => Navigator.of(sheetContext).pop(_ReportAction.copy),
            ),
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted) return;

  switch (action) {
    case _ReportAction.copy:
      try {
        await Clipboard.setData(ClipboardData(text: content));
      } catch (error) {
        debugPrint('[PerfMonitor] 复制报告失败: $error');
      }
      if (context.mounted) AppDialogs.showSuccess('报告已复制到剪贴板');
    case _ReportAction.share:
      final ok = await PerfExportService.instance.shareReport(
        path: saved.path,
        content: content,
        mimeType: format.mimeType,
        title: '分享性能报告',
      );
      if (!context.mounted) return;
      if (ok) {
        AppDialogs.showSuccess('已打开分享面板');
      } else {
        AppDialogs.showInfo('已保存到 ${saved.path}');
      }
  }
}

// ==================== 自动导出 ====================

/// 自动导出配置行（图标 + 标题 + 当前值 + 可点编辑）。
class _AutoExportRow extends StatelessWidget {
  const _AutoExportRow({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String value;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      enabled: enabled,
      leading: Icon(
        icon,
        size: AppTypography.iconMD,
        color: enabled ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(title, style: theme.textTheme.bodyMedium),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Icon(
            TablerIcons.chevron_right,
            size: AppTypography.iconSM,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
      onTap: enabled ? onTap : null,
    );
  }
}

/// 自动导出配置卡：开关 + 间隔 + 格式 + 保留份数。
///
/// **仅配置 UI + 状态展示**：[PerfAutoExportService] 的 start/stop 由
/// [perfAutoExportServiceProvider]（见 `logic.dart`）统一驱动，本卡不再启停服务，
/// 以免「概览页开采样、报告页未挂载」时出现静默回归。此处仍保留对服务与
/// 监控状态的 watch，用于显示当前是否运行。
class _AutoExportCard extends ConsumerStatefulWidget {
  const _AutoExportCard();

  @override
  ConsumerState<_AutoExportCard> createState() => _AutoExportCardState();
}

class _AutoExportCardState extends ConsumerState<_AutoExportCard> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 保持服务存活；start/stop 由 perfAutoExportServiceProvider 统一驱动。
    ref.watch(perfAutoExportServiceProvider);
    final settings = ref.watch(perfAutoExportSettingsProvider);
    final perfState = ref.watch(perfMonitorProvider);
    final pageActive = perfState.live || perfState.sampling;
    final shouldRun = pageActive && settings.enabled;

    final status = !settings.enabled
        ? '关闭（默认）'
        : shouldRun
        ? '运行中 · 每 ${settings.intervalMinutes} 分钟导出'
        : '已开启 · 需「实时刷新」或「后台采样」运行时生效';
    return Card(
      margin: AppSpacing.allLG,
      child: Column(
        children: [
          SwitchListTile(
            key: const Key('perf_auto_export_switch'),
            secondary: Icon(
              TablerIcons.calendar_stats,
              size: AppTypography.iconMD,
              color: scheme.primary,
            ),
            title: const Text('自动导出'),
            subtitle: Text(status),
            value: settings.enabled,
            onChanged: (value) => _save(settings.copyWith(enabled: value)),
          ),
          const Divider(height: AppSpacing.md),
          _AutoExportRow(
            key: const Key('perf_auto_export_interval'),
            icon: TablerIcons.clock,
            title: '导出间隔',
            value: '每 ${settings.intervalMinutes} 分钟',
            enabled: settings.enabled,
            onTap: () => _editInterval(settings),
          ),
          _AutoExportRow(
            key: const Key('perf_auto_export_format'),
            icon: TablerIcons.file_description,
            title: '导出格式',
            value: settings.format.label,
            enabled: settings.enabled,
            onTap: () => _editFormat(settings),
          ),
          _AutoExportRow(
            key: const Key('perf_auto_export_keep'),
            icon: TablerIcons.stack,
            title: '保留份数',
            value: '最近 ${settings.maxKeep} 份',
            enabled: settings.enabled,
            onTap: () => _editKeep(settings),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '自动导出仅在「实时刷新」或「后台采样」运行时按间隔执行；'
                '超出保留份数的最旧报告会被自动删除。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save(PerfAutoExportSettings settings) =>
      ref.read(perfAutoExportSettingsProvider.notifier).save(settings);

  Future<void> _editInterval(PerfAutoExportSettings settings) async {
    final minutes = await AppSheet.showCustom<int>(
      context: context,
      builder: (sheetContext) => _AutoExportIntSheet(
        title: '导出间隔',
        subtitle: '自动导出的时间间隔（分钟，最小 1）',
        initial: settings.intervalMinutes,
        minValue: kPerfAutoExportMinIntervalMinutes,
        suffix: '分钟',
        keyPrefix: 'perf_auto_export_interval',
      ),
    );
    if (minutes == null || !mounted) return;
    await _save(settings.copyWith(intervalMinutes: minutes));
  }

  Future<void> _editKeep(PerfAutoExportSettings settings) async {
    final keep = await AppSheet.showCustom<int>(
      context: context,
      builder: (sheetContext) => _AutoExportIntSheet(
        title: '保留份数',
        subtitle: '保留最近 N 份报告（最小 1，超出删除最旧）',
        initial: settings.maxKeep,
        minValue: kPerfAutoExportMinMaxKeep,
        suffix: '份',
        keyPrefix: 'perf_auto_export_keep',
      ),
    );
    if (keep == null || !mounted) return;
    await _save(settings.copyWith(maxKeep: keep));
  }

  Future<void> _editFormat(PerfAutoExportSettings settings) async {
    final selected = await AppSheet.showCustom<PerfAutoExportFormat>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: '导出格式',
        subtitle: '选择自动导出的文件格式',
        icon: const Icon(TablerIcons.file_description),
        content: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < PerfAutoExportFormat.values.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                _buildFormatTile(
                  sheetContext,
                  settings,
                  PerfAutoExportFormat.values[i],
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _save(settings.copyWith(format: selected));
  }

  Widget _buildFormatTile(
    BuildContext sheetContext,
    PerfAutoExportSettings settings,
    PerfAutoExportFormat format,
  ) {
    final selected = settings.format == format;
    return AppSelectionStyle.wrapRow(
      context: sheetContext,
      selected: selected,
      child: Material(
        // 材质透明：露出下方 AppSelectionStyle 的整行选中底色。
        color: Colors.transparent,
        child: ListTile(
          key: Key('perf_auto_export_format_${format.value}'),
          selected: selected,
          contentPadding: const EdgeInsetsDirectional.only(
            start: AppSpacing.md,
            end: AppSpacing.md,
          ),
          title: Text(
            format.label,
            style: Theme.of(sheetContext).textTheme.bodyLarge?.copyWith(
              color: AppSelectionStyle.foregroundColor(
                sheetContext,
                selected: selected,
              ),
              fontWeight: selected ? AppTypography.weightMedium : null,
            ),
          ),
          onTap: () => Navigator.of(sheetContext).pop(format),
        ),
      ),
    );
  }
}

/// 整数编辑弹层（间隔 / 保留份数共用）：保存 `pop(int)`，取消 `pop(null)`。
class _AutoExportIntSheet extends StatefulWidget {
  const _AutoExportIntSheet({
    required this.title,
    required this.subtitle,
    required this.initial,
    required this.minValue,
    required this.suffix,
    required this.keyPrefix,
  });

  final String title;
  final String subtitle;
  final int initial;
  final int minValue;
  final String suffix;
  final String keyPrefix;

  @override
  State<_AutoExportIntSheet> createState() => _AutoExportIntSheetState();
}

class _AutoExportIntSheetState extends State<_AutoExportIntSheet> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial.toString());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = int.tryParse(_controller.text.trim());
    if (value == null || value < widget.minValue) {
      AppDialogs.showError('请输入不小于 ${widget.minValue} 的整数');
      return;
    }
    Navigator.of(context).pop<int>(value);
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: widget.title,
      subtitle: widget.subtitle,
      content: TextField(
        key: Key('${widget.keyPrefix}_input'),
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(suffixText: widget.suffix, isDense: true),
      ),
      actions: [
        TextButton(
          key: Key('${widget.keyPrefix}_cancel'),
          onPressed: () => Navigator.of(context).pop<int>(null),
          child: const Text('取消'),
        ),
        FilledButton(
          key: Key('${widget.keyPrefix}_save'),
          onPressed: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

// ==================== FPS 会话录制 ====================

/// FPS 会话录制卡：开始/停止、实时时长/当前 FPS/样本数、最近会话列表
/// （统计 + 删除 + 导出 CSV）。
///
/// 录制器经 [fpsSessionRecorderProvider] 注入（测试覆盖为假 sampler + 内存
/// store）；列表经 [fpsSessionStoreProvider] 读取。录制器为 [ChangeNotifier]，
/// 其 `stop`（含超时自动停止）落盘后通知本卡刷新列表。
class _FpsSessionCard extends ConsumerStatefulWidget {
  const _FpsSessionCard();

  @override
  ConsumerState<_FpsSessionCard> createState() => _FpsSessionCardState();
}

class _FpsSessionCardState extends ConsumerState<_FpsSessionCard> {
  List<FpsSession> _sessions = const <FpsSession>[];
  bool _loading = true;
  late final FpsSessionRecorder _recorder;
  bool _wasRecording = false;

  @override
  void initState() {
    super.initState();
    _recorder = ref.read(fpsSessionRecorderProvider);
    _wasRecording = _recorder.isRecording;
    _recorder.addListener(_onRecorderChanged);
    _load();
  }

  @override
  void dispose() {
    _recorder.removeListener(_onRecorderChanged);
    super.dispose();
  }

  /// 录制器状态变化：实时刷新；若由「录制中」变为「已停止」（手动或超时自动）
  /// 则重新读取会话列表。
  void _onRecorderChanged() {
    if (!mounted) return;
    final nowRecording = _recorder.isRecording;
    final stopped = _wasRecording && !nowRecording;
    _wasRecording = nowRecording;
    setState(() {});
    if (stopped) _load();
  }

  Future<void> _load() async {
    List<FpsSession> sessions;
    try {
      sessions = await ref.read(fpsSessionStoreProvider).load();
    } catch (error) {
      debugPrint('[PerfMonitor] 读取 FPS 会话失败: $error');
      sessions = const <FpsSession>[];
    }
    if (!mounted) return;
    setState(() {
      _sessions = sessions;
      _loading = false;
    });
  }

  Future<void> _toggle() async {
    final recorder = _recorder;
    if (recorder.isRecording) {
      final session = await recorder.stop();
      if (!mounted) return;
      if (session != null) {
        AppDialogs.showSuccess('已保存 FPS 会话（${session.sampleCount} 样本）');
      }
      await _load();
    } else {
      recorder.start();
      if (mounted) setState(() {});
    }
  }

  Future<void> _delete(FpsSession session) async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除会话？',
      message: '将删除「${session.label}」，此操作无法撤销。',
      confirmText: '删除',
      isDangerous: true,
    );
    if (ok != true || !mounted) return;
    final deleted = await ref.read(fpsSessionStoreProvider).delete(session.id);
    if (!mounted) return;
    if (deleted) {
      AppDialogs.showInfo('已删除会话');
    } else {
      AppDialogs.showError('删除会话失败');
    }
    await _load();
  }

  Future<void> _export(FpsSession session) async {
    final content = buildFpsSessionCsv(session);
    final shared = await PerfExportService.instance.shareText(
      content,
      subject: 'FPS 会话 ${session.label}',
      title: '分享 FPS 会话',
    );
    if (!mounted) return;
    if (shared) {
      AppDialogs.showSuccess('已打开分享面板');
      return;
    }
    // 分享不可用（无宿主 / 未覆盖）：退化为复制 CSV 到剪贴板。
    try {
      await Clipboard.setData(ClipboardData(text: content));
      if (mounted) AppDialogs.showInfo('已复制会话 CSV 到剪贴板');
    } catch (error) {
      debugPrint('[PerfMonitor] 导出 FPS 会话失败: $error');
      if (mounted) AppDialogs.showError('导出失败，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final recorder = _recorder;
    final recording = recorder.isRecording;
    return Card(
      margin: AppSpacing.allLG,
      child: Padding(
        padding: AppSpacing.allLG,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            perfSectionHeader(context, TablerIcons.activity, 'FPS 会话录制'),
            const SizedBox(height: AppSpacing.md),
            _livePanel(context, recorder, recording),
            const SizedBox(height: AppSpacing.md),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                key: const Key('perf_fps_record_toggle'),
                onPressed: _toggle,
                icon: Icon(
                  recording
                      ? TablerIcons.player_stop
                      : TablerIcons.player_record,
                  size: AppTypography.iconSM,
                ),
                label: Text(recording ? '停止录制' : '开始录制'),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            _sessionsPanel(context),
          ],
        ),
      ),
    );
  }

  /// 实时状态面板（时长 / 当前 FPS / 样本数）。
  Widget _livePanel(
    BuildContext context,
    FpsSessionRecorder recorder,
    bool recording,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final elapsedMs = recorder.elapsed.inMilliseconds;
    final fps = recorder.currentFps;
    return Container(
      key: const Key('perf_fps_record_live'),
      width: double.infinity,
      padding: AppSpacing.allMD,
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allMD,
      ),
      child: recording
          ? Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.sm,
              children: [
                perfMetric(
                  context,
                  '时长',
                  '${(elapsedMs / 1000).toStringAsFixed(1)} 秒',
                ),
                perfMetric(
                  context,
                  '当前 FPS',
                  fps == null ? '—' : fps.toStringAsFixed(1),
                ),
                perfMetric(context, '样本数', '${recorder.sampleCount}'),
              ],
            )
          : Text(
              '未录制。点击「开始录制」按 1 秒/次采样系统帧率。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
    );
  }

  /// 最近会话列表面板。
  Widget _sessionsPanel(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      key: const Key('perf_fps_sessions'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '最近会话',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_loading)
          const Row(
            children: [
              AppLoading(size: AppLoadingSize.small),
              SizedBox(width: AppSpacing.md),
              Expanded(child: Text('读取中…')),
            ],
          )
        else if (_sessions.isEmpty)
          Text(
            '暂无会话（点击「开始录制」并停止后在此查看）',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          for (final session in _sessions) _sessionTile(context, session),
      ],
    );
  }

  Widget _sessionTile(BuildContext context, FpsSession session) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = session.label.isEmpty ? 'FPS 会话' : session.label;
    // Scene-parity 指标（复用 fps_analysis 纯函数；阈值取自 scene_thresholds）。
    final fluency = fpsFluencyRatio(session.samples);
    final hot = highTempRatio(session.temperatures);
    final metaParts = <String>[
      if (session.mode.isNotEmpty) '模式 ${session.mode}',
      if (session.viewSize.isNotEmpty) '视图 ${session.viewSize}',
    ];
    final subtitle = StringBuffer()
      ..write('${formatFpsSessionDuration(session.durationMs)} · ')
      ..write('avg ${session.avg.toStringAsFixed(1)} · ')
      ..write('min ${session.min.toStringAsFixed(1)} · ')
      ..write('max ${session.max.toStringAsFixed(1)} · ')
      ..write('${session.sampleCount} 样本')
      ..write('\n流畅度 ')
      ..write(
        _sceneRatioPercent(fluency, hasSamples: session.samples.isNotEmpty),
      )
      ..write(' · 高温占比 ')
      ..write(
        _sceneRatioPercent(hot, hasSamples: session.temperatures.isNotEmpty),
      )
      ..write(' · 功耗 ${_scenePowerText(session.avgPower)}');
    if (metaParts.isNotEmpty) {
      subtitle.write('\n${metaParts.join(' · ')}');
    }
    return ListTile(
      key: Key('perf_fps_session_${session.id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        TablerIcons.chart_line,
        size: AppTypography.iconMD,
        color: scheme.primary,
      ),
      title: Text(label, style: theme.textTheme.bodyMedium),
      subtitle: Text(
        subtitle.toString(),
        maxLines: metaParts.isEmpty ? 2 : 3,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      onTap: () => _showSessionDetail(session),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: Key('perf_fps_session_export_${session.id}'),
            tooltip: '导出 CSV',
            icon: const Icon(TablerIcons.download),
            onPressed: () => _export(session),
          ),
          IconButton(
            key: Key('perf_fps_session_delete_${session.id}'),
            tooltip: '删除',
            icon: const Icon(TablerIcons.trash),
            onPressed: () => _delete(session),
          ),
        ],
      ),
    );
  }

  /// 会话详情弹层：完整展示 Scene-parity 指标 + 既有统计。
  Future<void> _showSessionDetail(FpsSession session) {
    final label = session.label.isEmpty ? 'FPS 会话' : session.label;
    final fluency = fpsFluencyRatio(session.samples);
    final hot = highTempRatio(session.temperatures);
    return AppSheet.showCustom<void>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: label,
        subtitle: 'FPS 会话详情',
        icon: const Icon(TablerIcons.chart_line),
        content: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              perfKv(
                sheetContext,
                '模式',
                session.mode.isEmpty ? '未记录' : session.mode,
              ),
              perfKv(
                sheetContext,
                '视图尺寸',
                session.viewSize.isEmpty ? '未记录' : session.viewSize,
              ),
              perfKv(sheetContext, '平均功耗', _scenePowerText(session.avgPower)),
              perfKv(
                sheetContext,
                '流畅度',
                _sceneRatioPercent(
                  fluency,
                  hasSamples: session.samples.isNotEmpty,
                ),
              ),
              perfKv(
                sheetContext,
                '高温占比',
                _sceneRatioPercent(
                  hot,
                  hasSamples: session.temperatures.isNotEmpty,
                ),
              ),
              const Divider(height: AppSpacing.lg),
              perfKv(
                sheetContext,
                '时长',
                formatFpsSessionDuration(session.durationMs),
              ),
              perfKv(sheetContext, '平均帧率', session.avg.toStringAsFixed(1)),
              perfKv(sheetContext, '最低帧率', session.min.toStringAsFixed(1)),
              perfKv(sheetContext, '最高帧率', session.max.toStringAsFixed(1)),
              perfKv(sheetContext, '样本数', '${session.sampleCount}'),
            ],
          ),
        ),
      ),
    );
  }
}

// ==================== 最近报告 ====================

/// 最近报告条目（报告元信息 + 近似字节大小）。
class _ReportEntry {
  const _ReportEntry(this.report, this.sizeBytes);

  final SavedPerfReport report;
  final int sizeBytes;
}

/// 报告条目操作。
enum _RecentReportAction { view, share, copy }

/// 最近报告列表卡：列出已保存报告（时间 + 文件名 + 大小），支持查看 / 分享 /
/// 复制 / 删除（滑动或菜单）与「全部清除」。
class _RecentReportsCard extends ConsumerStatefulWidget {
  const _RecentReportsCard();

  @override
  ConsumerState<_RecentReportsCard> createState() => _RecentReportsCardState();
}

class _RecentReportsCardState extends ConsumerState<_RecentReportsCard> {
  List<_ReportEntry> _entries = const <_ReportEntry>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = ref.read(perfReportStoreProvider);
    var entries = const <_ReportEntry>[];
    try {
      final reports = await store.listReports();
      final built = <_ReportEntry>[];
      for (final report in reports) {
        final content = await store.readReport(report.path);
        built.add(
          _ReportEntry(
            report,
            content == null ? 0 : utf8.encode(content).length,
          ),
        );
      }
      entries = built;
    } catch (error) {
      debugPrint('[PerfMonitor] 读取最近报告失败: $error');
    }
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: AppSpacing.allLG,
      child: Padding(
        padding: AppSpacing.allLG,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  TablerIcons.history,
                  size: AppTypography.iconMD,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '最近报告',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: AppTypography.weightSemiBold,
                    ),
                  ),
                ),
                if (_entries.isNotEmpty)
                  TextButton(
                    key: const Key('perf_reports_clear_all'),
                    onPressed: _clearAll,
                    child: const Text('全部清除'),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (_loading)
              const Row(
                children: [
                  AppLoading(size: AppLoadingSize.small),
                  SizedBox(width: AppSpacing.md),
                  Expanded(child: Text('读取中…')),
                ],
              )
            else if (_entries.isEmpty)
              Text(
                '暂无报告（开启自动导出或点击右上角「导出报告」后在此查看）',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              Column(
                children: [
                  for (final entry in _entries) _reportTile(context, entry),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _reportTile(BuildContext context, _ReportEntry entry) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = entry.report;
    final ts = report.timestamp.millisecondsSinceEpoch;
    return Dismissible(
      key: ValueKey<String>('perf_report_dismiss_$ts'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: AppSpacing.onlyHorizontalLG,
        color: scheme.errorContainer,
        child: Icon(
          TablerIcons.trash,
          size: AppTypography.iconMD,
          color: scheme.onErrorContainer,
        ),
      ),
      confirmDismiss: (_) => _confirmDelete(report),
      onDismissed: (_) => _delete(report),
      child: ListTile(
        key: Key('perf_report_$ts'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          report.format == PerfReportFormat.json
              ? TablerIcons.braces
              : TablerIcons.table,
          size: AppTypography.iconMD,
          color: scheme.primary,
        ),
        title: Text(
          _formatReportTime(report.timestamp),
          style: theme.textTheme.bodyMedium,
        ),
        subtitle: Text(
          '${report.fileName} · ${perfBytesHuman(entry.sizeBytes.toDouble())}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        onTap: () => _openActions(report),
        trailing: PopupMenuButton<String>(
          key: Key('perf_report_menu_$ts'),
          onSelected: (value) {
            switch (value) {
              case 'view':
                _openActions(report);
              case 'delete':
                _deleteWithConfirm(report);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem<String>(value: 'view', child: Text('查看 / 分享')),
            PopupMenuItem<String>(value: 'delete', child: Text('删除')),
          ],
        ),
      ),
    );
  }

  Future<bool> _confirmDelete(SavedPerfReport report) async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除报告？',
      message: '将删除 ${report.fileName}，此操作无法撤销。',
      confirmText: '删除',
      isDangerous: true,
    );
    return ok ?? false;
  }

  Future<void> _deleteWithConfirm(SavedPerfReport report) async {
    if (await _confirmDelete(report)) await _delete(report);
  }

  Future<void> _delete(SavedPerfReport report) async {
    final ok = await ref
        .read(perfReportStoreProvider)
        .deleteReport(report.path);
    if (!mounted) return;
    if (ok) {
      AppDialogs.showInfo('已删除报告');
    } else {
      AppDialogs.showError('删除报告失败');
    }
    await _load();
  }

  Future<void> _clearAll() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清除全部报告？',
      message: '将删除最近报告中的全部文件，此操作无法撤销。',
      confirmText: '全部清除',
      isDangerous: true,
    );
    if (ok != true || !mounted) return;
    final store = ref.read(perfReportStoreProvider);
    for (final entry in _entries) {
      await store.deleteReport(entry.report.path);
    }
    if (!mounted) return;
    AppDialogs.showInfo('已清除全部报告');
    await _load();
  }

  Future<void> _openActions(SavedPerfReport report) async {
    final action = await AppSheet.showCustom<_RecentReportAction>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: '报告操作',
        subtitle: report.fileName,
        icon: const Icon(TablerIcons.file_description),
        content: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('perf_report_view'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(TablerIcons.eye),
                title: const Text('查看'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_RecentReportAction.view),
              ),
              const Divider(height: 1),
              ListTile(
                key: const Key('perf_report_share'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(TablerIcons.share),
                title: const Text('分享'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_RecentReportAction.share),
              ),
              const Divider(height: 1),
              ListTile(
                key: const Key('perf_report_copy'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(TablerIcons.copy),
                title: const Text('复制'),
                onTap: () =>
                    Navigator.of(sheetContext).pop(_RecentReportAction.copy),
              ),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    final store = ref.read(perfReportStoreProvider);
    final content = await store.readReport(report.path);
    if (!mounted) return;
    if (content == null) {
      AppDialogs.showError('报告已不存在');
      await _load();
      return;
    }
    switch (action) {
      case _RecentReportAction.view:
        await _showContent(report, content);
      case _RecentReportAction.copy:
        try {
          await Clipboard.setData(ClipboardData(text: content));
        } catch (error) {
          debugPrint('[PerfMonitor] 复制报告失败: $error');
        }
        if (mounted) AppDialogs.showSuccess('报告已复制到剪贴板');
      case _RecentReportAction.share:
        final ok = await PerfExportService.instance.shareReport(
          path: report.path,
          content: content,
          mimeType: report.format.mimeType,
          title: '分享性能报告',
        );
        if (!mounted) return;
        if (ok) {
          AppDialogs.showSuccess('已打开分享面板');
        } else {
          AppDialogs.showInfo('已保存到 ${report.path}');
        }
    }
  }

  Future<void> _showContent(SavedPerfReport report, String content) {
    return AppSheet.showCustom<void>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: '报告内容',
        subtitle:
            '${report.fileName} · ${report.format.extension.toUpperCase()}',
        icon: const Icon(TablerIcons.file_description),
        content: Material(
          type: MaterialType.transparency,
          child: SelectableText(
            content,
            style: Theme.of(sheetContext).textTheme.bodySmall,
          ),
        ),
      ),
    );
  }
}

/// 时间 → `yyyy-MM-dd HH:mm:ss`（本地时区，零依赖）。
String _formatReportTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

/// 比率（`[0, 1]`）→ 百分比串（`0.667` → `67%`）；无有效样本时为 `—`。
String _sceneRatioPercent(double ratio, {required bool hasSamples}) =>
    hasSamples ? '${(ratio * 100).round()}%' : '—';

/// 平均功耗（W）→ 保留两位小数的展示串（如 `1.25 W`）。
String _scenePowerText(double watts) => '${watts.toStringAsFixed(2)} W';
