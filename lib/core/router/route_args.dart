/// GoRouter `state.extra` 安全解析 helpers。
///
/// 约定：
/// - 参数缺失或类型不符时记录 `debugPrint`（仅记录类型/key，不记录值，避免
///   把可能含 URL/token 的 extra 内容写入日志），并返回安全的 `null`/空映射；
/// - 合法路径保持与既有页面构造行为一致，不改变现有导航语义。
library;

import 'package:flutter/foundation.dart' show debugPrint;

const Map<String, Object?> _emptyRouteArgs = <String, Object?>{};

/// 将 `state.extra` 安全归一化为 `Map<String, Object?>`。
///
/// - `null` → 空映射；
/// - `Map` → 浅拷贝并只保留 String key（非 String key 记录日志后忽略）；
/// - 其它类型 → 记录日志并返回空映射。
Map<String, Object?> routeExtraMap(
  Object? extra, {
  String routeName = 'route',
}) {
  if (extra == null) return _emptyRouteArgs;
  if (extra is Map) {
    final normalized = <String, Object?>{};
    for (final entry in extra.entries) {
      final key = entry.key;
      if (key is String) {
        normalized[key] = entry.value;
      } else {
        debugPrint(
          '[Router] $routeName: 忽略非字符串 extra key（${key.runtimeType}）',
        );
      }
    }
    return normalized;
  }
  debugPrint(
    '[Router] $routeName: extra 类型不符（期望 Map，实际 ${extra.runtimeType}），'
    '已按空参数处理',
  );
  return _emptyRouteArgs;
}

/// 读取字符串参数；类型不符记录日志并返回 `null`。
String? routeExtraString(
  Map<String, Object?> args,
  String key, {
  String routeName = 'route',
}) {
  final value = args[key];
  if (value == null) return null;
  if (value is String) return value;
  debugPrint(
    '[Router] $routeName: extra["$key"] 期望 String，实际 ${value.runtimeType}，'
    '已忽略',
  );
  return null;
}

/// 读取整数参数；兼容 `int`、`num` 与可解析的字符串，失败记录日志并返回 `null`。
int? routeExtraInt(
  Map<String, Object?> args,
  String key, {
  String routeName = 'route',
}) {
  final value = args[key];
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) {
    final parsed = int.tryParse(value);
    if (parsed != null) return parsed;
    debugPrint(
      '[Router] $routeName: extra["$key"] 不是合法整数，已忽略',
    );
    return null;
  }
  debugPrint(
    '[Router] $routeName: extra["$key"] 期望 int，实际 ${value.runtimeType}，'
    '已忽略',
  );
  return null;
}

/// 读取对象类型 extra（如 `AppDetailRequest`/`CaptureRulePrefill`/`AppCategory`）。
///
/// 类型不符记录日志并返回 `null`。
T? routeExtraAs<T>(Object? extra, {String routeName = 'route'}) {
  if (extra == null) return null;
  if (extra is T) return extra as T;
  debugPrint(
    '[Router] $routeName: extra 期望 $T，实际 ${extra.runtimeType}，已忽略',
  );
  return null;
}
