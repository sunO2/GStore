// AgentService 工具类型映射与 AiAction 构建（MCP/标准/下载/热插拔模块工具）。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 工具类型映射与 AiAction 构建（MCP/标准/下载/热插拔模块工具）。
extension _AgentServiceActionsPart on AgentService {
  /// 工具名 → AgentToolType（用于工具消息图标/标签）
  AgentToolType _toolTypeForName(String name) {
    switch (name) {
      case AgentService.searchToolName:
        return AgentToolType.search;
      case AgentService.downloadToolName:
        return AgentToolType.download;
      case AgentService.installToolName:
        return AgentToolType.install;
      case AgentService.manageAppToolName:
        return AgentToolType.manageApp;
      case AgentService.channelAppToolName:
        return AgentToolType.manageApp;
      case AgentService.appInfoToolName:
        return AgentToolType.appInfo;
      case AgentService.updateAppsToolName:
        return AgentToolType.update;
      case AgentService.backupToolName:
        return AgentToolType.backup;
      case AgentService.manageDownloadToolName:
        return AgentToolType.manageDownload;
      case AgentService.themeToolName:
        return AgentToolType.theme;
      case AgentService.fdroidRepoToolName:
        return AgentToolType.fdroid;
      case AgentService.webdavSyncToolName:
        return AgentToolType.webdav;
      case AgentService.installedAppsToolName:
        return AgentToolType.installed;
      case AgentService.configManagerToolName:
        return AgentToolType.config;
      case AgentService.showConfigControlToolName:
      case AgentService.showConfigSwitchToolName:
        return AgentToolType.config;
      case AgentService.runJsChannelToolName:
        return AgentToolType.config;
      case AgentService.fileListToolName:
      case AgentService.fileReadToolName:
      case AgentService.fileApproveToolName:
      case AgentService.fileWriteToolName:
      case AgentService.fileEditToolName:
      case AgentService.fileMkdirToolName:
      case AgentService.fileDeleteToolName:
      case AgentService.fileMoveToolName:
        return AgentToolType.files;
      case AgentService.scriptListToolName:
      case AgentService.scriptReadToolName:
      case AgentService.scriptValidateToolName:
      case AgentService.scriptInstallToolName:
      case AgentService.scriptUninstallToolName:
        return AgentToolType.script;
      case AgentService.delegateTasksToolName:
        return AgentToolType.subagent;
      case AgentService.appSnapshotToolName:
      case AgentService.snapshotCompareToolName:
      case AgentService.apkBrowserToolName:
        return AgentToolType.snapshot;
      case AgentService.webSearchToolName:
      case AgentService.webFetchToolName:
        return AgentToolType.web;
      case AgentService.webViewToolName:
        return AgentToolType.webView;
      case AgentService.httpRequestToolName:
        return AgentToolType.httpRequest;
      case AgentService.requestDebugToolName:
        return AgentToolType.requestDebug;
      case AgentService.renderA2uiToolName:
        return AgentToolType.a2ui;
      default:
        return name.startsWith('mcp__')
            ? AgentToolType.mcp
            : AgentToolType.manageApp;
    }
  }
  /// MCP 工具 AiAction：参数不经过 ActionController 校验（MCP schema 可能很复杂），
  /// 直接把模型参数交给 MCP tools/call。
  AiAction _buildMcpAction(AgentToolSpec spec) {
    return AiAction(
      name: spec.name,
      description: spec.brief,
      parameters: const <ActionParameter>[],
      handler: (params) async {
        final result = await _callMcpTool(spec, params);
        return _successAction(result);
      },
    );
  }

  /// 标准工具 AiAction：handler 委托 [_executeTool] 分发到内部实现
  AiAction _buildStandardAction(AgentToolSpec spec) {
    return AiAction(
      name: spec.name,
      description: spec.brief,
      parameters: [for (final p in spec.params) _actionParameter(p)],
      handler: (params) async {
        final result = await _executeTool(spec.name, params);
        return _successAction(result);
      },
    );
  }

  /// 参数类型映射（协议注册表 type → AiAction 参数类型）
  ///
  /// The function-calling schema is generated from [AgentToolParam.type], so
  /// the ActionController's [ActionParameter] types must match it: an integer
  /// schema that is registered here as a string would reject every numeric
  /// model argument ("limit must be a string"). Keep the switch total.
  ActionParameter _actionParameter(AgentToolParam p) {
    switch (p.type) {
      case 'bool':
      case 'boolean':
        return ActionParameter.boolean(
          name: p.name,
          description: p.description,
          required: p.required,
        );
      case 'int':
      case 'integer':
      case 'number':
      case 'double':
        return ActionParameter.number(
          name: p.name,
          description: p.description,
          required: p.required,
        );
      case 'json':
      case 'object':
        return ActionParameter.object(
          name: p.name,
          description: p.description,
          required: p.required,
        );
      case 'array':
        return ActionParameter.array(
          name: p.name,
          description: p.description,
          required: p.required,
        );
      default:
        return ActionParameter.string(
          name: p.name,
          description: p.description,
          required: p.required,
        );
    }
  }

  /// 下载工具 AiAction（专用：同步段捕获消息卡/任务引用以驱动进度与续接）
  AiAction _buildDownloadAction(AgentToolSpec spec) {
    return AiAction(
      name: spec.name,
      description: spec.brief,
      parameters: [for (final p in spec.params) _actionParameter(p)],
      handler: (params) async {
        final appId = params['appId']?.toString() ?? '';
        final channel = params['channel']?.toString() ?? '';
        final url = params['url']?.toString() ?? '';
        final name = params['name']?.toString() ?? '';
        final version = params['version']?.toString() ?? 'unknown';
        final vivoId = params['vivoId']?.toString();
        final installAfterDownload = params['installAfterDownload'] == true ||
            params['installAfterDownload'] == 'true';
        final asyncTask = _currentAsyncTask; // 同步段捕获（onFinished 异步触发时该字段已清空）
        final toolMsg = _currentToolMsg; // 同步段捕获（进度回调触发时该字段已被 finally 清空）
        final result = await _downloadApp(
          appId,
          channel,
          url,
          name,
          version,
          vivoId: vivoId,
          installAfterDownload: installAfterDownload,
          onStatus: (status) {
            _currentDownloadStatus = status;
            if (toolMsg != null) {
              _updateToolMessage(toolMsg, downloadStatus: status);
            }
          },
          onFinished: (success, message) {
            _currentDownloadStatus = null;
            if (asyncTask != null) {
              _finalizeAsyncTask(
                task: asyncTask,
                success: success,
                message: message,
              );
            }
          },
        );
        return _successAction(result);
      },
    );
  }

  /// 构建模块化工具（协议注册表未声明）的 AiAction 列表
  List<AiAction> _extraActions() {
    final result = <AiAction>[];
    for (final tool in _agentTools) {
      if (AgentToolCatalog.byName(tool.toolName) != null) continue;
      result.add(AiAction(
        name: tool.toolName,
        description: tool.toolDescription,
        parameters: [
          for (final p in tool.toolParams) _actionParameter(p),
        ],
        handler: (params) async {
          final result = await tool.execute(_toolContext, params);
          return _successAction(result);
        },
      ));
    }
    return result;
  }

  /// 工具执行成功结果包装
  ActionResult _successAction(String result) {
    return ActionResult.createSuccess({'result': result});
  }
}
