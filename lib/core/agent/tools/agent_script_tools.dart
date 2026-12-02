/// 用户脚本工具（scriptList / scriptRead / scriptValidate /
/// scriptInstall / scriptUninstall）。
///
/// 从 `AgentService` 中抽出的**纯逻辑**执行体：
/// * 依赖注入：[BrowserScriptRepository]（脚本仓库）、文件访问开关、
///   工作区服务（供 `path=` 形式读取工作区脚本）、用户确认回调；
/// * 返回值与原实现逐字一致：成功为可读文本，失败为「xx失败：…」文本，
///   **不抛出异常**（`scriptValidate/scriptInstall` 内部把异常收敛为失败文本）；
/// * 安装/卸载**必须**经用户确认，确认文案里列出匹配规则与权限，避免
///   模型静默安装可读写网页的脚本；
/// * `scriptInstall` 走 `repository.installWithResult`，同 `namespace + name`
///   视为更新，保留 id / 启用状态 / GM 存储值。
library;

import 'package:flutter/foundation.dart' show ValueListenable;

import '../../webview/browser_script_repository.dart';
import '../../webview/web_userscript.dart';
import '../agent_workspace_service.dart';
import 'agent_file_tools.dart' show AgentToolConfirm;

/// 用户脚本工具执行体。
class AgentScriptTools {
  AgentScriptTools({
    required BrowserScriptRepository repository,
    required ValueListenable<bool> fileAccessEnabled,
    required AgentWorkspaceService Function() workspaceService,
    required AgentToolConfirm requestConfirmation,
  })  : _repository = repository,
        _fileAccessEnabled = fileAccessEnabled,
        _workspaceService = workspaceService,
        _requestConfirmation = requestConfirmation;

  /// 本类负责的工具名（与 `AgentToolCatalog` 中的名称一致）。
  static const Set<String> toolNames = {
    'scriptList',
    'scriptRead',
    'scriptValidate',
    'scriptInstall',
    'scriptUninstall',
  };

  final BrowserScriptRepository _repository;
  final ValueListenable<bool> _fileAccessEnabled;
  final AgentWorkspaceService Function() _workspaceService;
  final AgentToolConfirm _requestConfirmation;

  /// 是否由本类处理该工具名。
  bool handles(String name) => toolNames.contains(name);

  /// 执行一个脚本工具，返回给模型的可读文本（不抛出异常）。
  Future<String> execute(String name, Map<String, dynamic> params) {
    switch (name) {
      case 'scriptList':
        return _scriptList(params);
      case 'scriptRead':
        return _scriptRead(params);
      case 'scriptValidate':
        return _scriptValidate(params);
      case 'scriptInstall':
        return _scriptInstall(params);
      case 'scriptUninstall':
        return _scriptUninstall(params);
      default:
        return Future.value('未知脚本工具：$name');
    }
  }

  Future<String> _scriptList(Map<String, dynamic> params) async {
    try {
      await _repository.ensureLoaded();
      final url = params['url']?.toString() ?? '';
      final scripts = url.trim().isEmpty
          ? _repository.scripts
          : _repository.scriptsForUrl(url.trim());
      if (scripts.isEmpty) {
        return url.trim().isEmpty ? '还没有安装用户脚本' : '当前地址没有命中用户脚本';
      }
      final buffer = StringBuffer('用户脚本 ${scripts.length} 个：');
      for (final script in scripts) {
        buffer
          ..writeln()
          ..write('- ${script.name} v${script.version} '
              '[${script.enabled ? '启用' : '停用'}] id=${script.id}');
        final rules = [...script.matches, ...script.includes];
        if (rules.isNotEmpty) buffer.write(' match=${rules.join(',')}');
        final grants =
            script.grants.where((grant) => grant != 'none').toList();
        if (grants.isNotEmpty) buffer.write(' grant=${grants.join(',')}');
      }
      return buffer.toString();
    } catch (error) {
      return '读取脚本列表失败：$error';
    }
  }

  Future<String> _scriptRead(Map<String, dynamic> params) async {
    try {
      final id = params['id']?.toString() ?? '';
      final path = params['path']?.toString() ?? '';
      final String code;
      final String label;
      if (id.trim().isNotEmpty) {
        code = await _repository.readCode(id.trim());
        label = '脚本 $id';
        if (code.trim().isEmpty) return '脚本不存在或内容为空：$id';
      } else if (path.trim().isNotEmpty) {
        final source = await _readWorkspaceScript(path.trim());
        code = source;
        label = path;
      } else {
        return 'scriptRead 需要 id 或 path';
      }
      const maxChars = 64000;
      final clipped = code.length > maxChars
          ? '${code.substring(0, maxChars)}\n…（已截断，共 ${code.length} 字符）'
          : code;
      return '$label\n\n$clipped';
    } catch (error) {
      return '读取脚本失败：$error';
    }
  }

  Future<String> _scriptValidate(Map<String, dynamic> params) async {
    try {
      final source = await _resolveScriptSource(params);
      final result = _validateScriptCode(source.code);
      if (result.error != null) return '校验失败：${result.error}';
      final script = result.script!;
      final rules = [...script.matches, ...script.includes];
      final grants = script.grants.where((grant) => grant != 'none').toList();
      return '校验通过：${script.name} v${script.version}\n'
          '匹配：${rules.isEmpty ? '（无）' : rules.join(',')}\n'
          '权限：${grants.isEmpty ? '（无）' : grants.join(',')}\n'
          '大小：${_formatBytes(script.code.length)}';
    } catch (error) {
      return '校验失败：$error';
    }
  }

  Future<String> _scriptInstall(Map<String, dynamic> params) async {
    try {
      final source = await _resolveScriptSource(params);
      final result = _validateScriptCode(
        source.code,
        sourceUrl: params['sourceUrl']?.toString() ?? '',
      );
      if (result.error != null) return '安装失败：${result.error}';
      final script = result.script!;
      final rules = [...script.matches, ...script.includes];
      final grants =
          script.grants.where((grant) => grant != 'none').toList();
      final choice = await _requestConfirmation(
        'AI 请求安装用户脚本\n'
        '名称：${script.name}\n'
        '版本：${script.version}\n'
        '匹配：${rules.join(',')}\n'
        '权限：${grants.isEmpty ? '（无）' : grants.join(',')}\n\n'
        '用户脚本可以读取和修改这些网站的页面内容，只安装你信任的脚本。\n'
        '是否允许安装？',
        options: const ['安装', '取消'],
      );
      if (!choice.contains('安装')) return '用户已取消安装';

      final installed = await _repository.installWithResult(
        script,
        sourcePath: source.path,
      );
      return '已${installed.updated ? '更新' : '安装'}「'
          '${installed.script.name}」v${installed.script.version}'
          '（id=${installed.script.id}）。请刷新页面验证效果。';
    } catch (error) {
      return '安装失败：$error';
    }
  }

  Future<String> _scriptUninstall(Map<String, dynamic> params) async {
    try {
      await _repository.ensureLoaded();
      final id = params['id']?.toString().trim() ?? '';
      if (id.isEmpty) return 'scriptUninstall 需要 id';
      WebUserScript? target;
      for (final script in _repository.scripts) {
        if (script.id == id) {
          target = script;
          break;
        }
      }
      if (target == null) return '脚本不存在：$id';
      final choice = await _requestConfirmation(
        'AI 请求卸载用户脚本\n'
        '名称：${target.name}\n'
        '版本：${target.version}\n\n'
        '是否允许卸载？',
        options: const ['卸载', '取消'],
      );
      if (!choice.contains('卸载')) return '用户已取消卸载';
      await _repository.remove(id);
      return '已卸载「${target.name}」。请刷新页面。';
    } catch (error) {
      return '卸载失败：$error';
    }
  }

  Future<({String code, String? path})> _resolveScriptSource(
    Map<String, dynamic> params,
  ) async {
    final code = params['code']?.toString() ?? '';
    if (code.trim().isNotEmpty) return (code: code, path: null);
    final path = params['path']?.toString().trim() ?? '';
    if (path.isEmpty) {
      throw const FormatException('需要 path 或 code');
    }
    final text = await _readWorkspaceScript(path);
    return (code: text, path: path);
  }

  Future<String> _readWorkspaceScript(String path) async {
    if (!_fileAccessEnabled.value) {
      throw const FormatException('文件访问未启用，请先开启 AI 文件访问');
    }
    final result = await _workspaceService().read(path);
    if (result.binary || result.text == null) {
      throw FormatException('$path 是二进制文件，无法作为用户脚本读取');
    }
    return result.text!;
  }

  ({WebUserScript? script, String? error}) _validateScriptCode(
    String code, {
    String? sourceUrl,
  }) {
    if (code.trim().isEmpty) return (script: null, error: '脚本内容为空');
    if (code.length > kWebUserScriptMaxBytes) {
      return (script: null, error: '脚本超过 8MB 上限');
    }
    final parsed = parseWebUserScript(code, sourceUrl: sourceUrl ?? '');
    final script = parsed.script;
    if (!parsed.ok || script == null) {
      return (script: null, error: parsed.error ?? '不是合法的用户脚本');
    }
    if (!script.hasMatchers) {
      return (script: null, error: '缺少 @match 或 @include');
    }
    for (final pattern in script.matches) {
      final normalized = pattern.trim();
      if (normalized == '*://*/*' || normalized == '*://*') {
        return (
          script: null,
          error: '@match 不能是 $normalized，请收敛到当前站点',
        );
      }
    }
    return (script: script, error: null);
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)}KB';
    }
    return '$bytes B';
  }
}
