import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gstore/db/apps/AppInfo.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_registry.dart';

// 设计系统
export 'package:gstore/core/design/design_tokens.dart';

// 通用扫码（可嵌入组件 + 全屏页面壳）
export 'package:gstore/core/qr_scan/qr_scan.dart';

// 新的统一数据模型
export 'package:gstore/core/model/IDetailInfo.dart';
export 'package:gstore/core/model/BackupData.dart';
export 'package:gstore/core/model/AppIdentity.dart';
export 'package:gstore/core/model/AppSummary.dart';
export 'package:gstore/core/data/metadata_repository.dart';

// 核心服务
export 'package:gstore/core/service/user_manager.dart';
export 'package:gstore/core/service/user_provider.dart';
export 'package:gstore/core/service/backup_service.dart';
export 'package:gstore/core/service/install_manager.dart';
export 'package:gstore/core/install/install_queue.dart';
export 'package:gstore/core/service/badge_service.dart';
export 'package:gstore/core/service/app_version_service.dart';
export 'package:gstore/core/service/core_version_service.dart';
export 'package:gstore/core/utils/logger.dart';
export 'package:gstore/core/utils/unit.dart';
export 'package:gstore/core/routers.dart';

// 渠道相关
export 'package:gstore/core/channel/channel.dart';

// 聚合和下载
export 'package:gstore/core/aggregate/aggregate.dart';
export 'package:gstore/core/download/download.dart';

// F-Droid 相关
export 'package:gstore/core/fdroid/FdroidRepoManager.dart';
export 'package:gstore/core/fdroid/FdroidRepoModels.dart';

// WebDAV 相关
export 'package:gstore/core/webdav/webdav_client.dart';
export 'package:gstore/core/webdav/webdav_config.dart';

// 日志管理
export 'package:gstore/core/logger/LogManager.dart' hide LogLevel;

// 错误处理和配置
export 'package:gstore/core/exception/AppException.dart';
export 'package:gstore/core/config/AppConfig.dart';
export 'package:gstore/core/config/config_service.dart';
export 'package:gstore/core/config/config_registry.dart';
export 'package:gstore/core/error/ErrorHandler.dart';
export 'package:gstore/core/security/UrlValidator.dart';

// 主题控制
export 'package:gstore/core/theme/app_font_catalog.dart';
export 'package:gstore/core/theme/app_font_manager.dart';
export 'package:gstore/core/theme/theme_controller.dart';

// 缓存管理
export 'package:gstore/core/cache/CacheManager.dart';

// 事件系统
export 'package:gstore/core/event/database_event.dart';

// Agent 智能助手
export 'package:gstore/core/agent/agent_model_store.dart';
export 'package:gstore/core/agent/agent_profile.dart';
export 'package:gstore/core/agent/agent_runtime.dart';
export 'package:gstore/core/agent/agent_session_controller.dart';
export 'package:gstore/core/agent/agent_session_store.dart';
export 'package:gstore/core/agent/agent_session_tokens.dart';
export 'package:gstore/core/agent/agent_file_settings.dart';
export 'package:gstore/core/agent/agent_workspace_service.dart';
export 'package:gstore/core/agent/agent_service.dart';
export 'package:gstore/core/agent/platform_arch.dart';

// 模块化框架（ModuleManager + 动态代理）
export 'package:gstore/core/navigation/home_tab_visibility.dart';
export 'package:gstore/core/module/module.dart';

// 更新管理模块
export 'package:gstore/core/update/app_update_info.dart';
export 'package:gstore/core/update/update_log.dart';
export 'package:gstore/core/update/update_facade.dart';
export 'package:gstore/core/update/update_center.dart';
export 'package:gstore/core/update/update_batch_coordinator.dart';
export 'package:gstore/core/update/update_manager.dart';

// 资源管理
export 'package:gstore/core/resource/Disposable.dart';

// 第三方库
export 'package:gstore/db/apps/AppInfo.dart';
// 兼容保留：仍有其它 Workstream 范围外的文件依赖 barrel 转出的 dart:async /
// dart:convert 符号；待这些文件补齐直接 import 后再移除（WS-E 报告已登记）。
export 'dart:async';
export 'dart:convert';

/// 内存中的应用版本配置（version-only，代理配置走 ConfigService B 轨）。
///
/// 静态 holder：`getConfig` 读取（替代原 GetX tagged DI）。
AppInfoConfig? _configHolder;

void updateConfig(String? version) {
  _configHolder = AppInfoConfig(version ?? "0.0.0", null);
}

void updateDataBaseVersion(String? version) {
  updateConfig(version);
}

/// 代理缓存；null 表示尚未从 ConfigService 加载（getProxy 返回 defaultProxy）
String? _proxyCache;

/// ConfigService proxy_url 订阅（loadProxyFromConfig 建立，resetProxyForTest 取消）
StreamSubscription<ConfigChangeEvent>? _proxySubscription;

/// 代理加载 Future memoize：并发调用复用同一 Future，消除双订阅竞态
Future<void>? _loadFuture;

/// 代理值归一化：null（未设置/清除）→ 默认代理；'' 及具体值 → 原值
String _resolveProxyValue(Object? value) {
  if (value == null) return defaultProxy;
  return value.toString();
}

/// 从统一配置服务加载代理并订阅变化（幂等，重复调用直接返回）
///
/// - 读取 ConfigService.snapshot(ConfigKeys.proxyUrl) 初始化缓存
///   （未设置 → snapshot 为 null → defaultProxy；显式 '' → ''）
/// - 订阅 proxy_url 变化：B 轨写入（set/clear）后 getProxy() 即时反映
/// - Future memoize：首次调用执行 _doLoadProxyFromConfig，并发调用
///   复用同一 Future（幂等 + 只建立一次订阅）
Future<void> loadProxyFromConfig() {
  return _loadFuture ??= _doLoadProxyFromConfig().catchError(
    (Object e, StackTrace st) {
      _loadFuture = null; // 失败后可重试
      Error.throwWithStackTrace(e, st);
    },
  );
}

Future<void> _doLoadProxyFromConfig() async {
  // snapshot 的 value 仅在 key 真正有提交值时非 null：未设置 → null（回落
  // defaultProxy），显式空串 → ''。不能用 get：未设置时它返回注册表默认值 ''，
  // 会与「显式空白」混淆。
  final snap = await ConfigService.instance.snapshot(ConfigKeys.proxyUrl);
  _proxyCache = _resolveProxyValue(snap?.value);
  _proxySubscription =
      ConfigService.instance.watch(ConfigKeys.proxyUrl).listen((event) {
    _proxyCache = _resolveProxyValue(event.newValue);
  });
}

/// 更新代理配置（B 轨：写入 ConfigService + 缓存即时更新）
///
/// - null：走 [ConfigService.clear] 删除该 key（恢复「未设置」）
/// - 其他：写入统一存储并广播变化事件
/// - 缓存同步更新保证 getProxy() 立即生效（set 异步不阻塞即时读）
Future<void> updateProxy(String? proxyUrl) async {
  // 保持乐观更新：先让 getProxy() 立即反映用户操作，持久化失败仅告警。
  _proxyCache = _resolveProxyValue(proxyUrl);
  try {
    final ConfigOpResult result;
    if (proxyUrl == null) {
      // 不能用 set(key, null)：Rust 对 String 等强类型条目会以
      // ConfigTypeMismatch 拒绝 JSON null，旧值不会被删除。清除必须走
      // 专用的 clear/remove 路径。
      result = await ConfigService.instance.clear(ConfigKeys.proxyUrl);
    } else {
      result = await ConfigService.instance.set(ConfigKeys.proxyUrl, proxyUrl);
    }
    if (!result.success) {
      debugPrint('代理配置持久化失败: ${result.message}');
    }
  } catch (e) {
    debugPrint('代理配置持久化失败: $e');
  }
  // 写回复核：set 广播的变化事件异步送达（可能晚于后续写入），
  // 按最新写入值重设缓存，避免过期事件覆盖即时更新。
  _proxyCache = _resolveProxyValue(proxyUrl);
}

AppInfoConfig? getConfig() {
  return _configHolder;
}

/// 默认 GitHub 代理前缀
const String defaultProxy = 'https://gh-proxy.org/';

/// 获取当前代理前缀
/// - 已加载（loadProxyFromConfig / updateProxy 后）：返回缓存值
///   （'' 表示不使用代理；清除/null 后为 defaultProxy）
/// - 未加载时返回 defaultProxy
String getProxy() {
  return _proxyCache ?? defaultProxy;
}

String get proxy => getProxy();

/// 取消代理订阅并重置缓存（仅测试使用）
@visibleForTesting
void resetProxyForTest() {
  _proxySubscription?.cancel();
  _proxySubscription = null;
  _proxyCache = null;
  _loadFuture = null;
}
