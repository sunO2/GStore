// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import 'web_page_chat_sheet.dart';

/// 阅读模式：把网页正文抽出来用原生排版展示（去广告、去导航、可选中复制）。
class WebReaderPage extends StatelessWidget {
  const WebReaderPage({
    super.key,
    required this.text,
    this.title = '',
    this.url = '',
    this.sessionId = 0,
  });

  final String text;
  final String title;
  final String url;

  /// 来源标签页 id：从这里打开「问 AI」会接着该窗口的对话。
  final int sessionId;

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: text));
    AppDialogs.showSuccess('已复制全文');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final host = Uri.tryParse(url)?.host ?? '';
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title.isEmpty ? '阅读模式' : title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium,
            ),
            if (host.isNotEmpty)
              Text(
                host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '问 AI',
            icon: const Icon(TablerIcons.sparkles),
            onPressed: () {
              final clipped =
                  text.length > 12000 ? text.substring(0, 12000) : text;
              showWebPageChatSheet(
                context,
                title: title,
                url: url,
                text: clipped,
                sessionId: sessionId,
              );
            },
          ),
          IconButton(
            tooltip: '复制全文',
            icon: const Icon(TablerIcons.copy),
            onPressed: _copyAll,
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.xxl,
        ),
        child: SelectableText(
          text,
          style: textTheme.bodyLarge?.copyWith(
            height: 1.75,
            fontSize: 17,
          ),
        ),
      ),
    );
  }
}
