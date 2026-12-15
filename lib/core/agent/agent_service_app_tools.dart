// AgentService 应用/渠道/安装/更新/备份/下载记录等商店工具实现。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 应用/渠道/安装/更新/备份/下载记录等商店工具实现。
extension _AgentServiceAppToolsPart on AgentService {
  /// 搜索应用（跨渠道聚合）
  /// 联网搜索（P3-7）：Tavily keyless/keyed，结果带来源与注入防护提示。
  Future<String> _searchApps(String keyword) async {
    if (keyword.isEmpty) return '搜索关键词不能为空';

    try {
      final manager = ChannelManager.instance;
      final results = <String>[];

      // 遍历所有渠道搜索
      for (final channel in ChannelType.values) {
        // 已请求停止 → 中断搜索
        if (_cancelRequested) return '已停止搜索';
        try {
          final result = await manager.searchApps(
            keyword,
            from: channel,
            forceRefresh: true,
          );
          if (result.success && result.data != null) {
            for (final app in result.data!) {
              // 附带渠道特有信息（如 vivo 的 vivoId）
              var extraInfo = '';
              if (channel == ChannelType.vivo && app.repositories.isNotEmpty) {
                extraInfo = '  vivoId=${app.repositories}';
              }
              results.add('• ${app.name} (appId=${app.appId})'
                  '$extraInfo\n'
                  '  简介: ${app.des}\n'
                  '  渠道: ${channel.code}');
            }
          }
        } catch (e) {
          // 单个渠道失败不影响整体
        }
      }

      if (results.isEmpty) {
        return '未找到与"$keyword"相关的应用。';
      }

      return '找到 ${results.length} 个应用：\n${results.join('\n')}';
    } catch (e) {
      return '搜索失败: $e';
    }
  }
  /// 解析渠道实例：枚举渠道 type.code 优先，其次动态脚本渠道 channelKey（js_xxx）。
  /// 脚本渠道不在 ChannelType 枚举内，统一走 getChannelByCode 才能命中。
  IChannel? _resolveChannel(String code) {
    if (code.isEmpty) return null;
    final manager = ChannelManager.instance;
    final type = ChannelType.fromCode(code);
    if (type != null) {
      final ch = manager.getChannel(type);
      if (ch != null) return ch;
    }
    return manager.getChannelByCode(code);
  }

  /// 执行脚本渠道（js_xxx）的自定义方法——Agent 渠道包 JS 执行能力。
  ///
  /// [channel] 脚本渠道 channelKey（如 js_pingan）；
  /// [method] 统一通道分发的函数名（如 getConfig/versionOptions/switchVersion）；
  /// [params] 透传的参数 map。
  /// 数据读取经统一入口 `ChannelApi`/`RustChannelFacade`；未暴露的方法 → 提示降级。
  Future<String> _runJsChannel(
      String channel, String method, dynamic params) async {
    if (channel.isEmpty) return '执行脚本渠道方法需要 channel（如 js_pingan）';
    if (method.isEmpty) return '执行脚本渠道方法需要 method';

    // 脚本渠道数据一律走统一通道入口（`ChannelApi`/`RustChannelFacade`），
    // 不再经 `ScriptApi.run`（已从 Dart 面契约移除）。
    if (!channel.startsWith('js_')) {
      return '渠道 $channel 不是脚本渠道（js_xxx），无法执行脚本方法';
    }
    return _runScriptLaneChannel(channel, method, params);
  }
  /// Runs one script-channel method through the unified channel entry.
  ///
  /// The pack must be installed (startup load or the settings import action);
  /// the data reads go through [RustChannelFacade] (`ChannelApi`) — the single
  /// JS data entry — never a raw `ScriptApi.run`. A method the unified entry
  /// does not expose returns a hint so the agent falls back to the preset tools.
  Future<String> _runScriptLaneChannel(
    String channel,
    String method,
    dynamic params,
  ) async {
    try {
      await ScriptChannelService.instance.ensureInitialized();
      final packs = await ScriptApi.instance.list();
      if (!packs.any((pack) => pack.key == channel)) {
        return '渠道 $channel 未安装到脚本通道，请先在设置中导入脚本渠道包';
      }
      final args = params is Map
          ? params.map((k, v) => MapEntry(k.toString(), v))
          : const <String, dynamic>{};
      _updateToolStep('执行脚本方法 $method…');
      final result = await runScriptChannelMethod(
        channel: channel,
        method: method,
        args: args,
      );
      if (result == null) {
        return '脚本渠道 $channel 不支持方法 $method（统一通道仅暴露 getAllApps/'
            'searchApps/getAppInfo/getAppDetail/getConfig/versionOptions/'
            'switchVersion/buildHistory/detailMenu/checkUpdate）';
      }
      _updateToolStep('脚本方法 $method 已返回');
      return '脚本 $channel.$method 返回：\n${jsonEncode(result)}';
    } catch (e) {
      return '执行脚本方法失败: $e';
    }
  }
  /// 安装应用
  Future<String> _installApp(String savePath) async {
    // 安装模块下线 → 注册表取不到服务，降级提示不抛
    final manager = ModuleManager.instance.get<InstallManager>();
    if (manager == null) return '安装模块未启用';
    if (savePath.isEmpty) return '安装路径不能为空';

    try {
      if (!savePath.endsWith('.apk')) {
        return '仅支持安装 APK 文件: $savePath';
      }
      final file = File(savePath);
      if (!await file.exists()) {
        return 'APK 文件不存在: $savePath';
      }

      // 使用 InstallManager 统一安装（Shizuku 静默安装优先，回退系统安装）
      final (outcome, _) = await manager.installApk(savePath);
      switch (outcome) {
        case InstallOutcome.launched:
          return '安装请求已发送，请在弹出的系统安装界面确认。';
        case InstallOutcome.installed:
          return '已静默安装 $savePath';
        case InstallOutcome.alreadyInstalled:
          return '应用已安装';
        case InstallOutcome.failed:
          return '安装失败，请检查 APK 文件或重试';
      }
    } catch (e) {
      return '安装失败: $e';
    }
  }

  /// 管理已添加应用（list/add/remove/isAdded）
  Future<String> _manageApp(
      String action, String appId, String channel, String name) async {
    try {
      final addedAppsFacade = AddedAppsFacade.instance;

      switch (action) {
        case 'list':
          final apps = await addedAppsFacade.list();
          if (apps.isEmpty) return '我的应用中还没有添加任何应用。';
          final lines =
              apps.map((a) => '• ${a.appId} 渠道: ${a.channelId}').toList();
          return '我的应用共 ${apps.length} 个：\n${lines.join('\n')}';

        case 'add':
          if (appId.isEmpty || channel.isEmpty) {
            return '添加应用需要 appId 和 channel';
          }
          final manager = ChannelManager.instance;
          if (manager.getChannelByCode(channel) == null &&
              !manager.facadeEligible(channel)) {
            return '渠道 $channel 不可用';
          }
          final result = await manager.getAppInfoByCode(channel, appId);
          if (!result.success || result.data == null) {
            return '获取应用信息失败: ${result.error ?? '未知错误'}';
          }
          await addedAppsFacade.add(
            channel,
            result.data!.appId,
            appInfo: result.data,
          );
          return '已添加 ${result.data!.name} 到我的应用';

        case 'remove':
          if (appId.isEmpty || channel.isEmpty) {
            return '移除应用需要 appId 和 channel';
          }
          await addedAppsFacade.remove(channel, appId);
          return '已移除 $name（$appId）';

        case 'isAdded':
          if (appId.isEmpty || channel.isEmpty) {
            return '检查需要 appId 和 channel';
          }
          final isAdded = await addedAppsFacade.isAdded(channel, appId);
          return isAdded ? '$appId 已在我的应用中' : '$appId 尚未添加';

        default:
          return '未知操作: $action（支持 list/add/remove/isAdded）';
      }
    } on LegacyWriteBlocked catch (blocked) {
      final warning = CoreWriteBlockedWarning(
        domain: blocked.domain,
        operation: 'manageApp',
        detail: 'agent write refused; the Rust core owns this domain',
      );
      appLog.warning('AgentService: $warning');
      return '管理应用失败: $warning';
    } catch (e) {
      return '管理应用失败: $e';
    }
  }

  /// 渠道应用管理（渠道数据库中的已添加应用）
  Future<String> _manageChannelApp(
    String action,
    String appId,
    String channel,
    String name,
  ) async {
    if (channel.isEmpty) return '渠道管理需要指定 channel';
    try {
      final manager = ChannelManager.instance;
      final inst = _resolveChannel(channel);
      if (inst == null && !manager.facadeEligible(channel)) {
        return '未知渠道: $channel';
      }
      final channelLabel =
          ChannelType.fromCode(channel)?.description ?? '脚本渠道 $channel';

      switch (action) {
        case 'list':
          final result =
              await manager.getAllAppsByCode(channel, forceRefresh: true);
          if (!result.success || result.data == null) {
            return '获取渠道应用失败: ${result.error ?? '未知错误'}';
          }
          if (result.data!.isEmpty) {
            return '$channelLabel 渠道暂无已添加应用';
          }
          final lines =
              result.data!.map((a) => '• ${a.name} (${a.appId})').toList();
          return '$channelLabel 渠道应用共 ${result.data!.length} 个：\n${lines.join('\n')}';

        case 'add':
          if (appId.isEmpty) return '添加渠道应用需要 appId';
          final appInfo = AppSummary(
            appId: appId,
            packageName: null,
            name: name.isEmpty ? appId : name,
            user: '',
            repositories: '',
            icon: '',
            des: '',
          );
          final r = await manager.addAppByCode(channel, appInfo);
          return r.success
              ? '已添加 ${name.isEmpty ? appId : name} 到$channelLabel渠道'
              : '添加失败: ${r.error ?? '未知错误'}';

        case 'remove':
          if (appId.isEmpty) return '移除渠道应用需要 appId';
          final r = await manager.removeAppByCode(channel, appId);
          return r.success
              ? '已从$channelLabel渠道移除 $appId'
              : '移除失败: ${r.error ?? '未知错误'}';

        default:
          return '未知操作: $action（支持 list/add/remove）';
      }
    } catch (e) {
      return '渠道管理失败: $e';
    }
  }

  /// 获取应用详情（含版本、简介等）
  Future<String> _getAppInfo(String appId, String channel) async {
    if (appId.isEmpty) return '需要 appId';
    try {
      final manager = ChannelManager.instance;
      final inst = channel.isNotEmpty ? _resolveChannel(channel) : null;
      final facadeEligible =
          channel.isNotEmpty && manager.facadeEligible(channel);
      if (inst == null && !facadeEligible) {
        // 未指定渠道，尝试从所有渠道获取（门面可用渠道走 core）。
        for (final ch in ChannelType.values) {
          final c = manager.getChannel(ch);
          if (c == null) continue;
          final r = await manager.getAppInfo(appId, from: ch);
          if (r.success && r.data != null) {
            return _formatAppInfo(r.data!, ch);
          }
        }
        return '未找到应用 $appId';
      }
      final r =
          await manager.getAppInfoByCode(channel, appId, forceRefresh: true);
      if (!r.success || r.data == null) {
        return '获取应用信息失败: ${r.error ?? '未知错误'}';
      }
      final type = ChannelType.fromCode(channel) ??
          inst?.info.type ??
          ChannelType.custom;
      return _formatAppInfo(r.data!, type);
    } catch (e) {
      return '获取应用详情失败: $e';
    }
  }

  /// 格式化应用信息
  String _formatAppInfo(AppSummary app, ChannelType channel) {
    final buffer = StringBuffer()
      ..writeln('应用: ${app.name}')
      ..writeln('包名: ${app.appId}')
      ..writeln('渠道: ${channel.code}')
      ..writeln('开发者: ${app.user}');
    if (app.des.isNotEmpty) {
      buffer.writeln('简介: ${app.des}');
    }
    return buffer.toString();
  }

  /// 检查应用更新
  Future<String> _checkUpdates(String appId, String channel) async {
    try {
      final manager = UpdateFacade.instance;

      // 指定应用时只查该应用（渠道直查或读缓存，不污染全量）
      if (appId.isNotEmpty) {
        _updateToolStep('检查 $appId 更新…');
        if (channel.isEmpty) {
          return '检查更新需要指定渠道 channel';
        }
        final info = await manager.checkApp(appId, channelCode: channel);
        if (info == null) {
          return '$appId 未发现可更新（未安装/渠道无版本/已是最新）';
        }
        final appName = info.appName;
        return '$appName 有更新: ${info.installedVersion} → ${info.latestVersion}';
      }

      // 检查所有已添加应用：触发懒检测（锁+时间窗防重），然后读共享结果
      _updateToolStep('正在检查全部已添加应用的更新…');
      await manager.ensureChecked();
      final updates = manager.updatableApps;
      _updateToolStep('检查完成：发现 ${updates.length} 个可更新');
      if (updates.isEmpty) {
        return '已检查所有应用，均是最新版本。';
      }
      final lines = updates
          .map((u) =>
              '• ${u.appName}: ${u.installedVersion} → ${u.latestVersion} ⬆ 可更新')
          .toList();
      return '发现 ${updates.length} 个可更新应用：\n${lines.join('\n')}';
    } catch (e) {
      return '更新检查失败: $e';
    }
  }

  /// 备份/恢复
  Future<String> _backup(String action, String filePath) async {
    try {
      // 经注册表取实现：backup 模块下线 → 降级提示（不抛）
      final service = ModuleManager.instance.get<IBackupService>();
      if (service == null) {
        return '备份模块未启用';
      }
      switch (action) {
        case 'export':
          // 统一 tar.gz 格式：生成压缩包字节并写入默认备份文件
          _updateToolStep('正在导出备份数据…');
          // Explicit opt-in: the agent export tool has always included app
          // config (models/API keys, F-Droid sources, JS env, proxy/WebDAV).
          // Now that exportCompressedBackup forwards the flag correctly, the
          // call site must opt in or those sections silently disappear.
          final bytes = await service.exportCompressedBackup(
            includeAppConfig: true,
          );
          if (bytes.isEmpty) return '备份导出失败：生成字节为空';
          _updateToolStep('备份数据生成完成，写入文件…');
          final directory = await getApplicationDocumentsDirectory();
          final backupDir = Directory('${directory.path}/backups');
          if (!await backupDir.exists()) {
            await backupDir.create(recursive: true);
          }
          final timestamp = DateTime.now()
              .toIso8601String()
              .replaceAll(':', '-')
              .split('.')[0];
          final target = '${backupDir.path}/gstore_backup_$timestamp.tar.gz';
          await File(target).writeAsBytes(bytes);
          _updateToolStep('备份完成');
          return '备份已导出: $target';
        case 'import':
          if (filePath.isEmpty) return '导入需要 filePath';
          _updateToolStep('正在从备份恢复…');
          final result = await service.importFromFile(filePath);
          if (!result.success) {
            // A blocked/failed restore must NEVER be reported as success: the
            // typed CORE_E_WRITE_BLOCKED warning is the caller-visible failure.
            for (final warning in result.writeWarnings) {
              appLog.warning('AgentService: $warning');
            }
            final detail = result.writeWarnings.isNotEmpty
                ? result.writeWarnings.join('; ')
                : (result.error ?? '恢复未完成');
            if (result.writeWarnings.isEmpty) {
              appLog.error('AgentService: 恢复失败: $detail');
            }
            return '恢复失败: $detail';
          }
          _updateToolStep('恢复完成');
          return '已从 $filePath 恢复';
        default:
          return '未知操作: $action（支持 export/import）';
      }
    } catch (e) {
      return '备份操作失败: $e';
    }
  }

  /// 下载管理
  Future<String> _manageDownloads(String action, String fileName) async {
    try {
      final service = ModuleManager.instance.get<IDownloadService>();
      switch (action) {
        case 'list':
          if (service == null) return '下载模块未启用';
          final items = await service.listTasks();
          if (items.isEmpty) return '暂无下载记录';
          final lines = items
              .map((d) =>
                  '• ${d.appName} ${d.fileName} 状态: ${_statusLabel(d.status)}')
              .toList();
          return '下载记录共 ${items.length} 条：\n${lines.join('\n')}';

        case 'pause':
          if (fileName.isEmpty) return '暂停需要 fileName';
          if (service == null) return '下载模块未启用';
          final items = await service.listTasks();
          final item = items.where((d) => d.fileName == fileName).firstOrNull;
          if (item == null) return '未找到下载: $fileName';
          final id = item.id;
          if (id == null) return '未找到下载: $fileName';
          await service.pause(id);
          return '已暂停 $fileName';

        case 'resume':
          if (fileName.isEmpty) return '恢复需要 fileName';
          if (service == null) return '下载模块未启用';
          final items = await service.listTasks();
          final item = items.where((d) => d.fileName == fileName).firstOrNull;
          if (item == null) return '未找到下载: $fileName';
          final id = item.id;
          if (id == null) return '未找到下载: $fileName';
          await service.resume(id);
          return '已恢复下载 $fileName';

        case 'cleanCompleted':
          if (service == null) return '下载模块未启用';
          final items = await service.listTasks();
          final done = items.where((d) =>
              d.status == DownloadStatusEnum.completed ||
              d.status == DownloadStatusEnum.failed ||
              d.status == DownloadStatusEnum.cancelled);
          for (final d in done) {
            final id = d.id;
            if (id != null) await service.remove(id);
          }
          return '已清理所有已完成下载记录';

        case 'clearAll':
          if (service == null) return '下载模块未启用';
          final items = await service.listTasks();
          for (final d in items) {
            final id = d.id;
            if (id != null) await service.remove(id);
          }
          return '已清空所有下载记录';

        default:
          return '未知操作: $action（支持 list/pause/resume/cleanCompleted/clearAll）';
      }
    } catch (e) {
      return '下载管理失败: $e';
    }
  }

  /// 下载状态文字
  String _statusLabel(DownloadStatusEnum status) {
    switch (status) {
      case DownloadStatusEnum.queued:
      case DownloadStatusEnum.connecting:
      case DownloadStatusEnum.downloading:
        return '下载中';
      case DownloadStatusEnum.paused:
        return '已暂停';
      case DownloadStatusEnum.completed:
        return '已完成';
      case DownloadStatusEnum.failed:
        return '失败';
      case DownloadStatusEnum.cancelled:
        return '已取消';
    }
  }
}
