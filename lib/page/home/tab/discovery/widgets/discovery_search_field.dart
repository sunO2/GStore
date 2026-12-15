// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

/// 发现页搜索框（独立 StatefulWidget：输入防抖 250ms，仅局部刷新清除按钮）。
class DiscoverySearchField extends StatefulWidget {
  /// 外部当前生效的关键词（来自 DiscoveryState.searchKeyword）。
  final String keyword;

  /// 防抖后/立即清空时回调，由页面转调 logic.setSearchKeyword。
  final ValueChanged<String> onKeywordChanged;

  /// 搜索提示文案（可体现当前渠道范围）。
  final String hintText;

  const DiscoverySearchField({
    super.key,
    required this.keyword,
    required this.onKeywordChanged,
    this.hintText = '搜索应用...',
  });

  @override
  State<DiscoverySearchField> createState() => _DiscoverySearchFieldState();
}

class _DiscoverySearchFieldState extends State<DiscoverySearchField> {
  static const Duration _debounceDuration = Duration(milliseconds: 250);

  late final TextEditingController _controller;
  Timer? _debounce;
  late String _lastExternalKeyword;
  bool _hasText = false;
  bool _syncingExternal = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.keyword);
    _lastExternalKeyword = widget.keyword;
    _hasText = widget.keyword.isNotEmpty;
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant DiscoverySearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final external = widget.keyword;
    if (external != _lastExternalKeyword && external != _controller.text) {
      _debounce?.cancel();
      _syncingExternal = true;
      _controller.value = TextEditingValue(
        text: external,
        selection: TextSelection.collapsed(offset: external.length),
      );
      _syncingExternal = false;
      _hasText = external.isNotEmpty;
    }
    _lastExternalKeyword = external;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (_syncingExternal) return;
    final hasText = _controller.text.isNotEmpty;
    if (hasText != _hasText && mounted) {
      setState(() => _hasText = hasText);
    }
  }

  void _handleChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      // 空关键词立即同步清除，不等防抖。
      widget.onKeywordChanged('');
      return;
    }
    _debounce = Timer(_debounceDuration, () {
      if (!mounted) return;
      widget.onKeywordChanged(value);
    });
  }

  void _handleSubmitted(String value) {
    _debounce?.cancel();
    widget.onKeywordChanged(value.trim().isEmpty ? '' : value);
    FocusScope.of(context).unfocus();
  }

  void _clear() {
    _debounce?.cancel();
    _controller.clear();
    widget.onKeywordChanged('');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: AppSpacing.allLG,
      child: Semantics(
        label: widget.hintText,
        child: TextField(
          controller: _controller,
          onChanged: _handleChanged,
          onSubmitted: _handleSubmitted,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: widget.hintText,
            hintStyle: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
            prefixIcon: Icon(
              TablerIcons.search,
              color: scheme.onSurfaceVariant,
            ),
            suffixIcon: _hasText
                ? IconButton(
                    tooltip: '清除搜索',
                    icon: const Icon(TablerIcons.x),
                    onPressed: _clear,
                  )
                : null,
            border: OutlineInputBorder(
              // 胶囊形搜索框（与 AI 输入栏/悬浮导航胶囊风格统一）
              borderRadius: BorderRadius.circular(AppRadius.circle),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.circle),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.circle),
              borderSide: BorderSide.none,
            ),
            filled: true,
            // 半透明填充（透出磨砂质感，随主题变化）
            fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
            contentPadding: AppSpacing.allMD,
          ),
        ),
      ),
    );
  }
}
