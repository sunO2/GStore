/// 「请求调试」响应 diff 视图（plan todo 18）。
///
/// 对两条历史响应快照的 Body 文本做按行 diff 并高亮：新增行用
/// `primaryContainer`、删除行用 `errorContainer`、未变行无色。无历史（两个
/// 快照均为空）时展示空态。
///
/// 顶部工具栏提供新增 / 删除行数摘要、复制 diff 与上一个 / 下一个差异跳转。
///
/// 设计约束：颜色 / 字号全取主题令牌（[Theme.of] / [AppTypography]），零硬编码。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_motion.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/request_debug/request_debug.dart';

/// 两条响应快照的按行 diff 视图。
class ResponseDiffView extends StatefulWidget {
  const ResponseDiffView({super.key, this.before, this.after});

  /// 「旧」侧快照（`null` = 无历史）。
  final DebugResponseSnapshot? before;

  /// 「新」侧快照（`null` = 无历史）。
  final DebugResponseSnapshot? after;

  @override
  State<ResponseDiffView> createState() => _ResponseDiffViewState();
}

class _ResponseDiffViewState extends State<ResponseDiffView> {
  final ScrollController _scrollController = ScrollController();

  List<DiffLine> _lines = const <DiffLine>[];
  List<int> _changedIndices = const <int>[];
  int _addedCount = 0;
  int _removedCount = 0;
  int _diffCursor = -1;

  bool get _hasHistory => widget.before != null || widget.after != null;

  /// 单行估算高度（`AppTypography.code` 行高 + 上下 padding），用于跳转估算。
  static const double _estimatedLineExtent =
      AppTypography.sizeSM * AppTypography.heightNormal + AppSpacing.xs * 2;

  @override
  void initState() {
    super.initState();
    _recompute();
  }

  @override
  void didUpdateWidget(covariant ResponseDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.before != widget.before || oldWidget.after != widget.after) {
      _recompute();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _recompute() {
    final lines = diffResponseLines(
      widget.before?.bodyText,
      widget.after?.bodyText,
    );
    _lines = lines;
    var added = 0;
    var removed = 0;
    final changed = <int>[];
    for (var i = 0; i < lines.length; i++) {
      switch (lines[i].kind) {
        case DiffLineKind.added:
          added++;
          changed.add(i);
        case DiffLineKind.removed:
          removed++;
          changed.add(i);
        case DiffLineKind.unchanged:
          break;
      }
    }
    _addedCount = added;
    _removedCount = removed;
    _changedIndices = changed;
    if (_diffCursor >= changed.length) _diffCursor = changed.isEmpty ? -1 : 0;
  }

  String get _copyText {
    final buffer = StringBuffer();
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i];
      final sign = switch (line.kind) {
        DiffLineKind.added => '+',
        DiffLineKind.removed => '-',
        DiffLineKind.unchanged => ' ',
      };
      if (i > 0) buffer.write('\n');
      buffer.write('$sign${line.text}');
    }
    return buffer.toString();
  }

  Future<void> _copyDiff() async {
    await Clipboard.setData(ClipboardData(text: _copyText));
    if (!mounted) return;
    AppDialogs.showSuccess('已复制 diff');
  }

  void _jump(int delta) {
    if (_changedIndices.isEmpty) return;
    setState(() {
      if (delta > 0) {
        _diffCursor = _diffCursor < 0
            ? 0
            : (_diffCursor + 1) % _changedIndices.length;
      } else {
        _diffCursor = _diffCursor <= 0
            ? _changedIndices.length - 1
            : _diffCursor - 1;
      }
    });
    final lineIndex = _changedIndices[_diffCursor];
    if (!_scrollController.hasClients) return;
    final target = (lineIndex * _estimatedLineExtent).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: AppMotion.fast,
      curve: AppMotion.standard,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasHistory) return _empty(context);
    if (_lines.isEmpty) return _empty(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildToolbar(context),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            key: const Key('response-diff-list'),
            controller: _scrollController,
            // 水平内边距由骨架内容卡片统一提供（8 + 12 = 20）。
            padding: AppSpacing.onlyVerticalSM,
            itemCount: _lines.length,
            itemBuilder: (context, index) =>
                _buildLine(context, _lines[index], index),
          ),
        ),
      ],
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final position = _diffCursor < 0 ? 0 : _diffCursor + 1;
    return Padding(
      // 水平内边距由骨架内容卡片统一提供（8 + 12 = 20）。
      padding: AppSpacing.onlyVerticalSM,
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _summaryChip(
                  context,
                  key: const Key('response-diff-added-count'),
                  text: '+$_addedCount 新增',
                  background: scheme.primaryContainer,
                  foreground: scheme.onPrimaryContainer,
                ),
                _summaryChip(
                  context,
                  key: const Key('response-diff-removed-count'),
                  text: '-$_removedCount 删除',
                  background: scheme.errorContainer,
                  foreground: scheme.onErrorContainer,
                ),
                Text(
                  '$position/${_changedIndices.length}',
                  key: const Key('response-diff-position'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('response-diff-prev'),
            tooltip: '上一个差异',
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: _changedIndices.isEmpty ? null : () => _jump(-1),
          ),
          IconButton(
            key: const Key('response-diff-next'),
            tooltip: '下一个差异',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: _changedIndices.isEmpty ? null : () => _jump(1),
          ),
          IconButton(
            key: const Key('response-diff-copy'),
            tooltip: '复制 diff',
            icon: const Icon(Icons.copy_rounded),
            onPressed: _copyDiff,
          ),
        ],
      ),
    );
  }

  Widget _summaryChip(
    BuildContext context, {
    required Key key,
    required String text,
    required Color background,
    required Color foreground,
  }) {
    final theme = Theme.of(context);
    return Container(
      key: key,
      padding: AppSpacing.horizontalSM_verticalXS,
      decoration: BoxDecoration(
        color: background,
        borderRadius: AppRadius.allSM,
      ),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: foreground,
          fontWeight: AppTypography.weightSemiBold,
        ),
      ),
    );
  }

  Widget _buildLine(BuildContext context, DiffLine line, int index) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (
      Color? background,
      Color foreground,
      String sign,
    ) = switch (line.kind) {
      DiffLineKind.added => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        '+',
      ),
      DiffLineKind.removed => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        '-',
      ),
      DiffLineKind.unchanged => (null, scheme.onSurface, ' '),
    };
    return Container(
      key: Key('response-diff-${line.kind.name}-$index'),
      color: background,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppSpacing.lg,
            child: Text(
              sign,
              style: AppTypography.code.copyWith(
                color: foreground,
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              line.text.isEmpty ? ' ' : line.text,
              style: AppTypography.code.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      key: const Key('response-diff-empty'),
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.compare_arrows,
              size: AppTypography.iconXXXL,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('无可对比的历史响应', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '至少发送两次请求后，才能对比两条历史响应。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
