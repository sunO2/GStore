/// 文件工作区工具（fileList / fileRead / fileApprove / fileWrite /
/// fileEdit / fileMkdir / fileDelete / fileMove）。
///
/// 从 `AgentService` 中抽出的**纯逻辑**执行体：
/// * 依赖全部由构造函数注入（工作区服务、文件访问开关、当前工作区、
///   用户确认回调、页面问答写入子目录回调），不依赖任何 UI / GetX；
/// * 返回值与原 `AgentService` 中的实现逐字一致（成功为可读文本，失败为
///   「xx失败：…」文本，**不抛出异常**）；
/// * `fileApprove` 只负责向用户申请审批并返回 `approvalId`，真正的写入由
///   `fileWrite/fileEdit/fileDelete/fileMove` 携带 `approvalId` 执行，
///   审批与执行分离，避免模型一次调用即落盘。
///
/// `writeSubdir` 通过回调读取（而非构造时快照），保证 Profile 切换后
/// 页面问答的写入沙箱范围立即生效。
library;

import 'package:flutter/foundation.dart' show ValueListenable;

import '../agent_workspace_service.dart';

/// 向用户提问并返回其选择结果的回调。
///
/// 约定与 `AgentService._requestUserConfirmation` 一致：
/// * [options] 为 null 时二选一（确认/取消）；
/// * [multiSelect] 为 true 时返回多个选项以「、」连接；
/// * 返回用户所选选项文本，调用方自行做包含判断。
typedef AgentToolConfirm = Future<String> Function(
  String question, {
  List<String>? options,
  bool multiSelect,
});

/// 文件工作区工具执行体。
class AgentFileTools {
  AgentFileTools({
    required AgentWorkspaceService Function() workspaceService,
    required ValueListenable<bool> fileAccessEnabled,
    required ValueListenable<AgentWorkspaceInfo?> currentWorkspace,
    required AgentToolConfirm requestConfirmation,
    required String? Function() writeSubdir,
  })  : _workspaceService = workspaceService,
        _fileAccessEnabled = fileAccessEnabled,
        _currentWorkspace = currentWorkspace,
        _requestConfirmation = requestConfirmation,
        _writeSubdir = writeSubdir;

  /// 本类负责的工具名（与 `AgentToolCatalog` 中的名称一致）。
  static const Set<String> toolNames = {
    'fileList',
    'fileRead',
    'fileApprove',
    'fileWrite',
    'fileEdit',
    'fileMkdir',
    'fileDelete',
    'fileMove',
  };

  final AgentWorkspaceService Function() _workspaceService;
  final ValueListenable<bool> _fileAccessEnabled;
  final ValueListenable<AgentWorkspaceInfo?> _currentWorkspace;
  final AgentToolConfirm _requestConfirmation;
  final String? Function() _writeSubdir;

  static const String _disabledMessage = '文件访问未启用，请先在 AI 助手设置中开启';

  AgentWorkspaceService get _workspace => _workspaceService();

  /// 是否由本类处理该工具名。
  bool handles(String name) => toolNames.contains(name);

  /// 执行一个文件工具，返回给模型的可读文本（不抛出异常）。
  Future<String> execute(String name, Map<String, dynamic> params) {
    switch (name) {
      case 'fileList':
        return _fileList(params['dir']?.toString() ?? '');
      case 'fileRead':
        return _fileRead(params['path']?.toString() ?? '');
      case 'fileApprove':
        return _fileApprove(params);
      case 'fileWrite':
        return _fileWrite(params);
      case 'fileEdit':
        return _fileEdit(params);
      case 'fileMkdir':
        return _fileMkdir(params['path']?.toString() ?? '');
      case 'fileDelete':
        return _fileDelete(params);
      case 'fileMove':
        return _fileMove(params);
      default:
        return Future.value('未知文件工具：$name');
    }
  }

  Future<String> _fileList(String dir) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    try {
      final workspace = _workspace;
      final entries = await workspace.list(dir: dir);
      final stats = await workspace.stats();
      final wsName = _currentWorkspace.value?.name ?? workspace.workspaceId;
      final header =
          '工作区 $wsName · ${dir.trim().isEmpty ? '/' : dir} · ${entries.length} 项 · '
          '${_formatBytes(stats.bytes)} / ${_formatBytes(stats.maxBytes)}';
      if (entries.isEmpty) return '$header\n（空目录）';
      final lines = <String>[header];
      for (final entry in entries) {
        final prefix = entry.isDirectory ? '[D]' : '[F]';
        final size = entry.isDirectory ? '' : '  ${_formatBytes(entry.bytes)}';
        lines.add('$prefix ${entry.path}$size');
      }
      return lines.join('\n');
    } catch (error) {
      return '列出文件失败：$error';
    }
  }

  Future<String> _fileRead(String path) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    if (path.trim().isEmpty) return 'fileRead 需要 path';
    try {
      final result = await _workspace.read(path);
      if (result.binary || result.text == null) {
        return '${result.path} 是二进制文件（${_formatBytes(result.bytes)}），'
            '暂不返回内容';
      }
      final text = result.text!;
      const maxChars = 32000;
      final clipped = text.length > maxChars
          ? '${text.substring(0, maxChars)}\n…（已截断，原文件 ${_formatBytes(result.bytes)}）'
          : text;
      final truncated = result.truncated
          ? '\n（文件较大，已读取前 ${_formatBytes(AgentWorkspaceService.maxReadBytes)}）'
          : '';
      return '${result.path}（${_formatBytes(result.bytes)}）\n\n$clipped$truncated';
    } catch (error) {
      return '读取文件失败：$error';
    }
  }

  /// 页面问答只允许写 `scripts/`；普通助手不受限。
  bool _inWriteScope(String path, {String? target, String? scope}) {
    final subdir = scope ?? _writeSubdir()?.trim() ?? '';
    if (subdir.isEmpty) return true;
    bool inside(String raw) {
      final value = raw.trim().replaceAll('\\', '/');
      final prefix = subdir.endsWith('/') ? subdir : '$subdir/';
      return value == subdir || value.startsWith(prefix);
    }

    return inside(path) && (target == null || inside(target));
  }

  String? _writeScopeError(String path, {String? target}) {
    final scope = _writeSubdir()?.trim() ?? '';
    if (_inWriteScope(path, target: target, scope: scope)) return null;
    return '页面问答只允许写入「$scope/」目录';
  }

  Future<String> _fileApprove(Map<String, dynamic> params) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    final action = params['action']?.toString() ?? '';
    final path = params['path']?.toString() ?? '';
    final content = params['content']?.toString() ?? '';
    final target = params['target']?.toString() ?? '';
    final oldText = params['oldText']?.toString() ?? '';
    final newText = params['newText']?.toString() ?? '';
    final replaceAll = params['replaceAll'] == true ||
        params['replaceAll']?.toString() == 'true';
    if (!const {'write', 'create', 'edit', 'delete', 'move'}.contains(action)) {
      return 'fileApprove 支持 action=write/create/edit/delete/move';
    }
    if (path.trim().isEmpty) return 'fileApprove 需要 path';
    final scopeError = _writeScopeError(
      path,
      target: action == 'move' ? target : null,
    );
    if (scopeError != null) return scopeError;

    try {
      final workspace = _workspace;
      final detail = StringBuffer();
      var bytes = 0;
      switch (action) {
        case 'write':
        case 'create':
          bytes = await workspace.validateWrite(
            action: action,
            path: path,
            content: content,
          );
          detail.write('路径：$path\n');
          detail.write('大小：${_formatBytes(bytes)}\n\n');
          detail.write('内容预览：\n${_fileContentPreview(content)}');
        case 'delete':
          final result = await workspace.validateDelete(path);
          bytes = result.bytes;
          detail.write('路径：$path\n');
          detail.write('大小：${_formatBytes(bytes)}\n');
          detail.write('操作：删除');
        case 'move':
          if (target.trim().isEmpty) {
            return 'fileApprove(action=move) 需要 target';
          }
          final result = await workspace.validateMove(path, target);
          bytes = result.bytes;
          detail.write('源：$path\n');
          detail.write('目标：$target\n');
          detail.write('大小：${_formatBytes(bytes)}\n');
          detail.write('操作：移动/重命名');
        case 'edit':
          if (oldText.isEmpty) {
            return 'fileApprove(action=edit) 需要 oldText';
          }
          final result = await workspace.validateEdit(
            path: path,
            oldText: oldText,
            newText: newText,
            replaceAll: replaceAll,
          );
          bytes = result.newBytes;
          detail.write('路径：$path\n');
          detail.write('匹配：${result.matches} 处'
              '${replaceAll ? '（全部替换）' : ''}\n');
          detail.write('大小：${_formatBytes(result.oldBytes)} → '
              '${_formatBytes(result.newBytes)}\n\n');
          detail.write('修改前：\n${_fileContentPreview(oldText)}\n\n');
          detail.write('修改后：\n${_fileContentPreview(newText)}');
      }

      final choice = await _requestConfirmation(
        'AI 请求${_fileActionLabel(action)}\n$detail\n\n是否允许？',
        options: const ['允许', '取消'],
      );
      if (!choice.contains('允许')) {
        return '用户已取消文件操作';
      }
      final approval = await workspace.createApproval(
        action: action,
        path: path,
        content: content,
        target: target.isEmpty ? null : target,
        oldText: oldText,
        newText: newText,
        replaceAll: replaceAll,
      );
      final call = switch (action) {
        'write' || 'create' => 'fileWrite(approvalId="${approval.id}", '
            'path="$path", content=...)',
        'edit' => 'fileEdit(approvalId="${approval.id}", path="$path", '
            'oldText=..., newText=..., replaceAll=$replaceAll)',
        'delete' => 'fileDelete(approvalId="${approval.id}", path="$path")',
        _ => 'fileMove(approvalId="${approval.id}", path="$path", '
            'target="$target")',
      };
      return '已通过用户审批。approvalId=${approval.id}\n'
          '请立即调用 $call，参数必须与本次审批完全一致。';
    } catch (error) {
      return '无法申请文件操作：$error';
    }
  }

  String _fileActionLabel(String action) => switch (action) {
        'create' => '创建文件',
        'edit' => '修改文件',
        'delete' => '删除文件',
        'move' => '移动/重命名文件',
        _ => '写入文件',
      };

  Future<String> _fileWrite(Map<String, dynamic> params) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    final approvalId = params['approvalId']?.toString() ?? '';
    final path = params['path']?.toString() ?? '';
    final content = params['content']?.toString() ?? '';
    if (approvalId.isEmpty) {
      return '缺少 approvalId，请先调用 fileApprove';
    }
    final scopeError = _writeScopeError(path);
    if (scopeError != null) return scopeError;
    try {
      final result = await _workspace.write(
        approvalId: approvalId,
        path: path,
        content: content,
      );
      return '已写入 ${result.path}（${_formatBytes(result.bytes)}）';
    } catch (error) {
      return '写入文件失败：$error';
    }
  }

  Future<String> _fileEdit(Map<String, dynamic> params) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    final approvalId = params['approvalId']?.toString() ?? '';
    final path = params['path']?.toString() ?? '';
    final oldText = params['oldText']?.toString() ?? '';
    final newText = params['newText']?.toString() ?? '';
    final replaceAll = params['replaceAll'] == true ||
        params['replaceAll']?.toString() == 'true';
    if (approvalId.isEmpty) return '缺少 approvalId，请先调用 fileApprove';
    final scopeError = _writeScopeError(path);
    if (scopeError != null) return scopeError;
    try {
      final result = await _workspace.editWithApproval(
        approvalId: approvalId,
        path: path,
        oldText: oldText,
        newText: newText,
        replaceAll: replaceAll,
      );
      return '已修改 ${result.path}（${_formatBytes(result.bytes)}）';
    } catch (error) {
      return '修改文件失败：$error';
    }
  }

  Future<String> _fileMkdir(String path) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    if (path.trim().isEmpty) return 'fileMkdir 需要 path';
    final scopeError = _writeScopeError(path);
    if (scopeError != null) return scopeError;
    try {
      await _workspace.mkdir(path);
      return '已创建目录 $path';
    } catch (error) {
      return '创建目录失败：$error';
    }
  }

  Future<String> _fileDelete(Map<String, dynamic> params) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    final approvalId = params['approvalId']?.toString() ?? '';
    final path = params['path']?.toString() ?? '';
    if (approvalId.isEmpty) return '缺少 approvalId，请先调用 fileApprove';
    final scopeError = _writeScopeError(path);
    if (scopeError != null) return scopeError;
    try {
      await _workspace.deleteWithApproval(
        approvalId: approvalId,
        path: path,
      );
      return '已删除 $path';
    } catch (error) {
      return '删除失败：$error';
    }
  }

  Future<String> _fileMove(Map<String, dynamic> params) async {
    if (!_fileAccessEnabled.value) {
      return _disabledMessage;
    }
    final approvalId = params['approvalId']?.toString() ?? '';
    final path = params['path']?.toString() ?? '';
    final target = params['target']?.toString() ?? '';
    if (approvalId.isEmpty) return '缺少 approvalId，请先调用 fileApprove';
    final scopeError = _writeScopeError(path, target: target);
    if (scopeError != null) return scopeError;
    try {
      await _workspace.moveWithApproval(
        approvalId: approvalId,
        path: path,
        target: target,
      );
      return '已移动 $path → $target';
    } catch (error) {
      return '移动失败：$error';
    }
  }

  String _fileContentPreview(String content) {
    final lines = content.split('\n');
    final head = lines.take(20).join('\n');
    final clipped = head.length > 800 ? '${head.substring(0, 800)}…' : head;
    final lineNote = lines.length > 20 ? '\n…（共 ${lines.length} 行）' : '';
    return clipped.isEmpty ? '（空内容）$lineNote' : '$clipped$lineNote';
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
