// ignore: unnecessary_import
import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_utils.dart';
import 'package:gstore/core/theme/theme_provider.dart';
import 'package:gstore/core/theme/theme_reveal.dart';
import 'package:gstore/core/theme/theme_state_store.dart';
import 'package:gstore/core/theme/theme_data_builder.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'package:gstore/compent/module_install_banner.dart';
import 'package:gstore/core/boot/startup_gate.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/agent/agent_tool_module.dart';
import 'package:gstore/core/download/download_pending_hint.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/config/config_initializer.dart';
import 'package:gstore/core/config/migration/config_migration_tool.dart';
import 'package:gstore/core/core_flags.dart';
import 'package:gstore/core/event/app_event_bus_bootstrap.dart';
import 'package:gstore/core/module/app_modules.dart';
import 'package:gstore/core/module/infra_modules.dart';
import 'package:gstore/core/module/module_toggle_config.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/perf/battery_history_gate.dart';
import 'package:gstore/core/browser/browser_intents.dart';
import 'package:gstore/core/fdroid/fdroid_repo_auto_sync.dart';
import 'package:gstore/core/fdroid/fdroid_repo_intent_bridge.dart';
import 'package:gstore/core/webview/webview_warmup.dart';
import 'package:gstore/core/config/startup_preferences.dart';
import 'package:gstore/core/navigation/app_shell_navigator.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/service/proxy_connect_controller.dart';
import 'package:gstore/core/service/proxy_connect_intent_bridge.dart';
import 'package:gstore/core/service/proxy_settings_config_watcher.dart';
import 'package:gstore/core/service/proxy_status_notification.dart';
import 'package:gstore/core/service/proxy_vpn_service.dart';
import 'package:gstore/core/rust/core_bootstrap.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/page/proxy/proxy_active_profile_store.dart';
import 'package:gstore/page/proxy/proxy_engine_settings_store.dart';
import 'package:gstore/page/proxy/proxy_home_facade.dart';
import 'package:gstore/page/proxy/proxy_routing_mode_store.dart';
import 'package:gstore/page/proxy/proxy_run_mode_store.dart';
import 'package:gstore/core/rust/DioModuleFetcher.dart';
import 'package:gstore/debug/core_smoke.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/ModuleDownloader.dart';
import 'package:gstore/core/rust/ModuleLoader.dart';
import 'package:gstore/core/rust/ModuleManifestClient.dart';

/// 首页焦点重置与全局转场已迁移至 lib/core/router/app_router.dart
/// （HomeFocusResetObserver）与主题 pageTransitionsTheme（转场复刻）。

registerService() async {
  // LogManager 单例惰性初始化（appLog 首次访问即创建；LogModule 负责注册到注册表）
  appLog.info('registerService: 开始');
  final sw = Stopwatch()..start();
  final degradedSteps = <String>[];

  Future<void> runStep(String name, FutureOr<void> Function() action) async {
    try {
      await action();
    } catch (error, stackTrace) {
      degradedSteps.add(name);
      appLog.error('registerService: 步骤 $name 失败（降级继续）', data: {
        'step': name,
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
  }

  // 统一事件总线：把 DB / 模块生命周期 / 配置事件源适配进 AppEventBus
  // （幂等；配置变化将经此下行到 Rust 模块）
  await runStep('event-bus-bootstrap', AppEventBusBootstrap.initialize);

  // 代理状态通知（应用级）：订阅代理模块事件，动态展示上/下行速率、当前订阅、
  // 当前节点与代理模式。best-effort，且不主动加载代理模块（按需安装门禁），
  // 初始化失败绝不影响启动。
  await runStep(
    'proxy-status-notification',
    () => unawaited(ProxyStatusNotificationService.instance.start()),
  );

  // 快捷设置磁贴「连接」意图桥（QS tile → MainActivity 的 ACTION_PROXY_CONNECT）：
  // 冷启动 / 回前台消费一次性请求，命中则复用首页同款连接编排器（best-effort，
  // 失败绝不影响启动）。
  await runStep('proxy-connect-intent-bridge', _startProxyConnectIntentBridge);

  // 快捷设置磁贴「长按」意图桥：复用 ProxyConnectIntentBridge 作为通用 pending
  // 意图桥（仅注入接缝不同），冷启动 / 回前台消费一次性请求，命中则跳转代理页
  // （best-effort，失败绝不影响启动）。
  await runStep('proxy-open-intent-bridge', _startProxyOpenIntentBridge);

  // 接线原生模块远程下载源：slim 包未内置 libgstore_mod_*.so 时，
  // 首次使用/管理页下载经此清单解析 Release 资产。Release 元数据
  //（api.github.com）直连；仅清单正文（github.com 资产）经代理读取。
  // 随包 v2 清单为签名 APK 内可信下限：其命名资产的哈希固定于 APK 内，
  // 网络/缓存不可用时亦可兜底（本地未生成该资产则自动关闭兜底）。
  await runStep('rust-module-remote-source', () {
    RustModuleLoader.instance.configureRemote(
      manifestSource: ModuleManifestClient(
        proxyProvider: ModuleDownloader.configuredProxy, // 与 .so 下载同一代理规则
        bundledManifestLoader: (key) async {
          try {
            return await rootBundle.loadString(key);
          } catch (_) {
            return null; // 本地构建/未生成资产 → 关闭兜底
          }
        },
      ),
      downloader: DioModuleFetcher.rhttp(),
    );
  });

  // 统一「按需安装」门（on-use install gate）：llm 属大体积 arm64 模块，
  // 安装前必须经统一底部弹层确认（[ModuleInstallPolicy.confirm]）。
  // 处理器仅在真正请求安装时被调用，不阻塞启动；无宿主 context 时安全拒绝。
  await runStep('module-install-confirm-handler', () {
    ModuleBootstrap.instance.setConfirmHandler(confirmLargeModuleInstall);
  });

  // 初始化模块中心：注入上下文（配置/Agent 工具/服务联动）并注册全部模块。
  // 模块通过 dependencies 声明依赖，ModuleManager 拓扑排序 + 分层并行初始化
  //（类似 Linux 包管理器：依赖就绪后才初始化下一层，同层无依赖模块并行）。
  await runStep('module-manager', () => _initModuleManager(sw));

  if (degradedSteps.isEmpty) {
    appLog.info('registerService: 全部初始化完成（总耗时 ${sw.elapsedMilliseconds}ms）');
  } else {
    appLog.warning('registerService: 初始化完成但存在降级步骤', data: {
      'elapsedMs': sw.elapsedMilliseconds,
      'degradedSteps': degradedSteps,
    });
  }
}

/// 启动磁贴连接意图桥：冷启动 / 回前台消费 `consumeProxyConnect`，命中则连接。
///
/// [ProxyVpnTrigger.consumeProxyConnect] 已对平台通道缺失 / 原生报错防御；
/// 命中触发 [_connectFromTileRequest]，复用 [ProxyConnectController] 与代理首页
/// 完全一致的连接流程。桥对象由 `WidgetsBinding` 观察者列表持有，无需额外引用。
void _startProxyConnectIntentBridge() {
  ProxyConnectIntentBridge(
    consumeRequest: ProxyVpnTrigger.consumeProxyConnect,
    onConnectRequested: _connectFromTileRequest,
  ).start();
}

/// 磁贴连接请求命中后的连接动作（镜像代理首页 `initState` 的编排器构造）。
///
/// 读取持久化的运行模式（默认 VPN）与选中订阅 id，经 [ProxyConnectController]
/// 执行 `prepare → core.start → 重放路由模式`。best-effort：任何失败（模块不可用 /
/// 未授权 / 存储异常）仅记录日志，绝不崩溃 App。
Future<void> _connectFromTileRequest() async {
  try {
    final runMode =
        await const ConfigStoreProxyRunModeStore().read() ?? ProxyMode.vpn;
    final profileId = await const ConfigStoreProxyActiveProfileStore().read();
    await ProxyConnectController(
      facade: ProxyModuleHomeFacade(),
      vpnConsent: const PlatformProxyVpnConsent(),
      engineSettingsStore: const ConfigStoreProxyEngineSettingsStore(),
      routingModeStore: const ConfigStoreProxyRoutingModeStore(),
    ).connect(targetMode: runMode, profileId: profileId);
    appLog.info('快捷磁贴：连接请求已交由 ProxyConnectController 处理');
  } catch (e, st) {
    appLog.error('快捷磁贴：连接失败（已忽略，不影响 App）', data: {
      'error': e.toString(),
      'stack': st.toString(),
    });
  }
}

/// 启动磁贴「长按 → 打开代理页」意图桥。
///
/// 复用 [ProxyConnectIntentBridge] 作为通用 pending 意图桥：长按由系统解析到
/// 声明 `QS_TILE_PREFERENCES` 的 MainActivity，原生置位一次性标志，
/// [ProxyVpnTrigger.consumeProxyOpen] 消费命中后跳转代理页。best-effort。
void _startProxyOpenIntentBridge() {
  ProxyConnectIntentBridge(
    consumeRequest: ProxyVpnTrigger.consumeProxyOpen,
    onConnectRequested: _openProxyPageFromTileRequest,
  ).start();
}

/// 磁贴长按请求命中后的动作：首帧后 push 代理页。
///
/// 冷启动时路由器可能尚未就绪，故排到首帧之后；失败仅记录日志，绝不崩溃 App。
Future<void> _openProxyPageFromTileRequest() async {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    try {
      appRouter.push(AppRoute.proxy);
      appLog.info('快捷磁贴：长按请求已跳转网络调试页');
    } catch (e) {
      debugPrint('[ProxyTileOpen] 跳转代理页失败（已忽略）: $e');
    }
  });
}

/// 门控启动电池/功耗历史采样器（Scene `power8.records` 等价，todo 19）。
///
/// **默认 OFF**：仅当持久化配置 `perf.history.enabled`
/// （[ConfigKeys.perfHistoryEnabled]）为 `true` 时才启动；未开启 / 未设置时
/// **不启动、也不实例化 Rust `PerfModule`**（单例惰性构造，`start()` 前不采样）。
/// 用户经性能页「后台采样」开关显式开启/关闭（见 `lib/page/perf/logic.dart`
/// `toggleSampling`），该开关写回本键，故下次启动由本门控恢复。
///
/// 单例 [batteryHistoryRecorder] 按 Scene 节拍（1s 初始延迟 + 3s 周期）采样；
/// 门控（亮屏、非充电/满电、数值完整）与静默语义见
/// `battery_history_recorder.dart`。**manifest 决策**：本记录器在 Flutter 进程内
/// 运行、不新增任何前台服务 / 权限 / 组件，故 **无需 AndroidManifest 变更**
/// （电池经既有 Rust `PerfModule`；屏幕 / 前台经既有 Shizuku 通道）。best-effort：
/// 读取配置失败按关闭处理，启动失败仅记录日志，绝不阻塞或崩溃 App。
Future<void> _startBatteryHistoryRecorderIfEnabled() async {
  final started = await startBatteryHistoryRecorderIfEnabled(
    log: (message) => appLog.info(message),
  );
  if (!started) {
    appLog.debug('电池历史采样器未启用（perf.history.enabled 未开启），跳过启动');
  }
}

/// 请求设备显示支持的最高刷新率（120Hz / 90Hz / 144Hz 等）。
///
/// 经 Android 平台通道 `gstore/display_refresh` 调用原生
/// [DisplayRefreshChannel]：读 `Display.getSupportedModes()` 选最高 fps 模式，
/// 经 `preferredDisplayModeId` + `Surface.setFrameRate` 应用。非 Android /
/// 通道缺失 / 设备不支持一律静默降级（返回 `null` 或抛错都忽略），
/// 绝不阻塞或崩溃启动。幂等：可重复调用。
Future<void> _applyHighestRefreshRate() async {
  if (!Platform.isAndroid) return;
  try {
    const channel = MethodChannel('gstore/display_refresh');
    final result =
        await channel.invokeMethod<dynamic>('applyHighestRefreshRate');
    appLog.info('高刷新率：已请求设备最高刷新率', data: {
      'result': result?.toString() ?? 'null',
    });
  } catch (e) {
    appLog.warning('高刷新率：请求失败（已忽略，不影响启动）', data: {
      'error': e.toString(),
    });
  }
}

/// llm 大体积 arm64 模块的安装确认处理（[ModuleInstallPolicy.confirm]）。
///
/// 经统一底部弹层 [AppDialogs.showConfirmSheet] 呈现（GStore 设计规范：
/// 禁止裸 `showDialog` / `Get.defaultDialog` / 手写 `showModalBottomSheet`）。
///
/// 宿主 Navigator 尚未挂载（`appNavigatorKey.currentContext == null`）时返回
/// `false`（拒绝安装）且**绝不抛错**，由 [ModuleBootstrap] 归一为「用户拒绝」。
Future<bool> confirmLargeModuleInstall(String module) async {
  final ctx = appNavigatorKey.currentContext;
  if (ctx == null) return false;
  final ok = await AppDialogs.showConfirmSheet(
    title: '安装模块',
    message: '该模块体积较大且仅支持 arm64 设备，需下载后使用。',
    confirmText: '下载并继续',
    cancelText: '取消',
  );
  return ok ?? false;
}

/// 读取当前在线 [AgentToolsModule] 持有的工具名集合（未注册时为空）。
///
/// 作为 [ModuleContext.unregisterAgentTools] 的防御性过滤依据：其他模块下线
/// 时不得误删单一清单持有方仍然提供的工具。
Set<String> _agentToolsOwnedNames(ModuleManager manager) {
  final toolsModule = manager.getModule(AgentToolsModule.moduleNameValue);
  if (toolsModule is! AgentToolsModule) return const <String>{};
  return toolsModule.tools.map((tool) => tool.toolName).toSet();
}

/// 构建注入给 [ModuleManager] 的模块上下文。
///
/// Agent 工具注册/注销回调以 [AgentToolsModule.tools] 为单一清单来源：
/// - 注册：仅接收 [AgentToolModule] 实例，转发到当前已绑定的 [AgentService]
///   （未绑定则忽略，由 AgentToolsModule.onRegister 在绑定后统一注册）；
/// - 注销：过滤掉仍由在线 [AgentToolsModule] 持有的工具名，避免任意其他
///   模块热插拔下线时误删 AgentToolsModule 单一清单仍提供的工具。
@visibleForTesting
ModuleContext buildModuleContext(ModuleManager manager) {
  return ModuleContext(
    config: ConfigService.instance,
    bindService: (type, impl) => manager.bindByType(type, impl),
    unbindService: (type) => manager.unbindByType(type),
    registerAgentTools: (rawTools) {
      final tools =
          rawTools.whereType<AgentToolModule>().toList(growable: false);
      if (tools.isEmpty) return;
      final agent = manager.get<AgentService>();
      if (agent == null) {
        // AgentToolsModule 尚未初始化或已禁用：由该模块统一注册，避免重复。
        appLog.debug(
            'ModuleContext.registerAgentTools: AgentService 未绑定，忽略 ${tools.length} 个工具');
        return;
      }
      agent.registerAgentTools(tools);
    },
    unregisterAgentTools: (toolNames) {
      if (toolNames.isEmpty) return;
      final agent = manager.get<AgentService>();
      if (agent == null) return;
      final ownedByAgentTools = _agentToolsOwnedNames(manager);
      final names = toolNames
          .where((name) => !ownedByAgentTools.contains(name))
          .toList(growable: false);
      if (names.isEmpty) return;
      agent.unregisterAgentTools(names);
    },
    manager: manager,
  );
}

/// 初始化模块中心
///
/// 1. 注入 ModuleContext：Agent 工具注册/注销、服务绑定/解绑、配置服务联动
/// 2. 注册全部基础设施 + 业务模块（登记，不初始化）
/// 3. initializeAll：按依赖拓扑排序分层并行初始化（onInit → onRegister）
Future<void> _initModuleManager(Stopwatch sw) async {
  final manager = ModuleManager.instance;

  manager.injectContext(buildModuleContext(manager));

  // 内置模块清单（initializeModule 自动补注册依赖时查找）
  manager.registerKnownModules(() => [...InfraModules.all, ...CoreModules.all]);

  // 注册全部模块（登记，不初始化）；单模块登记失败不阻断其余模块。
  Future<void> registerOne(AppModule module) async {
    try {
      await manager.registerModule(module);
    } catch (error, stackTrace) {
      appLog.error('_initModuleManager: 注册模块 ${module.moduleName} 失败（降级继续）',
          data: {
            'module': module.moduleName,
            'error': error.toString(),
            'stack': stackTrace.toString(),
          });
    }
  }

  await registerOne(LogModule());
  for (final module in InfraModules.all) {
    await registerOne(module);
  }
  for (final module in CoreModules.all) {
    await registerOne(module);
  }
  appLog.info('_initModuleManager: 已注册 ${manager.moduleCount} 个模块');

  // 模块开关预置：按持久化配置禁用（仅 9 个可开关业务模块；update/badge/infra 恒启用）。
  // 必须位于 registerModule 循环之后、initializeAll 之前——disabled 模块启动即跳过
  //（_initModule 短路，isInitialized 保持 false，业务模块启动跳过真实生效）。
  try {
    await ModuleToggleConfig.preApplyToggles(manager);
  } catch (error, stackTrace) {
    appLog.error('_initModuleManager: 模块开关预置失败（降级继续初始化）', data: {
      'error': error.toString(),
      'stack': stackTrace.toString(),
    });
  }

  // 按依赖拓扑排序分层并行初始化
  // 任一模块 onInit/onRegister 抛异常 → ModuleManager 捕获并记录，继续其他模块/层，
  // 不闪退；已初始化模块的服务保持可用，失败模块对应功能降级（日志查看器可见）。
  final initSw = Stopwatch()..start();
  try {
    await manager.initializeAll();
    initSw.stop();
    final failures = manager.initFailures;
    if (failures.isEmpty) {
      appLog.info(
          '_initModuleManager: 全部模块初始化完成（${initSw.elapsedMilliseconds}ms）');
    } else {
      appLog.warning(
          '_initModuleManager: 模块初始化完成但存在降级（${failures.length} 个失败，'
          '${initSw.elapsedMilliseconds}ms）',
          data: {
            'failedModules': failures.keys.toList(),
          });
    }
  } catch (e, st) {
    initSw.stop();
    appLog.error('_initModuleManager: 模块初始化异常（降级继续启动）', data: {
      'elapsedMs': initSw.elapsedMilliseconds,
      'error': e.toString(),
      'stack': st.toString(),
    });
  }
}

/// 全局错误处理重入保护：避免日志系统自身异常递归进入全局错误入口。
bool _reportingGlobalError = false;

/// 安装全局错误入口（Flutter framework 错误 + 平台/异步错误）。
///
/// 统一经 `appLog.error` 记录；日志写入本身异常时静默丢弃，禁止递归/崩溃。
@visibleForTesting
void installGlobalErrorHandlers() {
  FlutterError.onError = (FlutterErrorDetails details) {
    reportGlobalError(
      details.exception,
      details.stack ?? StackTrace.current,
      source: 'flutter',
      details: details,
    );
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stackTrace) {
    reportGlobalError(error, stackTrace, source: 'platform');
    // 已处理：返回 true 避免平台继续上报/终止进程。
    return true;
  };
}

/// 统一上报未捕获异常到日志系统（best-effort，绝不抛出）。
@visibleForTesting
void reportGlobalError(
  Object error,
  StackTrace stackTrace, {
  String source = 'zone',
  FlutterErrorDetails? details,
}) {
  if (_reportingGlobalError) return;
  _reportingGlobalError = true;
  try {
    final data = <String, dynamic>{
      'source': source,
      'error': error.toString(),
      'stack': stackTrace.toString(),
    };
    if (details != null) {
      if (details.library != null) data['library'] = details.library;
      if (details.context != null) data['context'] = details.context.toString();
    }
    appLog.error('全局未捕获异常', data: data);
  } catch (_) {
    // 日志系统自身异常：静默丢弃，禁止递归触发全局错误入口。
  } finally {
    _reportingGlobalError = false;
  }
}

void main() {
  runZonedGuarded(
    () {
      installGlobalErrorHandlers();
      unawaited(_bootstrap());
    },
    (error, stackTrace) {
      reportGlobalError(error, stackTrace, source: 'zone');
    },
  );
}

Future<void> _bootstrap() async {
  final bootSw = Stopwatch()..start();
  void bootMark(String node) =>
      appLog.info('⏱️ boot: $node elapsedMs=${bootSw.elapsedMilliseconds}');
  bootMark('main-enter');

  WidgetsFlutterBinding.ensureInitialized();
  // binding 初始化后再装一次，防止平台/引擎初始化过程重置 onError 句柄。
  installGlobalErrorHandlers();
  // 首页/浏览器双根分支切换器的兜底路由（shell 首帧前也能导航）。
  AppShellNavigator.attachRouter(() => appRouter);
  // 启动页偏好：首帧前同步可用，GoRouter 首次 redirect 据此进入首页/浏览器。
  await StartupPreferences.load();
  bootMark('binding-ready');

  // 图片缓存上限：默认 1000 条 / 100MB 对长会话（抓包截图、README 图、
  // 图标）过大，且 release 下不会提前回收。按条目 + 字节双限，避免
  // 大图长期驻留把内存顶到 OOM。
  PaintingBinding.instance.imageCache
    ..maximumSize = 300
    ..maximumSizeBytes = 64 << 20;

  // 首帧优先：昂贵的启动装配（高刷 / 核心自举 / 配置 / 模块注册）整体挪到
  // runApp 之后（见 [_bootAfterFirstFrame]），使第一帧就是真实页面骨架
  //（chrome + 列表 loading），而不是装配期间的纯白窗口。
  // 单元测试从不调用 main()，故门默认关闭，测试行为与拆分前完全一致。
  StartupGate.enable();

  // 系统"管理空间"入口（ManageSpaceActivity）：Android 系统设置 →
  // 应用 → GStore → 存储 → 管理空间。中转 Activity 会复用 MainActivity
  // 并置位一次性请求标记，此处消费（冷启动）并交由 _ManageSpaceRouter
  // 在首帧后跳转缓存管理页（返回键回首页）；后台恢复场景由 Router 监听处理。
  // 实测 0ms，保留在 runApp 之前以维持既有语义（首帧即可知道要不要跳转）。
  _ManageSpaceRouterState.coldHit = await _consumeManageSpaceEntry();
  if (_ManageSpaceRouterState.coldHit) {
    // 管理空间是显式入口，优先于「启动进浏览器」。
    StartupPreferences.cancelColdStartRedirect();
  }
  bootMark('manage-space');

  // 电池/功耗历史采样器（Scene `power8` 等价，todo 19）：**默认 OFF**，仅当用户
  // 显式开启性能监控（持久化 `perf.history.enabled`）时启动。它读取持久化配置，
  // 因此必须晚于 Rust 核心 + 配置初始化（见 [_bootAfterFirstFrame] 的确定性
  // 序列），绝不在这里、核心就绪之前读配置/FFI。

  // ProviderScope：Riverpod 根容器（已迁移页面使用 ConsumerWidget/Notifier）。
  // 树结构不变，整体移入 [_AppRoot] 只是为了让 runApp 更早被调用。
  runApp(const ProviderScope(child: _AppRoot()));
  bootMark('run-app-called');

  // 「用 GStore 打开链接 / 分享链接到 GStore」：监听 Android 侧推来的 URL。
  BrowserIntents.start();
  // F-Droid 仓库深链（fdroidrepo[s]://）：监听原生推送并跳转仓库页等待确认。
  // 桥内部吞掉异常，这里再兜底一层，确保绝不阻塞/破坏启动。
  try {
    FdroidRepoIntentBridge.instance.start();
  } catch (error) {
    debugPrint('[FdroidRepoIntentBridge] 启动失败（已忽略）: $error');
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    bootMark('first-frame');
    // 浏览器 WebView 预热：首帧后延迟启动，真正打开浏览器时直接释放。
    WebViewWarmup.instance.schedule();
  });

  // 首帧后的启动装配：不阻塞首帧，完成后经 [StartupGate] 放行首屏列表加载。
  // 配置迁移 / 配置初始化 / 本地库迁移 / 模块注册全部在同一条 awaited 序列内，
  // 不存在额外的 post-frame 迁移触发（Todo 23 / C13）。
  unawaited(_bootAfterFirstFrame(bootSw));
}

/// 配置迁移进度框的载荷（与 [AppDialogs.showProgress] 的监听类型一致）。
typedef BootMigrationProgress = ({int done, int total, String message});

/// 启动配置阶段步骤标识（顺序与生产序列一致）。
enum BootConfigPhaseStep {
  coreReady('core-ready'),
  configMigration('config-migration'),
  configInit('config-init'),
  deferredMigrations('deferred-migrations'),
  batteryHistory('battery-history');

  final String node;
  const BootConfigPhaseStep(this.node);
}

/// 单个启动步骤的执行结果。
class BootConfigStepStatus {
  final BootConfigPhaseStep step;
  final bool success;
  final int elapsedMs;
  final String? error;
  final String? stackTrace;

  const BootConfigStepStatus({
    required this.step,
    required this.success,
    required this.elapsedMs,
    this.error,
    this.stackTrace,
  });

  bool get failed => !success;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'step': step.node,
        'success': success,
        'elapsedMs': elapsedMs,
        if (error != null) 'error': error,
      };

  @override
  String toString() =>
      'BootConfigStepStatus(${step.node}, success=$success, ${elapsedMs}ms'
      '${error == null ? '' : ', error=$error'})';
}

/// 启动配置阶段报告（所有步骤均被尝试执行，并记录成功/失败状态）。
class BootConfigPhaseReport {
  final List<BootConfigStepStatus> steps;

  const BootConfigPhaseReport({required this.steps});

  bool get allSucceeded => steps.every((s) => s.success);

  bool get degraded => !allSucceeded;

  List<BootConfigStepStatus> get failedSteps =>
      steps.where((s) => s.failed).toList(growable: false);

  BootConfigStepStatus? statusOf(BootConfigPhaseStep step) {
    for (final s in steps) {
      if (s.step == step) return s;
    }
    return null;
  }

  /// 可观测摘要（供日志/诊断使用；不包含 stackTrace，避免日志泄漏与膨胀）。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'allSucceeded': allSucceeded,
        'degraded': degraded,
        'failedSteps': failedSteps.map((s) => s.step.node).toList(),
        'steps': steps.map((s) => s.toJson()).toList(growable: false),
      };

  @override
  String toString() =>
      'BootConfigPhaseReport(allSucceeded=$allSucceeded, steps=$steps)';
}

class _BootStepOutcome {
  const _BootStepOutcome.success()
      : ok = true,
        error = null,
        stackTrace = null;

  const _BootStepOutcome.failure(this.error, this.stackTrace) : ok = false;

  final bool ok;
  final Object? error;
  final StackTrace? stackTrace;
}

Future<_BootStepOutcome> _guardBootStep(Future<void> Function() action) async {
  try {
    await action();
    return const _BootStepOutcome.success();
  } catch (error, stackTrace) {
    return _BootStepOutcome.failure(error, stackTrace);
  }
}

Future<_BootStepOutcome> _guardBootOutcome(
  Future<_BootStepOutcome> Function() action,
) async {
  try {
    return await action();
  } catch (error, stackTrace) {
    return _BootStepOutcome.failure(error, stackTrace);
  }
}

/// 配置启动阶段的可注入步骤（仅测试使用；生产全部使用默认实现）。
///
/// 生产序列（Todo 23 / C13，确定性、单一路径）：
///   核心就绪 → 配置迁移 → 配置初始化 → 本地库迁移 → 电池历史采样器 →
///   `registerService`。
@visibleForTesting
class BootConfigPhaseSeams {
  const BootConfigPhaseSeams({
    this.startCore,
    this.migrateConfig,
    this.initializeConfig,
    this.runDeferredMigrations,
    this.startBatteryHistory,
    this.navigatorReady,
    this.showMigrationProgress,
    this.dismissMigrationProgress,
  });

  final Future<void> Function()? startCore;
  final Future<ConfigMigrationReport> Function(
      ConfigMigrationProgress? onProgress)? migrateConfig;
  final Future<void> Function()? initializeConfig;
  final Future<void> Function()? runDeferredMigrations;
  final Future<void> Function()? startBatteryHistory;
  final Future<bool> Function()? navigatorReady;
  final void Function(ValueNotifier<BootMigrationProgress> progress)?
      showMigrationProgress;
  final void Function()? dismissMigrationProgress;
}

/// 运行「核心就绪之后」的配置启动阶段（生产唯一调用点：[_bootAfterFirstFrame]）。
///
/// 每一步都 `await`，顺序固定；每步独立 try/catch 并记录状态（[BootConfigPhaseReport]），
/// 单步失败只记录日志并继续后续步骤，绝不向上抛出。测试通过
/// [BootConfigPhaseSeams] 注入记录器，不需要真实的 FFI / platform channel。
@visibleForTesting
Future<BootConfigPhaseReport> runBootConfigPhase({
  BootConfigPhaseSeams seams = const BootConfigPhaseSeams(),
  void Function(String node)? mark,
}) async {
  final statuses = <BootConfigStepStatus>[];

  BootConfigStepStatus record(
    BootConfigPhaseStep step,
    Stopwatch sw,
    _BootStepOutcome outcome,
  ) {
    sw.stop();
    final status = BootConfigStepStatus(
      step: step,
      success: outcome.ok,
      elapsedMs: sw.elapsedMilliseconds,
      error: outcome.error?.toString(),
      stackTrace: outcome.stackTrace?.toString(),
    );
    statuses.add(status);
    if (outcome.ok) {
      appLog.debug('启动阶段 ${step.node} 完成（${status.elapsedMs}ms）');
    } else {
      appLog.error('启动阶段 ${step.node} 失败（降级继续）', data: {
        'step': step.node,
        'error': status.error,
        'stack': status.stackTrace,
      });
    }
    return status;
  }

  void callMark(String node) {
    try {
      mark?.call(node);
    } catch (error, stackTrace) {
      appLog.warning('启动阶段 mark($node) 回调失败（已忽略）', data: {
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
  }

  // 1) 核心就绪（失败也继续尝试后续步骤并逐项记录，不阻断 registerService）
  var sw = Stopwatch()..start();
  var outcome = await _guardBootStep(
      () async => await (seams.startCore ?? _defaultStartCore)());
  record(BootConfigPhaseStep.coreReady, sw, outcome);
  callMark('core-ready');

  // 2) 配置迁移（内部吞掉进度框/迁移异常并回传结果，外层仍兜底 try/catch）
  sw = Stopwatch()..start();
  outcome =
      await _guardBootOutcome(() => _runConfigMigrationWithProgress(seams));
  record(BootConfigPhaseStep.configMigration, sw, outcome);
  callMark('config-migration');

  // 3) 配置初始化
  sw = Stopwatch()..start();
  outcome = await _guardBootStep(() async =>
      await (seams.initializeConfig ?? ConfigInitializer.initialize)());
  record(BootConfigPhaseStep.configInit, sw, outcome);
  callMark('config-init');

  // 4) 本地库迁移
  sw = Stopwatch()..start();
  outcome = await _guardBootStep(() async =>
      await (seams.runDeferredMigrations ??
          CoreBootstrap.runDeferredMigrations)());
  record(BootConfigPhaseStep.deferredMigrations, sw, outcome);
  callMark('deferred-migrations');

  // 5) 电池历史采样器
  sw = Stopwatch()..start();
  outcome = await _guardBootStep(() async => await (seams.startBatteryHistory ??
      _startBatteryHistoryRecorderIfEnabled)());
  record(BootConfigPhaseStep.batteryHistory, sw, outcome);
  callMark('battery-history');

  final report = BootConfigPhaseReport(steps: List.unmodifiable(statuses));
  if (report.degraded) {
    appLog.warning('启动配置阶段存在降级步骤', data: {
      'failedSteps': report.failedSteps.map((s) => s.step.node).toList(),
    });
  }
  return report;
}

Future<void> _defaultStartCore() =>
    CoreBootstrap.start(includeInventory: false);

Future<ConfigMigrationReport> _defaultConfigMigration(
  ConfigMigrationProgress? onProgress,
) =>
    ConfigMigrationTool.run(onProgress: onProgress);

/// 生产进度框显示：**命名参数**调用，避免 tear-off 被 `??` 推断成裸
/// [Function] 后按位置参数调用而抛 `NoSuchMethodError`。
void _defaultShowMigrationProgress(ValueNotifier<BootMigrationProgress> p) =>
    AppDialogs.showProgress(progress: p);

/// 生产进度框关闭（navigator 未挂载时静默 no-op）。
void _defaultDismissMigrationProgress() => AppDialogs.dismissLoading();

/// 配置迁移 + 进度框（Todo 23）。
///
/// 进度框依赖 [appNavigatorKey]；先等一帧结束并确认导航上下文存在。上下文
/// 不可用时**跳过进度框**并继续迁移——绝不因为 UI 不可用而放弃迁移/拖垮启动。
///
/// UI 层只是装饰：显示/关闭进度框的异常都在这里被吞掉并降级为"无进度框"，
/// 绝不能中断迁移。迁移异常/未完成以失败结果返回给阶段报告，不在本函数抛出。
Future<_BootStepOutcome> _runConfigMigrationWithProgress(
    BootConfigPhaseSeams seams) async {
  final progress = ValueNotifier<BootMigrationProgress>(
    (done: 0, total: 0, message: '正在迁移配置数据…'),
  );
  var sheetShown = false;
  var outcome = const _BootStepOutcome.success();
  try {
    final navigatorReady =
        await (seams.navigatorReady ?? _navigatorReadyAfterFrame)();
    if (navigatorReady) {
      // 两侧都是 `void Function(ValueNotifier<...>)`，`??` 不会退化成裸
      // Function；且这次调用在 try 内，显示失败只降级不抛出。
      try {
        (seams.showMigrationProgress ?? _defaultShowMigrationProgress)(
          progress,
        );
        sheetShown = true;
      } catch (error, stackTrace) {
        appLog.warning('配置迁移：进度框显示失败，继续无进度框迁移', data: {
          'error': error.toString(),
          'stack': stackTrace.toString(),
        });
      }
    } else {
      appLog.warning('配置迁移：导航尚未挂载，跳过进度框（迁移继续，不影响启动）');
    }
  } catch (error, stackTrace) {
    // 等待帧/探测导航本身失败也按"无进度框"处理。
    appLog.warning('配置迁移：导航就绪检查失败，跳过进度框（迁移继续）', data: {
      'error': error.toString(),
      'stack': stackTrace.toString(),
    });
  }

  try {
    final report = await (seams.migrateConfig ?? _defaultConfigMigration)(
      (done, total) {
        progress.value = (
          done: done,
          total: total,
          message: '正在迁移配置数据…',
        );
      },
    );
    appLog.info('配置迁移完成', data: {
      'alreadyDone': report.alreadyDone,
      'coreReady': report.coreReady,
      'totalStorageKeys': report.totalStorageKeys,
      'applied': report.applied,
      'unchanged': report.unchanged,
      'failed': report.failed,
      'verifyFailures': report.verifyFailures,
      'markerWritten': report.markerWritten,
      'secretScanClean': report.secretScanClean,
      'errorCode': report.errorCode,
    });
    if (!report.success && !report.alreadyDone) {
      appLog.warning('配置迁移未完成（非致命）：旧键保留，下次启动重试');
      outcome = _BootStepOutcome.failure(
        StateError(
          '配置迁移未完成${report.errorCode == null ? '' : '（${report.errorCode}）'}',
        ),
        StackTrace.current,
      );
    }
  } catch (error, stackTrace) {
    // ConfigMigrationTool.run 自身不抛；这里兜底，绝不让迁移拖垮启动。
    outcome = _BootStepOutcome.failure(error, stackTrace);
  } finally {
    if (sheetShown) {
      try {
        (seams.dismissMigrationProgress ?? _defaultDismissMigrationProgress)();
      } catch (error, stackTrace) {
        // 关闭进度框失败绝不能影响迁移结果或后续启动步骤。
        appLog.warning('配置迁移：进度框关闭失败（已忽略）', data: {
          'error': error.toString(),
          'stack': stackTrace.toString(),
        });
      }
    }
    try {
      progress.dispose();
    } catch (_) {
      // dispose 是 best-effort：绝不因为清理失败而中断启动。
    }
  }
  return outcome;
}

/// 等待一帧结束并确认导航已挂载（进度框依赖 [appNavigatorKey]）。
///
/// 首帧已渲染且导航就绪时立即返回 `true`（零等待）；否则最多再等一帧。
/// 仍无上下文时返回 `false`，调用方跳过进度框但继续迁移。
Future<bool> _navigatorReadyAfterFrame() async {
  if (appNavigatorKey.currentContext != null) return true;
  try {
    await WidgetsBinding.instance.endOfFrame.timeout(
      const Duration(seconds: 2),
    );
  } catch (_) {
    // 无可用帧（例如无 UI 宿主）时按未挂载处理。
  }
  return appNavigatorKey.currentContext != null;
}

/// 首帧之后执行原本位于 `runApp` 之前的昂贵启动装配。
///
/// 顺序：高刷 → 前台任务端口 / 版本 / debugPrint 重定向 →
/// 核心自举 → 配置迁移 → 配置初始化 → 本地库迁移 → 电池历史采样器 →
/// 模块注册。失败只记录日志；`finally` 无论如何都放行 [StartupGate]，
/// 保证 UI 不会永久停在 loading。
Future<void> _bootAfterFirstFrame(Stopwatch bootSw) async {
  void bootMark(String node) =>
      appLog.info('⏱️ boot: $node elapsedMs=${bootSw.elapsedMilliseconds}');
  try {
    // 高刷新率（120Hz 等）：请求设备显示支持的最高 fps（见 _applyHighestRefreshRate）。
    // 失败静默，绝不影响启动。
    await _applyHighestRefreshRate();
    bootMark('refresh-rate');

    // 调试专用核心冒烟（F3 真机 QA）：仅当构建带
    // `--dart-define=GSTORE_CORE_SMOKE=true` 且 kDebugMode 时执行，正常启动
    // 完全惰性（enabled 为编译期 false）。失败时记录日志后重新抛出，避免
    // "看起来成功" 的静默降级。
    await _runCoreSmokeIfEnabled();

    // 初始化前台任务通信端口（后台 isolate 保活）
    FlutterForegroundTask.initCommunicationPort();
    bootMark('fg-task-port');

    // 核心自举 → 配置迁移 → 配置初始化 → 本地库迁移 → 电池历史采样器：
    // 单条 awaited 序列（Todo 23 / C13），无额外 post-frame 迁移触发。
    //
    // **顺序约束**：核心必须早于任何配置/FFI 读取（`ConfigApi` 依赖已初始化的
    // `CoreApi`）；配置迁移必须在配置初始化之前，先把旧 SharedPreferences /
    // secure 键导入 Rust；配置初始化必须在 registerService 之前（模块开关预置
    // 需要按持久化配置读值）；电池历史采样器同样在配置初始化之后读取开关。
    //
    // 清单推送不在这条关键路径上：原先的 `await CoreBootstrap.start();` 会同步
    // 等待 list-installed（真机 ≈314ms），而首页列表并不需要清单；现在只等事实 +
    // catalog，清单在后台推送（完成后再刷新更新状态），列表可提前 ~300ms 加载。
    // 配置阶段自身逐步骤隔离且不抛出；这里再兜底一层，确保无论配置阶段发生
    // 什么异常都仍尽力执行 registerService（降级启动）。
    try {
      final phaseReport = await runBootConfigPhase(mark: bootMark);
      _logBootConfigPhaseReport(phaseReport);
    } catch (error, stackTrace) {
      appLog.error('配置启动阶段异常（降级继续，仍尝试 registerService）', data: {
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
    // 首帧可能早于配置初始化：主题存储的首次持久化读取会失败；配置阶段完成后
    // 补读一次，确保重启恢复主题模式/主题配置（含在线字体选择）。
    try {
      ThemeStateStore.instance.initialize();
    } catch (error, stackTrace) {
      appLog.error('主题持久化配置补读失败（降级继续）', data: {
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }

    try {
      await registerService();
    } catch (error, stackTrace) {
      appLog.error('registerService 异常（降级继续启动）', data: {
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
    bootMark('register-service');

    // F-Droid 自动同步：按配置间隔（默认关闭）挂起应用级定时调度；页面仅
    // 负责配置与展示，离开页面后调度器继续运行。失败只降级记录，不影响启动。
    try {
      await _startFdroidRepoAutoSync();
    } catch (error, stackTrace) {
      appLog.error('启动 F-Droid 自动同步失败（降级继续）', data: {
        'error': error.toString(),
        'stack': stackTrace.toString(),
      });
    }
    bootMark('fdroid-auto-sync');

    // 外部（Agent / 备份恢复 / 其他写入方）修改 proxy.* 时，重新推送给运行中的
    // VPN 服务；仅监听四个代理设置键，100ms 防抖。启动时不主动 apply（VPN
    // 通常未运行，连接路径会读取配置）。best-effort，失败不影响启动。
    unawaited(ProxySettingsConfigWatcher.instance.start());
    bootMark('proxy-settings-watcher');

    // 版本号只喂一行启动日志，故移出 registerService 之前的关键路径（平台通道
    // 往返真机 ≈62ms）；bootMark 标签保持不变，计时表仍可比。
    final appVersion = await AppVersionService.versionName() ?? 'unknown';
    bootMark('app-version');
    appLog.info('应用启动', data: {
      'version': appVersion,
    });

    _redirectDebugPrintToAppLog();
  } catch (error, stackTrace) {
    appLog.error('首帧后启动装配失败（功能降级，UI 继续可用）', data: {
      'error': error.toString(),
      'stack': stackTrace.toString(),
    });
  } finally {
    // 无论成功失败都放行首屏列表加载：UI 绝不永久停在 loading。
    StartupGate.complete();
    bootMark('startup-ready');

    // 冷启动不加载下载模块；只有上次可能还有未完成任务时才在后台把它拉起来（恢复下载）。
    unawaited(_resumePendingDownloadsIfNeeded());

    // 清单推送必须在首屏可用之后：PackageManager 枚举（~320ms）会与模块初始化
    // 争用平台线程（实测把 registerService 131ms 拖到 472ms）。延时让它落在
    // 首屏渲染之后，完成后刷新更新状态。
    unawaited(_schedulePostStartupInventoryAndUpdateCheck());
    bootMark('inventory-kickoff');
  }
}

/// 调试构建的核心冒烟（编译期开关关闭时零开销）；失败记录日志后重新抛出。
Future<void> _runCoreSmokeIfEnabled() async {
  if (!CoreSmoke.enabled) return;
  try {
    await CoreSmoke.run();
  } on Object catch (error, stackTrace) {
    appLog.error('CoreSmoke: 启动失败', data: {
      'error': error.toString(),
      'stack': stackTrace.toString(),
    });
    rethrow;
  }
}

/// 记录配置启动阶段报告：失败降级时必须可观测（含失败步骤与逐步骤摘要）。
void _logBootConfigPhaseReport(BootConfigPhaseReport report) {
  if (!report.degraded) {
    appLog.debug('配置启动阶段全部成功', data: report.toJson());
    return;
  }
  appLog.warning('配置启动阶段存在失败步骤（降级继续，尝试 registerService）', data: {
    'failedSteps': report.failedSteps.map((s) => s.step.node).toList(),
    'report': report.toJson(),
  });
}

/// debugPrint 重定向到 appLog（过滤 flutter_gen_ai_chat_ui 库的内部调试噪音）。
void _redirectDebugPrintToAppLog() {
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message == null) return;
    if (_isChatUiNoise(message)) return;
    appLog.debug(message);
  };
}

/// 初始化应用级 F-Droid 自动同步调度器（默认关闭，读取持久化间隔）。
Future<void> _startFdroidRepoAutoSync() async {
  final hours = await FdroidRepoAutoSyncConfig.readIntervalHours();
  final scheduler = FdroidRepoAutoSyncScheduler.instance;
  scheduler.applyConfig(hours);
  if (hours > 0) {
    scheduler.start();
  } else {
    scheduler.stop();
  }
  appLog.info('F-Droid 自动同步初始化完成', data: {
    'intervalHours': hours,
    'active': scheduler.isActive,
  });
}

/// 冷启动不主动加载下载模块；仅当上次可能仍有未完成任务时后台恢复 watcher。
Future<void> _resumePendingDownloadsIfNeeded() async {
  try {
    if (await DownloadPendingHint.hasPending()) {
      DownloadTaskWatcher.instance.start(RustDownloadService.instance);
    }
  } catch (error) {
    appLog.error('下载未完成提示检查失败（非致命）', data: {'error': error.toString()});
  }
}

/// 首屏可用后延时推送应用清单并触发更新检测（避免与模块初始化争用平台线程）。
Future<void> _schedulePostStartupInventoryAndUpdateCheck() async {
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  try {
    await CoreBootstrap.startInventory();
    await UpdateFacade.instance.ensureChecked();
  } catch (error) {
    appLog.error('启动后清单推送/更新检测失败（非致命）', data: {
      'error': error.toString(),
    });
  }
}

/// 应用根 widget：与拆分前 `runApp` 内联的树逐字一致。
class _AppRoot extends StatefulWidget {
  const _AppRoot();

  @override
  State<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<_AppRoot> {
  String? _requestedFontId;

  /// 幂等触发本地字体加载（失败只记日志，不阻塞首帧/启动）。
  void _ensureSelectedFontLoaded(String fontId) {
    if (_requestedFontId == fontId) return;
    _requestedFontId = fontId;
    if (fontId == AppFontCatalog.systemFontId) {
      // 系统字体无需 FontLoader 注册；仍异步扫描一次本地字体目录（不联网）。
      unawaited(
        AppFontManager.instance.initialize().catchError((Object error) {
          debugPrint('[AppFont] 扫描本地字体失败（已忽略）: $error');
        }),
      );
      return;
    }
    unawaited(
      AppFontManager.instance.ensureFontLoaded(fontId).catchError(
        (Object error) {
          debugPrint('[AppFont] 加载字体 $fontId 失败，回退系统字体: $error');
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(builder: (light, dark) {
      return Consumer(builder: (context, ref, _) {
        // 主题状态由 Riverpod 权威管理（themeProvider 常驻，不随 theme 模块
        // 上下线而失效——模块开关只影响 IThemeService 服务绑定/agent 工具）
        final theme = ref.watch(themeProvider);
        _ensureSelectedFontLoaded(theme.config.fontId);
        return ListenableBuilder(
          listenable: AppFontManager.instance,
          builder: (context, _) {
            return _ManageSpaceRouter(
              child: MaterialApp.router(
                // AppDialogs Snackbar 通道：ScaffoldMessenger 优先于 GetX overlay
                scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
                routerConfig: appRouter,
                builder: (context, child) {
                  configStatusBar(context);
                  // 顶部「模块安装中」横幅：覆盖在 Material 之上，不位移/不遮挡
                  // 应用内容（overlay 包 IgnorePointer，触摸穿透）。
                  final paperMode = theme.config.paperTexture;
                  return ThemeRevealHost(
                    child: RepaintBoundary(
                      key: ThemeReveal.instance.captureKey,
                      child: ModuleInstallBanner(
                        child: PaperBackdrop(
                          mode: paperMode,
                          child: Material(
                            // 画布纸纹模式下根 Material 必须透明，否则会盖住
                            // PaperBackdrop 的纸基色与颗粒层。
                            type: paperMode == AppPaperTexture.canvas
                                ? MaterialType.transparency
                                : MaterialType.canvas,
                            child: SafeArea(
                              top: false,
                              bottom: false,
                              child: child!,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
                themeMode: theme.themeModeValue,
                // 换肤走 ThemeReveal 的圆形揭示：禁用 MaterialApp 内建的
                // 200ms 主题颜色插值，避免「先淡变到新主题、再播放揭示动画」的
                // 双重过渡（AnimatedTheme 会逐帧插值整棵树）。
                themeAnimationDuration: Duration.zero,
                theme: ThemeDataBuilder.buildLightTheme(
                  light,
                  config: theme.config,
                ),
                darkTheme: ThemeDataBuilder.buildDarkTheme(
                  dark,
                  config: theme.config,
                ),
              ),
            );
          },
        );
      });
    });
  }
}

/// 消费"管理空间"入口请求。
///
/// MainActivity 冷启动（onCreate）或热启动（onNewIntent）收到
/// ManageSpaceActivity 转发的请求后置位一次性标记，此处经 MethodChannel
/// `consumeManageSpace` 查询并消费。非 Android / 普通启动 → false，零开销。
Future<bool> _consumeManageSpaceEntry() async {
  if (!Platform.isAndroid) return false;
  try {
    const channel = MethodChannel('gstore/manage_space');
    final hit = await channel.invokeMethod<bool>('consumeManageSpace');
    if (hit == true) {
      appLog.info('启动入口：系统"管理空间"请求已消费，将跳转缓存管理页');
    }
    return hit == true;
  } catch (e) {
    return false;
  }
}

/// 管理空间入口路由封装。
///
/// 冷启动时 main() 已在 runApp 前消费过一次请求（[coldManageSpace] 为 true），
/// 此处等首帧渲染完成后 push 缓存管理页（在首页之上，返回键回首页）；
/// 应用已在后台运行时 main() 不会重跑，原生 onNewIntent 置位发生在引擎存活期，
/// 故监听 AppLifecycleState.resumed 再次消费——回到前台即跳转。
class _ManageSpaceRouter extends StatefulWidget {
  const _ManageSpaceRouter({required this.child});

  final Widget child;

  @override
  State<_ManageSpaceRouter> createState() => _ManageSpaceRouterState();
}

class _ManageSpaceRouterState extends State<_ManageSpaceRouter>
    with WidgetsBindingObserver {
  /// 冷启动消费结果（main() 在 runApp 前写入）。
  static bool coldHit = false;

  /// 首帧跳转是否已执行（防重复 push）。
  bool _handledCold = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 冷启动：首帧后跳转（此时 MaterialApp.router 路由已就绪）
    if (coldHit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _handledCold) return;
        _handledCold = true;
        _openCacheManage();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 热启动恢复：应用已在后台被 ManageSpaceActivity 带回前台，onNewIntent
    // 已在原生置位 → 回到 resumed 时消费并跳转
    if (state == AppLifecycleState.resumed) {
      // Host/外部可能在后台更新了 Rust feature flags：恢复前台时补一次刷新，
      // 避免 Dart 侧镜像长期陈旧（best-effort，失败静默）。
      unawaited(CoreFlags.refresh().catchError((_) {}));
      _consumeOnResume();
    }
  }

  Future<void> _consumeOnResume() async {
    if (!Platform.isAndroid) return;
    try {
      const channel = MethodChannel('gstore/manage_space');
      final hit = await channel.invokeMethod<bool>('consumeManageSpace');
      if (hit == true && mounted) {
        appLog.info('后台恢复：消费系统"管理空间"请求，跳转缓存管理页');
        _openCacheManage();
      }
    } catch (_) {
      // 非管理空间通道（普通恢复）→ 忽略
    }
  }

  void _openCacheManage() {
    appRouter.push(AppRoute.cacheManage);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// flutter_gen_ai_chat_ui 库内部调试日志的关键词
/// 这些日志不包含业务信息，仅库内部消息流/滚动/状态机调试，过滤掉避免刷屏
const List<String> _chatUiNoisePatterns = [
  'ChatMessagesController:',
  'MESSAGE TYPE:',
  'SCROLL DECISION:',
  'NOT SCROLLING:',
  'SCROLLING:',
  'Streaming message set to:',
  'USER MESSAGE:',
  'NEW RESPONSE:',
  'CHAIN MESSAGE:',
  'AiChatWidget:',
  'USER SCROLL:',
  'Manual scrolling',
];

/// 判断是否为 ai_chat_ui 库的内部噪音日志
bool _isChatUiNoise(String message) {
  for (final pattern in _chatUiNoisePatterns) {
    if (message.contains(pattern)) return true;
  }
  return false;
}
