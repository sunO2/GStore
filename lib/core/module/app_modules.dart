/// 应用业务模块
///
/// 将 GStore 核心业务能力（渠道/下载/备份/WebDAV/F-Droid/主题/安装/聚合/Agent 工具）
/// 封装为 AppModule，注册到 ModuleManager：
/// - 上线（onInit + onRegister）：依赖就绪后初始化自身并绑定服务/配置/工具
/// - 下线（onUnregister）：解绑服务接口 + 注销配置 + 注销 Agent 工具
///
/// 模块通过 dependencies 声明依赖（如 channel 依赖 db、backup 依赖 db+config+channel），
/// 由 ModuleManager 拓扑排序按依赖顺序初始化（类似 Linux 包管理器）。
library;


import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:gstore/core/core.dart';
import 'package:gstore/core/aggregate/aggregate_service_adapter.dart';
import 'package:gstore/core/agent/agent_tool_module.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_backend.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_server.dart';
import 'package:gstore/core/agent/tools/builtin_tools.dart';
import 'package:gstore/core/agent/tools/perf_control_tools.dart';
import 'package:gstore/core/agent/tools/perf_tools.dart';
import 'package:gstore/core/agent/tools/perf_tunables_tools.dart';
import 'package:gstore/core/channel/ChannelIntegration.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/download/rust/rust_download_service.dart';
import 'package:gstore/core/perf/battery_history_recorder.dart'
    show batteryHistoryRecorder;
import 'package:gstore/core/perf/perf_control_session.dart';
import 'package:gstore/core/perf/perf_profile_store.dart';
import 'package:gstore/core/perf/perf_profiles_coordinator.dart';
import 'package:gstore/core/perf/privileged_shell.dart';
import 'package:gstore/core/rust/perf/PerfModule.dart';
import 'package:gstore/core/service/install_resume_bridge.dart';
import 'package:gstore/core/webdav/webdav_service.dart';
import 'package:gstore/core/webdav/webdav_task_manager.dart';
import 'interfaces/service_interfaces.dart';

/// 核心业务模块注册器
///
/// 集中注册全部内置业务模块（启动时调用一次）。
class CoreModules {
  CoreModules._();

  /// 全部内置业务模块
  static List<AppModule> get all => [
        ChannelModule(),
        DownloadModule(),
        BackupModule(),
        WebDavModule(),
        FdroidModule(),
        ThemeModule(),
        InstallModule(),
        AggregateModule(),
        AgentToolsModule(),
        AgentBridgeModule(),
        UpdateModule(),
        BadgeModule(),
        PerfMonitorModule(),
      ];

  /// 注册全部内置业务模块到 ModuleManager
  static Future<void> registerAll(ModuleManager manager) async {
    for (final module in all) {
      await manager.registerModule(module);
    }
  }
}

/// 渠道模块（依赖 db）
class ChannelModule extends AppModule {
  @override
  String get moduleName => 'channel';

  @override
  List<String> get dependencies => const ['db'];

  @override
  int get priority => 10;

  @override
  Future<void> onInit(ModuleContext context) async {
    await ChannelIntegration.initialize();
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    // 按类型绑定（与 Get.put(manager, tag: 'channelManager') 同一实例）：
    // 消费方经 ModuleManager.get<ChannelManager>() 取用，模块下线后软降级
    context.bindService?.call(ChannelManager, ChannelManager.instance);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(ChannelManager);
  }
}

/// 下载模块（依赖 channel + config）
class DownloadModule extends AppModule {
  @override
  String get moduleName => 'download';

  @override
  List<String> get dependencies => const ['channel', 'config'];

  @override
  int get priority => 20;

  @override
  Future<void> onRegister(ModuleContext context) async {
    final config = context.config;
    config?.registerModule(AppCoreConfigModule());
    // 下载内核只有一个：RustDownloadService。没有运行时内核选择器、没有惰性路由、
    // 没有 Dart 回落——模块不可用时由服务抛出
    // DownloadModuleUnavailableException（CORE_E_DOWNLOAD_MODULE_UNAVAILABLE）。
    context.bindService?.call(IDownloadService, RustDownloadService.instance);
    // 不在此处启动全局下载监听（watcher）：它在 onRegister 里 `watchAll()` 会走
    // `_ensureCoreReady()`（挂载模块 + `importLegacyOnce`），让冷启动白白 dlopen
    // 原生模块并建核心 DB。watcher 改为**惰性启动**——首次入队
    // （`RustDownloadService._downloadViaCore`）、打开下载页
    // （`DownloadManagerNotifier.build`）或启动时命中未完成提示
    // （`main.dart` 的 `DownloadPendingHint` 检查）时才绑定。
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IDownloadService);
    // 注意：不注销 app_core 配置——AppCoreConfigModule 持有 themeMode/webdavConfig/
    // proxyUrl/agentModels/fdroidSources 等全局配置 key（config_registry.dart:57-154），
    // 配置是全局的，不随 download 模块下线注销（否则运行期关 download 会清空整个配置注册表）。
  }
}

/// 备份模块（依赖 db + config + channel）
class BackupModule extends AppModule {
  @override
  String get moduleName => 'backup';

  @override
  List<String> get dependencies => const ['db', 'config', 'channel'];

  @override
  int get priority => 30;

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(IBackupService, BackupService.instance);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IBackupService);
  }
}

/// WebDAV 模块（依赖 backup + config）
class WebDavModule extends AppModule {
  @override
  String get moduleName => 'webdav';

  @override
  List<String> get dependencies => const ['backup', 'config'];

  @override
  int get priority => 40;

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(IWebDavService, WebDavService.instance);
    context.bindService?.call(IWebDavTaskManager, WebDavTaskManager.instance);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IWebDavService);
    context.unbindService?.call(IWebDavTaskManager);
  }
}

/// F-Droid 模块（依赖 config + db）
///
/// onInit 中完成 Rust 后端初始化（原 main.dart 迁入）。
class FdroidModule extends AppModule {
  @override
  String get moduleName => 'fdroid';

  @override
  List<String> get dependencies => const ['config', 'db'];

  @override
  int get priority => 50;

  @override
  Future<void> onInit(ModuleContext context) async {
    final fdroidManager = FdroidRepoManager.instance;
    // 启动不阻塞首帧：Rust 后端与源配置加载转后台，服务先绑定；
    // 功能侧读到未完成状态时按既有语义降级，初始化完成后经 notifyListeners 刷新。
    unawaited(fdroidManager.ensureInitialized().catchError((Object e) {
      appLog.error('FdroidModule: F-Droid 初始化失败（降级，渠道懒初始化） - $e');
    }));
    ModuleManager.instance.bind<FdroidRepoManager>(fdroidManager);
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(IFdroidRepoService, FdroidRepoManager.instance);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IFdroidRepoService);
  }
}

/// 主题模块（依赖 config）
///
/// onInit 中注册 ThemeController（原 main.dart 迁入）。
class ThemeModule extends AppModule {
  @override
  String get moduleName => 'theme';

  @override
  List<String> get dependencies => const ['config'];

  @override
  int get priority => 60;

  @override
  Future<void> onInit(ModuleContext context) async {
    final controller = ThemeController.instance;
    controller.initialize();
    ModuleManager.instance.bind<ThemeController>(controller);
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(
        IThemeService, ThemeController.instance);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IThemeService);
  }
}

/// 安装模块（无依赖）
class InstallModule extends AppModule {
  @override
  String get moduleName => 'install';

  @override
  int get priority => 70;

  /// 回前台安装校验桥：用户在系统安装器完成安装后返回前台时，对仍 `pending`
  /// 的行做一次平台校验（隐式广播在后台被 Android 拦截，见桥内注释）。
  InstallResumeBridge? _resumeBridge;

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(IInstallService, InstallManager.instance);
    // 按具体类型绑定（消费方 get<InstallManager>() 覆盖接口外方法：
    // isShizukuAvailable/openUninstallInSystem/openAppDetailsInSystem 等）
    context.bindService?.call(InstallManager, InstallManager.instance);
    // 全仓唯一的 `gstore/install_events` 订阅者：上线即消费终端安装结果。
    InstallManager.instance.startEventBridge();
    // 回到前台时兜底校验仍 pending 的安装（安装器前台期间广播被拦截）。
    (_resumeBridge ??= InstallResumeBridge(
      onResumed: () => InstallManager.instance.recheckPendingInstalls(),
    ))
        .start();
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    _resumeBridge?.dispose();
    _resumeBridge = null;
    await InstallManager.instance.stopEventBridge();
    context.unbindService?.call(IInstallService);
    context.unbindService?.call(InstallManager);
  }
}

/// 聚合（我的应用）模块（依赖 db）
///
/// onInit 中完成聚合数据库初始化（原 main.dart 迁入）。
class AggregateModule extends AppModule {
  @override
  String get moduleName => 'aggregate';

  @override
  List<String> get dependencies => const ['db'];

  @override
  int get priority => 80;

  @override
  Future<void> onInit(ModuleContext context) async {
    final aggregator = AppAggregatorManager.instance;
    await aggregator.initialize();
    ModuleManager.instance.bind<AppAggregatorManager>(aggregator);
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    // AppAggregatorManager is now DB-free (pure join) and no longer implements
    // IAggregateService; a thin adapter over the core-only AddedAppsFacade keeps
    // the public contract (reads/writes + appsChangedStream) for consumers.
    context.bindService?.call(
      IAggregateService,
      AggregateServiceAdapter(),
    );
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(IAggregateService);
  }
}

/// Agent 工具模块（依赖 config + channel）
///
/// 管理 AgentService 生命周期 + 内置 Agent 工具：
/// - 上线（onInit）：创建并自持 AgentService 实例（模块体系内注册，不依赖 GetX）
/// - 上线（onRegister）：按类型绑定 AgentService 到注册表（消费方经
///   ModuleManager.get<AgentService>() 取用，模块下线后软降级）+ 注册内置工具
/// - 下线（onUnregister）：解绑 AgentService + 注销内置工具 + dispose 实例
class AgentToolsModule extends AppModule {
  @override
  String get moduleName => 'agent_tools';

  @override
  List<String> get dependencies => const ['config', 'channel'];

  @override
  int get priority => 90;

  /// 内置工具模块列表（AgentService 实际消费的工具全集）
  ///
  /// 必须并入 [PerfTools]：`main.dart` 未向 [ModuleContext] 注入
  /// `registerAgentTools`，故 `PerfMonitorModule.onInit` 里的
  /// `context.registerAgentTools?.call(...)` 是 no-op；AgentService 初始化时
  /// 只从 `getModule('agent_tools').tools` 拉取工具（见 agent_service.dart），
  /// 若此处不含 perf 工具，三个性能工具运行时将永不注册。
  ///
  /// 名称按 toolName 由 AgentService 去重；与 `PerfMonitorModule` 的注册
  /// （同为 no-op 或未来接线后）不会产生重复工具。
  ///
  /// 含 Wave 5 的性能扩展工具：只读 [PerfTools]（快照/第三方/帧）、只读
  /// [PerfTunablesTools]（`perfTunables`：可控面 + 能力图）、危险门控
  /// [PerfControlTools]（`perfControl`：需 confirm=true + 能力门禁）。
  /// 注销走 [onUnregister] 的 `tools.map((t) => t.toolName)`，与上线对称。
  List<AgentToolModule> get tools => <AgentToolModule>[
        ...BuiltinAgentTools.all,
        ...PerfTools().tools,
        ...PerfTunablesTools().tools,
        ...PerfControlTools().tools,
      ];

  /// 模块自持的 AgentService 实例（替代 Get.put；模块上下线管理生命周期）
  AgentService? _agentService;

  @override
  Future<void> onInit(ModuleContext context) async {
    // AgentService 归模块管理：agent_tools 禁用时永不注册（对话不可用）
    _agentService ??= AgentService();
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(AgentService, _agentService!);
    context.registerAgentTools?.call(tools);
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    context.unbindService?.call(AgentService);
    context.unregisterAgentTools?.call(tools.map((t) => t.toolName).toList());
    // 释放资源；重新上线时重建新实例（会话数据持久化在 AgentSessionStore，无丢失）
    _agentService?.dispose();
    _agentService = null;
  }
}

/// Agent 端口桥接模块（App 内 Agent Bridge）。
///
/// 依赖 `agent_tools`：后者在 `onRegister` 绑定 [AgentService] 后，本模块
/// 才能创建 HTTP 服务。服务默认关闭，设置页开启后随下次启动/即时启动监听
/// 本机端口；模块下线时先停服务，避免端口指向已释放的 AgentService。
class AgentBridgeModule extends AppModule {
  @override
  String get moduleName => 'agent_bridge';

  @override
  List<String> get dependencies => const ['agent_tools'];

  @override
  int get priority => 91;

  AgentBridgeServer? _server;

  @override
  Future<void> onInit(ModuleContext context) async {
    // agent_tools 被禁用时依赖模块未上线：静默跳过，不阻塞启动。
    final agent = context.manager?.get<AgentService>();
    if (agent == null) {
      debugPrint('AgentBridgeModule: AgentService 未上线，端口服务跳过');
      return;
    }
    try {
      _server = await AgentBridgeServer.create(
        AgentServiceBridgeBackend(agent),
      );
    } catch (error) {
      appLog.error('AgentBridgeModule: 创建端口服务失败 - $error');
      _server = null;
    }
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    final server = _server;
    if (server == null) return;
    context.bindService?.call(AgentBridgeServer, server);
    if (!server.settings.enabled) return;
    try {
      await server.start();
    } catch (error) {
      appLog.error('AgentBridgeModule: 启动端口服务失败 - $error');
    }
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    final server = _server;
    if (server == null) return;
    context.unbindService?.call(AgentBridgeServer);
    await server.stop();
    _server = null;
  }
}

/// 更新管理模块（依赖 channel + aggregate）
///
/// 注册集中式 UpdateManager（统一检测入口 + 状态仓库）。
class UpdateModule extends AppModule {
  @override
  String get moduleName => 'update';

  @override
  List<String> get dependencies => const ['channel', 'aggregate'];

  @override
  int get priority => 95;

  @override
  Future<void> onInit(ModuleContext context) async {
    // 启动恢复上次检测缓存（重启后立即展示可更新应用，后台静默）。
    // 更新入口统一走 facade；旧服务的实例由 facade 在需要时解析。
    UpdateFacade.instance.restoreCacheInBackground();
  }
}

/// 红点模块（依赖 channel + download + aggregate + update）
///
/// onInit 中注册 BadgeService 并异步触发红点检测（原 main.dart 迁入）。
class BadgeModule extends AppModule {
  @override
  String get moduleName => 'badge';

  @override
  List<String> get dependencies => const ['channel', 'download', 'aggregate', 'update'];

  @override
  int get priority => 100;

  @override
  Future<void> onInit(ModuleContext context) async {
    ModuleManager.instance.bind<BadgeService>(BadgeService.instance);
    // 启动后异步检测红点（应用更新走 UpdateManager 懒检测 / 数据库更新等），不阻塞 UI
    // catchError：检测异常不成为未处理异步异常（红点缺失可接受，不影响启动）
    unawaited(BadgeService.instance.checkAll().catchError((Object e, StackTrace st) {
      appLog.error('BadgeService: 启动检测异常 - $e');
    }));
  }
}

/// 性能监控模块（Rust `perf` 原生模块的 AppModule 生命周期入口）。
///
/// 让应用模块体系「知道」`perf`：注册后 [ModuleManager] 会管理其上下线，
/// 并把 [PerfModule] 门面绑定进服务注册表（消费方 `get<PerfModule>()`）。
///
/// **懒加载 / 启动零副作用**：[onInit] 只登记只读 Agent 工具，绝不预热、绝不调用
/// `perf.start`——采样只能由用户在性能页显式开启（见 [PerfModule.startSampling]）。
/// 门面在 [onRegister] 的绑定也只是构造网关（无 FFI / 无网络 / 无安装）；
/// Rust 模块的下载与挂载仍由首次真实调用经 `ModuleBootstrap` 按需触发。
///
/// **每应用性能模式（todos 20/23/24）生命周期**：全局开关
/// `perf.profiles.enabled`（[ConfigKeys.perfProfilesEnabled]）**默认 OFF**。
/// [onRegister] 订阅该开关并按现值同步：
/// - OFF（默认）→ **不构造** [PerfProfilesCoordinator]：零轮询、零 Shizuku / FFI；
/// - ON → 启动协调器（前台监视器 + 自动应用引擎，共用单例 [PerfControlSession]）；
/// - 开关运行期变化 → 即时 start / stop；
/// - [onUnregister]（模块下线）→ 停止并**还原**会话登记的所有覆盖项。
class PerfMonitorModule extends AppModule {
  @override
  String get moduleName => 'perf_monitor';

  /// 最后初始化：无业务依赖，排在全部既有模块之后。
  @override
  int get priority => 110;

  /// 测试用：替换每应用性能模式运行时协调器的构造（注入假 shell / tunables /
  /// 会话 / 监视器）。生产为 `null`（使用 [_buildCoordinator] 的真实装配）。
  @visibleForTesting
  static PerfProfilesCoordinator Function()? coordinatorFactoryOverride;

  /// 性能监控 Agent 工具（只读）。在 [onInit] 构建，[onUnregister] 用同一批名注销。
  List<AgentToolModule> _perfTools = const <AgentToolModule>[];

  /// 每应用性能模式运行时；全局开关 OFF（或未启动）时为 `null`。
  PerfProfilesCoordinator? _perfProfiles;

  /// 全局开关变化订阅（[onUnregister] 取消）。
  StreamSubscription<StorageChangeEvent>? _profilesToggleSub;

  /// 当前全局开关缓存（供自动应用引擎的 `isGloballyEnabled` 读取）。
  bool _profilesEnabled = false;

  /// 电池历史采样开关变化订阅（[onUnregister] 取消）。
  StreamSubscription<StorageChangeEvent>? _historyToggleSub;

  /// 本模块是否已启动电池历史采样器（仅用于对称停止，保持惰性语义）。
  bool _historyStarted = false;

  /// 当前电池历史采样开关缓存。
  bool _historyEnabled = false;

  /// 测试注入：替代真实 BatteryHistoryRecorder start/stop（避免 Rust/Shizuku/定时器）。
  @visibleForTesting
  static Future<void> Function(bool enabled)? historySyncOverride;

  /// 当前每应用性能模式运行时（未启用 / 已关闭 / 启动失败时为 `null`）。
  PerfProfilesCoordinator? get perfProfiles => _perfProfiles;

  @override
  Future<void> onInit(ModuleContext context) async {
    // 纯按需功能：启动不预热 / 不采样 / 不触达 FFI（构造工具仅持有闭包），
    // 仅把只读 Agent 工具登记到运行时工具清单（`registerAgentTools` 在 main.dart
    // 未注入时是 no-op；真正的注册路径是 `AgentToolsModule.tools`）。
    _perfTools = PerfTools().tools;
    context.registerAgentTools?.call(_perfTools);
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(PerfModule, PerfModule.instance);
    await _attachProfiles();
    await _attachHistoryGate();
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    await _detachProfiles();
    await _detachHistoryGate();
    context.unregisterAgentTools?.call(
      _perfTools.map((t) => t.toolName).toList(),
    );
    _perfTools = const <AgentToolModule>[];
    context.unbindService?.call(PerfModule);
  }

  // ==================== 每应用性能模式生命周期 ====================

  /// 订阅全局开关（`perf.profiles.enabled`）并按现值同步运行时。
  ///
  /// 订阅本身零副作用；OFF 时**绝不**构造协调器（零轮询 / 零 Shizuku / FFI）。
  Future<void> _attachProfiles() async {
    try {
      _profilesToggleSub = ConfigStore.instance
          .watch(ConfigKeys.perfProfilesEnabled)
          .listen(_onProfilesToggle);
      final enabled =
          await ConfigStore.instance.readBool(ConfigKeys.perfProfilesEnabled) ??
              false;
      await _syncProfiles(enabled);
    } catch (error) {
      debugPrint('[PerfMonitorModule] 每应用性能模式接线失败（降级，功能不可用）: $error');
    }
  }

  void _onProfilesToggle(StorageChangeEvent event) {
    unawaited(_syncProfiles(event.value == true));
  }

  /// 按开关值同步：ON → 启动（幂等）；OFF → 停止 + 会话还原（幂等）。绝不抛出。
  Future<void> _syncProfiles(bool enabled) async {
    _profilesEnabled = enabled;
    if (enabled) {
      if (_perfProfiles != null) return;
      final coordinator = _buildCoordinator();
      try {
        final started = await coordinator.start();
        if (started) {
          _perfProfiles = coordinator;
        } else {
          // tunables 不可用（fail-closed）→ 不保留半成品运行时，允许重试。
          await coordinator.stop();
        }
      } catch (error) {
        debugPrint('[PerfMonitorModule] 每应用性能模式启动失败（降级）: $error');
        await coordinator.stop();
      }
    } else {
      final coordinator = _perfProfiles;
      _perfProfiles = null;
      if (coordinator != null) await coordinator.stop();
    }
  }

  /// 构造生产运行时协调器（测试经 [coordinatorFactoryOverride] 覆盖）。
  PerfProfilesCoordinator _buildCoordinator() {
    final override = coordinatorFactoryOverride;
    if (override != null) return override();
    return PerfProfilesCoordinator(
      store: const ConfigPerfProfileStore(),
      session: sharedPerfControlSession,
      shell: PrivilegedShell(),
      tunablesLoader: () => PerfModule.instance.tunables(),
      isGloballyEnabled: () => _profilesEnabled,
    );
  }

  /// 取消订阅并停止运行时（模块下线）。绝不抛出。
  Future<void> _detachProfiles() async {
    await _profilesToggleSub?.cancel();
    _profilesToggleSub = null;
    final coordinator = _perfProfiles;
    _perfProfiles = null;
    _profilesEnabled = false;
    if (coordinator != null) await coordinator.stop();
  }

  // ==================== 电池历史采样生命周期 ====================

  /// 订阅电池历史采样开关（`perf.history.enabled`）并按现值同步采样器。
  ///
  /// 订阅本身零副作用；OFF 时**绝不**取用 [batteryHistoryRecorder]（惰性构造，
  /// 不触碰 Rust `PerfModule`）。
  Future<void> _attachHistoryGate() async {
    try {
      _historyToggleSub = ConfigStore.instance
          .watch(ConfigKeys.perfHistoryEnabled)
          .listen((event) {
        unawaited(_syncHistory(event.value == true));
      });
      final enabled =
          await ConfigStore.instance.readBool(ConfigKeys.perfHistoryEnabled) ??
              false;
      await _syncHistory(enabled);
    } catch (error) {
      debugPrint('[PerfMonitorModule] 电池历史采样开关接线失败（降级）: $error');
    }
  }

  /// 按开关值同步电池历史采样器：ON → start（幂等）；OFF → 仅当本模块启动过
  /// 才 stop（保持惰性，未启动时绝不触碰单例）。绝不抛出。
  Future<void> _syncHistory(bool enabled) async {
    if (_historyEnabled != enabled) {
      debugPrint('[PerfMonitorModule] 电池历史采样开关: $enabled');
    }
    _historyEnabled = enabled;
    final override = historySyncOverride;
    if (override != null) {
      await override(enabled);
      return;
    }
    try {
      if (enabled) {
        batteryHistoryRecorder.start();
        _historyStarted = true;
      } else if (_historyStarted) {
        batteryHistoryRecorder.stop();
        _historyStarted = false;
      }
    } catch (error) {
      debugPrint('[PerfMonitorModule] 电池历史采样器同步失败（降级）: $error');
    }
  }

  /// 取消订阅并停止本模块启动过的采样器。绝不抛出。
  Future<void> _detachHistoryGate() async {
    await _historyToggleSub?.cancel();
    _historyToggleSub = null;
    if (_historyStarted) {
      try {
        if (historySyncOverride != null) {
          await historySyncOverride!(false);
        } else {
          batteryHistoryRecorder.stop();
        }
      } catch (error) {
        debugPrint('[PerfMonitorModule] 电池历史采样器停止失败（忽略）: $error');
      }
      _historyStarted = false;
    }
    _historyEnabled = false;
  }
}
