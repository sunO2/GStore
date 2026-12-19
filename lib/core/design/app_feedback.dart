// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'app_button.dart';
import 'app_card.dart';
import 'app_colors.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

/// 空态/错误态图标底容器边长（88 圆角方，符合 Paperlight 空态规范）。
const double _stateIconContainerSize = 88;

// ========== EmptyState ==========
/// Unified empty state component
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.message,
    this.icon,
    this.actionLabel,
    this.onActionPressed,
  });

  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onActionPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Container(
                width: _stateIconContainerSize,
                height: _stateIconContainerSize,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(AppRadius.xxl),
                ),
                child: Icon(
                  icon,
                  size: AppTypography.iconXXXL,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            if (actionLabel != null && onActionPressed != null) ...[
              const SizedBox(height: AppSpacing.lg),
              AppButton(
                text: actionLabel!,
                onPressed: onActionPressed,
                style: AppButtonStyle.secondary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ========== ErrorState ==========
/// Unified error state component
class ErrorState extends StatelessWidget {
  const ErrorState({
    super.key,
    required this.message,
    this.retryLabel,
    this.onRetryPressed,
  });

  final String message;
  final String? retryLabel;
  final VoidCallback? onRetryPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: _stateIconContainerSize,
              height: _stateIconContainerSize,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(AppRadius.xxl),
              ),
              child: Icon(
                TablerIcons.alert_circle,
                size: AppTypography.iconXXXL,
                color: scheme.error,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            if (retryLabel != null && onRetryPressed != null) ...[
              const SizedBox(height: AppSpacing.lg),
              AppButton(
                text: retryLabel!,
                onPressed: onRetryPressed,
                style: AppButtonStyle.secondary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ========== InfoCard ==========
/// Information card with icon
class InfoCard extends StatelessWidget {
  const InfoCard({
    super.key,
    required this.message,
    this.type = InfoCardType.info,
    this.onTap,
  });

  final String message;
  final InfoCardType type;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final config = _getConfig(theme);

    return AppCard(
      padding: AppSpacing.horizontalMD_verticalSM,
      backgroundColor: config.backgroundColor,
      border: Border.all(color: config.borderColor),
      borderRadius: AppRadius.allMD,
      onTap: onTap,
      child: Row(
        children: [
          Icon(
            config.icon,
            color: config.iconColor,
            size: AppTypography.iconMD,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: config.textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  _InfoCardConfig _getConfig(ThemeData theme) {
    final scheme = theme.colorScheme;
    final status = theme.statusColors;
    switch (type) {
      case InfoCardType.info:
        return _InfoCardConfig(
          icon: TablerIcons.info_circle,
          iconColor: status.info,
          backgroundColor: status.infoContainer,
          borderColor: status.info.withValues(alpha: 0.4),
          textColor: status.onInfoContainer,
        );
      case InfoCardType.success:
        return _InfoCardConfig(
          icon: TablerIcons.circle_check,
          iconColor: status.success,
          backgroundColor: status.successContainer,
          borderColor: status.success.withValues(alpha: 0.4),
          textColor: status.onSuccessContainer,
        );
      case InfoCardType.warning:
        return _InfoCardConfig(
          icon: TablerIcons.alert_triangle,
          iconColor: status.warning,
          backgroundColor: status.warningContainer,
          borderColor: status.warning.withValues(alpha: 0.4),
          textColor: status.onWarningContainer,
        );
      case InfoCardType.error:
        return _InfoCardConfig(
          icon: TablerIcons.alert_circle,
          iconColor: scheme.error,
          backgroundColor: scheme.errorContainer,
          borderColor: scheme.error.withValues(alpha: 0.4),
          textColor: scheme.onErrorContainer,
        );
    }
  }
}

enum InfoCardType { info, success, warning, error }

class _InfoCardConfig {
  final IconData icon;
  final Color iconColor;
  final Color backgroundColor;
  final Color borderColor;
  final Color textColor;

  _InfoCardConfig({
    required this.icon,
    required this.iconColor,
    required this.backgroundColor,
    required this.borderColor,
    required this.textColor,
  });
}
