import 'package:flutter/animation.dart';

import 'app_motion.dart';

/// App animation timing constants（兼容别名，转发到 [AppMotion]）。
///
/// 新代码请直接使用 [AppMotion]。
class AppAnimation {
  AppAnimation._();

  /// 快速（状态微交互）
  static const Duration fast = AppMotion.fast;

  /// 中速（区块展开/折叠）
  static const Duration medium = AppMotion.medium;

  /// 慢速（页面级/loading 过渡）
  static const Duration slow = AppMotion.slow;

  /// 基础曲线（展开/出现）
  static const Curve curve = AppMotion.standard;

  /// 弹性曲线（展开轻过冲）
  static const Curve spring = AppMotion.spring;

  /// 交错间隔（列表/区块依次出现）
  static const Duration stagger = AppMotion.stagger;
}
