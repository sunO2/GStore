import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/router/module_route_guard.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleLoader.dart' show ModuleProgressCallback;
import 'package:gstore/core/rust/ModuleManager.dart' show RustModuleInstance;
import 'package:gstore/core/rust/generated/bridge.dart' show ModuleHandle;
import 'package:gstore/core/routers.dart';
import 'package:mockito/mockito.dart';

class _FakeModuleHandle extends Mock implements ModuleHandle {}

class _FakeRustModuleInstance extends Mock implements RustModuleInstance {}

GoRouterState _stateFor(String location, {Object? extra}) {
  final uri = Uri.parse(location);
  return GoRouterState(
    appRouter.configuration,
    uri: uri,
    matchedLocation: uri.path,
    fullPath: uri.path,
    pathParameters: const <String, String>{},
    pageKey: ValueKey<String>(location),
    extra: extra,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bootstrap = ModuleBootstrap.instance;

  setUp(() {
    bootstrap.debugReset();
    ModuleRouteHandoff.instance.debugReset();
  });

  tearDown(() {
    bootstrap.debugReset();
    ModuleRouteHandoff.instance.debugReset();
  });

  void configureReady() {
    bootstrap.debugConfigure(
      ensureOverride: (
        String module, {
        required bool allowDownload,
        ModuleProgressCallback? onProgress,
      }) async => true,
      loadOverride: (String module) async => _FakeModuleHandle(),
      factoryOverride: (ModuleHandle handle) async => _FakeRustModuleInstance(),
      delayOverride: (Duration duration) async {},
    );
  }

  group('路由插件需求声明', () {
    test('代理/仓库/性能/本地模型/下载中心声明了对应模块', () {
      expect(requiredModulesForRoute(_stateFor(AppRoute.proxy)), ['proxy']);
      expect(
        requiredModulesForRoute(_stateFor(AppRoute.proxyCaptureSettings)),
        ['proxy'],
      );
      expect(requiredModulesForRoute(_stateFor(AppRoute.proxyCaptureCa)), [
        'proxy',
      ]);
      expect(requiredModulesForRoute(_stateFor(AppRoute.fdroidRepo)), ['repo']);
      expect(requiredModulesForRoute(_stateFor(AppRoute.perfMonitor)), [
        'perf',
      ]);
      expect(requiredModulesForRoute(_stateFor(AppRoute.perfProfiles)), [
        'perf',
      ]);
      expect(requiredModulesForRoute(_stateFor(AppRoute.localLlm)), ['llm']);
      expect(requiredModulesForRoute(_stateFor(AppRoute.downloadCenter)), [
        'download',
      ]);
    });

    test('动作级路由与中转页自身不整页拦截', () {
      expect(requiredModulesForRoute(_stateFor(AppRoute.home)), isEmpty);
      expect(requiredModulesForRoute(_stateFor(AppRoute.qrTool)), isEmpty);
      expect(
        requiredModulesForRoute(_stateFor(AppRoute.requestDebug)),
        isEmpty,
      );
      expect(
        requiredModulesForRoute(_stateFor(AppRoute.modulePrepare)),
        isEmpty,
      );
    });
  });

  group('moduleRouteRedirect', () {
    test('模块未就绪时跳到中转页，并保留原始 query 与 extra', () {
      final extra = <String, Object?>{'from': 'test'};
      final state = _stateFor('${AppRoute.proxy}?tab=1', extra: extra);

      final target = moduleRouteRedirect(state);
      expect(target, isNotNull);
      expect(target, startsWith(AppRoute.modulePrepare));
      final token = Uri.parse(target!).queryParameters['token'];
      expect(token, isNotNull);

      final entry = ModuleRouteHandoff.instance.take(token!);
      expect(entry, isNotNull);
      expect(entry!.targetLocation, '${AppRoute.proxy}?tab=1');
      expect(entry.extra, same(extra));
      expect(entry.modules, ['proxy']);

      // 交接记录一次性消费。
      expect(ModuleRouteHandoff.instance.take(token), isNull);
    });

    test('模块已通过路由准备后就绪时直接放行', () async {
      configureReady();
      await bootstrap.prepareRouteModule('proxy');
      expect(bootstrap.isReadyForRoute('proxy'), isTrue);

      final state = _stateFor(AppRoute.proxy);
      expect(moduleRouteRedirect(state), isNull);
    });

    test('中转页自身永不重定向（避免循环）', () {
      configureReady();
      final state = _stateFor(AppRoute.modulePrepare);
      expect(moduleRouteRedirect(state), isNull);
    });
  });

  group('prepareRouteModule', () {
    test('proxy 准备会安装+加载并缓存默认实例，目标页可直接复用', () async {
      configureReady();
      await bootstrap.prepareRouteModule('proxy');

      expect(bootstrap.isReadyForRoute('proxy'), isTrue);
      expect(bootstrap.hasInstance('proxy'), isTrue);
      // 默认实例已缓存：后续 acquire 命中缓存，不再重新 loading。
      final inst = await bootstrap.acquire('proxy');
      expect(inst, isNotNull);
    });

    test('repo/download 走 ensureMounted，不创建默认 Dart 实例', () async {
      configureReady();
      await bootstrap.prepareRouteModule('repo');
      await bootstrap.prepareRouteModule('download');

      expect(bootstrap.isReadyForRoute('repo'), isTrue);
      expect(bootstrap.isReadyForRoute('download'), isTrue);
      expect(bootstrap.hasInstance('repo'), isFalse);
      expect(bootstrap.hasInstance('download'), isFalse);

      // 目标页后续用自定义身份键创建实例时不再发布 downloading/initializing。
      final events = <ModuleBootstrapState>[];
      final sub = bootstrap.watch('repo').listen(events.add);
      await bootstrap.acquire('repo', instanceKey: 'source-a');
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(
        events.where((e) => e.phase == ModuleBootstrapPhase.downloading),
        isEmpty,
      );
      expect(
        events.where((e) => e.phase == ModuleBootstrapPhase.initializing),
        isEmpty,
      );
    });

    test('invalidate 清除路由准备标记，需重新准备', () async {
      configureReady();
      await bootstrap.prepareRouteModule('proxy');
      expect(bootstrap.isReadyForRoute('proxy'), isTrue);

      bootstrap.invalidate('proxy');
      expect(bootstrap.isReadyForRoute('proxy'), isFalse);
    });

    test('ensure 失败抛出 ModuleInstallFailedException 并保留 failed 终态', () async {
      bootstrap.debugConfigure(
        ensureOverride: (
          String module, {
          required bool allowDownload,
          ModuleProgressCallback? onProgress,
        }) async => false,
        delayOverride: (Duration duration) async {},
      );

      await expectLater(
        bootstrap.prepareRouteModule('proxy'),
        throwsA(isA<ModuleInstallFailedException>()),
      );
      expect(bootstrap.isReadyForRoute('proxy'), isFalse);
      expect(bootstrap.stateOf('proxy')?.phase, ModuleBootstrapPhase.failed);
    });
  });
}
