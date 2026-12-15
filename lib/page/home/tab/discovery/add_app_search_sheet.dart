// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import 'discovery_channels.dart';
import 'discovery_queries.dart';
import 'search_channel.dart';

/// 添加应用搜索内容（嵌入统一底部弹层 [AppSheetScaffold]）
/// 直接搜索，下方渠道多选（默认 F-Droid，记忆选中）
class DiscoveryAddAppSearchSheet extends StatefulWidget {
  /// 可选搜索渠道（Dart 渠道 + Rust 脚本通道包的轻量描述）
  final List<SearchChannelOption> channels;

  /// 初始选中的渠道 codes
  final List<String> initialSelectedCodes;

  /// 单渠道搜索回调（发现页控制器按 code 路由到 lane / ChannelManager）
  final Future<List<AppSummary>> Function(String code, String keyword) onSearch;

  /// 保存到渠道回调（返回类型化结果）
  final Future<SearchSaveOutcome> Function(String code, AppSummary appInfo)
      onSaveToChannel;

  /// 选中渠道变化回调（持久化）
  final Future<void> Function(List<String> codes) onSelectionChanged;

  const DiscoveryAddAppSearchSheet({
    super.key,
    required this.channels,
    required this.initialSelectedCodes,
    required this.onSearch,
    required this.onSaveToChannel,
    required this.onSelectionChanged,
  });

  @override
  State<DiscoveryAddAppSearchSheet> createState() =>
      _DiscoveryAddAppSearchSheetState();
}

class _DiscoveryAddAppSearchSheetState
    extends State<DiscoveryAddAppSearchSheet> {
  late final Set<String> _selectedCodes;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  /// 搜索结果：应用 + 来源渠道 code
  final List<(AppSummary, String)> _results = [];

  bool _searching = false;
  bool _searched = false;
  String? _searchError;
  Timer? _debounce;

  /// 搜索请求序号：切换渠道/新输入/清空时递增，忽略过期响应
  int _searchSeq = 0;

  /// 已保存到渠道的应用 key（code:appId）
  final Set<String> _savedKeys = {};

  /// 正在保存的 key（支持多个条目并发保存）
  final Set<String> _savingKeys = {};

  /// 渠道 code → 展示名（来自选择器选项；lane 通道包名为准）
  late final Map<String, String> _channelNames = {
    for (final option in widget.channels) option.code: option.name,
  };

  @override
  void initState() {
    super.initState();
    // 初始选中 = 记忆的选中（过滤无效渠道）；
    // 为空时优先默认 fdroid，否则取第一个可用渠道。
    final validCodes = widget.channels.map((c) => c.code).toSet();
    final initial =
        widget.initialSelectedCodes.where(validCodes.contains).toSet();
    if (initial.isNotEmpty) {
      _selectedCodes = initial;
    } else if (validCodes.contains('fdroid')) {
      _selectedCodes = {'fdroid'};
    } else if (widget.channels.isNotEmpty) {
      _selectedCodes = {widget.channels.first.code};
    } else {
      _selectedCodes = <String>{};
    }
    // 首帧后再请求焦点，避免弹层切换动画期间强制弹出键盘造成跳动。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 切换渠道选中
  void _toggleChannel(String code) {
    setState(() {
      if (!_selectedCodes.remove(code)) {
        _selectedCodes.add(code);
      }
    });
    // 持久化选中
    widget.onSelectionChanged(_selectedCodes.toList());
    // 有搜索词则重新搜索（作废旧请求）
    final keyword = _searchController.text.trim();
    if (keyword.isNotEmpty) {
      _debounce?.cancel();
      _doSearch(keyword);
    }
  }

  /// 防抖搜索
  void _onKeywordChanged(String value) {
    _debounce?.cancel();
    // 新输入立即使进行中的旧请求过期，避免旧结果覆盖新搜索。
    _searchSeq++;
    final keyword = value.trim();
    if (keyword.isEmpty) {
      if (!mounted) return;
      setState(() {
        _results.clear();
        _searching = false;
        _searched = false;
        _searchError = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      _doSearch(keyword);
    });
  }

  /// 提交搜索：立即执行并收起键盘
  void _onSubmitted(String value) {
    _debounce?.cancel();
    _focusNode.unfocus();
    final keyword = value.trim();
    if (keyword.isEmpty) {
      _clearResults();
      return;
    }
    _doSearch(keyword);
  }

  /// 清除搜索词并重置结果状态
  void _clearSearch() {
    _debounce?.cancel();
    _searchSeq++;
    _searchController.clear();
    setState(() {
      _results.clear();
      _searching = false;
      _searched = false;
      _searchError = null;
    });
    _focusNode.requestFocus();
  }

  /// 清空结果但不改动输入框内容（用于空关键词提交）
  void _clearResults() {
    _searchSeq++;
    if (!mounted) return;
    setState(() {
      _results.clear();
      _searching = false;
      _searched = false;
      _searchError = null;
    });
  }

  /// 并行搜索所有选中渠道，聚合结果
  Future<void> _doSearch(String keyword) async {
    final seq = ++_searchSeq;
    final channels = widget.channels
        .where((c) => _selectedCodes.contains(c.code))
        .toList();
    if (channels.isEmpty) {
      if (!mounted) return;
      setState(() {
        _results.clear();
        _searching = false;
        _searched = true;
        _searchError = null;
      });
      return;
    }

    setState(() {
      _searching = true;
      _searched = true;
      _searchError = null;
    });

    final outcomes = await Future.wait(
      channels.map((channel) async {
        final code = channel.code;
        try {
          final apps = await widget.onSearch(code, keyword);
          return (code, apps, false);
        } catch (e) {
          appLog.error('_AddAppSearchSheet: 搜索 $code 失败 - $e');
          return (code, const <AppSummary>[], true);
        }
      }),
    );

    // 过期响应（切换渠道/新输入/清空均已递增序号）直接丢弃。
    if (!mounted || seq != _searchSeq) return;

    // 按搜索词相似度排序（名称/包名完全匹配 > 前缀 > 包含 > 描述包含）
    final kw = keyword.toLowerCase();
    final scored = <({AppSummary app, String code, int score})>[];
    var failedCount = 0;
    for (final (code, apps, failed) in outcomes) {
      if (failed) failedCount++;
      for (final app in apps) {
        scored.add((
          app: app,
          code: code,
          score: scoreDiscoverySearchResult(app, kw),
        ));
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    final newResults = <(AppSummary, String)>[
      for (final item in scored) (item.app, item.code),
    ];

    final String? searchError;
    if (failedCount == 0) {
      searchError = null;
    } else if (failedCount >= channels.length) {
      searchError = '搜索失败，请稍后重试';
    } else {
      searchError = '部分渠道搜索失败，结果可能不完整';
    }

    setState(() {
      _results
        ..clear()
        ..addAll(newResults);
      _searching = false;
      _searchError = searchError;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return AppSheetScaffold(
      title: '搜索应用',
      icon: const Icon(TablerIcons.search),
      headerTrailing: IconButton(
        tooltip: '关闭',
        icon: const Icon(TablerIcons.x),
        onPressed: () => Navigator.of(context).pop(),
      ),
      showHandle: true,
      maxHeightFactor: 0.85,
      scrollable: false,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 渠道多选
          SizedBox(
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: widget.channels.map((channel) {
                  final code = channel.code;
                  final selected = _selectedCodes.contains(code);
                  return Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: FilterChip(
                      avatar: Icon(
                        discoveryChannelIconForCode(code),
                        size: AppTypography.iconSM,
                        color: selected
                            ? scheme.onSecondaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                      label: Text(_channelName(code)),
                      selected: selected,
                      onSelected: (_) => _toggleChannel(code),
                      visualDensity: VisualDensity.compact,
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
          const Divider(height: 1),

          // 搜索输入框
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: TextField(
              controller: _searchController,
              focusNode: _focusNode,
              onChanged: _onKeywordChanged,
              onSubmitted: _onSubmitted,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '输入应用名称或包名搜索',
                prefixIcon: const Icon(TablerIcons.search),
                suffixIcon: IconButton(
                  tooltip: '清除',
                  icon: const Icon(TablerIcons.x),
                  onPressed: _clearSearch,
                ),
                filled: true,
                fillColor: scheme.surfaceContainerHighest,
                border: const OutlineInputBorder(
                  borderRadius: AppRadius.allMD,
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  vertical: AppSpacing.md,
                ),
              ),
            ),
          ),

          if (!_searching && _searchError != null && _results.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Icon(
                    TablerIcons.alert_circle_filled,
                    size: AppTypography.iconSM,
                    color: scheme.error,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      _searchError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          if (!_searching && _searched && _results.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.xs,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '共 ${_results.length} 个结果',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),

          // 搜索结果
          Flexible(
            child: _buildResultArea(context),
          ),
        ],
      ),
    );
  }

  /// 结果区域
  Widget _buildResultArea(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_searching) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.xxl),
        child: Center(
          child: AppLoading(size: AppLoadingSize.medium),
        ),
      );
    }

    if (!_searched) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xxxl),
        child: Center(
          child: Text(
            '输入关键词，搜索所选渠道的应用',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    if (_results.isEmpty) {
      final error = _searchError;
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xxxl),
        child: Center(
          child: Text(
            error ?? '未找到相关应用',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: error != null ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      itemCount: _results.length,
      itemBuilder: (context, index) {
        final (app, code) = _results[index];
        final rowScheme = Theme.of(context).colorScheme;
        final rowTextTheme = Theme.of(context).textTheme;
        return ListTile(
          leading: AppIcon(
            url: app.icon,
            width: 40,
            height: 40,
            borderRadius: AppRadius.sm,
          ),
          // 标题行：应用名 + 渠道标签（渠道名始终可见，不被截断）
          title: Row(
            children: [
              Flexible(
                child: Text(
                  app.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: rowTextTheme.bodyLarge,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: rowScheme.secondaryContainer,
                  borderRadius: AppRadius.allXS,
                ),
                child: Text(
                  _channelName(code),
                  style: rowTextTheme.labelSmall?.copyWith(
                    color: rowScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
          subtitle: app.des.isNotEmpty
              ? Text(
                  app.des,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: rowTextTheme.bodySmall?.copyWith(
                    color: rowScheme.onSurfaceVariant,
                  ),
                )
              : null,
          trailing: _buildSaveButton(context, code, app),
        );
      },
    );
  }

  /// 保存按钮：保存到渠道数据库（不直接入库首页）
  Widget _buildSaveButton(BuildContext context, String code, AppSummary app) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final key = '$code:${app.appId}';
    final saved = _savedKeys.contains(key);
    final saving = _savingKeys.contains(key);

    if (saved) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              TablerIcons.circle_check_filled,
              size: AppTypography.iconMD,
              color: scheme.primary,
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              '已添加',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.primary,
                fontWeight: AppTypography.weightMedium,
              ),
            ),
          ],
        ),
      );
    }

    return FilledButton.tonal(
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
      ),
      onPressed: saving ? null : () => _saveToChannel(code, app),
      child: saving
          ? const AppLoading(size: AppLoadingSize.small)
          : const Text('添加'),
    );
  }

  /// 保存到渠道（保存搜索结果，供后续入库）
  Future<void> _saveToChannel(String code, AppSummary app) async {
    final key = '$code:${app.appId}';
    if (_savingKeys.contains(key)) return;
    setState(() => _savingKeys.add(key));

    final channelName = _channelName(code);
    SearchSaveOutcome outcome;
    try {
      outcome = await widget.onSaveToChannel(code, app);
    } catch (e) {
      appLog.error('_AddAppSearchSheet: 保存 $key 失败 - $e');
      if (!mounted) return;
      setState(() => _savingKeys.remove(key));
      AppDialogs.showError(
        '${app.name} 保存到$channelName失败：$e',
        title: '添加失败',
      );
      return;
    }
    if (!mounted) return;

    switch (outcome) {
      case SearchSaved():
        setState(() {
          _savingKeys.remove(key);
          _savedKeys.add(key);
        });
        AppDialogs.showSuccess(
          '${app.name} 已保存，可到渠道列表中选择入库',
          title: '已添加到$channelName',
        );
      case SearchSaveFailed(:final message):
        setState(() => _savingKeys.remove(key));
        AppDialogs.showError(
          '${app.name} 保存到$channelName失败：$message',
          title: '添加失败',
        );
    }
  }

  /// 渠道名称：优先选择器选项名，否则复用发现页统一映射。
  String _channelName(String code) {
    final optionName = _channelNames[code];
    if (optionName != null && optionName.isNotEmpty) return optionName;
    return discoveryChannelName(code, manager: ChannelManager.instance);
  }
}
