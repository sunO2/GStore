// AgentService 下载工具：渠道解析、策略下载、进度订阅与下载通知。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 下载工具：渠道解析、策略下载、进度订阅与下载通知。
extension _AgentServiceDownloadPart on AgentService {
  /// 网络搜索（cn.bing.com，国内可直接访问）
  /// 用于推荐候选应用、补充应用背景资料、回答外部知识问题
  /// 下载应用
  /// 优先使用策略管理器走正常下载流程（与详情页一致）
  /// 若传入 URL 有效则直接下载；否则通过渠道详情获取真实下载地址
  /// [vivoId] vivo 渠道专用：vivo 应用在 vivo 应用市场的 ID（详情接口必需）
  /// [onStatus] 下载状态回调（用于 UI 显示进度）
  /// [installAfterDownload] 是否在下载完成后自动安装（默认 false，仅下载不安装）
  Future<String> _downloadApp(
      String appId, String channel, String url, String name, String version,
      {String? vivoId,
      bool installAfterDownload = false,
      void Function(DownloadTask)? onStatus,
      void Function(bool success, String message)? onFinished}) async {
    if (appId.isEmpty) return '下载参数不完整（缺少 appId）';

    try {
      // 下载模块下线 → 注册表取不到服务，降级提示不抛（先于渠道解析，保持降级语义）
      final service = ModuleManager.instance.get<IDownloadService>();
      if (service == null) {
        return '下载模块未启用';
      }

      // 方式1：已有完整 URL → 直接下载（只需下载服务，不依赖渠道注册）
      if (url.isNotEmpty &&
          (url.startsWith('http://') || url.startsWith('https://'))) {
        final task = await service.download(
          appId,
          name,
          version,
          url,
          name,
          installAfterDownload: installAfterDownload,
        );
        _watchDownloadProgress(service, task, onStatus, onFinished);
        return '已开始下载 $name，保存路径: ${task.filePath}';
      }

      // 解析渠道：优先枚举渠道 type.code，其次动态脚本渠道 channelKey（js_xxx）。
      // 脚本渠道不在 ChannelType 枚举内，必须用 _resolveChannel 才能解析。
      final manager = ChannelManager.instance;
      final channelInst = _resolveChannel(channel);
      if (channelInst == null && !manager.facadeEligible(channel)) {
        return '未知渠道: $channel（支持: github/fdroid/vivo/http/local_db，及自定义脚本渠道 js_xxx）';
      }

      // 方式2：通过渠道详情获取真实下载地址
      // vivo 渠道需使用 vivoId 查询详情
      var detailAppId = appId;
      final isVivo =
          (channelInst?.info.type ?? ChannelType.fromCode(channel)) ==
              ChannelType.vivo;
      if (isVivo && vivoId != null && vivoId.isNotEmpty) {
        detailAppId = vivoId;
      } else if (isVivo) {
        // 无 vivoId：尝试通过搜索获取（搜索结果含 vivoId）
        detailAppId = await _resolveVivoId(appId);
        if (detailAppId.isEmpty) {
          return '无法获取 $name 的 vivo 应用信息（缺少 vivoId），请在详情页查看或稍后重试';
        }
      }

      final detailResult = await manager
          .getAppDetailByCode(channel, detailAppId, forceRefresh: true);
      if (!detailResult.success || detailResult.data == null) {
        return '获取 $name 的下载信息失败: ${detailResult.error ?? '未知错误'}';
      }

      final detail = detailResult.data!;
      final downloads = detail.downloads;
      if (downloads.isEmpty) {
        return '该应用没有可用的下载文件';
      }

      // 选择与当前设备 CPU 架构匹配的下载文件（GitHub 等渠道有多个架构的 asset）
      final download = PlatformArch.selectBestAsset(
        downloads,
        (item) => item.name,
        isApk: (item) => item.name.toLowerCase().endsWith('.apk'),
      );
      if (download == null) {
        return '没有找到合适的下载文件';
      }
      debugPrint(
          'AgentService: 选择下载文件 ${download.name} (平台: ${download.platform ?? '未知'}, 设备 ABI: ${PlatformArch.abi})');

      // 使用策略管理器创建下载请求（自动选择对应渠道策略）
      final strategyManager = DownloadStrategyManager.instance;
      if (strategyManager.strategyCount == 0) {
        // 首次使用，注册所有策略
        strategyManager.registerAll([
          LocalDbDownloadStrategy(),
          VivoDownloadStrategy(),
          GitHubDownloadStrategy(),
          HttpDownloadStrategy(),
          FdroidDownloadStrategy(),
        ]);
      }

      final request = await strategyManager.createRequest(download, detail);
      final DownloadTask task;
      if (request == null) {
        // 策略创建失败，降级为直接下载（用详情 URL）
        task = await service.download(
          appId,
          name,
          download.version ?? version,
          download.url,
          download.name,
          installAfterDownload: installAfterDownload,
        );
      } else {
        task = await service.downloadWithContext(
          request,
          appId,
          name,
          download.version ?? version,
          download.name,
          installAfterDownload: installAfterDownload,
        );
      }

      _watchDownloadProgress(service, task, onStatus, onFinished);
      return '已开始下载 $name，保存路径: ${task.filePath}';
    } catch (e) {
      return '下载失败: $e';
    }
  }

  /// 订阅下载任务流，实时推送进度（进度条/百分比/终态）。
  ///
  /// [IDownloadService.download] 只创建排队任务（status=queued）并异步启动，
  /// 立即返回——需订阅 [IDownloadService.watch] 才能拿到真实进度与终态。
  /// 每次状态变化回调 [onStatus]（节流由引擎/仓库层保证），终态后自动取消订阅。
  /// [onFinished] 终态回调（success, message）——供异步任务等待：下载完成/失败时
  /// 更新消息卡并触发 agent 继续生成（不阻塞本轮生成流）。
  /// 附带下载进度通知汇报（退出 AI 页面后仍可见，B2）。
  void _watchDownloadProgress(
    IDownloadService service,
    DownloadTask task,
    void Function(DownloadTask)? onStatus,
    void Function(bool success, String message)? onFinished,
  ) {
    if (_disposed) return;
    final id = task.id;
    if (id == null) {
      onStatus?.call(task);
      return;
    }

    // 先推送一次当前状态（可能已是终态：极快完成/缓存命中）
    onStatus?.call(task);
    _publishDownloadNotification(task);

    // 订阅流：progress/merging/completed/failed 均推送，终态后取消
    StreamSubscription<DownloadTask>? sub;
    sub = service.watch(id).listen((da) {
      if (_disposed) return;
      if (_cancelRequested) {
        // 用户停止：取消下载并结束订阅
        try {
          service.cancel(id);
        } catch (_) {}
        sub?.cancel();
        _downloadWatchSubs.remove(id);
        return;
      }
      onStatus?.call(da);
      _publishDownloadNotification(da);
      _currentDownloadStatus = da;
      final terminal = da.status == DownloadStatusEnum.completed ||
          da.status == DownloadStatusEnum.failed ||
          da.status == DownloadStatusEnum.cancelled ||
          da.status == DownloadStatusEnum.paused;
      if (terminal) {
        sub?.cancel();
        _downloadWatchSubs.remove(id);
        _currentDownloadStatus = null;
        // 终态通知（成功/失败）
        _publishDownloadTerminal(da);
        // 异步任务完成回调：驱动 agent 继续
        final success = da.status == DownloadStatusEnum.completed;
        onFinished?.call(
          success,
          success
              ? '${da.appName} 已下载完成，保存路径: ${da.filePath}'
              : '${da.appName} 下载失败：${da.error ?? '未知原因'}',
        );
      }
    });

    // 竞态兜底：任务在订阅前已终态（watch 不再推送）时，读一次当前状态收尾
    unawaited(service.getTask(id).then((current) {
      if (_disposed) return;
      if (current != null) {
        final terminal = current.status == DownloadStatusEnum.completed ||
            current.status == DownloadStatusEnum.failed ||
            current.status == DownloadStatusEnum.cancelled ||
            current.status == DownloadStatusEnum.paused;
        if (terminal) {
          onStatus?.call(current);
          _publishDownloadTerminal(current);
          sub?.cancel();
          _downloadWatchSubs.remove(id);
          _currentDownloadStatus = null;
          final success = current.status == DownloadStatusEnum.completed;
          onFinished?.call(
            success,
            success
                ? '${current.appName} 已下载完成，保存路径: ${current.filePath}'
                : '${current.appName} 下载失败：${current.error ?? '未知原因'}',
          );
        }
      }
    }));

    // 保留引用防止被 GC；终态后由回调 cancel
    if (!_disposed) _downloadWatchSubs[id] = sub;
  }

  /// 推送下载进度通知（B2：退出页面后仍可见；页面内对话时消息卡进度条已实时展示，跳过）
  void _publishDownloadNotification(DownloadTask task) {
    if (!_notifyOnlyWhenBackground) return;
    try {
      AgentNotificationService.instance.init();
      final percent =
          task.total > 0 ? (task.received / task.total * 100).round() : 0;
      AgentNotificationService.instance.onToolProgress(
        title: 'AI 助手 · 下载中',
        message: '${task.appName} · $percent%',
        progress: task.received,
        maxProgress: task.total,
      );
    } catch (e) {
      appLog.error('AgentService: 下载进度通知失败 - $e');
    }
  }

  /// 推送下载终态通知（成功/失败；页面内对话时消息卡已展示，跳过）
  void _publishDownloadTerminal(DownloadTask task) {
    if (!_notifyOnlyWhenBackground) return;
    try {
      AgentNotificationService.instance.init();
      final success = task.status == DownloadStatusEnum.completed;
      AgentNotificationService.instance.onToolDone(
        success: success,
        message: success
            ? '${task.appName} 已下载完成'
            : '${task.appName} 下载失败：${task.error ?? '未知原因'}',
      );
    } catch (e) {
      appLog.error('AgentService: 下载终态通知失败 - $e');
    }
  }
  /// 通过搜索解析 vivo 应用的 vivoId
  /// 搜索结果中 vivo 渠道应用的 repositories 字段存有 vivoId
  Future<String> _resolveVivoId(String packageName) async {
    try {
      final manager = ChannelManager.instance;
      final result = await manager.searchApps(
        packageName,
        from: ChannelType.vivo,
        forceRefresh: true,
      );
      if (result.success && result.data != null) {
        for (final app in result.data!) {
          // 精确匹配包名
          if (app.appId == packageName && app.repositories.isNotEmpty) {
            appLog.info(
                'AgentService: 解析 vivoId - ${app.repositories} ($packageName)');
            return app.repositories;
          }
        }
        // 兜底：取第一个非空 repositories
        for (final app in result.data!) {
          if (app.repositories.isNotEmpty) {
            return app.repositories;
          }
        }
      }
    } catch (e) {
      appLog.error('AgentService: 解析 vivoId 失败 - $e');
    }
    return '';
  }
}
