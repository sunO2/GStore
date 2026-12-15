import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/webview/web_download_location.dart';

/// 浏览器下载完成后把文件复制到用户选的 SAF 目录。
///
/// 下载本体仍然落到应用私有目录（下载中心、安装、FileProvider 都依赖它），
/// 这里只做一次流式拷贝，两个位置都保留。
class WebDownloadSaver {
  WebDownloadSaver._();

  static final WebDownloadSaver instance = WebDownloadSaver._();

  /// 监听任务直到完成，再复制。返回复制后的文件名（失败返回 null）。
  Future<String?> saveWhenCompleted(
    DownloadTask task,
    WebDownloadLocation location,
  ) async {
    if (!location.isSaf) return null;
    try {
      final service = ModuleManager.instance.get<IDownloadService>();
      final id = task.id;
      if (service == null || id == null) return null;

      var latest = task;
      if (!latest.isCompleted) {
        await for (final update in service.watch(id)) {
          if (update.status == DownloadStatusEnum.completed) {
            latest = update;
            break;
          }
          if (update.status == DownloadStatusEnum.failed ||
              update.status == DownloadStatusEnum.cancelled) {
            return null;
          }
        }
      }
      return await _copy(latest, location);
    } catch (error) {
      debugPrint('WebDownloadSaver: 保存失败 - $error');
      return null;
    }
  }

  Future<String?> _copy(
    DownloadTask task,
    WebDownloadLocation location,
  ) async {
    final source = task.filePath;
    if (source.isEmpty || !await File(source).exists()) {
      AppDialogs.showError('下载完成但文件已不存在，无法保存到文件夹');
      return null;
    }
    return saveFileTo(
      location,
      sourcePath: source,
      fileName: task.fileName.isEmpty ? 'download' : task.fileName,
    );
  }

  /// 把任意本地文件复制到已授权的 SAF 目录（「保存网页」等复用）。
  Future<String?> saveFileTo(
    WebDownloadLocation location, {
    required String sourcePath,
    required String fileName,
  }) async {
    if (!location.isSaf) return null;
    if (!await File(sourcePath).exists()) {
      AppDialogs.showError('文件不存在，无法保存到文件夹');
      return null;
    }
    try {
      final name = await _uniqueName(location.treeUri, fileName);
      await SafWorkspaceFs.copyFileIntoTree(
        treeUri: location.treeUri,
        path: name,
        sourcePath: sourcePath,
        mime: '',
      );
      AppDialogs.showSuccess('已保存到「${location.displayLabel}」：$name');
      return name;
    } catch (error) {
      AppDialogs.showError('保存到文件夹失败：$error');
      return null;
    }
  }

  /// 目标重名时追加 ` (1)`、` (2)`…，避免静默覆盖用户已有文件。
  Future<String> _uniqueName(String treeUri, String name) async {
    final workspace = SafWorkspaceFs(treeUri);
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final extension = dot > 0 ? name.substring(dot) : '';
    var candidate = name;
    for (var index = 1; index <= 99; index++) {
      try {
        final resolved = await workspace.resolve(candidate);
        if (!resolved.exists) return candidate;
      } catch (_) {
        // 目录授权失效等情况：直接交给拷贝步骤报错。
        return candidate;
      }
      candidate = '$base ($index)$extension';
    }
    return '$base-${DateTime.now().millisecondsSinceEpoch}$extension';
  }
}
