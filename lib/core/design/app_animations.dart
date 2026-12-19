import 'package:flutter/material.dart';

import 'app_motion.dart';

/// App animation duration constants（兼容别名，转发到 [AppMotion]）。
///
/// 新代码请直接使用 [AppMotion]。
class AppAnimations {
  AppAnimations._();

  static const Duration fast = AppMotion.fast;
  static const Duration normal = AppMotion.medium;
  static const Duration slow = AppMotion.slow;

  // Snackbar 显示时长
  static const Duration snackBar = AppMotion.snackBar;
  static const Duration snackBarShort = AppMotion.snackBarShort;

  // Animation curves
  static const Curve curveDefault = AppMotion.standard;
  static const Curve curveEaseIn = Curves.easeIn;
  static const Curve curveEaseOut = Curves.easeOut;
  static const Curve curveBounce = Curves.bounceInOut;

  // Common duration with curve combinations
  static const Cubic cubicDefault = AppMotion.standard;
}
