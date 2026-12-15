/// 模块注册中心
///
/// 管理应用模块的注册（上线）、注销（下线）、查询、依赖排序初始化与事件通知。
///
/// 模块依赖注入式初始化（类似 Linux 包管理器）：
/// - 模块通过 [AppModule.dependencies]（模块名）与 [AppModule.serviceDependencies]（服务类型）
///   声明依赖
/// - [initializeAll] 按拓扑排序分层初始化：依赖满足的模块同层并行（Future.wait），
///   依赖就绪后才初始化下一层
/// - [initializeModule] 单模块上线：自动递归补注册/初始化其依赖（apt 自动装依赖）
/// - 环检测：循环依赖抛错并输出依赖链
///
/// 性能设计（"几乎 0 损耗"）：
/// - 主路径：调用方在初始化时通过 [get]/[require] 取一次实现引用，
///   后续方法调用为编译期接口绑定（仅一次 O(1) Map 查找）。
/// - 热插拔：模块上下线通过 [onChange] 事件通知调用方重取或降级；
///   [ModuleProxy] 提供可选的运行期动态代理（拦截/延迟绑定）。
library;

import 'dart:async';

import '../logger/LogManager.dart';
import 'module.dart';

/// 单模块初始化失败记录（供启动降级诊断/日志查看器展示）
class ModuleInitFailure {
  final String moduleName;
  final Object error;
  final StackTrace stackTrace;
  final DateTime timestamp;

  ModuleInitFailure({
    required this.moduleName,
    required this.error,
    required this.stackTrace,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  String get errorMessage => error.toString();

  @override
  String toString() =>
      'ModuleInitFailure{module: $moduleName, error: $errorMessage}';
}

/// 模块注册中心（单例）
class ModuleManager {
  ModuleManager._internal();

  static ModuleManager? _instance;
  static ModuleManager get instance => _instance ??= ModuleManager._internal();

  /// 已注册模块（moduleName → module）
  final Map<String, AppModule> _modules = {};

  /// 已初始化模块（moduleName → true）
  final Set<String> _initialized = {};

  /// 已禁用模块（运行时下线；_initModule 短路跳过，自动补注册不再复活）
  final Set<String> _disabledModules = {};

  /// per-module 上下线操作链（同名 setModuleEnabled 串行，防双连击竞态）
  final Map<String, Future<void>> _toggleChains = {};

  /// 全局初始化操作串行链：initializeAll / initializeModule 串行执行，
  /// 避免热插拔与启动初始化并发修改 `_initialized` / 依赖顺序。
  ///
  /// 仅在存在在途初始化时持有 pending future，完成后释放（置 null），
  /// 不跨异步 Zone 保留已完成的 Future（widget 测试 FakeAsync 与真实 Zone
  /// 交替时，等待另一 Zone 的已完成 Future 可能永远不恢复）。
  Future<void>? _initChain;

  /// 模块初始化失败记录（模块名 → 最近一次失败）
  final Map<String, ModuleInitFailure> _initFailures = {};

  /// 初始化失败记录（只读视图；单模块失败不会中断 initializeAll）
  Map<String, ModuleInitFailure> get initFailures =>
      Map.unmodifiable(_initFailures);

  /// 最近一次失败记录（无失败返回 null）
  ModuleInitFailure? get lastInitFailure =>
      _initFailures.isEmpty ? null : _initFailures.values.last;

  /// 服务接口绑定（Type → 实现）
  final Map<Type, Object> _services = {};

  /// 延迟工厂注册（Type → factory；首次 get 时创建并缓存）
  final Map<Type, dynamic Function()> _lazyFactories = {};

  /// 内置模块清单（自动补注册依赖时查找）
  List<AppModule> Function()? _knownModulesProvider;

  /// 模块上下线事件控制器
  final _changeController = StreamController<ModuleEvent>.broadcast();

  /// 模块上下线事件流
  Stream<ModuleEvent> get onChange => _changeController.stream;

  /// 监听指定模块的上下线事件（broadcast，按 moduleName 过滤）
  Stream<ModuleEvent> watchModule(String moduleName) =>
      onChange.where((e) => e.moduleName == moduleName);

  /// 模块上下文（注入 Agent 工具/服务绑定回调，由外部初始化）
  ModuleContext? _context;

  /// 注入模块上下文（配置/工具/服务联动能力；null 清除）
  void injectContext(ModuleContext? context) {
    _context = context;
  }

  /// 当前模块上下文
  ModuleContext? get context => _context;

  /// 注册内置模块清单提供器（自动补注册依赖时从清单查找未注册模块）
  void registerKnownModules(List<AppModule> Function() provider) {
    _knownModulesProvider = provider;
  }

  /// 注册模块（登记 + 发事件；初始化由 initializeAll/initializeModule 驱动）
  Future<void> registerModule(AppModule module) async {
    final name = module.moduleName;
    if (_modules.containsKey(name)) {
      await unregisterModule(name);
    }
    _modules[name] = module;
    _initialized.remove(name);
    _emit(name, ModuleLifecycle.registered);
  }

  /// 注册并初始化模块（热插拔上线一步完成，自动补注册/初始化依赖）
  Future<void> activate(AppModule module) async {
    await registerModule(module);
    await initializeModule(module.moduleName);
  }

  /// 注销模块（下线；未注册时忽略）
  ///
  /// 下线钩子异常会被隔离并记录日志，不阻断模块移除、事件广播或后续模块
  /// 的上下线（避免热插拔/降级时因单个模块清理失败卡死开关链）。
  Future<void> unregisterModule(String moduleName) async {
    final module = _modules.remove(moduleName);
    if (module == null) return;
    _initialized.remove(moduleName);
    try {
      await module.onUnregister(_context ?? ModuleContext(config: null));
    } catch (error, stackTrace) {
      appLog.error('ModuleManager: 模块 $moduleName 下线钩子失败（已隔离，继续清理）', data: {
        'module': moduleName,
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
    _emit(moduleName, ModuleLifecycle.unregistered);
  }

  /// 是否已注册指定模块
  bool hasModule(String moduleName) => _modules.containsKey(moduleName);

  /// 已注册模块名列表
  List<String> get moduleNames => _modules.keys.toList();

  /// 已注册模块数量
  int get moduleCount => _modules.length;

  /// 获取模块实例
  AppModule? getModule(String moduleName) => _modules[moduleName];

  /// 模块是否已初始化完成
  bool isInitialized(String moduleName) => _initialized.contains(moduleName);

  /// 初始化全部已注册模块：自动补注册缺失依赖 + 拓扑排序分层并行
  ///
  /// 依赖满足的模块同层 Future.wait 并行；层间按依赖顺序。
  /// 单模块 onInit/onRegister 失败会被捕获并记录到 [initFailures]，继续
  /// 初始化同层其他模块与后续层（降级启动）；循环依赖/依赖图结构错误仍抛错。
  Future<void> initializeAll() {
    return _serializeInit(() async {
      // 自动补注册：把已注册模块声明的、但未注册的依赖模块从已知清单补上
      _autoRegisterMissingDependencies();

      // 环检测
      _detectCycles();

      // 分层拓扑排序 + 层内并行
      final layers = _topologicalLayers();
      for (final layer in layers) {
        await Future.wait(layer.map((name) async {
          try {
            await _initModule(name);
            _initFailures.remove(name);
          } catch (error, stackTrace) {
            _recordInitFailure(name, error, stackTrace);
          }
        }));
      }
    });
  }

  /// 初始化指定模块（热插拔上线）：自动递归补注册/初始化其依赖
  ///
  /// 并发调用按 [_initChain] 串行执行；失败记录到 [initFailures] 后向调用方抛出。
  Future<void> initializeModule(String moduleName) {
    return _serializeInit(() async {
      _autoRegisterMissingDependencies();
      try {
        await _initModule(moduleName);
        _initFailures.remove(moduleName);
      } catch (error, stackTrace) {
        _recordInitFailure(moduleName, error, stackTrace);
        rethrow;
      }
    });
  }

  Future<T> _serializeInit<T>(Future<T> Function() action) async {
    final previous = _initChain;
    final completer = Completer<void>();
    final current = completer.future;
    _initChain = current;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_initChain, current)) _initChain = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  void _recordInitFailure(String moduleName, Object error, StackTrace st) {
    _initFailures[moduleName] = ModuleInitFailure(
      moduleName: moduleName,
      error: error,
      stackTrace: st,
    );
    appLog.error('ModuleManager: 模块 $moduleName 初始化失败（已隔离，继续其他模块）', data: {
      'module': moduleName,
      'error': error.toString(),
      'stack': st.toString(),
    });
  }

  /// 补注册缺失依赖模块（从已知清单）
  void _autoRegisterMissingDependencies() {
    final provider = _knownModulesProvider;
    if (provider == null) return;
    final known = provider();
    var changed = true;
    // 迭代：补注册的模块可能又引入新依赖
    while (changed) {
      changed = false;
      for (final module in _modules.values.toList()) {
        for (final dep in module.dependencies) {
          // 禁用中的模块不补注册（防 unregister 后被自动复活）
          if (!_modules.containsKey(dep) && !_disabledModules.contains(dep)) {
            final found = known.where((m) => m.moduleName == dep).toList();
            if (found.isNotEmpty) {
              _modules[dep] = found.first;
              changed = true;
            }
          }
        }
      }
    }
  }

  /// 单模块初始化（递归解析依赖）
  Future<void> _initModule(String name) async {
    // 禁用中的模块短路跳过（不修改 _initialized，保持 isInitialized 真实）
    if (_disabledModules.contains(name)) return;
    final module = _modules[name];
    if (module == null) {
      throw StateError('模块 $name 未注册');
    }
    if (_initialized.contains(name)) return;

    // 递归初始化依赖（模块名依赖）
    for (final dep in module.dependencies) {
      if (!_initialized.contains(dep)) {
        final depFailure = _initFailures[dep];
        if (depFailure != null && !_disabledModules.contains(dep)) {
          throw StateError(
            '模块 ${module.moduleName} 依赖的模块 $dep 初始化失败: '
            '${depFailure.errorMessage}',
          );
        }
        await _initModule(dep);
      }
    }
    // 服务类型依赖：若未绑定且清单中有对应模块，尝试解析
    for (final serviceType in module.serviceDependencies) {
      if (!_services.containsKey(serviceType)) {
        throw StateError('模块 ${module.moduleName} 的服务依赖 $serviceType 未绑定');
      }
    }

    final ctx = _context ?? ModuleContext(config: null, manager: this);
    // 自身初始化 → 绑定（原子完成）
    await module.onInit(ctx);
    await module.onRegister(ctx);
    _initialized.add(name);
    _initFailures.remove(name);
  }

  /// 拓扑分层：返回按依赖深度分层的模块名列表（同层内按 priority 排序）
  ///
  /// 每层内的模块依赖均已不在 remaining（即已被更早层处理或本就未注册）。
  List<List<String>> _topologicalLayers() {
    final layers = <List<String>>[];
    final remaining = Map<String, AppModule>.from(_modules);

    while (remaining.isNotEmpty) {
      // 依赖全部已被处理（不在 remaining）的模块进入本层
      final ready = remaining.entries
          .where((e) =>
              e.value.dependencies.every((d) => !remaining.containsKey(d)))
          .toList()
        ..sort((a, b) => a.value.priority.compareTo(b.value.priority));

      if (ready.isEmpty) {
        final blocked = remaining.keys.join(', ');
        throw StateError('模块依赖无法满足（可能缺失依赖模块）: $blocked');
      }

      final layer = ready.map((e) => e.key).toList();
      layers.add(layer);
      for (final name in layer) {
        remaining.remove(name);
      }
    }
    return layers;
  }

  /// 检测循环依赖（DFS）
  void _detectCycles() {
    final visiting = <String>{};
    final visited = <String>{};

    void dfs(String name, List<String> chain) {
      if (visiting.contains(name)) {
        final start = chain.indexOf(name);
        final cycle = [...chain.sublist(start), name];
        throw StateError('检测到模块循环依赖: ${cycle.join(' → ')}');
      }
      if (visited.contains(name)) return;
      visiting.add(name);
      chain.add(name);
      final module = _modules[name];
      if (module != null) {
        for (final dep in module.dependencies) {
          if (_modules.containsKey(dep)) {
            dfs(dep, chain);
          }
        }
      }
      chain.removeLast();
      visiting.remove(name);
      visited.add(name);
    }

    for (final name in _modules.keys) {
      dfs(name, []);
    }
  }

  /// 获取服务实现（未注册返回 null）
  ///
  /// 主路径性能入口：调用方缓存返回值后直接调用接口方法。
  /// 若注册了延迟工厂（[lazyPut]）且尚未创建，则首次调用创建并缓存。
  T? get<T>() {
    final impl = _services[T];
    if (impl != null) return impl is T ? impl as T : null;
    final factory = _lazyFactories[T];
    if (factory != null) {
      final created = factory();
      _services[T] = created as Object;
      _lazyFactories.remove(T);
      return created is T ? created as T : null;
    }
    return null;
  }

  /// 注册延迟工厂（等价 GetX lazyPut：首次 [get]/[require] 时创建并缓存）
  void lazyPut<T>(T Function() factory) {
    _lazyFactories[T] = factory as dynamic Function();
  }

  /// 获取服务实现（未注册抛异常）
  T require<T>() {
    final impl = get<T>();
    if (impl == null) {
      throw StateError('服务 $T 未注册（模块可能未上线或已下线）');
    }
    return impl;
  }

  /// 绑定服务实现（模块上线时调用）
  void bind<T>(T impl) {
    _services[T] = impl as Object;
    _lazyFactories.remove(T);
  }

  /// 按运行时类型绑定（供 ModuleContext.bindService 回调使用）
  void bindByType(Type type, Object impl) {
    _services[type] = impl;
    _lazyFactories.remove(type);
  }

  /// 解绑服务实现（模块下线时调用）
  void unbind<T>() {
    _services.remove(T);
    _lazyFactories.remove(T);
  }

  /// 按运行时类型解绑（供 ModuleContext.unbindService 回调使用）
  void unbindByType(Type type) {
    _services.remove(type);
    _lazyFactories.remove(type);
  }

  /// 是否已绑定服务
  bool hasService<T>() => _services.containsKey(T);

  /// 模块是否启用（未被运行时禁用）
  bool isModuleEnabled(String name) => !_disabledModules.contains(name);

  /// 运行时上下线开关。per-module Future 链序列化防双连击竞态。
  ///
  /// - 已初始化：unregisterModule(name)（触发 onUnregister 解绑服务 + unregistered 事件）
  ///   后再加入 [_disabledModules]
  /// - 未初始化：仅加入 [_disabledModules]（[_initModule] 短路跳过，isInitialized 保持 false）
  /// - 有活跃依赖者（dependencies 含 name 且已初始化的模块）时返回 false 拒绝
  /// - 幂等：已 disabled 时重复 disable 无操作
  /// - 启用：从 [_knownModulesProvider] 查 AppModule 实例 → 移除 disabled → activate
  /// - 异常安全：无论成功/异常，finally 都会复位本模块链（异常向上抛出但链已清理，
  ///   后续 toggle 可重试，不会因失败 future 卡死）
  Future<bool> setModuleEnabled(String name, bool enabled) async {
    final prev = _toggleChains[name];
    final completer = Completer<void>();
    final chain = prev ?? Future<void>.value();
    _toggleChains[name] = completer.future;
    try {
      await chain; // 等待前一操作完成（成功或失败均由其 finally 释放）
      return await _applyModuleEnabled(name, enabled);
    } finally {
      // 仅当链未被后续调用接管时移除（保持最新调用持有链）
      if (identical(_toggleChains[name], completer.future)) {
        _toggleChains.remove(name);
      }
      completer.complete(); // 释放后续等待（无论成败）
    }
  }

  /// [setModuleEnabled] 的实际执行体（由 per-module 链串行调度）
  Future<bool> _applyModuleEnabled(String name, bool enabled) async {
    if (enabled) {
      // 幂等：已启用
      if (!_disabledModules.contains(name)) return true;
      final provider = _knownModulesProvider;
      final known = provider?.call() ?? const <AppModule>[];
      final found = known.where((m) => m.moduleName == name).toList();
      if (found.isEmpty) return false;
      _disabledModules.remove(name);
      await activate(found.first);
      return true;
    }

    // 幂等：已禁用
    if (_disabledModules.contains(name)) return true;
    // 依赖者检查：有活跃依赖者（已初始化且声明依赖本模块）时拒绝
    final hasActiveDependents = _modules.values.any(
      (m) =>
          m.dependencies.contains(name) && _initialized.contains(m.moduleName),
    );
    if (hasActiveDependents) return false;
    if (_initialized.contains(name)) {
      await unregisterModule(name);
    }
    _disabledModules.add(name);
    return true;
  }

  /// 已绑定的服务类型列表
  List<Type> get serviceTypes => _services.keys.toList();

  void _emit(String moduleName, ModuleLifecycle lifecycle) {
    if (_changeController.isClosed) return;
    _changeController.add(ModuleEvent(
      moduleName: moduleName,
      lifecycle: lifecycle,
    ));
  }

  /// 清空全部模块与服务（测试/重置用）
  Future<void> clear() async {
    final pending = _initChain;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        // 在途初始化失败不阻断测试/重置清理。
      }
    }
    _initChain = null;
    final names = _modules.keys.toList();
    for (final name in names) {
      await unregisterModule(name);
    }
    _services.clear();
    _lazyFactories.clear();
    _initialized.clear();
    _disabledModules.clear();
    _toggleChains.clear();
    _initFailures.clear();
  }

  /// 释放资源
  void dispose() {
    _changeController.close();
  }
}
