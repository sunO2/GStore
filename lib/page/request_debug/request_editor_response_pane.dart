/// 请求编辑器的响应区分段（发送中 loading / 空态 / 响应查看器）。
library;

// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/request_debug/request_debug.dart';

import 'response_viewer.dart';

/// 「响应」分段内容。
class RequestEditorResponsePane extends StatelessWidget {
  const RequestEditorResponsePane({
    super.key,
    required this.sending,
    required this.onCancel,
    required this.response,
    required this.method,
    required this.url,
    required this.onSaveAsRewrite,
    this.bodyScrollController,
  });

  final bool sending;
  final VoidCallback onCancel;
  final DebugResponse? response;
  final String method;
  final String url;
  final Future<CaptureRulesResult<DebugRewriteRule>> Function(
    DebugRewriteRule rule,
  )? onSaveAsRewrite;
  final ScrollController? bodyScrollController;

  @override
  Widget build(BuildContext context) {
    if (sending) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoading(size: AppLoadingSize.medium),
            const SizedBox(height: AppSpacing.md),
            TextButton.icon(
              key: const Key('request-editor-cancel'),
              onPressed: onCancel,
              icon: const Icon(TablerIcons.x),
              label: const Text('取消请求'),
            ),
          ],
        ),
      );
    }
    final response = this.response;
    final theme = Theme.of(context);
    if (response == null) {
      return Center(
        child: Text(
          '尚未发送请求',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return ResponseViewer(
      response: response,
      method: method,
      url: url,
      onSaveAsRewrite: onSaveAsRewrite,
      bodyScrollController: bodyScrollController,
    );
  }
}
