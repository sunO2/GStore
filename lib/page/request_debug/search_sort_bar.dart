/// 「请求调试」各分区共用的搜索框 + 排序菜单（plan todo 15）。
///
/// 纯展示组件：不自持查询状态，由分区注入 [controller] / [query] / [sort] 并
/// 回传变更。搜索输入带短防抖（默认 150ms），清空与键盘提交立即生效；排序
/// 走紧凑 [PopupMenuButton]；颜色 / 字号全取主题令牌。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/request_debug/debug_search.dart';

/// 分区搜索 + 排序条。
class DebugSearchSortBar extends StatefulWidget {
  const DebugSearchSortBar({
    super.key,
    required this.sectionId,
    required this.hint,
    required this.query,
    required this.sort,
    required this.onQueryChanged,
    required this.onSortChanged,
    this.controller,
    this.padding,
    this.debounce = const Duration(milliseconds: 150),
  });

  /// 分区 id 前缀，用于生成稳定测试键（`<id>-search` / `<id>-sort`）。
  final String sectionId;

  /// 搜索框提示文案。
  final String hint;

  /// 当前查询串（用于显示清除按钮）。
  final String query;

  /// 当前排序。
  final DebugSortOrder sort;

  /// 查询变更回调（含清除）。输入经过 [debounce] 防抖后触发。
  final ValueChanged<String> onQueryChanged;

  /// 排序变更回调。
  final ValueChanged<DebugSortOrder> onSortChanged;

  /// 可选外部控制器（便于分区测试注入 / 清空）。
  final TextEditingController? controller;

  /// 可选外边距。
  final EdgeInsetsGeometry? padding;

  /// 输入防抖时长；`Duration.zero` 表示不防抖。
  final Duration debounce;

  @override
  State<DebugSearchSortBar> createState() => _DebugSearchSortBarState();
}

class _DebugSearchSortBarState extends State<DebugSearchSortBar> {
  Timer? _debounce;
  String _pending = '';
  TextEditingController? _fallbackController;
  late bool _hasInput;

  TextEditingController? get _effectiveController =>
      widget.controller ?? _fallbackController;

  @override
  void initState() {
    super.initState();
    _hasInput = widget.query.trim().isNotEmpty;
    if (widget.controller == null) {
      _fallbackController = TextEditingController();
    }
  }

  @override
  void didUpdateWidget(covariant DebugSearchSortBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != oldWidget.query) {
      _hasInput = widget.query.trim().isNotEmpty;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _fallbackController?.dispose();
    super.dispose();
  }

  void _emitImmediately(String value) {
    _debounce?.cancel();
    _debounce = null;
    widget.onQueryChanged(value);
  }

  void _handleChanged(String value) {
    final hasInput = value.trim().isNotEmpty;
    if (hasInput != _hasInput) {
      setState(() => _hasInput = hasInput);
    }
    _debounce?.cancel();
    // 清空立即生效，避免用户等待防抖计时结束。
    if (!hasInput || widget.debounce <= Duration.zero) {
      _emitImmediately(value);
      return;
    }
    _pending = value;
    _debounce = Timer(widget.debounce, () {
      _debounce = null;
      if (!mounted) return;
      widget.onQueryChanged(_pending);
    });
  }

  void _clear() {
    _debounce?.cancel();
    _debounce = null;
    _effectiveController?.clear();
    if (_hasInput) {
      setState(() => _hasInput = false);
    }
    widget.onQueryChanged('');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasQuery = _hasInput || widget.query.trim().isNotEmpty;
    return Padding(
      padding:
          widget.padding ??
          const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
      child: Row(
        children: [
          Expanded(
            child: AppTextField(
              key: Key('${widget.sectionId}-search'),
              controller: _effectiveController,
              hint: widget.hint,
              prefixIcon: TablerIcons.search,
              suffixIcon: hasQuery ? TablerIcons.x : null,
              onSuffixIconPressed: hasQuery ? _clear : null,
              textInputAction: TextInputAction.search,
              onChanged: _handleChanged,
              onSubmitted: _emitImmediately,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          PopupMenuButton<DebugSortOrder>(
            key: Key('${widget.sectionId}-sort'),
            tooltip: '排序',
            icon: Icon(
              TablerIcons.arrows_sort,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            initialValue: widget.sort,
            onSelected: widget.onSortChanged,
            itemBuilder: (_) => [
              for (final order in DebugSortOrder.values)
                PopupMenuItem<DebugSortOrder>(
                  key: Key('${widget.sectionId}-sort-${order.wire}'),
                  value: order,
                  child: Text(order.label),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
