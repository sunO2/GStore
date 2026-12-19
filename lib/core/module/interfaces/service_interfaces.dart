/// 服务接口定义
///
/// 各业务服务的抽象接口，供 ModuleManager 绑定与动态代理使用：
/// - 调用方依赖接口而非具体类（不直接调用模块组件功能）
/// - 模块上线时 bind 实现，下线时 unbind
/// - 可选 DynamicProxy 实现延迟绑定/热插拔
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gstore/core/aggregate/added_app_types.dart';
import 'package:gstore/core/aggregate/AppAggregatorManager.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/model/AppSummary.dart';
import 'package:gstore/core/model/BackupData.dart';
import 'package:gstore/core/service/backup_service.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/webdav/webdav_client.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/webdav/webdav_config.dart';

/// 下载服务接口
abstract class IDownloadService {
  /// 下载应用 APK
  Future<DownloadTask> download(
    String appid,
    String appName,
    String version,
    String url,
    String fileName, {
    int? downloadSize,
    bool breakPoint = true,
    String? saveFileName,
    bool forceDownload = false,
    bool installAfterDownload = true,
  });

  /// 使用下载上下文下载（策略模式：自定义请求头/代理/URL 转换/超时）
  Future<DownloadTask> downloadWithContext(
    DownloadRequest request,
    String appid,
    String appName,
    String version,
    String fileName, {
    bool breakPoint = true,
    String? saveFileName,
    bool installAfterDownload = true,
  });

  /// 暂停下载任务
  Future<void> pause(int id);

  /// 恢复下载任务
  Future<void> resume(int id);

  /// 取消下载任务
  Future<void> cancel(int id);

  /// 删除任务记录。**必须由实现方删除自己的持久化数据**
  /// （Rust 内核在模块库里，只删 Dart 的 Floor 会导致记录"复活"）
  Future<void> remove(int id);

  /// 重试下载任务
  Future<void> retry(int id);

  /// 重新下载：**清空已下分段与进度，从 0 开始**。
  ///
  /// 与 [resume] / [retry]（保留分段续传）语义不同，用于文件损坏、源变更等需要重来的场景。
  Future<void> restart(int id);

  /// 获取下载任务
  Future<DownloadTask?> getTask(int id);

  /// 列出全部下载任务。
  ///
  /// **这是面板任务列表的数据源**——换实现即换真源：
  /// Rust 实现向内核查询。调用方只应经本接口读取，不得直连任何 Dart 持久化
  /// 实现，否则面板会看不到内核任务。
  Future<List<DownloadTask>> listTasks();

  /// 监听下载任务状态
  Stream<DownloadTask> watch(int id);

  /// 全局任务流（所有任务）。供通知栏 / 自动安装统一消费。
  /// Dart 内核返回空流：它已自行驱动通知，避免重复弹。
  Stream<DownloadTask> watchAll();
}

/// [IDownloadService] 的任务态操作默认实现（优先按 [DownloadTask.moduleTaskId] 寻址）。
///
/// 说明：Dart 的 `implements` 不会继承抽象类中的具体方法，若直接在
/// [IDownloadService] 内新增具体方法会让仓库里大量仅实现旧 `int id` 接口的
/// fake 无法编译。因此这里用扩展提供默认实现：
/// - 若具体服务声明了同名实例方法（如 `RustDownloadService` 的
///   `pauseTask` 等，优先使用 `moduleTaskId`），动态分派会调用该实现；
/// - 否则回退调用旧的 `int id` 方法，任务 id 为空时抛出明确的 [StateError]。
extension IDownloadServiceTaskOperations on IDownloadService {
  /// 暂停任务（任务态寻址）。
  Future<void> pauseTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'pauseTask',
        () => (this as dynamic).pauseTask(task),
        (id) => pause(id),
      );

  /// 恢复任务（任务态寻址）。
  Future<void> resumeTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'resumeTask',
        () => (this as dynamic).resumeTask(task),
        (id) => resume(id),
      );

  /// 取消任务（任务态寻址）。
  Future<void> cancelTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'cancelTask',
        () => (this as dynamic).cancelTask(task),
        (id) => cancel(id),
      );

  /// 重试任务（任务态寻址）。
  Future<void> retryTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'retryTask',
        () => (this as dynamic).retryTask(task),
        (id) => retry(id),
      );

  /// 重新下载任务（清空分段，任务态寻址）。
  Future<void> restartTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'restartTask',
        () => (this as dynamic).restartTask(task),
        (id) => restart(id),
      );

  /// 删除任务记录（任务态寻址）。
  Future<void> removeTask(DownloadTask task) => _invokeTaskOperation(
        task,
        'removeTask',
        () => (this as dynamic).removeTask(task),
        (id) => remove(id),
      );
}

/// 手动添加下载能力（可选扩展接口）。
///
/// 用扩展 + 动态分派，保证仅实现旧 [IDownloadService] 方法的 fake 仍可编译；
/// 具体实现（如 RustDownloadService）声明同名实例方法即可被调用，缺失时抛
/// [UnsupportedError]。
extension IDownloadServiceManualAdd on IDownloadService {
  Future<DownloadTask> startManualDownload(ManualDownloadRequest request) async {
    Future<DownloadTask>? pending;
    try {
      final dynamic result = (this as dynamic).startManualDownload(request);
      if (result is Future<DownloadTask>) {
        pending = result;
      } else if (result is Future) {
        pending = result.then((value) => value as DownloadTask);
      } else if (result is DownloadTask) {
        return result;
      } else {
        throw StateError(
          'startManualDownload 返回值类型非法: ${result.runtimeType}',
        );
      }
    } on NoSuchMethodError {
      throw UnsupportedError('当前下载服务不支持手动添加下载');
    }
    return await pending;
  }
}

/// 调用具体实现类上的任务态方法；缺失时回退旧 `int id` 方法。
Future<void> _invokeTaskOperation(
  DownloadTask task,
  String methodName,
  dynamic Function() callTaskMethod,
  Future<void> Function(int id) fallback,
) async {
  Future<void>? pending;
  try {
    final dynamic result = callTaskMethod();
    if (result is Future<void>) {
      pending = result;
    } else if (result is Future) {
      pending = result.then<void>((_) {});
    } else if (result != null) {
      // 某些 mock/动态代理可能返回同步值；视为已完成。
      return;
    }
  } on NoSuchMethodError {
    // 实现类未声明任务态方法：回退旧接口。
    pending = null;
  }
  if (pending != null) {
    await pending;
    return;
  }
  final id = task.id;
  if (id == null) {
    throw StateError('下载任务缺少 id，无法执行 $methodName');
  }
  await fallback(id);
}

/// 备份服务接口
abstract class IBackupService {
  /// 导出备份数据
  Future<BackupData> exportData({BackupOptions? options});

  /// 从文件导入
  Future<BackupImportResult> importFromFile(
    String filePath, {
    BackupImportMode mode = BackupImportMode.merge,
    BackupLogCallback? onLog,
  });

  /// 导出备份压缩包（tar.gz bytes）——供 WebDAV 等传输层上传
  Future<Uint8List> exportCompressedBackup({
    BackupOptions? options,
    List<ChannelType>? channels,
    bool includeAppConfig = false,
    BackupLogCallback? onLog,
  });

  /// 从备份压缩包 bytes 恢复（下载层拉取后交给备份模块）
  Future<BackupImportResult> importBackupBytes(
    Uint8List bytes, {
    BackupImportMode mode = BackupImportMode.merge,
    bool restoreAppConfig = true,
    BackupLogCallback? onLog,
  });

  /// 列出备份文件
  Future<List<BackupFile>> getBackupFiles();

  /// 删除备份文件
  Future<void> deleteBackupFile(String filePath);
}

/// WebDAV 任务类型
enum WebDavTaskType {
  /// 上传任务
  upload,

  /// 下载任务
  download,
}

/// WebDAV 任务管理器接口（防重复 + 状态）
abstract class IWebDavTaskManager {
  /// 是否正在上传
  bool get isUploading;

  /// 是否正在下载
  bool get isDownloading;

  /// 是否有任务进行中
  bool get isBusy;

  /// 尝试开始任务（已 busy 时返回 false）
  bool tryStart(WebDavTaskType type);

  /// 结束任务（复位对应状态）
  void finish(WebDavTaskType type);
}

/// WebDAV 服务接口（纯传输层）
abstract class IWebDavService {
  /// 测试连接
  Future<bool> testWebDavConnection(WebDavConfig config);

  /// 列出目录文件
  Future<List<WebDavFile>> listFiles(String dirPath, {String? pattern});

  /// 上传备份到 WebDAV
  Future<String> uploadToWebDav({
    required WebDavConfig config,
    bool compressed = true,
    BackupOptions? options,
    List<ChannelType>? channels,
    bool includeAppConfig = false,
    BackupLogCallback? onLog,
  });

  /// 从 WebDAV 下载并导入
  Future<BackupImportResult> downloadFromWebDav({
    required WebDavConfig config,
    required String remotePath,
    BackupImportMode mode = BackupImportMode.merge,
    bool restoreAppConfig = true,
    BackupLogCallback? onLog,
  });
}

/// F-Droid 仓库服务接口
abstract class IFdroidRepoService {
  /// 加载仓库索引
  Future<void> loadRepository({bool forceRefresh = false});

  /// 搜索应用
  Future<List<Map<String, dynamic>>> searchApps(String keyword, {int limit = 50});

  /// 获取应用详情
  Future<Map<String, dynamic>?> getAppByPackageName(String packageName, {String? sourceId});

  /// 获取全部应用
  Future<List<Map<String, dynamic>>> getAllApps();

  /// 应用数量
  Future<int> getAppCount();

  /// 统计信息（**按源**：每个源自己库里的应用数，未同步过为 0）
  Future<List<FdroidSourceStat>> getStatistics();

  /// 切换源
  Future<void> switchSource(String sourceId);

  /// 当前配置的源列表（含启用状态与镜像配置）
  List<FdroidSource> get sources;

  /// 当前选中源（**仅用于显示/默认**，不得用于数据定位）
  FdroidSource? get currentSource;

  /// 源**存储身份键**（= 源 id，稳定不变）——渠道把源标识写入自有记录时使用。
  ///
  /// 不再指纹优先：指纹下载后才学到，作槽位键会导致首次加载中途翻槽。读取侧兼容
  /// 历史 `fp:`/`url:` 标识（见 `FdroidRustRepoManager.identityMatches`）。
  String identityKeyFor(FdroidSource source);

  /// 某源**实际生效**的资源基址（模块 `resolved_url`：镜像回退后真正下载成功的地址）。
  ///
  /// 这是资源地址的**唯一产出方**：宿主不得再用"第一个启用镜像"另算一套，
  /// 否则镜像挂掉时搜索走可用地址、列表图标仍指向坏镜像（真机图标 404）。
  /// 未缓存时返回 null（调用方用 [ensureBaseFor] 补读）。
  String? cachedBaseFor(FdroidSource source);

  /// 冷启动/缓存未命中时补读该源的 `resolved_url`（只读该源自己的本地库，不触网）
  Future<void> ensureBaseFor(FdroidSource source);

  /// 启用/禁用某个源（**多源可同时启用**）
  Future<void> setSourceEnabled(String sourceId, bool enabled);

  /// 逐个加载**全部已启用**的源（每个源独立库；单个失败不影响其它源）
  Future<int> loadAllEnabled();

  /// 添加源
  Future<void> addSource(FdroidSource source);

  /// 更新源配置（镜像启用/增删、是否启用镜像回退等）并持久化
  Future<void> updateSource(FdroidSource source);

  /// 移除源
  Future<void> removeSource(String sourceId);

  /// 清空数据
  Future<void> clearData();
}

/// 主题服务接口
abstract class IThemeService {
  /// 当前主题模式
  AppThemeMode get themeMode;

  /// 当前主题配置
  AppThemeConfig get themeConfig;

  /// 设置主题模式
  Future<void> setThemeMode(AppThemeMode mode);

  /// 切换深浅色
  Future<void> toggleTheme();

  /// 设置自定义颜色主题
  Future<void> setCustomColorTheme({
    required Color primaryColor,
    Color? secondaryColor,
    Color? tertiaryColor,
  });

  /// 重置默认
  Future<void> resetToDefault();
}

/// 安装服务接口
abstract class IInstallService {
  /// 安装 APK（Shizuku 静默或系统安装器）。
  ///
  /// 返回 [InstallOutcome]：`installed` 只在有真实同步结果时成立；仅"发起"
  /// 系统安装器 Intent 时返回 `launched`，绝不能谎报 `installed`。
  Future<(InstallOutcome, dynamic)> installApk(String filePath);

  /// 卸载应用
  Future<bool> managePackage(String packageName, String action);

  /// 清理应用数据
  Future<bool> clearAppData(String packageName);

  /// 清理应用缓存
  Future<bool> clearAppCache(String packageName);

  /// 强制停止应用
  Future<bool> forceStopApp(String packageName);
}

/// 聚合（我的应用）服务接口
abstract class IAggregateService {
  /// 已添加应用变化事件流
  Stream<List<AddedAppInfo>> get appsChangedStream;

  /// 移除应用
  Future<void> removeApp({
    required String channelCode,
    required String appId,
  });

  /// 是否已添加
  Future<bool> isAppAdded({
    required String channelCode,
    required String appId,
  });

  /// 全部已添加应用
  Future<List<AddedAppInfo>> getAllAddedApps();

  /// 按渠道获取
  Future<List<AddedAppInfo>> getAppsByChannel(String channelCode);

  /// 总数
  Future<int> getTotalCount();

  /// 批量添加应用
  Future<void> addApps({
    required String channelCode,
    required List<AppSummary> appInfos,
  });

  /// 切换应用添加状态
  Future<bool> toggleApp({
    required String channelCode,
    required AppSummary appInfo,
  });

  /// 获取应用的用户标签（无标签返回空列表）
  Future<List<String>> getTags({
    required String channelCode,
    required String appId,
  });

  /// 设置应用的用户标签（整体替换：先清空再写入）
  Future<void> setTags({
    required String channelCode,
    required String appId,
    required List<String> tags,
  });

  /// 清空指定渠道的所有应用
  Future<void> clearChannel(String channelCode);

  /// 获取已添加应用的索引（ChannelCode → Set<AppId>）
  Future<Map<String, Set<String>>> getAddedAppsIndex();

  /// 从渠道获取已添加应用的详细信息（聚合所有渠道）
  Future<List<AggregatedAppInfo>> getAggregatedApps();

  /// 分页获取聚合应用详情（首页列表用，避免一次性全量加载耗时）
  /// 返回 (本页聚合应用, 已添加应用总数)
  Future<(List<AggregatedAppInfo> apps, int total)> getAggregatedAppsPage({
    required int offset,
    required int limit,
  });
}

/// 已安装应用服务接口
abstract class IInstalledAppsService {
  /// 已安装应用列表
  Future<List<dynamic>> getInstalledApps();

  /// 是否已安装
  Future<bool?> isAppInstalled(String packageName);
}
