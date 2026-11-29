import 'dart:ui';

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';

/// AI 助手同款磨砂输入胶囊。
///
/// 从 AI 助手页的悬浮输入栏抽取，供旁路会话（网页问答）复用同一套
/// 高度/圆角/描边/磨砂与发送按钮交互。
class AgentCapsuleInput extends StatelessWidget {
  const AgentCapsuleInput({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
    this.hint = '输入你的需求...',
    this.enabled = true,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool isGenerating;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final String hint;
  final bool enabled;

  static const double _buttonSize = 40;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppBottomCapsule.horizontalMargin,
      ),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppBottomCapsule.radius),
          border: AppBorders.all(
            context,
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppBottomCapsule.radius),
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: AppShadows.backdropBlurSigma,
              sigmaY: AppShadows.backdropBlurSigma,
            ),
            child: Container(
              constraints: const BoxConstraints(
                minHeight: AppBottomCapsule.height,
              ),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
              decoration: BoxDecoration(
                color: scheme.surface.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(AppBottomCapsule.radius),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return ValueListenableBuilder<TextEditingValue>(
                    valueListenable: controller,
                    builder: (context, value, _) {
                      final wraps = _wraps(
                        context,
                        value.text,
                        constraints.maxWidth,
                      );
                      return Padding(
                        padding: wraps
                            ? const EdgeInsets.only(top: 18, bottom: 18)
                            : const EdgeInsets.all(12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  bottom: wraps ? 0 : 8,
                                ),
                                child: TextField(
                                  controller: controller,
                                  focusNode: focusNode,
                                  enabled: enabled,
                                  style: Theme.of(context).textTheme.bodyMedium,
                                  minLines: 1,
                                  maxLines: 4,
                                  keyboardType: TextInputType.multiline,
                                  textInputAction: TextInputAction.newline,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: hint,
                                    hintStyle: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    filled: false,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    disabledBorder: InputBorder.none,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.lg,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            _buildButton(context),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildButton(BuildContext context) {
    if (isGenerating) {
      return IconButton.filled(
        key: const Key('page-chat-stop-button'),
        style: IconButton.styleFrom(
          minimumSize: const Size(_buttonSize, _buttonSize),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onStop,
        icon: const Icon(TablerIcons.player_stop),
        tooltip: '停止生成',
      );
    }
    return IconButton.filled(
      key: const Key('page-chat-send-button'),
      style: IconButton.styleFrom(
        minimumSize: const Size(_buttonSize, _buttonSize),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: enabled ? onSend : null,
      icon: const Icon(TablerIcons.send),
      tooltip: '发送',
    );
  }

  bool _wraps(BuildContext context, String text, double contentWidth) {
    if (text.isEmpty) return false;
    final style = Theme.of(context).textTheme.bodyMedium;
    final textWidth =
        contentWidth - AppSpacing.xs - _buttonSize - AppSpacing.lg * 2 - 8;
    if (textWidth <= 0) return true;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 4,
    )..layout(maxWidth: textWidth);
    return painter.computeLineMetrics().length > 1;
  }
}
