import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/agent/agent_cookie_audit.dart';
import 'package:gstore/core/core.dart';

/// 凭证边界审计页（P1 Cookie 发送判定记录）。
///
/// 只展示域名与判定结果，不展示任何 Cookie 值；用于回答
/// “这次请求到底带没带登录态、为什么带 / 为什么没带”。
///
/// 支持按携带状态 / 判定原因筛选，并可把**当前筛选结果**导出为 JSON
/// （复制或另存文件，仅含判定元数据）。
class AgentCookieAuditPage extends StatefulWidget {
  const AgentCookieAuditPage({super.key});

  @override
  State<AgentCookieAuditPage> createState() => _AgentCookieAuditPageState();
}

class _AgentCookieAuditPageState extends State<AgentCookieAuditPage> {
  static const String _attachAll = 'all';
  static const String _attachOn = 'attached';
  static const String _attachOff = 'detached';
  static const String _attachPending = 'pending';

  List<AgentCookieAuditEntry> _entries = const <AgentCookieAuditEntry>[];
  bool _loading = true;
  bool _exporting = false;

  /// 携带状态筛选：全部 / 已携带 / 未携带 / 需确认。
  String _attachFilter = _attachAll;

  /// 判定原因筛选；null 表示全部原因。
  String? _reasonFilter;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final entries = await AgentCookieAudit.load();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
      // 记录可能被清空：筛选项里已不存在的原因自动回退为全部。
      if (_reasonFilter != null && !_reasons.contains(_reasonFilter)) {
        _reasonFilter = null;
      }
    });
  }

  Future<void> _clear() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清空凭证边界审计？',
      message: '只会删除域名与判定记录，不影响已授权域名和登录态。',
      confirmText: '清空',
      isDangerous: true,
    );
    if (ok != true) return;
    await AgentCookieAudit.clear();
    await _load();
  }

  // ========== 筛选 ==========

  /// 当前数据里出现过的判定原因（按首次出现顺序，去重）。
  List<String> get _reasons {
    final seen = <String>{};
    final reasons = <String>[];
    for (final entry in _entries) {
      if (entry.reason.isEmpty) continue;
      if (seen.add(entry.reason)) reasons.add(entry.reason);
    }
    return reasons;
  }

  bool _matchesAttach(AgentCookieAuditEntry entry) => switch (_attachFilter) {
        _attachOn => entry.attach,
        _attachOff => !entry.attach,
        // 与列表徽标一致：需确认但尚未确认。
        _attachPending => entry.requiresConfirmation && !entry.confirmed,
        _ => true,
      };

  List<AgentCookieAuditEntry> get _filtered => <AgentCookieAuditEntry>[
        for (final entry in _entries)
          if (_matchesAttach(entry) &&
              (_reasonFilter == null || entry.reason == _reasonFilter))
            entry,
      ];

  bool get _hasFilter => _attachFilter != _attachAll || _reasonFilter != null;

  void _resetFilters() {
    setState(() {
      _attachFilter = _attachAll;
      _reasonFilter = null;
    });
  }

  // ========== 导出 ==========

  Future<void> _export() async {
    final entries = _filtered;
    if (entries.isEmpty) {
      AppDialogs.showWarning('当前筛选没有可导出的记录', title: '无法导出');
      return;
    }
    final action = await AppDialogs.showBottomSheet<_AuditExportAction>(
      title: '导出凭证边界审计',
      children: [
        _exportActionTile(
          context: context,
          icon: TablerIcons.copy,
          label: '复制 JSON（${entries.length} 条）',
          result: _AuditExportAction.copyJson,
        ),
        _exportActionTile(
          context: context,
          icon: TablerIcons.file_code,
          label: '保存 JSON 文件（${entries.length} 条）',
          result: _AuditExportAction.saveJson,
        ),
      ],
    );
    if (action == null) return;
    switch (action) {
      case _AuditExportAction.copyJson:
        await _copyJson(entries);
      case _AuditExportAction.saveJson:
        await _saveJsonFile(entries);
    }
  }

  Future<void> _copyJson(List<AgentCookieAuditEntry> entries) async {
    final json = exportCookieAuditJson(entries);
    try {
      await Clipboard.setData(ClipboardData(text: json));
      AppDialogs.showSuccess(
        '已复制 JSON（${entries.length} 条 · ${json.length} 字符）',
      );
    } catch (error) {
      AppDialogs.showError('复制失败：$error');
    }
  }

  Future<void> _saveJsonFile(List<AgentCookieAuditEntry> entries) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final json = exportCookieAuditJson(entries);
    final fileName = 'cookie_audit_${_exportTimestamp()}.json';
    try {
      final uri = await FilePicker.saveFile(
        dialogTitle: '导出凭证边界审计',
        fileName: fileName,
        bytes: Uint8List.fromList(utf8.encode(json)),
      );
      if (!mounted) return;
      setState(() => _exporting = false);
      if (uri == null) {
        AppDialogs.showSnackbar('已取消导出', title: '已取消');
        return;
      }
      AppDialogs.showSuccess('已导出 $fileName（${entries.length} 条）');
    } catch (error) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppDialogs.showError('导出失败：$error');
    }
  }

  static String _exportTimestamp() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  }

  // ========== 构建 ==========

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filtered = _filtered;
    return Scaffold(
      appBar: AppBar(
        title: const Text('凭证边界审计'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(TablerIcons.refresh),
          ),
          IconButton(
            tooltip: '导出当前筛选结果',
            onPressed:
                (_loading || _exporting || filtered.isEmpty) ? null : _export,
            icon: _exporting
                ? const AppLoading(size: AppLoadingSize.small)
                : const Icon(TablerIcons.download),
          ),
          IconButton(
            tooltip: '清空',
            onPressed: _loading ? null : _clear,
            icon: const Icon(TablerIcons.trash),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: AppLoading())
          : Column(
              children: [
                Padding(
                  padding: AppSpacing.allLG,
                  child: Card(
                    elevation: 0,
                    margin: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      side: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Padding(
                      padding: AppSpacing.allMD,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            TablerIcons.shield_lock,
                            size: AppTypography.iconMD,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              '只记录域名和判定，不记录 Cookie 值。'
                              '每次 httpRequest 是否携带登录态、为什么携带 / 不携带，'
                              '都会记录在这里。',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_entries.isNotEmpty) _buildFilters(context),
                Expanded(
                  child: _entries.isEmpty
                      ? _buildEmpty(context)
                      : filtered.isEmpty
                          ? _buildNoMatch(context)
                          : ListView.separated(
                              padding: AppSpacing.onlyHorizontalLG +
                                  const EdgeInsets.only(bottom: AppSpacing.lg),
                              itemCount: filtered.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: AppSpacing.sm),
                              itemBuilder: (context, index) =>
                                  _AuditTile(entry: filtered[index]),
                            ),
                ),
              ],
            ),
    );
  }

  Widget _buildFilters(BuildContext context) {
    final reasons = _reasons;
    return Column(
      children: [
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: AppSpacing.onlyHorizontalLG,
            children: [
              _attachChip('全部', _attachAll),
              const SizedBox(width: AppSpacing.xs),
              _attachChip('已携带', _attachOn),
              const SizedBox(width: AppSpacing.xs),
              _attachChip('未携带', _attachOff),
              const SizedBox(width: AppSpacing.xs),
              _attachChip('需确认', _attachPending),
              if (_hasFilter) ...[
                const SizedBox(width: AppSpacing.xs),
                TextButton(
                  onPressed: _resetFilters,
                  child: const Text('重置'),
                ),
              ],
            ],
          ),
        ),
        if (reasons.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: AppSpacing.onlyHorizontalLG,
              children: [
                ChoiceChip(
                  label: const Text('全部原因'),
                  selected: _reasonFilter == null,
                  onSelected: (_) => setState(() => _reasonFilter = null),
                ),
                for (final reason in reasons) ...[
                  const SizedBox(width: AppSpacing.xs),
                  ChoiceChip(
                    label: Text(cookieAuditReasonLabel(reason)),
                    selected: _reasonFilter == reason,
                    onSelected: (selected) => setState(
                      () => _reasonFilter = selected ? reason : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _attachChip(String label, String value) {
    return ChoiceChip(
      label: Text(label),
      selected: _attachFilter == value,
      onSelected: (_) => setState(() => _attachFilter = value),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(TablerIcons.shield_lock, size: 48, color: scheme.outline),
          const SizedBox(height: AppSpacing.md),
          Text('还没有审计记录', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'AI 发起 httpRequest 后，这里会记录域名与 Cookie 判定。',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildNoMatch(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(TablerIcons.filter_off, size: 48, color: scheme.outline),
          const SizedBox(height: AppSpacing.md),
          Text('没有匹配的审计记录', style: theme.textTheme.titleSmall),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '换个筛选条件试试。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton(onPressed: _resetFilters, child: const Text('重置筛选')),
        ],
      ),
    );
  }
}

/// 导出动作（底部弹层返回）。
enum _AuditExportAction { copyJson, saveJson }

/// 弹层里的单个操作项（与列表操作弹层风格一致）。
Widget _exportActionTile<T>({
  required BuildContext context,
  required IconData icon,
  required String label,
  required T result,
}) {
  final scheme = Theme.of(context).colorScheme;
  return ListTile(
    contentPadding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.xl,
      vertical: AppSpacing.xs,
    ),
    leading: Icon(icon, color: scheme.primary),
    title: Text(label),
    onTap: () => AppDialogs.popSheet<T>(result),
  );
}

class _AuditTile extends StatelessWidget {
  const _AuditTile({required this.entry});

  final AgentCookieAuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final time = DateTime.fromMillisecondsSinceEpoch(entry.time);

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: AppSpacing.allMD,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  entry.attach ? TablerIcons.cookie : TablerIcons.cookie_off,
                  size: AppTypography.iconSM,
                  color:
                      entry.attach ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    entry.domain.isEmpty ? '-' : entry.domain,
                    style: Theme.of(context).textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  _formatTime(time),
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.xs,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _Badge(
                  label: entry.reasonLabel,
                  background: scheme.secondaryContainer,
                  foreground: scheme.onSecondaryContainer,
                ),
                _Badge(
                  label: entry.attach ? '已携带' : '未携带',
                  background: entry.attach
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  foreground: entry.attach
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
                if (entry.confirmed)
                  _Badge(
                    label: '已确认',
                    background: scheme.tertiaryContainer,
                    foreground: scheme.onTertiaryContainer,
                  )
                else if (entry.requiresConfirmation)
                  _Badge(
                    label: '需确认',
                    background: scheme.errorContainer,
                    foreground: scheme.onErrorContainer,
                  )
                else
                  _Badge(
                    label: '无需确认',
                    background: scheme.surfaceContainerHighest,
                    foreground: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _formatTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        label,
        style:
            Theme.of(context).textTheme.labelSmall?.copyWith(color: foreground),
      ),
    );
  }
}
