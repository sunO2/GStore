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
  });

  final int timeoutMs;
  final bool followRedirects;
  final bool useCookieJar;
  final bool skipTlsVerify;
}

/// 网络选项弹层（统一底部弹层骨架）。
///
/// 「跳过 TLS 证书校验」为危险开关：开启前必须经
/// [AppDialogs.showConfirmSheet] 且 `isDangerous: true` 确认，取消则保持严格。
class RequestEditorNetworkOptionsSheet extends StatefulWidget {
  const RequestEditorNetworkOptionsSheet({
    super.key,
    required this.initial,
  });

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
  String? _timeoutError;

  @override
  void initState() {
    super.initState();
    _timeout = TextEditingController(text: widget.initial.timeoutMs.toString());
    _followRedirects = widget.initial.followRedirects;
    _useCookieJar = widget.initial.useCookieJar;
    _skipTlsVerify = widget.initial.skipTlsVerify;
  }

  @override
  void dispose() {
    _timeout.dispose();
    super.dispose();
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
      message: '跳过校验会接受自签名 / 无效证书，仅应临时用于你信任的调试目标，'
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
    if (timeoutMs == null) {
      setState(() => _timeoutError = '超时必须是大于 0 的整数（毫秒）');
      return;
    }
    Navigator.of(context).pop(RequestEditorNetworkOptions(
      timeoutMs: timeoutMs,
      followRedirects: _followRedirects,
      useCookieJar: _useCookieJar,
      skipTlsVerify: _skipTlsVerify,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppSheetScaffold(
      title: '网络选项',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('request-editor-net-timeout'),
            controller: _timeout,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '超时（毫秒）',
              border: const OutlineInputBorder(),
              errorText: _timeoutError,
            ),
            onChanged: (_) {
              if (_timeoutError != null) setState(() => _timeoutError = null);
            },
          ),
          const SizedBox(height: AppSpacing.sm),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              key: const Key('request-editor-net-follow'),
              contentPadding: EdgeInsets.zero,
              title: const Text('跟随重定向'),
              value: _followRedirects,
              onChanged: (v) => setState(() => _followRedirects = v),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              key: const Key('request-editor-net-jar'),
              contentPadding: EdgeInsets.zero,
              title: const Text('使用 Cookie jar'),
              value: _useCookieJar,
              onChanged: (v) => setState(() => _useCookieJar = v),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              key: const Key('request-editor-net-skip-tls'),
              contentPadding: EdgeInsets.zero,
              title: const Text('跳过 TLS 证书校验'),
              subtitle: Text(
                '危险：仅对当前请求生效',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
              value: _skipTlsVerify,
              onChanged: _toggleSkipTls,
            ),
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
      contentPadding: AppSpacing.onlyHorizontalXL,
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
      contentPadding: AppSpacing.onlyHorizontalXL,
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

class _RequestEditorCodeGenSheetState
    extends State<RequestEditorCodeGenSheet> {
  CodeGenLanguage _language = CodeGenLanguage.curl;

  @override
  Widget build(BuildContext context) {
    final code = generateCode(widget.request, _language);
    return AppSheetScaffold(
      title: '生成代码',
      subtitle: '复制到目标语言运行；{{var}} 占位符保持原样',
      contentPadding: AppSpacing.onlyHorizontalXL,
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
  ) =>
      true;
}
