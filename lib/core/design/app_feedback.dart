// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'app_button.dart';
import 'app_card.dart';
import 'app_colors.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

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
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: AppTypography.iconXXXL,
                color: AppColors.grey400,
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            Text(
              message,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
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
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              TablerIcons.alert_circle,
              size: AppTypography.iconXXXL,
              color: AppColors.error,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              message,
              style: AppTypography.bodyMedium.copyWith(
                color: AppColors.textSecondary,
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
    final config = _getConfig();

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
              style: AppTypography.bodySmall.copyWith(
                color: config.textColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  _InfoCardConfig _getConfig() {
    switch (type) {
      case InfoCardType.info:
        return _InfoCardConfig(
          icon: TablerIcons.info_circle,
          iconColor: AppColors.info,
          backgroundColor: AppColors.infoLight,
          borderColor: AppColors.info,
          textColor: AppColors.infoDark,
        );
      case InfoCardType.success:
        return _InfoCardConfig(
          icon: TablerIcons.circle_check,
          iconColor: AppColors.success,
          backgroundColor: AppColors.successLight,
          borderColor: AppColors.success,
          textColor: AppColors.successDark,
        );
      case InfoCardType.warning:
        return _InfoCardConfig(
          icon: TablerIcons.alert_triangle,
          iconColor: AppColors.warning,
          backgroundColor: AppColors.warningLight,
          borderColor: AppColors.warning,
          textColor: AppColors.warningDark,
        );
      case InfoCardType.error:
        return _InfoCardConfig(
          icon: TablerIcons.alert_circle,
          iconColor: AppColors.error,
          backgroundColor: AppColors.errorLight,
          borderColor: AppColors.error,
          textColor: AppColors.errorDark,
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
