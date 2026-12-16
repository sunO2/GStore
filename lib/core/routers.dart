/// 全局路由路径常量（只读）。
///
/// 所有路由 path 统一为 `static const String`，避免运行时被意外修改。
library;

class AppRoute {
  static const String home = '/';

  /// 插件准备中转页（由全局路由守卫在目标插件未就绪时跳转）。
  static const String modulePrepare = '/GStore/modulePrepare';
  static const String appDetail = '/GStore/appDetail';
  static const String search = '/GStore/search';

  /// 历史拼写 `/GStore/seawrch` 的兼容常量（仅用于旧深链重定向）。
  ///
  /// 新代码请使用 [search]；路由层会把旧路径重定向到 [search]。
  static const String legacySearch = '/GStore/seawrch';
  static const String categoryPage = '/GStore/categoryPage';
  static const String downloadCenter = '/GStore/downloadCenter';
  static const String updateCenter = '/GStore/updateCenter';
  static const String webView = '/GStore/webView';
  static const String webViewSettings = '/GStore/webViewSettings';
  static const String webViewUserscripts = '/GStore/webViewUserscripts';
  static const String webReader = '/GStore/webReader';
  static const String sitePermissions = '/GStore/sitePermissions';
  static const String auth = '/GStore/auth';
  static const String fdroidRepo = '/GStore/fdroidRepo';
  static const String logViewer = '/GStore/logViewer';
  static const String qrTool = '/GStore/qrTool';
  static const String proxy = '/GStore/proxy';
  static const String proxyCaptureSettings = '/GStore/proxy/captureSettings';
  static const String proxyCaptureCa = '/GStore/proxy/captureCa';
  static const String requestDebug = '/GStore/requestDebug';
  static const String appSnapshotList = '/GStore/appSnapshotList';
  static const String itTools = '/GStore/itTools';
  static const String settings = '/GStore/settings';
  static const String about = '/GStore/about';
  static const String themeSettings = '/GStore/themeSettings';
  static const String backup = '/GStore/backup';
  static const String webdavConfig = '/GStore/webdavConfig';
  static const String agent = '/GStore/agent';
  static const String agentSettings = '/GStore/agentSettings';
  static const String agentWorkspace = '/GStore/agentWorkspace';
  static const String agentMcp = '/GStore/agentMcp';
  static const String agentTraces = '/GStore/agentTraces';
  static const String agentConversations = '/GStore/agentConversations';
  static const String agentShadowCompare = '/GStore/agentShadowCompare';
  static const String a2uiLab = '/GStore/a2uiLab';
  static const String localLlm = '/GStore/localLlm';
  static const String installedApps = '/GStore/installedApps';
  static const String moduleManage = '/GStore/moduleManage';
  static const String perfMonitor = '/GStore/perfMonitor';
  static const String perfProfiles = '/GStore/perfProfiles';
  static const String batteryStats = '/GStore/batteryStats';
  static const String chargeCurve = '/GStore/chargeCurve';
  static const String cacheManage = '/GStore/cacheManage';
  static const String databaseManage = '/GStore/databaseManage';
  static const String licenses = '/GStore/licenses';
}
