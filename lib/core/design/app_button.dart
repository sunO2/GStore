// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'app_loading.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

// ========== AppButton ==========
/// Unified button component with consistent styling
class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.text,
    required this.onPressed,
    this.onLongPress,
    this.style = AppButtonStyle.primary,
    this.size = AppButtonSize.medium,
    this.icon,
    this.iconPosition = AppButtonIconPosition.left,
    this.isFullWidth = false,
    this.isLoading = false,
    this.isDisabled = false,
  });

  final String text;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final AppButtonStyle style;
  final AppButtonSize size;
  final IconData? icon;
  final AppButtonIconPosition iconPosition;
  final bool isFullWidth;
  final bool isLoading;
  final bool isDisabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isEnabled = onPressed != null && !isDisabled && !isLoading;

    Widget buildChild() {
      if (isLoading) {
        return AppLoading(
          size: AppLoadingSize.small,
          color: _getForegroundColor(scheme),
        );
      }

      if (icon != null) {
        final iconWidget = Icon(icon, size: _getButtonIconSize());
        final textWidget = Text(
          text,
          style: _getTextStyle(),
        );

        return Row(
          mainAxisSize: isFullWidth ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: iconPosition == AppButtonIconPosition.left
              ? [iconWidget, const SizedBox(width: AppSpacing.sm), textWidget]
              : [textWidget, const SizedBox(width: AppSpacing.sm), iconWidget],
        );
      }

      return Text(
        text,
        style: _getTextStyle(),
        textAlign: TextAlign.center,
      );
    }

    return SizedBox(
      width: isFullWidth ? double.infinity : null,
      child: _buildButton(context, scheme, isEnabled, buildChild()),
    );
  }

  Widget _buildButton(
    BuildContext context,
    ColorScheme scheme,
    bool isEnabled,
    Widget child,
  ) {
    final padding = _getButtonPadding();
    final disabledBackgroundColor = scheme.onSurface.withValues(alpha: 0.12);
    final disabledForegroundColor = scheme.onSurface.withValues(alpha: 0.38);
    final shape = RoundedRectangleBorder(
      borderRadius: _getBorderRadius(),
    );

    switch (style) {
      case AppButtonStyle.primary:
        return ElevatedButton(
          onPressed: isEnabled ? onPressed : null,
          onLongPress: isEnabled ? onLongPress : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: _getBackgroundColor(scheme),
            foregroundColor: _getForegroundColor(scheme),
            disabledBackgroundColor: disabledBackgroundColor,
            disabledForegroundColor: disabledForegroundColor,
            padding: padding,
            shape: shape,
            elevation: 0,
          ),
          child: child,
        );

      case AppButtonStyle.secondary:
        return OutlinedButton(
          onPressed: isEnabled ? onPressed : null,
          onLongPress: isEnabled ? onLongPress : null,
          style: OutlinedButton.styleFrom(
            foregroundColor: _getForegroundColor(scheme),
            disabledForegroundColor: disabledForegroundColor,
            padding: padding,
            side: BorderSide(
              color: isEnabled
                  ? _getBorderColor(scheme)
                  : scheme.outline.withValues(alpha: 0.38),
            ),
            shape: shape,
          ),
          child: child,
        );

      case AppButtonStyle.text:
        return TextButton(
          onPressed: isEnabled ? onPressed : null,
          onLongPress: isEnabled ? onLongPress : null,
          style: TextButton.styleFrom(
            foregroundColor: _getForegroundColor(scheme),
            disabledForegroundColor: disabledForegroundColor,
            padding: padding,
            shape: shape,
          ),
          child: child,
        );

      case AppButtonStyle.danger:
        return ElevatedButton(
          onPressed: isEnabled ? onPressed : null,
          onLongPress: isEnabled ? onLongPress : null,
          style: ElevatedButton.styleFrom(
            backgroundColor: _getBackgroundColor(scheme),
            foregroundColor: _getForegroundColor(scheme),
            disabledBackgroundColor: disabledBackgroundColor,
            disabledForegroundColor: disabledForegroundColor,
            padding: padding,
            shape: shape,
            elevation: 0,
          ),
          child: child,
        );
    }
  }

  Color _getBackgroundColor(ColorScheme scheme) {
    switch (style) {
      case AppButtonStyle.primary:
        return scheme.primary;
      case AppButtonStyle.danger:
        return scheme.error;
      default:
        return Colors.transparent;
    }
  }

  Color _getForegroundColor(ColorScheme scheme) {
    switch (style) {
      case AppButtonStyle.primary:
        return scheme.onPrimary;
      case AppButtonStyle.danger:
        return scheme.onError;
      case AppButtonStyle.secondary:
      case AppButtonStyle.text:
        return scheme.primary;
    }
  }

  Color _getBorderColor(ColorScheme scheme) {
    return scheme.primary;
  }

  BorderRadius _getBorderRadius() {
    return AppRadius.allSM;
  }

  EdgeInsets _getButtonPadding() {
    switch (size) {
      case AppButtonSize.small:
        return AppSpacing.horizontalMD_verticalSM;
      case AppButtonSize.medium:
        return AppSpacing.buttonPadding;
      case AppButtonSize.large:
        return AppSpacing.horizontalXXL_verticalMD;
    }
  }

  TextStyle _getTextStyle() {
    switch (size) {
      case AppButtonSize.small:
        return AppTypography.labelMedium;
      case AppButtonSize.medium:
        return AppTypography.labelLarge;
      case AppButtonSize.large:
        return AppTypography.titleMedium.copyWith(
          fontSize: AppTypography.sizeMD,
        );
    }
  }

  double _getButtonIconSize() {
    switch (size) {
      case AppButtonSize.small:
        return AppTypography.iconSM;
      case AppButtonSize.medium:
        return AppTypography.iconMD;
      case AppButtonSize.large:
        return AppTypography.iconLG;
    }
  }
}

enum AppButtonStyle { primary, secondary, text, danger }
enum AppButtonSize { small, medium, large }
enum AppButtonIconPosition { left, right }
