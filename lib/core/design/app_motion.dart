import 'package:flutter/animation.dart';

/// App motion tokens（Paperlight 动效规范）。
///
/// 全应用统一的时长与曲线令牌；旧 [AppAnimation] / [AppAnimations]
/// 作为兼容别名转发到本类。
class AppMotion {
  AppMotion._();

  // ========== Durations ==========
  /// 即时反馈（按压反馈颜色等）
  static const Duration instant = Duration(milliseconds: 100);

  /// 快速（弹层进出、Chip、图标切换等）
  static const Duration fast = Duration(milliseconds: 160);

  /// 中速（卡片展开/折叠、内容切换、页面转场）
  static const Duration medium = Duration(milliseconds: 240);

  /// 慢速（Tab 淡入淡出、主题揭示、空态入场）
  static const Duration slow = Duration(milliseconds: 360);

  /// Snackbar 默认停留时长
  static const Duration snackBar = Duration(seconds: 2);

  /// Snackbar 短停留时长
  static const Duration snackBarShort = Duration(seconds: 1);

  /// 列表/区块交错入场间隔
  static const Duration stagger = Duration(milliseconds: 45);

  // ========== Curves ==========
  /// 标准曲线
  static const Cubic standard = Cubic(0.2, 0.0, 0.0, 1.0);

  /// 强调曲线
  static const Cubic emphasized = Cubic(0.05, 0.7, 0.1, 1.0);

  /// 退出曲线
  static const Cubic exit = Cubic(0.3, 0.0, 1.0, 1.0);

  /// 弹性曲线（轻过冲）
  static const Curve spring = Curves.easeOutBack;
}
