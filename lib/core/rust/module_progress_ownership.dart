import 'package:flutter/foundation.dart';

/// 前台页面接管的模块进度归属登记。
///
/// 路由准备中转页、或其它在页面内展示模块准备进度的前台页面，进入时对模块
/// 调用 [begin]，离开时调用 [end]。全局顶部横幅 [ModuleInstallBanner] 读取
/// [suppressed]：被前台接管的模块不再重复弹出顶部卡片，避免同一进度出现两处。
///
/// 使用计数而不是简单集合：多个前台视图（如页面内部标签 + 弹层）同时接管
/// 同一模块时，只有最后一个 [end] 才恢复顶部横幅。
class ModuleProgressOwnership {
  ModuleProgressOwnership._();

  static final ModuleProgressOwnership instance = ModuleProgressOwnership._();

  final Map<String, int> _counts = <String, int>{};

  /// 当前被前台接管的模块集合（每次变化发布新不可变集合，便于
  /// `ValueListenableBuilder` 精确重建）。
  final ValueNotifier<Set<String>> suppressed = ValueNotifier<Set<String>>(
    const <String>{},
  );

  /// 当前是否存在前台接管。
  bool get hasForegroundOwners => _counts.isNotEmpty;

  /// 前台视图开始接管 [module] 的进度展示。
  void begin(String module) {
    final next = (_counts[module] ?? 0) + 1;
    _counts[module] = next;
    _publish();
  }

  /// 前台视图结束接管 [module] 的进度展示。
  void end(String module) {
    final current = _counts[module];
    if (current == null) return;
    if (current <= 1) {
      _counts.remove(module);
    } else {
      _counts[module] = current - 1;
    }
    _publish();
  }

  /// 判断模块当前是否被前台接管。
  bool isSuppressed(String module) => _counts.containsKey(module);

  void _publish() {
    suppressed.value = Set<String>.unmodifiable(_counts.keys);
  }

  /// 测试专用：清空全部归属登记。
  @visibleForTesting
  void debugReset() {
    _counts.clear();
    suppressed.value = const <String>{};
  }
}
