// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

/// 让 AI 写用户脚本：先收集需求。
Future<String?> showAiScriptPromptSheet(
  BuildContext context, {
  required String url,
  required String title,
}) {
  return AppSheet.showCustom<String>(
    context: context,
    builder: (_) => _AiScriptPromptSheet(url: url, title: title),
  );
}

class _AiScriptPromptSheet extends StatefulWidget {
  const _AiScriptPromptSheet({required this.url, required this.title});

  final String url;
  final String title;

  @override
  State<_AiScriptPromptSheet> createState() => _AiScriptPromptSheetState();
}

class _AiScriptPromptSheetState extends State<_AiScriptPromptSheet> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  static const List<String> _examples = [
    '把页面主色换成护眼色',
    '自动展开所有折叠内容',
    '去掉侧边栏和广告位',
    '给所有代码块加复制按钮',
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '先描述一下你想让脚本做什么');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final host = Uri.tryParse(widget.url)?.host ?? widget.url;
    return AppSheetScaffold(
      title: 'AI 写用户脚本',
      subtitle: host.isEmpty ? null : host,
      icon: const Icon(TablerIcons.robot),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(TablerIcons.sparkles, size: 18),
          label: const Text('生成'),
        ),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '描述你想要的改动，AI 会生成一个只作用于当前站点的脚本，'
            '安装后自动刷新验证。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _controller,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: '例如：把正文宽度限制在 720px，两侧留白，字体大一点',
              errorText: _error,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              for (final example in _examples)
                ActionChip(
                  label: Text(example),
                  onPressed: () => setState(() {
                    _controller.text = example;
                    _error = null;
                  }),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 展示 AI 生成的文本结果（总结/翻译等）。
Future<void> showAiResultSheet(
  BuildContext context, {
  required String title,
  required String text,
  String? subtitle,
}) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (sheetContext) => AppSheetScaffold(
      title: title,
      subtitle: subtitle,
      icon: const Icon(TablerIcons.sparkles),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            AppDialogs.showSuccess('已复制');
          },
          child: const Text('复制'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: const Text('关闭'),
        ),
      ],
      content: SelectableText(
        text,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.6),
      ),
    ),
  );
}
