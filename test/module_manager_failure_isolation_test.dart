// WS-E A3：ModuleManager 单模块初始化失败隔离、失败记录与并发串行保护。

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/module/module.dart';

class _NamedModule extends AppModule {
  _NamedModule(
    this.moduleName, {
    this.dependencies = const [],
    this.onInitHook,
  });

  @override
  final String moduleName;

  @override
  final List<String> dependencies;

  final Future<void> Function()? onInitHook;

  int initCalls = 0;
  int registerCalls = 0;

  @override
  Future<void> onInit(ModuleContext context) async {
    initCalls++;
    await onInitHook?.call();
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    registerCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);
  });

  test('initializeAll 单模块失败不阻断同层与后续层，并记录失败', () async {
    final manager = ModuleManager.instance;
    final order = <String>[];

    final failing = _NamedModule('failing', onInitHook: () async {
      order.add('failing');
      throw StateError('boom');
    });
    final sibling = _NamedModule('sibling', onInitHook: () async {
      order.add('sibling');
    });
    final dependent = _NamedModule('dependent', dependencies: ['failing'],
        onInitHook: () async {
      order.add('dependent');
    });
    final independent = _NamedModule('independent', onInitHook: () async {
      order.add('independent');
    });

    await manager.registerModule(failing);
    await manager.registerModule(sibling);
    await manager.registerModule(dependent);
    await manager.registerModule(independent);

    await manager.initializeAll();

    expect(order, containsAll(<String>['failing', 'sibling', 'independent']));
    expect(order, isNot(contains('dependent')),
        reason: '依赖失败模块的模块应被标记失败而不是继续执行 onInit');
    expect(manager.isInitialized('failing'), isFalse);
    expect(manager.isInitialized('sibling'), isTrue);
    expect(manager.isInitialized('independent'), isTrue);
    expect(manager.isInitialized('dependent'), isFalse);
    expect(manager.initFailures.containsKey('failing'), isTrue);
    expect(manager.initFailures.containsKey('dependent'), isTrue);
    expect(manager.initFailures['failing']!.errorMessage, contains('boom'));
    expect(manager.lastInitFailure, isNotNull);
  });

  test('initializeAll 同层多模块失败全部记录且其他层继续', () async {
    final manager = ModuleManager.instance;
    final ok = <String>[];
    for (final name in ['fail_a', 'fail_b']) {
      await manager.registerModule(_NamedModule(name,
          onInitHook: () async => throw StateError('$name boom')));
    }
    await manager.registerModule(_NamedModule('ok_a', onInitHook: () async {
      ok.add('ok_a');
    }));
    await manager.registerModule(
        _NamedModule('ok_b', dependencies: ['fail_a'], onInitHook: () async {
      ok.add('ok_b');
    }));
    await manager.registerModule(
        _NamedModule('ok_c', dependencies: ['ok_a'], onInitHook: () async {
      ok.add('ok_c');
    }));

    await manager.initializeAll();

    expect(manager.initFailures.keys,
        containsAll(<String>['fail_a', 'fail_b', 'ok_b']));
    expect(manager.isInitialized('fail_a'), isFalse);
    expect(manager.isInitialized('fail_b'), isFalse);
    expect(manager.isInitialized('ok_a'), isTrue);
    expect(manager.isInitialized('ok_c'), isTrue);
    expect(ok, containsAll(<String>['ok_a', 'ok_c']));
  });

  test('initializeModule 失败向上抛出并记录，后续 initializeModule 可继续', () async {
    final manager = ModuleManager.instance;
    await manager.registerModule(_NamedModule('bad',
        onInitHook: () async => throw StateError('bad module')));
    await manager.registerModule(_NamedModule('good'));

    await expectLater(
      manager.initializeModule('bad'),
      throwsA(isA<StateError>()),
    );
    expect(manager.initFailures['bad']!.errorMessage, contains('bad module'));

    await manager.initializeModule('good');
    expect(manager.isInitialized('good'), isTrue);
  });

  test('initializeModule 并发调用被串行化（不会同时执行 onInit）', () async {
    final manager = ModuleManager.instance;
    var active = 0;
    var maxActive = 0;

    Future<void> body() async {
      active++;
      if (active > maxActive) maxActive = active;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      active--;
    }

    await manager.registerModule(_NamedModule('serial_a', onInitHook: body));
    await manager.registerModule(_NamedModule('serial_b', onInitHook: body));

    await Future.wait(<Future<void>>[
      manager.initializeModule('serial_a'),
      manager.initializeModule('serial_b'),
    ]);

    expect(maxActive, 1, reason: 'initializeModule 并发调用必须串行执行');
    expect(manager.isInitialized('serial_a'), isTrue);
    expect(manager.isInitialized('serial_b'), isTrue);
  });

  test('unregisterModule 下线钩子抛异常被隔离，仍移除模块并继续其他模块', () async {
    final manager = ModuleManager.instance;
    await manager.registerModule(_UnregisterFailingModule());
    await manager.registerModule(_NamedModule('healthy'));
    await manager.initializeAll();

    await expectLater(manager.unregisterModule('bad_unregister'), completes);
    expect(manager.hasModule('bad_unregister'), isFalse);
    expect(manager.isInitialized('bad_unregister'), isFalse);

    // 后一个模块仍可正常下线，不被前一个异常卡死。
    await expectLater(manager.unregisterModule('healthy'), completes);
    expect(manager.hasModule('healthy'), isFalse);
  });

  test('setModuleEnabled(false) 下线钩子失败仍完成禁用（不会卡死开关链）', () async {
    final manager = ModuleManager.instance;
    manager.registerKnownModules(() => [_UnregisterFailingModule()]);
    await manager.registerModule(_UnregisterFailingModule());
    await manager.initializeAll();

    expect(await manager.setModuleEnabled('bad_unregister', false), isTrue);
    expect(manager.hasModule('bad_unregister'), isFalse);
    expect(manager.isModuleEnabled('bad_unregister'), isFalse);
  });
}

/// onUnregister 恒抛错的模块（验证下线失败的隔离语义）。
class _UnregisterFailingModule extends AppModule {
  @override
  String get moduleName => 'bad_unregister';

  @override
  Future<void> onUnregister(ModuleContext context) async {
    throw StateError('unregister boom');
  }
}
