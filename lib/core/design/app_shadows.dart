import 'package:flutter/material.dart';

/// App shadow constants
/// Provides consistent elevation and shadow effects
class AppShadows {
  AppShadows._();

  static const double elevationNone = 0.0;
  static const double elevationSM = 1.0;
  static const double elevationMD = 4.0;
  static const double elevationLG = 8.0;

  static const List<BoxShadow> shadowSM = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.05),
      offset: Offset(0, 1),
      blurRadius: 2,
    ),
  ];

  static const List<BoxShadow> shadowMD = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.1),
      offset: Offset(0, 2),
      blurRadius: 4,
    ),
  ];

  static const List<BoxShadow> shadowLG = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.15),
      offset: Offset(0, 4),
      blurRadius: 8,
    ),
  ];

  // ========== Capsule / FAB ==========
  /// 浅色底部悬浮胶囊/FAB 投影：
  /// `0 8px 24px rgba(0,0,0,0.10)` + `0 1px 3px rgba(0,0,0,0.06)`。
  static const List<BoxShadow> capsuleLight = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.10),
      offset: Offset(0, 8),
      blurRadius: 24,
    ),
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.06),
      offset: Offset(0, 1),
      blurRadius: 3,
    ),
  ];

  /// 深色底部悬浮胶囊/FAB 投影：`0 8px 24px rgba(0,0,0,0.40)`。
  static const List<BoxShadow> capsuleDark = [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, 0.40),
      offset: Offset(0, 8),
      blurRadius: 24,
    ),
  ];

  /// 按主题亮度返回底部悬浮胶囊/FAB 投影令牌。
  static List<BoxShadow> capsuleFor(Brightness brightness) =>
      brightness == Brightness.dark ? capsuleDark : capsuleLight;
}
