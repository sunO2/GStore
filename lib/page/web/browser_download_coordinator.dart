/// 浏览器下载协调器：blob 分片缓冲（20MB/分片/生命周期边界）、保存到本地/SAF、
/// 普通下载接管与保存网页。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/webview/web_download.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:gstore/core/webview/web_download_saver.dart';
import 'package:gstore/core/webview/webview_bridge_security.dart';

import 'web_sheets.dart';

class BrowserDownloadCoordinator {
  /// `blob:` 下载的分片缓冲与 Dart 端边界守卫（20MB / 分片数 / id 生命周期）。
  final BlobTransferGuard _blobTransfers = BlobTransferGuard();

  int get activeBlobTransfers => _blobTransfers.activeCount;

  void clearBlobTransfers() => _blobTransfers.clear();

  BlobTransferResult addBlobChunk({
    required String id,
    required String data,
    required int index,
    required bool last,
    required String name,
    required String mime,
  }) =>
      _blobTransfers.addChunk(
        id: id,
        data: data,
        index: index,
        last: last,
        name: name,
        mime: mime,
      );

  Future<void> finishBlobDownload(
    String rawName,
    Uint8List bytes, {
    required bool Function() isMounted,
  }) async {
    if (!isMounted() || bytes.isEmpty) return;
    final trimmed = rawName.trim();
    final name = sanitizeWebLocalFileName(
      trimmed.isEmpty ? 'download' : trimmed,
    );
    try {
      final support = await getApplicationSupportDirectory();
      if (!isMounted()) return;
      final directory = Directory('${support.path}/blob_downloads');
      await directory.create(recursive: true);
      final path = '${directory.path}/$name';
      await File(path).writeAsBytes(bytes, flush: true);
      await WebDownloadLocationStore.instance.load();
      if (!isMounted()) return;
      final location = WebDownloadLocationStore.instance.location;
      if (location.isSaf) {
        await WebDownloadSaver.instance.saveFileTo(
          location,
          sourcePath: path,
          fileName: name,
        );
      } else if (isMounted()) {
        AppDialogs.showSuccess('已保存：$name');
      }
    } catch (error) {
      if (isMounted()) AppDialogs.showError('保存下载失败：$error');
    }
  }

  Future<void> handleDownload(
    DownloadStartRequest request, {
    required BuildContext context,
    required bool Function() isMounted,
  }) async {
    if (!isMounted()) return;
    final url = request.url.toString();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      AppDialogs.showError('不支持下载该链接');
      return;
    }
    if (!isMounted()) return;
    final service = ModuleManager.instance.get<IDownloadService>();
    if (service == null) {
      AppDialogs.showError('下载模块未启用');
      return;
    }
    final name = resolveWebDownloadFileName(
      suggestedFilename: request.suggestedFilename,
      contentDisposition: request.contentDisposition,
      mimeType: request.mimeType,
      url: Uri.tryParse(url) ?? Uri(),
    );
    final host = request.url.host;

    await WebDownloadLocationStore.instance.load();
    var location = WebDownloadLocationStore.instance.location;
    var needsPicker = location.askEachTime;
    if (!needsPicker && location.isSaf) {
      try {
        needsPicker = !await SafWorkspaceFs.hasPermission(location.treeUri);
      } catch (_) {
        needsPicker = true;
      }
    }
    if (needsPicker && isMounted() && context.mounted) {
      final choice = await showWebDownloadSheet(
        context,
        fileName: name,
        host: host,
        size: request.contentLength > 0 ? request.contentLength : null,
        initial: location,
      );
      if (choice == null || !isMounted()) return;
      location = choice.location;
      if (choice.remember) {
        await WebDownloadLocationStore.instance.save(choice.location);
      }
    }

    try {
      final task = await service.download(
        'web:${host.isEmpty ? 'download' : host}',
        name,
        '',
        url,
        name,
        downloadSize: request.contentLength > 0 ? request.contentLength : null,
        installAfterDownload: false,
      );
      if (location.isSaf) {
        // 下载本体仍在应用目录；完成后异步复制一份到用户选的文件夹。
        unawaited(
          WebDownloadSaver.instance.saveWhenCompleted(task, location),
        );
      }
      if (!isMounted()) return;
      AppDialogs.showSuccess(
        '已加入下载：$name',
        actionLabel: '查看',
        onAction: () {
          if (isMounted() && context.mounted) {
            context.push(AppRoute.downloadCenter);
          }
        },
      );
    } catch (error) {
      if (isMounted()) AppDialogs.showError('下载失败：$error');
    }
  }

  /// 只清当前站点的 Cookie 与本地存储（不动其它站点）。
  Future<void> clearSiteData(
    String currentUrl, {
    required BuildContext context,
    required bool Function() isMounted,
    required Future<void> Function() onReload,
  }) async {
    if (currentUrl.isEmpty) return;
    final uri = Uri.tryParse(currentUrl);
    if (uri == null || uri.host.isEmpty) return;
    final origin = '${uri.scheme}://${uri.host}';
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '清除本站数据',
      message: '将清除 $origin 的 Cookie、本地存储和站点数据，该站点会退出登录。',
      confirmText: '清除',
      isDangerous: true,
    );
    if (confirmed != true || !isMounted()) return;
    try {
      await CookieManager.instance().deleteCookies(
        url: WebUri('$origin/'),
        path: '/',
      );
      await WebStorageManager.instance().deleteOrigin(origin: origin);
    } catch (error) {
      debugPrint('WebPage: 清除本站数据失败 - $error');
    }
    if (!isMounted()) return;
    AppDialogs.showSuccess('已清除 $origin 的数据');
    await onReload();
  }

  /// 保存网页（MHTML）到应用私有目录，再按需复制到 SAF 文件夹。
  Future<void> savePage(
    InAppWebViewController controller, {
    required String pageTitle,
    required String host,
    required bool Function() isMounted,
  }) async {
    try {
      final support = await getApplicationSupportDirectory();
      final directory = Directory('${support.path}/browser_saves');
      await directory.create(recursive: true);
      final base = pageTitle.trim().isEmpty ? host : pageTitle;
      final name = '${sanitizeWebLocalFileName(base)}'
          '-${DateTime.now().millisecondsSinceEpoch}.mhtml';
      final saved = await controller.saveWebArchive(
        filePath: '${directory.path}/$name',
      );
      if (saved == null) {
        if (isMounted()) AppDialogs.showError('保存网页失败');
        return;
      }
      if (!isMounted()) return;
      AppDialogs.showSuccess(
        '已保存网页：$name',
        actionLabel: '保存到文件夹',
        onAction: () =>
            unawaited(savePageToFolder(saved, name, isMounted: isMounted)),
      );
    } catch (error) {
      if (isMounted()) AppDialogs.showError('保存网页失败：$error');
    }
  }

  Future<void> savePageToFolder(
    String path,
    String name, {
    required bool Function() isMounted,
  }) async {
    await WebDownloadLocationStore.instance.load();
    var location = WebDownloadLocationStore.instance.location;
    if (!location.isSaf) {
      try {
        final picked = await SafWorkspaceFs.pickDirectory();
        if (picked == null) return;
        location = location.copyWith(
          target: WebDownloadTarget.safDirectory,
          treeUri: picked.uri,
          label: picked.name,
        );
      } catch (error) {
        if (isMounted()) AppDialogs.showError('选择文件夹失败：$error');
        return;
      }
    }
    await WebDownloadSaver.instance.saveFileTo(
      location,
      sourcePath: path,
      fileName: name,
    );
  }
}
