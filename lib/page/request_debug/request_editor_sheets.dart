/// 请求编辑器的专用底部弹层：网络选项、KV 行编辑、批量编辑、生成代码。
///
/// 从 `request_editor_page.dart` 拆出，保持原有 Key、交互与安全确认语义
/// （跳过 TLS 校验仍需危险确认）。
library;

// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_sheet.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/request_debug/request_debug.dart';

/// 每请求网络选项值对象（弹层结果）。
class RequestEditorNetworkOptions {
  const RequestEditorNetworkOptions({
    required this.timeoutMs,
    required this.followRedirects,
    required this.useCookieJar,
    required this.skipTlsVerify,
    this.httpDns,
  });

  final int timeoutMs;
  final bool followRedirects;
  final bool useCookieJar;
  final bool skipTlsVerify;

  /// 每请求 HTTPDNS 域名映射；`null` = 未配置（走系统 DNS）。
  final DebugHttpDnsConfig? httpDns;
}

/// HTTPDNS 映射编辑行（域名 + 可选 IPv4 / IPv6）。
class _HttpDnsRow {
  _HttpDnsRow({String domain = '', String ipv4 = '', String ipv6 = ''})
    : domainCtrl = TextEditingController(text: domain),
      ipv4Ctrl = TextEditingController(text: ipv4),
      ipv6Ctrl = TextEditingController(text: ipv6);

  final TextEditingController domainCtrl;
  final TextEditingController ipv4Ctrl;
  final TextEditingController ipv6Ctrl;

  void dispose() {
    domainCtrl.dispose();
    ipv4Ctrl.dispose();
    ipv6Ctrl.dispose();
  }
}

/// 网络选项弹层（统一底部弹层骨架）。
///
/// 「跳过 TLS 证书校验」为危险开关：开启前必须经
/// [AppDialogs.showConfirmSheet] 且 `isDangerous: true` 确认，取消则保持严格。
class RequestEditorNetworkOptionsSheet extends StatefulWidget {
  const RequestEditorNetworkOptionsSheet({super.key, required this.initial});

  final RequestEditorNetworkOptions initial;

  @override
  State<RequestEditorNetworkOptionsSheet> createState() =>
      _RequestEditorNetworkOptionsSheetState();
}

class _RequestEditorNetworkOptionsSheetState
    extends State<RequestEditorNetworkOptionsSheet> {
  late final TextEditingController _timeout;
  late bool _followRedirects;
  late bool _useCookieJar;
  late bool _skipTlsVerify;
  late bool _httpDnsEnabled;
  final List<_HttpDnsRow> _httpDnsRows = <_HttpDnsRow>[];
  String? _timeoutError;
  String? _httpDnsError;

  @override
  void initState() {
    super.initState();
    _timeout = TextEditingController(text: widget.initial.timeoutMs.toString());
    _followRedirects = widget.initial.followRedirects;
    _useCookieJar = widget.initial.useCookieJar;
    _skipTlsVerify = widget.initial.skipTlsVerify;
    final httpDns = widget.initial.httpDns;
    _httpDnsEnabled = httpDns?.enabled ?? false;
    for (final entry in httpDns?.entries ?? const <DebugHttpDnsEntry>[]) {
      _httpDnsRows.add(
        _HttpDnsRow(
          domain: entry.domain,
          ipv4: entry.ipv4 ?? '',
          ipv6: entry.ipv6 ?? '',
        ),
      );
    }
  }

  @override
  void dispose() {
    _timeout.dispose();
    for (final row in _httpDnsRows) {
      row.dispose();
    }
    super.dispose();
  }

  void _addHttpDnsRow() {
    setState(() {
      _httpDnsError = null;
      _httpDnsRows.add(_HttpDnsRow());
    });
  }

  void _clearHttpDnsError() {
    if (_httpDnsError != null) setState(() => _httpDnsError = null);
  }

  void _removeHttpDnsRow(int index) {
    final removed = _httpDnsRows.removeAt(index);
    setState(() => _httpDnsError = null);
    // 等本帧重建（TextField 卸载）后再释放 controller，避免退场帧引用已释放对象。
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  /// 校验并收集 HTTPDNS 映射；返回错误文案（合法返回 `null`）。
  String? _collectHttpDnsEntries(List<DebugHttpDnsEntry> out) {
    out.clear();
    final seen = <String>{};
    for (var i = 0; i < _httpDnsRows.length; i++) {
      final row = _httpDnsRows[i];
      final domain = row.domainCtrl.text.trim();
      final ipv4 = row.ipv4Ctrl.text.trim();
      final ipv6 = row.ipv6Ctrl.text.trim();
      if (domain.isEmpty && ipv4.isEmpty && ipv6.isEmpty) continue;
      final label = '第 ${i + 1} 条映射';
      final domainError = validateDebugHttpDnsDomain(domain);
      if (domainError != null) return '$label：$domainError';
      final normalized = normalizeDebugHttpDnsDomain(domain);
      if (!seen.add(normalized)) return '$label：域名重复（$normalized）';
      if (ipv4.isEmpty && ipv6.isEmpty) {
        return '$label：至少填写一个 IPv4 或 IPv6';
      }
      final v4Error = validateDebugHttpDnsIpv4(ipv4);
      if (v4Error != null) return '$label：$v4Error';
      final v6Error = validateDebugHttpDnsIpv6(ipv6);
      if (v6Error != null) return '$label：$v6Error';
      out.add(
        DebugHttpDnsEntry(
          domain: normalized,
          ipv4: ipv4.isEmpty ? null : ipv4,
          ipv6: ipv6.isEmpty ? null : ipv6,
        ),
      );
    }
    if (_httpDnsEnabled && out.isEmpty) {
      return '启用 HTTPDNS 前请至少添加一条域名映射';
    }
    return null;
  }

  int? _parseTimeout() {
    final value = int.tryParse(_timeout.text.trim());
    if (value == null || value <= 0) return null;
    return value;
  }

  Future<void> _toggleSkipTls(bool value) async {
    if (!value) {
      setState(() => _skipTlsVerify = false);
      return;
    }
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '跳过 TLS 证书校验？',
      message:
          '跳过校验会接受自签名 / 无效证书，仅应临时用于你信任的调试目标，'
          '存在中间人攻击风险。此设置只对当前请求生效。',
      confirmText: '仍要跳过',
      cancelText: '取消',
      isDangerous: true,
    );
    if (!mounted) return;
    if (confirmed == true) setState(() => _skipTlsVerify = true);
  }

  void _confirm() {
    final timeoutMs = _parseTimeout();
    final entries = <DebugHttpDnsEntry>[];
    if (timeoutMs == null) {
      setState(() {
        _timeoutError = '超时必须是大于 0 的整数（毫秒）';
        _httpDnsError = null;
      });
      return;
    }
    final dnsError = _collectHttpDnsEntries(entries);
    if (dnsError != null) {
      setState(() {
        _timeoutError = null;
        _httpDnsError = dnsError;
      });
      return;
    }
    final httpDns = entries.isEmpty
        ? null
        : DebugHttpDnsConfig(enabled: _httpDnsEnabled, entries: entries);
    Navigator.of(context).pop(
      RequestEditorNetworkOptions(
        timeoutMs: timeoutMs,
        followRedirects: _followRedirects,
        useCookieJar: _useCookieJar,
        skipTlsVerify: _skipTlsVerify,
        httpDns: httpDns,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showHttpDnsRows = _httpDnsEnabled || _httpDnsRows.isNotEmpty;
    return AppSheetScaffold(
      title: '网络选项',
      subtitle: '仅对当前请求生效；默认值无需修改',
      icon: const ColoredAliIcon(icon: TablerIcons.adjustments),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('超时与转发', style: theme.textTheme.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          _buildGroupCard(
            context,
            children: [
              Padding(
                padding: AppSpacing.allMD,
                child: TextField(
                  key: const Key('request-editor-net-timeout'),
                  controller: _timeout,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: '超时（毫秒）',
                    prefixIcon: const Icon(
                      TablerIcons.clock,
                      size: AppTypography.iconMD,
                    ),
                    suffixText: 'ms',
                    border: const OutlineInputBorder(),
                    errorText: _timeoutError,
                  ),
                  onChanged: (_) {
                    if (_timeoutError != null) {
                      setState(() => _timeoutError = null);
                    }
                  },
                ),
              ),
              const Divider(
                height: 1,
                indent: AppSpacing.md,
                endIndent: AppSpacing.md,
              ),
              _buildSwitchTile(
                key: const Key('request-editor-net-follow'),
                icon: TablerIcons.arrows_split,
                title: '跟随重定向',
                value: _followRedirects,
                onChanged: (v) => setState(() => _followRedirects = v),
              ),
              const Divider(
                height: 1,
                indent: AppSpacing.md,
                endIndent: AppSpacing.md,
              ),
              _buildSwitchTile(
                key: const Key('request-editor-net-jar'),
                icon: TablerIcons.cookie,
                title: '使用 Cookie jar',
                value: _useCookieJar,
                onChanged: (v) => setState(() => _useCookieJar = v),
              ),
              const Divider(
                height: 1,
                indent: AppSpacing.md,
                endIndent: AppSpacing.md,
              ),
              _buildSwitchTile(
                key: const Key('request-editor-net-skip-tls'),
                icon: TablerIcons.shield,
                iconColor: _skipTlsVerify
                    ? scheme.error
                    : scheme.onSurfaceVariant,
                title: '跳过 TLS 证书校验',
                subtitle: '危险：仅对当前请求生效',
                subtitleColor: scheme.error,
                value: _skipTlsVerify,
                onChanged: _toggleSkipTls,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: Text('HTTPDNS 域名映射', style: theme.textTheme.titleSmall),
              ),
              if (_httpDnsRows.isNotEmpty)
                Container(
                  padding: AppSpacing.horizontalSM_verticalXS,
                  decoration: BoxDecoration(
                    color: _httpDnsEnabled
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: AppRadius.allSM,
                  ),
                  child: Text(
                    '${_httpDnsRows.length} 条映射',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: _httpDnsEnabled
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                      fontWeight: AppTypography.weightMedium,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _buildGroupCard(
            context,
            children: [
              _buildSwitchTile(
                key: const Key('request-editor-net-httpdns'),
                icon: TablerIcons.world,
                iconColor: _httpDnsEnabled
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
                title: '启用域名映射',
                subtitle: '将域名指向指定 IPv4 / IPv6，保留原域名 Host / SNI / 证书校验',
                value: _httpDnsEnabled,
                onChanged: (value) => setState(() {
                  _httpDnsEnabled = value;
                  _httpDnsError = null;
                  if (value && _httpDnsRows.isEmpty) {
                    _httpDnsRows.add(_HttpDnsRow());
                  }
                }),
              ),
              if (showHttpDnsRows) ...[
                const Divider(
                  height: 1,
                  indent: AppSpacing.md,
                  endIndent: AppSpacing.md,
                ),
                Padding(
                  padding: AppSpacing.allMD,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < _httpDnsRows.length; i++)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: i == _httpDnsRows.length - 1
                                ? 0
                                : AppSpacing.sm,
                          ),
                          child: _buildHttpDnsRow(context, i),
                        ),
                      if (_httpDnsRows.isNotEmpty)
                        const SizedBox(height: AppSpacing.sm),
                      OutlinedButton.icon(
                        key: const Key('request-editor-httpdns-add'),
                        onPressed: _addHttpDnsRow,
                        icon: const Icon(
                          TablerIcons.plus,
                          size: AppTypography.iconSM,
                        ),
                        label: const Text('添加域名映射'),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      _buildHintBox(
                        context,
                        '精确域名优先于通配（*.example.com 仅匹配子域）；同一域名先尝试 '
                        'IPv4，失败再尝试 IPv6；未命中映射时走系统 DNS。',
                      ),
                      if (_httpDnsError != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              TablerIcons.alert_circle,
                              size: AppTypography.iconSM,
                              color: scheme.error,
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                _httpDnsError!,
                                key: const Key('request-editor-httpdns-error'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('request-editor-net-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton(
          key: const Key('request-editor-net-confirm'),
          onPressed: _confirm,
          child: const Text('完成'),
        ),
      ],
    );
  }

  /// 分组卡片容器：统一底色 / 描边 / 圆角，随主题切换。
  Widget _buildGroupCard(
    BuildContext context, {
    required List<Widget> children,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: AppRadius.allMD,
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  /// 统一设置的开关行（保留 [SwitchListTile] 类型供测试读取 value）。
  Widget _buildSwitchTile({
    required Key key,
    required IconData icon,
    Color? iconColor,
    required String title,
    String? subtitle,
    Color? subtitleColor,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        key: key,
        secondary: Icon(
          icon,
          size: AppTypography.iconMD,
          color: iconColor ?? Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        title: Text(title),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color:
                      subtitleColor ??
                      Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
        value: value,
        onChanged: onChanged,
      ),
    );
  }

  Widget _buildHintBox(BuildContext context, String message) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: AppSpacing.allSM,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppRadius.allSM,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            TablerIcons.info_circle,
            size: AppTypography.iconSM,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHttpDnsRow(BuildContext context, int index) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final row = _httpDnsRows[index];
    Widget buildIpv4() => TextField(
      key: Key('request-editor-httpdns-ipv4-$index'),
      controller: row.ipv4Ctrl,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(
        isDense: true,
        labelText: 'IPv4（可选）',
        hintText: '1.2.3.4',
        border: OutlineInputBorder(),
      ),
      onChanged: (_) => _clearHttpDnsError(),
    );
    Widget buildIpv6() => TextField(
      key: Key('request-editor-httpdns-ipv6-$index'),
      controller: row.ipv6Ctrl,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(
        isDense: true,
        labelText: 'IPv6（可选）',
        hintText: '2001:db8::1',
        border: OutlineInputBorder(),
      ),
      onChanged: (_) => _clearHttpDnsError(),
    );
    return Container(
      key: Key('request-editor-httpdns-row-$index'),
      padding: AppSpacing.allSM,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppRadius.allSM,
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                TablerIcons.world,
                size: AppTypography.iconSM,
                color: scheme.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '映射 ${index + 1}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: AppTypography.weightSemiBold,
                  ),
                ),
              ),
              IconButton(
                key: Key('request-editor-httpdns-remove-$index'),
                tooltip: '删除映射',
                icon: Icon(
                  TablerIcons.trash,
                  size: AppTypography.iconMD,
                  color: scheme.error,
                ),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => _removeHttpDnsRow(index),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          TextField(
            key: Key('request-editor-httpdns-domain-$index'),
            controller: row.domainCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '域名',
              hintText: 'api.example.com 或 *.example.com',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => _clearHttpDnsError(),
          ),
          const SizedBox(height: AppSpacing.sm),
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 300) {
                return Column(
                  children: [
                    buildIpv4(),
                    const SizedBox(height: AppSpacing.xs),
                    buildIpv6(),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: buildIpv4()),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: buildIpv6()),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// 键 + 值表单弹层：新建 / 编辑 KV 行共用。
///
/// 内容自带 controller 生命周期，故用独立 StatefulWidget（弹层退场动画结束后
/// 才随 route 释放，避免提前 dispose 被退场帧引用）。
///
/// 值字段保留插入环境变量 / 粘贴 / 清空工具栏，并可选渲染建议 chips；
/// 确认时以 [RequestEditorKvDraft] 返回键 / 值，调用方负责写回或新增行。
class RequestEditorKvRowEditorSheet extends StatefulWidget {
  const RequestEditorKvRowEditorSheet({
    super.key,
    required this.title,
    this.initialName = '',
    this.initialValue = '',
    this.suggestions = const <String>[],
    this.onPickInsertVariable,
  });

  /// 弹层标题（新建「添加」/ 编辑「编辑」）。
  final String title;

  /// 键初值。
  final String initialName;

  /// 值初值。
  final String initialValue;

  /// 值建议 chips（请求头段注入；为空不渲染）。
  final List<String> suggestions;

  /// 「插入环境变量」入口；为 null 时不渲染该按钮。
  final void Function(TextEditingController controller)? onPickInsertVariable;

  @override
  State<RequestEditorKvRowEditorSheet> createState() =>
      _RequestEditorKvRowEditorSheetState();
}

class _RequestEditorKvRowEditorSheetState
    extends State<RequestEditorKvRowEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _value;
  late final FocusNode _nameFocus;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initialName);
    _value = TextEditingController(text: widget.initialValue);
    _nameFocus = FocusNode();
  }

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  void _confirm() {
    Navigator.of(context).pop(RequestEditorKvDraft(_name.text, _value.text));
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      key: const Key('request-editor-kv-row-editor'),
      title: widget.title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('request-editor-kv-editor-name'),
            controller: _name,
            focusNode: _nameFocus,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '键',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            key: const Key('request-editor-kv-editor-value'),
            controller: _value,
            minLines: 3,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            decoration: const InputDecoration(
              labelText: '值',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.onPickInsertVariable != null)
                IconButton(
                  key: const Key('request-editor-insert-var'),
                  tooltip: '插入环境变量',
                  icon: const Icon(TablerIcons.variable),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.onPickInsertVariable!(_value),
                ),
              AppEditorToolbar(controller: _value),
            ],
          ),
          if (widget.suggestions.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            AppSuggestionChips(widget.suggestions, controller: _value),
          ],
        ],
      ),
      actions: [
        TextButton(
          key: const Key('request-editor-kv-editor-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('request-editor-kv-editor-confirm'),
          onPressed: _confirm,
          child: const Text('完成'),
        ),
      ],
    );
  }
}

/// 批量编辑解析出的单行草稿。
class RequestEditorKvDraft {
  const RequestEditorKvDraft(this.name, this.value);

  final String name;
  final String value;
}

/// 批量编辑弹层：多行 `key: value` / `key=value` → 行列表。
///
/// 内容自带 controller 生命周期，故用独立 StatefulWidget（弹层退场动画结束后
/// 才随 route 释放，避免提前 dispose 被退场帧引用）。
class RequestEditorKvBulkEditSheet extends StatefulWidget {
  const RequestEditorKvBulkEditSheet({super.key});

  @override
  State<RequestEditorKvBulkEditSheet> createState() =>
      _RequestEditorKvBulkEditSheetState();
}

class _RequestEditorKvBulkEditSheetState
    extends State<RequestEditorKvBulkEditSheet> {
  final TextEditingController _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _confirm() {
    final parsed = parseRequestEditorKvLines(_input.text);
    if (parsed == null) {
      setState(() => _error = '存在无法解析的行，请使用 key: value 或 key=value');
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppSheetScaffold(
      title: '批量编辑',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('request-editor-kv-bulk-input'),
            controller: _input,
            minLines: 5,
            maxLines: null,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'key: value\nkey2=value2',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error != null)
            Padding(
              padding: AppSpacing.onlyTopXS,
              child: Text(
                _error!,
                key: const Key('request-editor-kv-bulk-error'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('request-editor-kv-bulk-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('request-editor-kv-bulk-confirm'),
          onPressed: _confirm,
          child: const Text('导入'),
        ),
      ],
    );
  }
}

/// 解析多行键值文本；任一非空行缺少 `:` / `=` 分隔或键为空时返回 `null`。
List<RequestEditorKvDraft>? parseRequestEditorKvLines(String text) {
  final result = <RequestEditorKvDraft>[];
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final index = _firstKvSeparator(line);
    if (index == null) return null;
    final name = line.substring(0, index).trim();
    if (name.isEmpty) return null;
    result.add(RequestEditorKvDraft(name, line.substring(index + 1).trim()));
  }
  return result;
}

/// 行内第一个 `:` 或 `=` 的位置；都没有返回 `null`。
int? _firstKvSeparator(String line) {
  final colon = line.indexOf(':');
  final equals = line.indexOf('=');
  if (colon < 0) return equals < 0 ? null : equals;
  if (equals < 0) return colon;
  return colon < equals ? colon : equals;
}

/// 「生成代码」弹层：语言下拉 + 只读可选中代码片段。
///
/// 纯展示：代码由 [generateCode] 依据传入（已脱敏）的 [request] 生成；切换语言
/// 仅重渲染，绝不修改请求。走统一底部弹层骨架（[AppSheetScaffold]），颜色 /
/// 字号全取主题令牌。
class RequestEditorCodeGenSheet extends StatefulWidget {
  const RequestEditorCodeGenSheet({super.key, required this.request});

  final DebugRequest request;

  @override
  State<RequestEditorCodeGenSheet> createState() =>
      _RequestEditorCodeGenSheetState();
}

class _RequestEditorCodeGenSheetState extends State<RequestEditorCodeGenSheet> {
  CodeGenLanguage _language = CodeGenLanguage.curl;

  @override
  Widget build(BuildContext context) {
    final code = generateCode(widget.request, _language);
    return AppSheetScaffold(
      title: '生成代码',
      subtitle: '复制到目标语言运行；{{var}} 占位符保持原样',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<CodeGenLanguage>(
            key: const Key('request-editor-codegen-language'),
            initialValue: _language,
            decoration: const InputDecoration(
              labelText: '语言',
              border: OutlineInputBorder(),
            ),
            items: CodeGenLanguage.values
                .map(
                  (language) => DropdownMenuItem<CodeGenLanguage>(
                    value: language,
                    child: Text(language.label),
                  ),
                )
                .toList(),
            onChanged: (value) {
              if (value == null) return;
              setState(() => _language = value);
            },
          ),
          const SizedBox(height: AppSpacing.md),
          SelectableText(
            code,
            key: const Key('request-editor-codegen-output'),
            style: AppTypography.code,
          ),
        ],
      ),
      actions: [
        FilledButton(
          key: const Key('request-editor-codegen-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 常驻的分段 tab 头（固定高度，SliverAppBar 收起后仍可见）。
class RequestEditorSegmentSwitchHeaderDelegate
    extends SliverPersistentHeaderDelegate {
  const RequestEditorSegmentSwitchHeaderDelegate({
    required this.extent,
    required this.child,
  });

  final double extent;
  final Widget child;

  @override
  double get minExtent => extent;

  @override
  double get maxExtent => extent;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox(
      height: extent,
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: child,
      ),
    );
  }

  @override
  bool shouldRebuild(
    covariant RequestEditorSegmentSwitchHeaderDelegate oldDelegate,
  ) => true;
}
