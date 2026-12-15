// AgentService 工具分发路由、Genkit 工具定义、工具参数归一化/截断、记忆/协议/快照/APK 工具与执行护栏入口。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 工具分发路由、Genkit 工具定义、工具参数归一化/截断、记忆/协议/快照/APK 工具与执行护栏入口。
extension _AgentServiceToolsPart on AgentService {
  bool _isFileTool(String name) => AgentService._fileToolNames.contains(name);
  /// 分发工具执行到对应实现（模块 execute 的委托目标）
  Future<String> _executeTool(String toolName, Map<String, dynamic> params) {
    // 已拆出的工具执行体（文件/脚本）优先路由，保持 AgentService 只做调度。
    if (_fileTools.handles(toolName)) {
      return _fileTools.execute(toolName, params);
    }
    if (_scriptTools.handles(toolName)) {
      return _scriptTools.execute(toolName, params);
    }
    if (_webTools.handles(toolName)) {
      return _webTools.execute(toolName, params);
    }
    switch (toolName) {
      case AgentService.searchToolName:
        return _searchApps(params['keyword']?.toString() ?? '');
      case AgentService.downloadToolName:
        return _downloadApp(
          params['appId']?.toString() ?? '',
          params['channel']?.toString() ?? '',
          params['url']?.toString() ?? '',
          params['name']?.toString() ?? '',
          params['version']?.toString() ?? '',
          vivoId: params['vivoId']?.toString(),
          installAfterDownload: params['installAfterDownload'] == true ||
              params['installAfterDownload'] == 'true',
        );
      case AgentService.installToolName:
        return _installApp(params['savePath']?.toString() ?? '');
      case AgentService.manageAppToolName:
        return _manageApp(
          params['action']?.toString() ?? '',
          params['appId']?.toString() ?? '',
          params['channel']?.toString() ?? '',
          params['name']?.toString() ?? '',
        );
      case AgentService.channelAppToolName:
        return _manageChannelApp(
          params['action']?.toString() ?? '',
          params['appId']?.toString() ?? '',
          params['channel']?.toString() ?? '',
          params['name']?.toString() ?? '',
        );
      case AgentService.appInfoToolName:
        return _getAppInfo(
          params['appId']?.toString() ?? '',
          params['channel']?.toString() ?? '',
        );
      case AgentService.updateAppsToolName:
        return _checkUpdates(
          params['appId']?.toString() ?? '',
          params['channel']?.toString() ?? '',
        );
      case AgentService.backupToolName:
        return _backup(
          params['action']?.toString() ?? '',
          params['filePath']?.toString() ?? '',
        );
      case AgentService.manageDownloadToolName:
        return _manageDownloads(
          params['action']?.toString() ?? '',
          params['fileName']?.toString() ?? '',
        );
      case AgentService.themeToolName:
        return _controlTheme(
          params['action']?.toString() ?? '',
          params['mode']?.toString() ?? '',
          params['hexColor']?.toString() ?? '',
        );
      case AgentService.fdroidRepoToolName:
        return _fdroidRepo(
          params['action']?.toString() ?? '',
          params['keyword']?.toString() ?? '',
          params['force']?.toString() == 'true',
        );
      case AgentService.webdavSyncToolName:
        return _webdavSync(params['action']?.toString() ?? '');
      case AgentService.configManagerToolName:
        return _configManager(
          params['action']?.toString() ?? '',
          params['key']?.toString() ?? '',
          params['value'],
        );
      case AgentService.showConfigControlToolName:
        return Future.value(
          _showConfigControl(
            params['key']?.toString() ?? '',
            params['type']?.toString() ?? '',
          ),
        );
      case AgentService.showConfigSwitchToolName:
        return Future.value(
          _showConfigControl(
            params['key']?.toString() ?? '',
            'switch',
          ),
        );
      case AgentService.delegateTasksToolName:
        return _subAgentTool.execute(params);
      case AgentService.installedAppsToolName:
        return _installedApps(
          params['action']?.toString() ?? '',
          params['keyword']?.toString() ?? '',
          params['packageName']?.toString() ?? '',
        );
      case AgentService.confirmToolName:
        return _confirmAction(params);
      case AgentService.cacheManageToolName:
        return _cacheManageAction(params);
      case AgentService.runJsChannelToolName:
        return _runJsChannel(
          params['channel']?.toString() ?? '',
          params['method']?.toString() ?? '',
          params['params'],
        );
      case AgentService.renderA2uiToolName:
        return _renderA2ui(params);
      case AgentService.loadProtocolToolName:
        return Future.value(_loadProtocol(params['target']?.toString() ?? ''));
      case AgentService.useSkillToolName:
        return _skillStore.readSkill(params['skillName']?.toString() ?? '');
      case AgentService.rememberToolName:
        return _remember(params['text']?.toString() ?? '');
      case AgentService.forgetToolName:
        return _forget(
          params['id']?.toString() ?? '',
          params['text']?.toString() ?? '',
        );
      case AgentService.appSnapshotToolName:
        return _appSnapshot(params);
      case AgentService.snapshotCompareToolName:
        return _snapshotCompare(params);
      case AgentService.apkBrowserToolName:
        return _apkBrowser(params);
      default:
        // 尝试模块化工具自身的 execute（可扩展执行体）
        for (final tool in _agentTools) {
          if (tool.toolName == toolName) {
            return tool.execute(_toolContext, params);
          }
        }
        return Future.value('未知工具: $toolName');
    }
  }
  /// 把工具参数的 JSON Schema 包装为 genkit 的 SchemanticType。
  ///
  /// 不传 inputSchema 时，OpenAI/Gemini 收到的 properties 为空，
  /// 模型只能从提示词猜参数名；传了之后 function-calling 才带真实参数。
  SchemanticType<Map<String, dynamic>> _toolInputSchema(
    Map<String, Object?> jsonSchema,
  ) {
    return SchemanticType.from<Map<String, dynamic>>(
      jsonSchema: jsonSchema,
      parse: (json) => Map<String, dynamic>.from(json as Map),
    );
  }

  /// 定义 Agent 工具（由协议注册表生成，委托到 ActionController 原生执行）
  ///
  /// 每个工具的 function-calling 描述取自 [AgentToolSpec.brief]（单一来源）；
  /// 元能力工具 loadProtocol 直接读取工具协议注册表，不经过 ActionController。
  void _defineTools() {
    final ai = _ai;
    if (ai == null) return;

    for (final spec in AgentToolCatalog.enabled) {
      ai.defineTool<Map<String, dynamic>, String>(
        name: spec.name,
        description: spec.brief,
        inputSchema: _toolInputSchema(spec.inputJsonSchema),
        fn: (input, _) async {
          if (spec.name == AgentService.loadProtocolToolName) {
            return ToolResult.response(
              _loadProtocol(input['target']?.toString() ?? ''),
            );
          }
          if (spec.name == AgentService.confirmToolName) {
            return ToolResult.response(await _confirmAction(input));
          }
          if (spec.name == AgentService.rememberToolName) {
            return ToolResult.response(
              await _remember(input['text']?.toString() ?? ''),
            );
          }
          if (spec.name == AgentService.forgetToolName) {
            return ToolResult.response(await _forget(
              input['id']?.toString() ?? '',
              input['text']?.toString() ?? '',
            ));
          }
          return ToolResult.response(await _runAction(
            spec.name,
            input,
            detail: _toolDetailFor(spec, input),
          ));
        },
      );
    }

    // 模块化热插拔工具（未在协议注册表中声明的自定义工具）
    for (final tool in _agentTools) {
      if (AgentToolCatalog.byName(tool.toolName) != null) continue;
      ai.defineTool<Map<String, dynamic>, String>(
        name: tool.toolName,
        description: tool.toolDescription,
        inputSchema: _toolInputSchema(toolParamsJsonSchema(tool.toolParams)),
        fn: (input, _) async {
          return ToolResult.response(await _runAction(
            tool.toolName,
            input,
            detail: '工具: ${tool.toolName}',
          ));
        },
      );
    }
  }

  /// 解析 confirmAction 的 options 参数（数组或逗号分隔字符串）
  List<String>? _parseOptions(Object? raw) {
    List<String>? options;
    if (raw is List) {
      options =
          raw.map((o) => o.toString()).where((o) => o.isNotEmpty).toList();
    } else if (raw is String && raw.trim().isNotEmpty) {
      options = raw
          .split(RegExp(r'[,，]'))
          .map((o) => o.trim())
          .where((o) => o.isNotEmpty)
          .toList();
    }
    if (options != null && options.isEmpty) return null;
    return options;
  }

  /// 工具调用的人类可读详情（时间轴/通知展示）
  String _toolDetailFor(AgentToolSpec spec, Map<String, dynamic> input) {
    String val(List<String> keys) {
      for (final k in keys) {
        final v = input[k]?.toString();
        if (v != null && v.isNotEmpty) return v;
      }
      return '';
    }

    switch (spec.name) {
      case AgentService.searchToolName:
        return '搜索"${val(['keyword'])}"';
      case AgentService.downloadToolName:
        final name = val(['name', 'appId']);
        final ver = val(['version']);
        return '下载 $name${ver.isEmpty ? '' : ' ($ver)'}';
      case AgentService.installToolName:
        final p = val(['savePath']);
        return '安装 ${p.split('/').last}';
      case AgentService.appInfoToolName:
        return '查询应用详情: ${val(['appId'])}';
      case AgentService.confirmToolName:
        return val(['question']);
      case AgentService.loadProtocolToolName:
        return '读取协议: ${val(['target'])}';
      case AgentService.renderA2uiToolName:
        final title = val(['title']);
        return title.isEmpty ? '生成界面' : '生成界面：$title';
      case AgentService.webSearchToolName:
        return '联网搜索"${val(['query'])}"';
      case AgentService.webFetchToolName:
        return '抓取 ${val(['url'])}';
      case AgentService.httpRequestToolName:
        final method = val(['method']);
        return '${method.isEmpty ? 'GET' : method} ${val(['url'])}';
      case AgentService.webViewToolName:
        final action = val(['action']);
        final target = val(['url', 'selector', 'script']);
        final detail = target.isEmpty ? action : '$action $target';
        return '网页调试: ${detail.length > 80 ? '${detail.substring(0, 80)}…' : detail}';
      case AgentService.requestDebugToolName:
        return '请求调试库: ${val(['action'])}';
    }
    final action = val(['action']);
    if (action.isNotEmpty) return '${spec.label}: $action';
    final key = val([
      'keyword',
      'appId',
      'name',
      'fileName',
      'packageName',
      'target',
      'method',
    ]);
    return key.isEmpty ? spec.label : '${spec.label}: $key';
  }

  /// 记住一条长期偏好/事实（懒加载存储，runTool 测试无需先 initialize）
  Future<String> _remember(String text) async {
    final normalized = AgentMemoryStore.normalize(text);
    if (normalized.isEmpty) return '记忆内容不能为空';
    final store = _memoryStore ??= await AgentMemoryStore.load();
    try {
      await store.add(normalized);
      return '已记住：$normalized';
    } catch (e) {
      return '记住失败：$e';
    }
  }

  /// 删除长期记忆（id 或文本包含匹配）
  Future<String> _forget(String id, String text) async {
    final key = id.trim().isNotEmpty ? id.trim() : text.trim();
    if (key.isEmpty) return '需要 id 或 text';
    final store = _memoryStore ??= await AgentMemoryStore.load();
    final removed = await store.remove(key);
    return removed > 0 ? '已删除 $removed 条记忆' : '未找到匹配的记忆';
  }

  /// 元能力工具：按需读取工具完整协议。
  ///
  /// 技能不再由此加载；模型应使用 Genkit Skills Middleware 提供的 `use_skill`。
  String _loadProtocol(String target) {
    final key = target.trim();
    if (key.isEmpty) return '需要 target（工具名）';
    if (key == 'all') {
      final buf = StringBuffer('=== 全部工具协议 ===\n');
      for (final s in AgentToolCatalog.enabled) {
        buf.writeln();
        buf.writeln(s.renderProtocol());
      }
      return buf.toString();
    }
    final tool = AgentToolCatalog.protocolFor(key);
    if (tool != null) return tool;
    final names = AgentToolCatalog.enabled.map((s) => s.name).join(', ');
    return '未找到工具协议 "$key"。可用工具: $names；技能请使用 use_skill。';
  }

  /// 解析整型参数（模型可能传字符串）
  int? _asInt(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    final s = value.toString().trim();
    return s.isEmpty ? null : int.tryParse(s);
  }

  /// 应用快照工具：创建 / 列表 / 详情 / 删除
  ///
  /// 采集与文本化都在 [AppSnapshotService]，此处只做参数校验与分发。
  Future<String> _appSnapshot(Map<String, dynamic> params) async {
    final service = AppSnapshotService.instance;
    final action = params['action']?.toString() ?? 'list';
    final packageName = params['packageName']?.toString() ?? '';

    switch (action) {
      case 'create':
        if (packageName.isEmpty) return '创建快照需要 packageName';
        _updateToolStep('正在采集 $packageName 的快照…');
        final result = await service.create(
          packageName: packageName,
          note: params['note']?.toString() ?? '',
        );
        if (!result.success) return result.message;
        _updateToolStep('快照采集完成');
        return result.message;
      case 'list':
        // 未指定应用时退化为"列出已有快照的应用"，避免模型无参调用时报错
        if (packageName.isEmpty) {
          return service.renderAppList(await service.listApps());
        }
        return service.renderRecordList(
          packageName,
          await service.listByApp(packageName),
        );
      case 'apps':
        return service.renderAppList(await service.listApps());
      case 'detail':
        final id = _asInt(params['id']);
        if (id == null) return 'detail 需要 id';
        final record = await service.getById(id);
        if (record == null) return '未找到快照 id=$id';
        return service.renderDetail(record);
      case 'delete':
        final id = _asInt(params['id']);
        if (id == null) return 'delete 需要 id';
        final ok = await service.delete(id);
        return ok ? '已删除快照 id=$id' : '删除失败（未找到快照 id=$id）';
      default:
        return '未知操作: $action（支持 create/list/apps/detail/delete）';
    }
  }

  /// 快照对比工具：省略 id 时对比最近两份
  Future<String> _snapshotCompare(Map<String, dynamic> params) async {
    final packageName = params['packageName']?.toString() ?? '';
    if (packageName.isEmpty) return '对比快照需要 packageName';
    final service = AppSnapshotService.instance;
    _updateToolStep('正在对比 $packageName 的快照…');
    final diff = await service.compare(
      packageName: packageName,
      oldId: _asInt(params['oldId']),
      newId: _asInt(params['newId']),
    );
    if (diff == null) {
      return '对比失败：$packageName 的快照不足两份，或指定的 id 不存在。'
          '先用 appSnapshot(action=list, packageName=$packageName) 查看现有快照，'
          '必要时用 appSnapshot(action=create) 采集当前版本。';
    }
    _updateToolStep('对比完成');
    return service.renderDiff(diff);
  }

  /// APK 内容浏览工具：列目录 / 读取文本内容
  ///
  /// 解压与嵌套容器解析在 Rust（唯一出口），此处只做参数校验与文本化。
  Future<String> _apkBrowser(Map<String, dynamic> params) async {
    final action = params['action']?.toString() ?? 'browse';
    final packageName = params['packageName']?.toString() ?? '';
    if (packageName.isEmpty) return '浏览 APK 需要 packageName';

    final apkPath = await ApkSourceService.instance.getSourceDir(packageName);
    if (apkPath == null || apkPath.isEmpty) {
      return '未找到 $packageName 的安装包（应用可能未安装）';
    }
    final chain = params['chain']?.toString() ?? '';
    final service = ApkBrowserService.instance;

    switch (action) {
      case 'browse':
        final dir = params['dir']?.toString() ?? '';
        _updateToolStep('正在列出 APK 目录…');
        final listing = await service.list(
          apkPath,
          containerChain: chain,
          dir: dir,
        );
        if (listing == null) return '分析模块未就绪，无法浏览 APK 内容';
        return _renderBrowse(listing);
      case 'read':
        final entry = params['path']?.toString() ?? '';
        if (entry.isEmpty) return 'read 需要 path';
        _updateToolStep('正在读取 $entry…');
        final text = await service.readEntryText(
          apkPath,
          entryPath: entry,
          containerChain: chain,
        );
        return text ?? '读取失败：条目不存在或分析模块未就绪（path=$entry）';
      default:
        return '未知操作: $action（支持 browse/read）';
    }
  }

  /// 目录列举 → 给模型阅读的文本（条目数有上限，避免超长上下文）
  String _renderBrowse(mt.ApkBrowseListing listing) {
    final buf = StringBuffer()
      ..writeln('容器：${listing.container.isEmpty ? 'APK 根' : listing.container}')
      ..writeln('目录：${listing.dir.isEmpty ? '（根）' : listing.dir}')
      ..writeln('条目总数：${listing.totalFiles}　'
          '当前容器大小：${byteSize(listing.containerSize)}');
    if (listing.canGoUp) {
      buf.writeln(
          '可返回：${listing.parentDir.isEmpty ? '上一容器' : listing.parentDir}');
    }
    buf.writeln('── 条目 ──');
    final entries = listing.entries.take(200).toList();
    for (final e in entries) {
      final mark = e.isDir ? '[D]' : (e.browsable ? '[Z]' : '[F]');
      final extra = e.isDir
          ? '目录'
          : '${apkEntryKindLabel(e.kind)} · ${byteSize(e.size)}'
              '${e.stored ? ' · STORED' : ''}'
              '${e.browsable ? ' · 可进入(chain=${e.path})' : ''}';
      buf.writeln('$mark ${e.name}  ($extra)');
    }
    if (listing.entries.length > entries.length) {
      buf.writeln('… 其余 ${listing.entries.length - entries.length} 条已省略');
    }
    if (listing.truncated) buf.writeln('（条目过多被截断，请用 dir 收窄目录）');
    return buf.toString().trimRight();
  }

  /// 工具名 → 中文标签（通知文案 / 时间轴）
  String _toolLabelForName(String name) =>
      AgentToolCatalog.byName(name)?.label ?? name;
  /// 执行工具（委托 ActionController 原生执行）
  /// 返回执行结果字符串供模型使用
  Future<String> _runAction(
    String name,
    Map<String, dynamic> params, {
    String? detail,
  }) async {
    // 已请求停止 → 拒绝新的工具调用
    if (_cancelRequested) {
      return '已停止，工具调用被取消';
    }
    // S1 安全护栏：敏感工具（卸载/清数据/恢复备份/MCP/alwaysSensitive 等）
    // 必须持有用户确认后签发的精确一次性审批凭据（绑定 toolName + 规范化
    // 参数哈希 + sessionId + turnId），校验后立即消费。没有精确凭据时：
    // 确认界面可见则由系统展示真实工具/参数直接向用户确认；不可见则拒绝。
    // 不存在任何仅凭回合/前台可见放行的宽泛路径。
    if (_isSensitiveTool(name, params)) {
      final rejection = await _authorizeSensitiveToolAction(name, params);
      if (rejection != null) {
        return rejection;
      }
    }
    // 工具调用前，把已输出的流式文本定稿为独立 agent 消息
    // （实现"回复→工具→回复→工具"的分步展示）
    _commitActiveStreamText();
    final stopwatch = Stopwatch()..start();
    // 参数归一化（bool 参数接受 "true"/"false" 字符串，满足 ActionController 类型校验）
    final spec = AgentToolCatalog.byName(name);
    final execParams = _normalizeParams(params, spec);
    // 创建工具消息（加入消息流，持久显示）；记录工具名与参数以便详情回看
    final msg = _addToolMessage(
      _toolTypeForName(name),
      detail ?? name,
      toolName: name,
      toolArgs: execParams,
    );
    // 记录当前工具消息：长任务（下载等）经 handler 回调实时更新进度卡
    _currentToolMsg = msg;
    _logAi('◆ 工具调用', data: {'tool': name, 'args': execParams});
    // 异步长任务：注册会话级任务记录（绑定归属会话，防切换串扰）
    AgentAsyncTask? asyncTask;
    if (_isAsyncTool(name)) {
      asyncTask = _registerAsyncTask(
        toolName: name,
        detail: detail ?? name,
      );
      _currentAsyncTask = asyncTask;
    }
    try {
      // 确保 action 已注册（AiActionProvider 可能尚未 build）
      if (!_actionController.actions.containsKey(name)) {
        for (final action in buildActions()) {
          if (action.name == name) {
            _actionController.registerAction(action);
            break;
          }
        }
      }
      final result = await _actionController.executeAction(name, execParams);
      // 用户已停止 → 标记工具为取消（不当作错误）
      if (_cancelRequested) {
        _updateToolMessage(msg,
            status: AgentToolStatus.error,
            detail: '已取消',
            durationMs: stopwatch.elapsedMilliseconds);
        return '已取消（用户停止）';
      }
      // 更新工具消息状态 + 持久化
      final data = result.data;
      final text = result.success
          ? (data is Map && data['result'] != null
              ? data['result'].toString()
              : '执行成功')
          : (result.error ?? '执行失败');
      _logAi('◆ 工具结果', data: {
        'tool': name,
        'ok': result.success,
        'result': _briefLog(text, max: 800),
      });
      // 异步长任务工具（下载）：保持 running（进度条跟随），由 onFinished 终态定稿。
      // 其余工具立即定稿 done/error。
      if (_isAsyncTool(name)) {
        _updateToolMessage(msg, status: AgentToolStatus.running, detail: text);
      } else {
        _updateToolMessage(
          msg,
          status: result.success ? AgentToolStatus.done : AgentToolStatus.error,
          detail: text,
          durationMs: stopwatch.elapsedMilliseconds,
        );
        // 工具终态通知（B2：退出页面后仍可见结果）
        _publishToolDoneNotification(
          success: result.success,
          toolLabel: _toolLabelForName(name),
          message: text,
        );
      }
      if (!result.success && _lastTurnTrace?.turnId == _currentTurnId) {
        _lastTurnTrace!.toolErrors++;
      }
      // UI 保留完整结果；回灌模型的结果做长度保护，避免一次搜索/列表
      // 把上下文窗口撑爆（模型需要更多时可缩小查询范围再查）。
      return _truncateToolResult(text, spec: spec);
    } catch (e) {
      if (_lastTurnTrace?.turnId == _currentTurnId) {
        _lastTurnTrace!.toolErrors++;
      }
      _updateToolMessage(msg,
          status: AgentToolStatus.error,
          detail: '执行失败: $e',
          durationMs: stopwatch.elapsedMilliseconds);
      _publishToolDoneNotification(
        success: false,
        toolLabel: _toolLabelForName(name),
        message: '执行失败: $e',
      );
      return '执行失败: $e';
    } finally {
      _currentToolMsg = null;
      _currentAsyncTask = null;
    }
  }
  /// 工具结果过长时截断并提示模型缩小范围（UI 展示不受影响）。
  ///
  /// [spec] 可声明专属上限：[AgentToolSpec.maxResultChars] <= 0 表示不截断
  /// （如已安装应用全量列表）。
  String _truncateToolResult(String text, {AgentToolSpec? spec}) {
    final maxChars = spec?.maxResultChars ?? AgentService._maxToolResultChars;
    if (maxChars <= 0 || text.length <= maxChars) return text;
    return '${text.substring(0, maxChars)}\n'
        '…（结果过长已截断：共 ${text.length} 字符，仅回传前 '
        '$maxChars 字符；如需更多请缩小查询范围/分页查询）';
  }
  /// 参数归一化：bool 类型参数接受 "true"/"false" 字符串
  ///
  /// 模型经常把布尔参数以字符串返回，而 ActionController 会按声明的
  /// [ActionParameterType] 校验，故在此统一转换为真实 bool。
  Map<String, dynamic> _normalizeParams(
    Map<String, dynamic> params,
    AgentToolSpec? spec,
  ) {
    if (spec == null || spec.params.isEmpty) return params;
    Map<String, dynamic>? out;
    void put(String name, Object? value) {
      out ??= Map<String, dynamic>.of(params);
      out![name] = value;
    }

    for (final p in spec.params) {
      final v = params[p.name];
      if (v == null) continue;
      final type = p.type.toLowerCase();
      switch (type) {
        case 'bool':
        case 'boolean':
          if (v is! String) break;
          final lower = v.trim().toLowerCase();
          if (lower == 'true') {
            put(p.name, true);
          } else if (lower == 'false') {
            put(p.name, false);
          }
        case 'int':
        case 'integer':
          if (v is String) {
            final parsed = num.tryParse(v.trim());
            if (parsed != null) {
              put(
                p.name,
                parsed is double && parsed == parsed.truncateToDouble()
                    ? parsed.toInt()
                    : parsed,
              );
            }
          } else if (v is double && v == v.truncateToDouble()) {
            put(p.name, v.toInt());
          }
        case 'number':
        case 'double':
          if (v is String) {
            final parsed = num.tryParse(v.trim());
            if (parsed != null) put(p.name, parsed);
          }
        case 'json':
        case 'object':
          if (v is String) {
            final text = v.trim();
            if (text.startsWith('{') && text.endsWith('}')) {
              try {
                final decoded = jsonDecode(text);
                if (decoded is Map) put(p.name, decoded);
              } catch (_) {
                // 保留原始字符串，交给工具自身报可读错误。
              }
            }
          }
        case 'array':
          if (v is String) {
            final text = v.trim();
            if (text.startsWith('[') && text.endsWith(']')) {
              try {
                final decoded = jsonDecode(text);
                if (decoded is List) put(p.name, decoded);
              } catch (_) {
                // 保留原始字符串。
              }
            }
          }
        default:
          break;
      }
    }
    return out ?? params;
  }
  /// 是否为异步长任务工具（工具调用后后台继续，消息卡保持 running 直到终态）
  bool _isAsyncTool(String name) =>
      AgentToolCatalog.byName(name)?.async ?? (name == AgentService.downloadToolName);
  /// 本轮可下发的工具：未开启文件访问时剔除文件工具。
  List<AgentToolSpec> _selectableToolSpecs() {
    final allowlist = _toolAllowlist;
    final all = allowlist == null
        ? AgentToolCatalog.enabled
        : AgentToolCatalog.enabled
            .where((spec) => allowlist.contains(spec.name))
            .toList(growable: false);
    if (fileAccessEnabled.value) return all;
    return all.where((spec) => !_isFileTool(spec.name)).toList(growable: false);
  }
}
