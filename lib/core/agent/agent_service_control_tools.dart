// AgentService 配置/主题/F-Droid/WebDAV/缓存管理/工作区绑定与已安装应用管理工具实现。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 配置/主题/F-Droid/WebDAV/缓存管理/工作区绑定与已安装应用管理工具实现。
extension _AgentServiceControlToolsPart on AgentService {
  /// 缓存管理工具执行（枚举 → 多选 → 清理）
  ///
  /// 一次调用完成：
  /// 1. 扫描缓存类别（网络图片/README/图标/通用/内存/临时等）与下载目录文件
  /// 2. 发起多选确认，用户勾选要清理的内容（可同时勾缓存类别与下载文件）
  /// 3. 按勾选执行清理，返回结果汇总
  Future<String> _cacheManageAction(Map<String, dynamic> params) async {
    // 工具执行前定稿流式文本（与其它工具一致）
    _commitActiveStreamText();

    final service = CacheManageService.instance;
    // 1. 枚举缓存类别与下载文件
    String categoriesText;
    final cacheNames = <String>[];
    try {
      final cats = await service.cacheCategorySizes();
      cacheNames.addAll(cats.map((c) => c.$2));
      // 过滤占用为 0 的类别（无可清理内容不展示）
      final nonEmpty = cats.where((c) => c.$3 > 0).toList();
      categoriesText = nonEmpty.isEmpty
          ? '（当前无可清理的缓存）'
          : nonEmpty.map((c) => '${c.$2}(${byteSize(c.$3)})').join('、');
    } catch (e) {
      appLog.error('AgentService: cacheManage 枚举缓存失败 - $e');
      categoriesText = '（枚举失败）';
    }

    // 下载目录文件（跳过下载残留分片）
    final files = <DownloadedFileItem>[];
    try {
      final (items, _) = await service.scanDownloads();
      files.addAll(items);
    } catch (e) {
      appLog.error('AgentService: cacheManage 枚举下载失败 - $e');
    }

    if (categoriesText == '（当前无可清理的缓存）' && files.isEmpty) {
      return '当前没有可清理的缓存或已下载文件，无需清理。';
    }

    // 2. 组装选项并多选确认
    final options = <String>[
      if (categoriesText != '（当前无可清理的缓存）') ...cacheNames,
      ...files.map((f) => '${AgentService._dlFilePrefix}${f.fileName}'),
    ];
    // 控制单次选项数量（避免过长）
    if (options.length > 12) {
      return '可清理项较多（缓存 ${options.length} 项），'
          '建议打开「缓存管理」页手动选择清理。'
          '当前缓存概况：$categoriesText'
          '${files.isNotEmpty ? '；已下载文件 ${files.length} 个' : ''}。';
    }

    final question = StringBuffer('请勾选要清理的内容（可多选）：\n');
    if (categoriesText != '（当前无可清理的缓存）') {
      question.write('缓存：$categoriesText\n');
    }
    if (files.isNotEmpty) {
      question.write('已下载文件：${files.length} 个（删除后不可恢复）');
    }
    final choice = await _requestUserConfirmation(
      question.toString().trim(),
      options: options,
      multiSelect: true,
    );
    if (choice == '用户已取消' || choice == '已取消') {
      return '已取消清理';
    }
    // 返回形如 "用户已选择：A、B" → 取 "：" 后拆分
    final selectedRaw = choice.contains('：')
        ? choice.substring(choice.indexOf('：') + 1)
        : choice;
    final selected = selectedRaw
        .split('、')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (selected.isEmpty) {
      return '未选择任何清理项';
    }

    // 3. 分类执行：缓存类别名 → clearByNames；下载文件前缀 → deleteDownloads
    final cacheNamesSelected =
        selected.where((s) => !s.startsWith(AgentService._dlFilePrefix)).toList();
    final fileNames = selected
        .where((s) => s.startsWith(AgentService._dlFilePrefix))
        .map((s) => s.substring(AgentService._dlFilePrefix.length))
        .toList();

    final results = <String>[];
    if (cacheNamesSelected.isNotEmpty) {
      try {
        final ok = await service.clearByNames(cacheNamesSelected);
        results.add('已清理缓存 $ok 项');
      } catch (e) {
        appLog.error('AgentService: 清理缓存失败 - $e');
        results.add('缓存清理失败');
      }
    }
    if (fileNames.isNotEmpty) {
      final paths = files
          .where((f) => fileNames.contains(f.fileName))
          .map((f) => f.filePath)
          .toList();
      try {
        final ok = await service.deleteDownloads(paths);
        results.add('已删除下载文件 $ok 个');
      } catch (e) {
        appLog.error('AgentService: 删除下载文件失败 - $e');
        results.add('下载文件删除失败');
      }
    }
    return results.isEmpty ? '未执行任何清理' : results.join('；');
  }
  /// 显式展示配置控件卡片：仅白名单内的配置；不修改配置。
  String _showConfigControl(String key, String type) {
    final spec = AgentInlineCards.controlForKey(
      key,
      kind: type.isEmpty ? null : type,
    );
    if (spec == null) {
      final allowed = AgentInlineCards.controlSpecs
          .map((s) => '${s.configKey}（${s.title}）')
          .join('、');
      return '不支持的配置控件: $key。可用：$allowed';
    }
    return '已展示配置控件：${spec.title}（${spec.kind.name}）';
  }
  /// 绑定调用方显式传入的工作区（页面问答的 tab 工作区）。
  Future<void> _bindExplicitWorkspace() async {
    final id = _workspaceIdOverride?.trim() ?? '';
    if (id.isEmpty) return;
    try {
      final info = await workspaceService.selectWorkspace(id);
      _setCurrentWorkspace(info);
    } catch (error) {
      appLog.warning('AgentService: 绑定工作区 $id 失败 - $error');
    }
  }

  /// 加载当前会话绑定的工作区（无绑定 → default）。
  Future<void> _loadSessionWorkspace() async {
    final session = _sessionStore?.current;
    if (session == null) {
      final info = await workspaceService
          .selectWorkspace(AgentWorkspaceService.defaultWorkspaceId);
      _setCurrentWorkspace(info);
      return;
    }
    String id = AgentWorkspaceService.defaultWorkspaceId;
    try {
      final raw = await _sessionStore?.readMeta(
        'session_workspace:${session.id}',
      );
      if (raw != null && raw.isNotEmpty) id = raw;
    } catch (error) {
      appLog.warning('AgentService: 读取会话工作区失败 - $error');
    }
    final info = await workspaceService.selectWorkspace(id);
    _setCurrentWorkspace(info);
  }
  /// 应用配置管理（统一 ConfigService 门面，结构化快照输出）
  ///
  /// list/get 返回结构化 JSON（含类型/当前值/默认值/可选项/示例/分组），
  /// set/clear 返回结构化结果。修改后相关功能自动生效。
  Future<String> _configManager(
      String action, String key, Object? value) async {
    final service = ConfigService.instance;
    // Rust 注册表是唯一事实来源：先水合元数据，`has`/`isAgentAccessible`
    // 才能在首次工具调用时就拿到分组 key（C2）。
    await service.ensureReady();
    switch (action) {
      case 'list':
        final snapshots = await service.snapshots();
        if (snapshots.isEmpty) return '暂无可配置项';
        final json = jsonEncode(
          snapshots.map(_maskedSnapshotJson).toList(),
        );
        return json;

      case 'get':
        if (key.isEmpty) return 'get 需要 key';
        if (!service.has(key)) return '未知配置项: $key';
        if (!service.isAgentAccessible(key)) {
          return '配置项 $key 不允许 Agent 读取';
        }
        final snapshot = await service.snapshot(key);
        if (snapshot == null) return '配置 $key 未设置';
        return jsonEncode(_maskedSnapshotJson(snapshot));

      case 'set':
        if (key.isEmpty) return 'set 需要 key';
        if (!service.has(key)) return '未知配置项: $key';
        if (!service.isAgentAccessible(key)) {
          return '配置项 $key 不允许 Agent 修改';
        }
        if (key == ConfigKeys.themeMode) {
          return _setThemeModeViaStore(value);
        }
        if (key == ConfigKeys.themeConfig) {
          return _setThemeConfigViaStore(value);
        }
        final result = await service.set(
          key,
          value,
          source: ConfigChangeSource.agent,
        );
        return _formatOpResult(result);

      case 'clear':
        if (key.isEmpty) return 'clear 需要 key';
        if (!service.has(key)) return '未知配置项: $key';
        if (!service.isAgentAccessible(key)) {
          return '配置项 $key 不允许 Agent 修改';
        }
        final result = await service.clear(
          key,
          source: ConfigChangeSource.agent,
        );
        return _formatOpResult(result);

      default:
        return '未知操作: $action（支持 list/get/set/clear）';
    }
  }

  /// 通过共享 [ThemeStateStore] 设置主题模式（持久化 + 立即应用）。
  Future<String> _setThemeModeViaStore(Object? raw) async {
    final index = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
    if (index == null || index < 0 || index >= AppThemeMode.values.length) {
      return _formatOpResult(const ConfigOpResult.failure(
        '主题模式必须是 0/1/2',
        key: ConfigKeys.themeMode,
      ));
    }
    await ThemeStateStore.instance.setThemeMode(AppThemeMode.values[index]);
    return _formatOpResult(ConfigOpResult.success(
      '已设置主题模式',
      key: ConfigKeys.themeMode,
      value: index,
      defaultValue: AppThemeMode.system.index,
    ));
  }

  /// 通过共享 [ThemeStateStore] 合并主题配置补丁（规范化颜色后持久化）。
  Future<String> _setThemeConfigViaStore(Object? raw) async {
    Map<String, dynamic>? patch;
    if (raw is Map) {
      patch = Map<String, dynamic>.from(raw);
    } else if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          patch = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // fall through to failure
      }
    }
    if (patch == null) {
      return _formatOpResult(const ConfigOpResult.failure(
        'theme.config 需要 JSON 对象',
        key: ConfigKeys.themeConfig,
      ));
    }
    final ok = await ThemeStateStore.instance.applyThemeConfigJson(patch);
    if (!ok) {
      return _formatOpResult(const ConfigOpResult.failure(
        '主题配置格式无效',
        key: ConfigKeys.themeConfig,
      ));
    }
    return _formatOpResult(ConfigOpResult.success(
      '已更新主题配置',
      key: ConfigKeys.themeConfig,
      value: patch,
    ));
  }

  /// Agent 工具输出脱敏（C3）。
  ///
  /// 敏感项（`sensitive: true`，如 `agent.models` / `webdav.password`）的当前值
  /// 一律输出 `***`；即使底层/后端误回传明文，也绝不把明文放进工具响应。
  Map<String, dynamic> _maskedSnapshotJson(ConfigSnapshot snapshot) {
    final json = snapshot.toJson();
    if (snapshot.sensitive && json['value'] != null) {
      json['value'] = '***';
    }
    return json;
  }

  /// 格式化配置操作结果为结构化 JSON。
  ///
  /// 敏感项（C3）的 `value`、`defaultValue` 与 `message` 全部脱敏：
  /// - `value` / `defaultValue` 一律输出 `***`；
  /// - `message` 经 [_redactSensitiveText] 兜底，即使某后端把明文拼进
  ///   消息体（当前 Rust/Dart 只拼 key）也不会泄露给 Agent。
  String _formatOpResult(ConfigOpResult result) {
    final key = result.key;
    final sensitive =
        key != null && (ConfigService.instance.entry(key)?.sensitive ?? false);
    final value = sensitive && result.value != null ? '***' : result.value;
    final defaultValue =
        sensitive && result.defaultValue != null ? '***' : result.defaultValue;
    return jsonEncode({
      'success': result.success,
      'message': _redactSensitiveText(
        result.message,
        sensitive: sensitive,
        secrets: <Object?>[result.value, result.defaultValue],
      ),
      'key': key,
      'value': value,
      'defaultValue': defaultValue,
    });
  }

  /// 敏感项文本兜底：把可能出现在 [message] 里的明文值替换为 `***`。
  ///
  /// 操作 message 目前只包含 key（不含值），因此正常情况下原样返回；本方法
  /// 是 C3 的第二层防护，专门防止后端/未来改动把值拼进 message。
  String _redactSensitiveText(
    String message, {
    required bool sensitive,
    required List<Object?> secrets,
  }) {
    if (!sensitive || message.isEmpty) return message;
    var out = message;
    for (final secret in secrets) {
      if (secret == null) continue;
      final text = secret is String ? secret : jsonEncode(secret);
      if (text.isEmpty || text == '***' || !out.contains(text)) continue;
      out = out.replaceAll(text, '***');
    }
    return out;
  }

  /// 主题控制
  Future<String> _controlTheme(
      String action, String mode, String hexColor) async {
    try {
      // 主题模块下线 → 注册表取不到服务，降级提示不抛
      final controller = ModuleManager.instance.get<IThemeService>();
      if (controller == null) {
        return '主题模块未启用';
      }
      switch (action) {
        case 'mode':
          final appMode = switch (mode) {
            'light' => AppThemeMode.light,
            'dark' => AppThemeMode.dark,
            _ => AppThemeMode.system,
          };
          await controller.setThemeMode(appMode);
          return '已切换主题模式: $mode';

        case 'toggle':
          await controller.toggleTheme();
          return '已切换深浅色主题';

        case 'color':
          if (hexColor.isEmpty) return '设置颜色需要 hexColor（如 0xFF1976D2）';
          final color = _parseHexColor(hexColor);
          if (color == null) return '无法解析颜色: $hexColor（请用 0xFFRRGGBB 格式）';
          await controller.setCustomColorTheme(primaryColor: color);
          return '已设置主题色为 $hexColor';

        default:
          return '未知操作: $action（支持 mode/toggle/color）';
      }
    } catch (e) {
      return '主题操作失败: $e';
    }
  }

  /// 解析十六进制颜色
  Color? _parseHexColor(String hex) {
    try {
      var h = hex.replaceAll('0x', '').replaceAll('#', '');
      if (h.length == 6) h = 'FF$h';
      if (h.length != 8) return null;
      return Color(int.parse(h, radix: 16));
    } catch (_) {
      return null;
    }
  }

  /// F-Droid 仓库管理
  Future<String> _fdroidRepo(String action, String keyword, bool force) async {
    try {
      final manager = FdroidRepoManager.instance;
      switch (action) {
        case 'list':
          final sources = manager.getSources();
          if (sources.isEmpty) return '暂无 F-Droid 仓库';
          final lines =
              sources.map((s) => '• ${s.name} (${s.repoUrl})').toList();
          return 'F-Droid 仓库共 ${sources.length} 个：\n${lines.join('\n')}';

        case 'load':
          appLog.info('AgentService: fdroidRepo load 开始, force=$force');
          await manager.loadRepository(forceRefresh: force);
          final stats = await manager.getStatistics();
          appLog.info('AgentService: fdroidRepo load 完成');
          return 'F-Droid 仓库加载完成。${_fdroidStatsLines(stats)}';

        case 'search':
          if (keyword.isEmpty) return '搜索需要 keyword';
          final apps = await manager.searchApps(keyword, limit: 20);
          if (apps.isEmpty) return '未找到与"$keyword"相关的 F-Droid 应用';
          final lines = apps
              .take(10)
              .map((a) => '• ${a['name'] ?? '未知'} (${a['packageName'] ?? ''})')
              .toList();
          return '找到 ${apps.length} 个应用（显示前 ${lines.length} 个）：\n${lines.join('\n')}';

        case 'stats':
          return 'F-Droid 应用统计（按源）：\n${_fdroidStatsLines(await manager.getStatistics())}';

        default:
          return '未知操作: $action（支持 list/load/search/stats）';
      }
    } catch (e) {
      return 'F-Droid 操作失败: $e';
    }
  }

  /// 按源统计的可读文案（多源下逐源列出 + 合计）
  String _fdroidStatsLines(List<FdroidSourceStat> stats) {
    if (stats.isEmpty) return '暂无已配置的源';
    final lines = stats
        .map((s) =>
            '• ${s.source.name}: ${s.appCount} 个应用${s.enabled ? '' : '（未启用）'}')
        .toList();
    final total = stats.fold<int>(0, (sum, s) => sum + s.appCount);
    return '${lines.join('\n')}\n合计: $total 个应用';
  }

  /// WebDAV 云备份
  Future<String> _webdavSync(String action) async {
    final service = ModuleManager.instance.get<IWebDavService>();
    if (service == null) {
      // webdav 模块下线 → 降级返回，不抛
      return 'WebDAV 模块未启用，无法执行云备份操作';
    }

    try {
      final hasConfig = await WebDavConfigManager.instance.hasConfig();
      if (!hasConfig) {
        return '尚未配置 WebDAV，请先在"备份管理"中配置网盘。';
      }
      final config = await WebDavConfigManager.instance.loadConfig();

      switch (action) {
        case 'list':
          _updateToolStep('正在读取 WebDAV 网盘备份列表…');
          final client = WebDavClient(config!);
          final files = await client.listFiles(
            config.backupPath,
            pattern: 'gstore_backup_*.tar.gz',
          );
          if (files.isEmpty) {
            return 'WebDAV 网盘中暂无备份（路径: ${config.backupPath}）';
          }
          files.sort((a, b) => b.modified.compareTo(a.modified));
          final lines = files
              .take(20)
              .map((f) =>
                  '• ${f.name}  (${f.formattedSize}, ${f.modified.toLocal().toString().substring(0, 16)})')
              .toList();
          _updateToolStep('读取完成：${files.length} 个备份');
          return 'WebDAV 网盘共有 ${files.length} 个备份（显示前 ${lines.length} 个）：\n${lines.join('\n')}';

        case 'upload':
          _updateToolStep('正在上传备份到 WebDAV…');
          await service.uploadToWebDav(config: config!, compressed: true);
          _updateToolStep('上传完成');
          return '已备份到 WebDAV 网盘';

        case 'download':
          final remotePath = '${config!.backupPath}/';
          await service.downloadFromWebDav(
            config: config,
            remotePath: remotePath,
          );
          return '已从 WebDAV 网盘恢复';

        case 'status':
          return 'WebDAV 已配置: ${config!.url}';

        default:
          return '未知操作: $action（支持 list/upload/download/status）';
      }
    } catch (e) {
      return 'WebDAV 操作失败: $e';
    }
  }

  /// 管理已安装应用（卸载/清理/停止，需 Shizuku）
  Future<String> _manageInstalledPackage(
      String action, String packageName) async {
    // 安装模块下线 → 注册表取不到服务，降级提示不抛
    final manager = ModuleManager.instance.get<InstallManager>();
    if (manager == null) return '安装模块未启用';
    if (!manager.isShizukuAvailable) {
      if (!manager.isChecked) await manager.checkShizuku();
      if (!manager.isShizukuAvailable) {
        return '需要 Shizuku 授权才能执行此操作。请先在"设置 → 安装与权限"中授权 Shizuku。';
      }
    }

    final actionLabel = switch (action) {
      'uninstall' => '卸载',
      'clearData' => '清理数据',
      'clearCache' => '清理缓存',
      'forceStop' => '强制停止',
      _ => '操作',
    };

    final ok = switch (action) {
      'uninstall' => await manager.managePackage(packageName, 'uninstall'),
      'clearData' => await manager.clearAppData(packageName),
      'clearCache' => await manager.clearAppCache(packageName),
      'forceStop' => await manager.forceStopApp(packageName),
      _ => false,
    };

    return ok
        ? '已$actionLabel $packageName'
        : '$actionLabel失败，请检查 Shizuku 权限或应用是否可操作';
  }
}
