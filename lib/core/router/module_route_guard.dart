// ignore_for_file: deprecated_member_use
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/routers.dart';

/// 单条路由的插件需求描述。
///
/// 路由守卫只负责声明「进入该页面前必须已安装并加载哪些原生模块」，具体的
/// 下载/加载/进度/重试由独立中转页 [AppRoute.modulePrepare] 完成。
class RouteModuleRequirement {
  const RouteModuleRequirement(this.modules, {this.appliesWhen});

  /// 所需模块名（与 `ModuleBootstrap` 的模块名一致）。
  final List<String> modules;

  /// 可选条件：同一路径仅在某些参数/入口下需要模块。
  ///
  /// 例如同一页面若存在「只读模式不需要模块」与「需要模块的模式」，可在此
  /// 返回 `false` 放行；默认 null 表示始终需要。
  final bool Function(GoRouterState state)? appliesWhen;
}

/// 顶层路由 → 原生模块需求表（集中维护，便于静态审计）。
///
/// 只收录「整页强依赖该模块」的路由；动作级依赖（如请求调试的抓包规则、
/// 二维码扫码模式、从详情页直接发起下载）不整页拦截，仍由既有页面内逻辑或
/// 后续 `ModuleGate` 处理。
const Map<String, RouteModuleRequirement> appRouteModuleRequirements =
    <String, RouteModuleRequirement>{
      AppRoute.proxy: RouteModuleRequirement(<String>['proxy']),
      AppRoute.proxyCaptureSettings: RouteModuleRequirement(<String>['proxy']),
      AppRoute.proxyCaptureCa: RouteModuleRequirement(<String>['proxy']),
      AppRoute.fdroidRepo: RouteModuleRequirement(<String>['repo']),
      AppRoute.perfMonitor: RouteModuleRequirement(<String>['perf']),
      AppRoute.perfProfiles: RouteModuleRequirement(<String>['perf']),
      AppRoute.localLlm: RouteModuleRequirement(<String>['llm']),
      AppRoute.downloadCenter: RouteModuleRequirement(<String>['download']),
    };

/// 返回当前路由状态需要准备的模块列表；无需求返回空列表。
List<String> requiredModulesForRoute(GoRouterState state) {
  final spec = appRouteModuleRequirements[state.matchedLocation];
  if (spec == null) return const <String>[];
  if (spec.appliesWhen != null && !spec.appliesWhen!(state)) {
    return const <String>[];
  }
  return spec.modules;
}

/// 同步路由中间件：目标路由所需模块未就绪时重定向到插件准备中转页。
///
/// 只做内存快照判断，绝不在此处 await 下载/加载；原始路由（含 query 与
/// `extra`）存入一次性 [ModuleRouteHandoff]，由中转页消费后替换回目标页。
String? moduleRouteRedirect(GoRouterState state) {
  // 中转页自身不拦截，避免重定向循环。
  if (state.matchedLocation == AppRoute.modulePrepare) return null;

  final required = requiredModulesForRoute(state);
  if (required.isEmpty) return null;

  final ready = required.every(
    (module) => ModuleBootstrap.instance.isReadyForRoute(module),
  );
  if (ready) return null;

  final token = ModuleRouteHandoff.instance.put(
    targetLocation: state.uri.toString(),
    extra: state.extra,
    modules: required,
  );
  return Uri(
    path: AppRoute.modulePrepare,
    queryParameters: <String, String>{'token': token},
  ).toString();
}

/// 一次被路由守卫拦截的导航交接记录（仅内存存活）。
@immutable
class ModuleRouteHandoffEntry {
  const ModuleRouteHandoffEntry({
    required this.targetLocation,
    required this.extra,
    required this.modules,
    required this.createdAt,
  });

  /// 原始目标 location（保留 path + query）。
  final String targetLocation;

  /// 原始 `GoRouterState.extra`（不可序列化对象只在本进程内有效）。
  final Object? extra;

  /// 需准备的模块列表（保持路由声明顺序）。
  final List<String> modules;

  /// 创建时间，用于清理过期条目。
  final DateTime createdAt;
}

/// 路由拦截交接表：`redirect` 写入，准备页一次性读取。
///
/// `go_router` 的 redirect 返回字符串会丢失 `state.extra`，因此这里以随机
/// token 作为 URL 参数，把目标 location / extra / 模块列表保存在内存中，供
/// 中转页完成后 `pushReplacement` 回目标页时原样恢复。
class ModuleRouteHandoff {
  ModuleRouteHandoff._();

  static final ModuleRouteHandoff instance = ModuleRouteHandoff._();

  static const int _maxEntries = 20;
  static const Duration _ttl = Duration(minutes: 10);

  final Map<String, ModuleRouteHandoffEntry> _entries =
      <String, ModuleRouteHandoffEntry>{};
  int _sequence = 0;

  /// 写入一次待处理导航并返回一次性 token。
  String put({
    required String targetLocation,
    required List<String> modules,
    Object? extra,
  }) {
    _prune();
    _sequence++;
    final token = '$_sequence-${DateTime.now().microsecondsSinceEpoch}';
    _entries[token] = ModuleRouteHandoffEntry(
      targetLocation: targetLocation,
      extra: extra,
      modules: List<String>.unmodifiable(modules),
      createdAt: DateTime.now(),
    );
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return token;
  }

  /// 读取并消费 token（一次性）。无效/过期返回 `null`。
  ModuleRouteHandoffEntry? take(String token) {
    _prune();
    return _entries.remove(token);
  }

  /// 当前待处理条目数（测试观测）。
  @visibleForTesting
  int get debugEntryCount => _entries.length;

  /// 测试专用：清空全部待处理导航。
  @visibleForTesting
  void debugReset() {
    _entries.clear();
    _sequence = 0;
  }

  void _prune() {
    final now = DateTime.now();
    _entries.removeWhere((_, entry) => now.difference(entry.createdAt) > _ttl);
  }
}
