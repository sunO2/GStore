// ignore_for_file: deprecated_member_use
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import 'discovery_queries.dart';
import 'search_channel.dart';

/// 添加应用搜索 Bottom Sheet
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

class _DiscoveryAddAppSearchSheetState extends State<DiscoveryAddAppSearchSheet> {
  late final Set<String> _selectedCodes;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  /// 搜索结果：应用 + 来源渠道 code
  final List<(AppSummary, String)> _results = [];

  bool _searching = false;
  bool _searched = false;
  Timer? _debounce;

  /// 已保存到渠道的应用 key（code:appId）
  final Set<String> _savedKeys = {};

  /// 正在保存的 key
  String? _savingKey;

  /// 渠道 code → 展示名（来自选择器选项；lane 通道包名为准）
  late final Map<String, String> _channelNames = {
    for (final option in widget.channels) option.code: option.name,
  };

  @override
  void initState() {
    super.initState();
    // 初始选中 = 记忆的选中（过滤无效渠道），空则默认 fdroid
    final validCodes = widget.channels.map((c) => c.code).toSet();
    final initial = widget.initialSelectedCodes.where(validCodes.contains).toSet();
    _selectedCodes = initial.isNotEmpty ? initial : {'fdroid'};
    _focusNode.requestFocus();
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
    // 有搜索词则重新搜索
    if (_searchController.text.trim().isNotEmpty) {
      _doSearch(_searchController.text.trim());
    }
  }

  /// 防抖搜索
  void _onKeywordChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      final keyword = value.trim();
      if (keyword.isEmpty) {
        setState(() {
          _results.clear();
          _searched = false;
        });
        return;
      }
      _doSearch(keyword);
    });
  }

  /// 搜索所有选中渠道，聚合结果
  Future<void> _doSearch(String keyword) async {
    final channels = widget.channels
        .where((c) => _selectedCodes.contains(c.code))
        .toList();
    if (channels.isEmpty) {
      setState(() {
        _results.clear();
        _searched = true;
      });
      return;
    }

    setState(() {
      _searching = true;
      _searched = true;
    });

    final newResults = <(AppSummary, String)>[];
    for (final channel in channels) {
      final code = channel.code;
      try {
        final apps = await widget.onSearch(code, keyword);
        for (final app in apps) {
          newResults.add((app, code));
        }
      } catch (e) {
        appLog.error('_AddAppSearchSheet: 搜索 $code 失败 - $e');
      }
    }

    // 按搜索词相似度排序（名称/包名完全匹配 > 前缀 > 包含 > 描述包含）
    final kw = keyword.toLowerCase();
    newResults.sort((a, b) =>
        scoreDiscoverySearchResult(b.$1, kw) -
        scoreDiscoverySearchResult(a.$1, kw));

    if (!mounted) return;
    setState(() {
      _results
        ..clear()
        ..addAll(newResults);
      _searching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 拖动指示器
            Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            // 标题
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  const Icon(TablerIcons.search, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    '搜索应用',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(TablerIcons.x),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),

            // 渠道多选
            SizedBox(
              width: double.infinity,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: widget.channels.map((channel) {
                    final code = channel.code;
                    final selected = _selectedCodes.contains(code);
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        avatar: Icon(
                          _channelIcon(code),
                          size: 16,
                          color: selected ? scheme.onSecondaryContainer : null,
                        ),
                        label: Text(channel.name),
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
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: TextField(
                controller: _searchController,
                focusNode: _focusNode,
                onChanged: _onKeywordChanged,
                onSubmitted: (value) {
                  final keyword = value.trim();
                  if (keyword.isNotEmpty) _doSearch(keyword);
                },
                decoration: InputDecoration(
                  hintText: '输入应用名称或包名搜索',
                  prefixIcon: const Icon(TablerIcons.search),
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),

            // 搜索结果
            Flexible(
              child: _buildResultArea(context),
            ),
          ],
        ),
      ),
    );
  }

  /// 结果区域
  Widget _buildResultArea(BuildContext context) {
    if (_searching) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: AppLoading(size: AppLoadingSize.medium),
      );
    }

    if (!_searched) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(
          child: Text('输入关键词，搜索所选渠道的应用'),
        ),
      );
    }

    if (_results.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: Text('未找到相关应用')),
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      itemCount: _results.length,
      itemBuilder: (context, index) {
        final (app, code) = _results[index];
        final scheme = Theme.of(context).colorScheme;
        return ListTile(
            leading: app.icon.isNotEmpty
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: CachedNetworkImage(
                      imageUrl: app.icon,
                      width: 40,
                      height: 40,
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          _defaultAppIcon(context),
                    ),
                  )
                : _defaultAppIcon(context),
            // 标题行：应用名 + 渠道标签（渠道名始终可见，不被截断）
            title: Row(
              children: [
                Flexible(
                  child: Text(
                    app.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _channelName(code),
                    style: TextStyle(
                      fontSize: 10,
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w500,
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
                  )
                : null,
            trailing: _buildSaveButton(code, app),
          );
        },
    );
  }

  /// 保存按钮：保存到渠道数据库（不直接入库首页）
  Widget _buildSaveButton(String code, AppSummary app) {
    final key = '$code:${app.appId}';
    final saved = _savedKeys.contains(key);
    final saving = _savingKey == key;

    if (saved) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(TablerIcons.circle_check_filled, size: 16, color: Colors.green),
            SizedBox(width: 4),
            Text('已添加', style: TextStyle(fontSize: 13)),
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
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Text('添加'),
    );
  }

  /// 保存到渠道（保存搜索结果，供后续入库）
  Future<void> _saveToChannel(String code, AppSummary app) async {
    final key = '$code:${app.appId}';
    setState(() => _savingKey = key);
    final outcome = await widget.onSaveToChannel(code, app);
    if (!mounted) return;
    setState(() {
      _savingKey = null;
      switch (outcome) {
        case SearchSaved():
          _savedKeys.add(key);
          AppDialogs.showSuccess(
            '${app.name} 已保存，可到渠道列表中选择入库',
            title: '已添加到${_channelName(code)}',
          );
        case SearchSaveFailed(:final message):
          AppDialogs.showError(
            '${app.name} 保存到${_channelName(code)}失败：$message',
            title: '添加失败',
          );
      }
    });
  }

  /// 默认应用图标
  Widget _defaultAppIcon(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Icon(TablerIcons.brand_android, color: Colors.grey),
    );
  }

  /// 渠道名称
  String _channelName(String code) {
    switch (ChannelType.fromCode(code)) {
      case ChannelType.localDb:
        return '本地数据库';
      case ChannelType.gstore:
        return 'GStore';
      case ChannelType.github:
        return 'GitHub';
      case ChannelType.http:
        return 'HTTP API';
      case ChannelType.vivo:
        return 'vivo';
      case ChannelType.fdroid:
        return 'F-Droid';
      case ChannelType.custom:
        return '自定义';
      case null:
        // 脚本渠道 / Rust 通道包：优先选择器提供的展示名（lane 包名），
        // 其次 Dart 渠道名，缺失回退 code
        final optionName = _channelNames[code];
        if (optionName != null && optionName.isNotEmpty) return optionName;
        return ChannelManager.instance.getChannelByKey(code)?.info.name ?? code;
    }
  }

  /// 渠道图标
  IconData _channelIcon(String code) {
    switch (ChannelType.fromCode(code)) {
      case ChannelType.localDb:
        return TablerIcons.database;
      case ChannelType.gstore:
        return TablerIcons.database;
      case ChannelType.github:
        return TablerIcons.code;
      case ChannelType.http:
        return TablerIcons.cloud_filled;
      case ChannelType.vivo:
        return TablerIcons.device_mobile;
      case ChannelType.fdroid:
        return TablerIcons.brand_android;
      case ChannelType.custom:
        return TablerIcons.apps_filled;
      case null:
        // 脚本渠道
        return TablerIcons.apps_filled;
    }
  }
}
