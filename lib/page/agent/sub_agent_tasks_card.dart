/// 聊天内「子 Agent 任务卡片」。
///
/// `delegateTasks` 的结果原先只是一行工具胶囊（“子 Agent 完成”），用户看不到
/// 具体派出了哪些子任务、哪个成功哪个失败。本卡片从
/// `message.toolArgs['tasks']` 还原任务列表，并用 `message.toolResult` 里的
/// `- agent / name: 结果` 行逐个对齐状态，点击卡片可在统一底部弹层里查看完整
/// 原始结果。
library;

import 'dart:convert';

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';

import 'sub_agent_session_page.dart';
import 'widgets/expandable_section.dart';

/// 子 Agent 任务卡片：标题 + 每个子任务一行（状态 / agent / 名称 / 任务 / 结果）。
///
/// 只处理 [AgentToolType.subagent] 消息；其他类型返回空组件，便于在工具
/// 分支里无条件插入。每个任务行可点击进入对应子 Agent 的完整会话。
class SubAgentTasksCard extends StatelessWidget {
  const SubAgentTasksCard({
    super.key,
    required this.message,
    this.onOpenSession,
  });

  /// 子 Agent 工具消息（`delegateTasks`）。
  final AgentMessage message;

  /// 打开某个子会话；默认 push [SubAgentSessionPage]。
  ///
  /// [live] 表示任务仍在运行，会话页会边跑边刷新。
  final void Function(BuildContext context, String sessionId, bool live)?
  onOpenSession;

  /// 卡片 key（供列表缓存/测试定位）。
  static Key cardKey(String messageId) =>
      ValueKey<String>('sub-agent-card-$messageId');

  @override
  Widget build(BuildContext context) {
    if (message.toolType != AgentToolType.subagent) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tasks = _parseTasks(message.toolArgs);
    final results = _parseResults(message.toolResult);
    final sessions = <int, String>{
      ..._parseSessions(message.toolResult),
      ...?message.subAgentSessions,
    };
    final isRunning = message.toolStatus == AgentToolStatus.running;
    final rows = _buildRows(
      tasks: tasks,
      results: results,
      sessions: sessions,
      isRunning: isRunning,
      rawResult: message.toolResult,
    );
    final hasFailure =
        message.toolStatus == AgentToolStatus.error ||
        rows.any((row) => row.status == _TaskStatus.failed);

    return GestureDetector(
      onTap: () => openDetail(context, message),
      child: Container(
        key: cardKey(message.id),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: AppRadius.allMD,
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(
              context,
              taskCount: tasks.length,
              isRunning: isRunning,
              hasFailure: hasFailure,
            ),
            if (rows.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  _fallbackSummary(message.toolResult) ?? '没有可显示的子任务',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: _TaskRows(
                  rows: rows,
                  onOpenSession: onOpenSession ?? _openSession,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required int taskCount,
    required bool isRunning,
    required bool hasFailure,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColor = hasFailure ? scheme.error : scheme.primary;
    final statusLabel = isRunning ? '执行中' : (hasFailure ? '失败' : '完成');

    return Row(
      children: [
        Icon(
          TablerIcons.users,
          size: AppTypography.iconMD,
          color: scheme.primary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          '子 Agent',
          style: theme.textTheme.labelMedium?.copyWith(
            color: scheme.primary,
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          '$taskCount 个任务',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const Spacer(),
        if (isRunning)
          const SizedBox(
            width: AppTypography.iconXS,
            height: AppTypography.iconXS,
            child: AppLoading(size: AppLoadingSize.small),
          )
        else
          Icon(
            hasFailure ? TablerIcons.alert_circle : TablerIcons.circle_check,
            size: AppTypography.iconXS,
            color: statusColor,
          ),
        const SizedBox(width: AppSpacing.xs),
        Text(
          statusLabel,
          style: theme.textTheme.labelSmall?.copyWith(
            color: statusColor,
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Icon(
          TablerIcons.chevron_right,
          size: AppTypography.iconXS,
          color: scheme.onSurfaceVariant,
        ),
      ],
    );
  }

  /// 默认打开子会话页。
  static void _openSession(BuildContext context, String sessionId, bool live) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SubAgentSessionPage(sessionId: sessionId, live: live),
      ),
    );
  }

  /// 打开统一底部弹层查看完整原始结果。
  static Future<void> openDetail(
    BuildContext context,
    AgentMessage message,
  ) async {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final raw = (message.toolResult ?? '').trim();
    final detail = (message.toolDetail ?? '').trim();
    final text = raw.isNotEmpty
        ? raw
        : (detail.isNotEmpty ? detail : '暂无子 Agent 结果');

    await AppSheet.show<void>(
      context: context,
      title: '子 Agent',
      subtitle: '${_parseTasks(message.toolArgs).length} 个任务',
      icon: const Icon(TablerIcons.users),
      iconColor: scheme.primary,
      contentPadding: AppSpacing.onlyHorizontalXL,
      content: SelectableText(text, style: theme.textTheme.bodySmall),
      actions: [
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: text));
            AppDialogs.showSuccess('子 Agent 结果已复制到剪贴板');
          },
          icon: const Icon(TablerIcons.copy, size: AppTypography.iconSM),
          label: const Text('复制'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 解析（纯函数）
// ---------------------------------------------------------------------------

/// 单个子任务（来自 `toolArgs['tasks']`）。
class _SubAgentTaskItem {
  const _SubAgentTaskItem({required this.agent, this.name, required this.task});

  final String agent;
  final String? name;
  final String task;

  /// 与 [SubAgentBatchResult.toText] 的行标题保持一致：`agent / name`。
  String get label {
    final name = this.name?.trim();
    return name == null || name.isEmpty ? agent : '$agent / $name';
  }
}

/// 单行结果（来自 `toolResult` 的 `- label: body`）。
class _SubAgentResultItem {
  const _SubAgentResultItem({required this.label, required this.body});

  final String label;
  final String body;

  bool get failed => body.startsWith('失败');
}

/// 任务行渲染模型（任务 + 对齐到的结果）。
class _SubAgentRow {
  const _SubAgentRow({
    required this.label,
    required this.task,
    required this.status,
    this.summary,
    this.sessionId,
  });

  final String label;
  final String task;
  final _TaskStatus status;
  final String? summary;

  /// 对应子会话 ID（旧结果/落库失败时为 null）。
  final String? sessionId;
}

enum _TaskStatus { running, done, failed, waiting }

/// 解析 `tasks` 参数：兼容 List、JSON 字符串、对象包装与损坏/缺失数据。
List<_SubAgentTaskItem> _parseTasks(Map<String, dynamic>? args) {
  final raw = args?['tasks'];
  Object? decoded = raw;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return const [];
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const [];
    }
  }
  if (decoded is Map) {
    final map = decoded.map((key, value) => MapEntry(key.toString(), value));
    final nested = map['tasks'];
    if (nested != null) return _parseTasks({'tasks': nested});
    if (map.containsKey('agent') || map.containsKey('task')) {
      decoded = [map];
    } else {
      final values = map.values.whereType<Map>().toList();
      if (values.isNotEmpty && values.length == map.length) decoded = values;
    }
  }
  if (decoded is! List) return const [];

  final tasks = <_SubAgentTaskItem>[];
  for (final entry in decoded) {
    if (entry is! Map) continue;
    final agent = entry['agent']?.toString().trim() ?? '';
    final name = entry['name']?.toString().trim() ?? '';
    final task = entry['task']?.toString().trim() ?? '';
    if (agent.isEmpty && name.isEmpty && task.isEmpty) continue;
    tasks.add(
      _SubAgentTaskItem(
        agent: agent.isEmpty ? '子 Agent' : agent,
        name: name.isEmpty ? null : name,
        task: task,
      ),
    );
  }
  return tasks;
}

/// 解析结果文本的行：`- researcher / sources: ok`。
///
/// 跳过头部 `[子 Agent] …` 与 `- …（其余 n 个任务省略）`。
List<_SubAgentResultItem> _parseResults(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  final results = <_SubAgentResultItem>[];
  for (final line in raw.split('\n')) {
    final text = line.trim();
    if (!text.startsWith('- ')) continue;
    final body = text.substring(2).trim();
    if (body.isEmpty || body.startsWith('…')) continue;

    var index = body.indexOf(': ');
    if (index <= 0) {
      final cn = body.indexOf('：');
      index = cn > 0 ? cn : -1;
    }
    if (index <= 0) {
      results.add(_SubAgentResultItem(label: '', body: body));
      continue;
    }
    final label = body.substring(0, index).trim();
    final detail = body.substring(index + 1).trim();
    if (detail.isEmpty) continue;
    results.add(_SubAgentResultItem(label: label, body: detail));
  }
  return results;
}

/// 按 `agent / name` 对齐；名称缺失时退化为 `agent` 对齐。
///
/// [used] 记录已消费的结果下标，避免同一 agent 的两个任务共用一行结果。
_SubAgentResultItem? _matchResult(
  _SubAgentTaskItem task,
  List<_SubAgentResultItem> results,
  Set<int> used,
) {
  for (var i = 0; i < results.length; i++) {
    if (used.contains(i)) continue;
    if (results[i].label == task.label) {
      used.add(i);
      return results[i];
    }
  }
  final agent = task.agent.toLowerCase();
  for (var i = 0; i < results.length; i++) {
    if (used.contains(i)) continue;
    final label = results[i].label.toLowerCase();
    if (label == agent || label.split(' / ').first.trim() == agent) {
      used.add(i);
      return results[i];
    }
  }
  return null;
}

List<_SubAgentRow> _buildRows({
  required List<_SubAgentTaskItem> tasks,
  required List<_SubAgentResultItem> results,
  required Map<int, String> sessions,
  required bool isRunning,
  required String? rawResult,
}) {
  final used = <int>{};
  final fallback = _fallbackSummary(rawResult);
  final rows = <_SubAgentRow>[];
  for (var i = 0; i < tasks.length; i++) {
    final task = tasks[i];
    final match = _matchResult(task, results, used);
    final _TaskStatus status;
    if (match != null) {
      status = match.failed ? _TaskStatus.failed : _TaskStatus.done;
    } else if (isRunning) {
      status = _TaskStatus.running;
    } else {
      status = _TaskStatus.waiting;
    }
    rows.add(
      _SubAgentRow(
        label: task.label,
        task: task.task,
        status: status,
        summary:
            match?.body ?? (status == _TaskStatus.waiting ? fallback : null),
        sessionId: sessions[i],
      ),
    );
  }
  return rows;
}

/// 解析 `toText(includeSessions: true)` 的会话索引块：
/// `#0: ses_xxx` → `{0: 'ses_xxx'}`。
Map<int, String> _parseSessions(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const {};
  final sessions = <int, String>{};
  var inBlock = false;
  for (final line in raw.split('\n')) {
    final text = line.trim();
    if (text == '[子 Agent 会话]') {
      inBlock = true;
      continue;
    }
    if (!inBlock) continue;
    if (text.isEmpty) continue;
    if (!text.startsWith('#')) break;
    final index = text.indexOf(':');
    if (index <= 1) continue;
    final seq = int.tryParse(text.substring(1, index).trim());
    final id = text.substring(index + 1).trim();
    if (seq == null || id.isEmpty) continue;
    sessions[seq] = id;
  }
  return sessions;
}

/// 首个结果行（用于任务与结果行无法对齐时的摘要兜底）。
String? _fallbackSummary(String? raw) {
  if (raw == null) return null;
  for (final line in raw.split('\n')) {
    final text = line.trim();
    if (text.isEmpty) continue;
    if (text.startsWith('- ')) {
      final body = text.substring(2).trim();
      if (body.isNotEmpty && !body.startsWith('…')) return body;
      continue;
    }
    if (text.startsWith('[子 Agent]')) continue;
    if (text == '[子 Agent 会话]') break;
    if (text.startsWith('#')) continue;
    return text;
  }
  return null;
}

// ---------------------------------------------------------------------------
// 任务行列表（可展开/折叠）
// ---------------------------------------------------------------------------

/// 默认展示前 [collapsedCount] 个任务，其余折叠。
class _TaskRows extends StatefulWidget {
  const _TaskRows({required this.rows, required this.onOpenSession});

  final List<_SubAgentRow> rows;
  final void Function(BuildContext context, String sessionId, bool live)?
  onOpenSession;

  static const int collapsedCount = 3;

  @override
  State<_TaskRows> createState() => _TaskRowsState();
}

class _TaskRowsState extends State<_TaskRows> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rows = widget.rows;
    final hasOverflow = rows.length > _TaskRows.collapsedCount;
    final baseRows = rows
        .take(hasOverflow ? _TaskRows.collapsedCount : rows.length)
        .toList(growable: false);
    final extraRows = hasOverflow
        ? rows.skip(_TaskRows.collapsedCount).toList(growable: false)
        : const <_SubAgentRow>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < baseRows.length; i++) ...[
          if (i > 0) _buildDivider(scheme),
          _buildRow(context, baseRows[i]),
        ],
        if (hasOverflow)
          ExpandableSection(
            expanded: _expanded,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in extraRows) ...[
                  _buildDivider(scheme),
                  _buildRow(context, row),
                ],
              ],
            ),
          ),
        if (hasOverflow)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: AppSpacing.xs,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: scheme.primary,
              ),
              icon: ExpandableChevron(
                expanded: _expanded,
                size: AppTypography.iconXS,
                color: scheme.primary,
              ),
              label: Text(
                _expanded ? '收起' : '展开全部（${rows.length} 个）',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildDivider(ColorScheme scheme) => Divider(
    height: 1,
    thickness: 1,
    color: scheme.outlineVariant.withValues(alpha: 0.5),
  );

  Widget _buildRow(BuildContext context, _SubAgentRow row) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failed = row.status == _TaskStatus.failed;
    final running = row.status == _TaskStatus.running;
    final taskColor = failed ? scheme.error : scheme.primary;
    final statusText = switch (row.status) {
      _TaskStatus.running => '运行中',
      _TaskStatus.done => '完成',
      _TaskStatus.failed => '失败',
      _TaskStatus.waiting => '未返回',
    };

    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppTypography.iconXS + 2,
            height: AppTypography.iconXS + 2,
            child: Center(
              child: running
                  ? const AppLoading(size: AppLoadingSize.small)
                  : Icon(
                      failed
                          ? TablerIcons.alert_circle
                          : TablerIcons.circle_check,
                      size: AppTypography.iconXS,
                      color: taskColor,
                    ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        row.label,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: taskColor,
                          fontWeight: AppTypography.weightSemiBold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      statusText,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: failed ? scheme.error : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (row.task.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      row.task,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurface,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (row.summary != null && row.summary!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      row.summary!,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: failed ? scheme.error : scheme.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          if (row.sessionId != null) ...[
            const SizedBox(width: AppSpacing.xs),
            Tooltip(
              message: '查看子 Agent 对话',
              child: Icon(
                TablerIcons.message_circle,
                size: AppTypography.iconXS,
                color: scheme.primary,
              ),
            ),
          ],
        ],
      ),
    );

    final sessionId = row.sessionId;
    if (sessionId == null) return content;
    final live = row.status == _TaskStatus.running;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: AppRadius.allSM,
        onTap: () => widget.onOpenSession?.call(context, sessionId, live),
        child: content,
      ),
    );
  }
}
