/// 内置浏览器 JS Bridge 注册与能力校验。
///
/// 统一负责每标签页能力令牌校验、主框架文档来源校验、主页白名单以及
/// `gstoreBlobChunk` / `gstoreBlobTooLarge` / `gstoreOpenLink` /
/// `gstoreWebviewRequest` / `gstoreScroll` / `gstoreUserscript` / `gstoreHome`
/// 的参数解析与边界检查。业务动作通过回调交回页面，避免安全判断散落。
library;

import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'browser_user_script_coordinator.dart';
import 'webview_bridge_security.dart';

typedef BrowserBlobChunkHandler = BlobTransferResult Function({
  required String id,
  required String data,
  required int index,
  required bool last,
  required String name,
  required String mime,
});

typedef BrowserUserscriptPayloadHandler = Future<Object?> Function(
  String scriptId,
  Map<String, Object?> payload,
);

class BrowserJsBridge {
  BrowserJsBridge({
    required this.token,
    required this.userScripts,
    required this.isMounted,
    required this.isDocumentAllowed,
    required this.isHomeDocumentAllowed,
    required this.isToolCaptureEnabled,
    required this.currentUrl,
    required this.onOpenInNewTab,
    required this.onScroll,
    required this.onAddBlobChunk,
    required this.onBlobCompleted,
    required this.onShowWarning,
    required this.onToolFetchPayload,
    required this.onUserscriptPayload,
    required this.onHomeData,
    required this.onHomeAddress,
    required this.onHomeOpen,
    required this.onHomeBookmarks,
    required this.onHomeHistory,
    required this.onHomeSettings,
  });

  /// 内建 JS Bridge 的每标签页能力令牌：只注入主框架脚本闭包，页面拿不到。
  final String token;
  final BrowserUserScriptCoordinator userScripts;
  final bool Function() isMounted;

  /// 普通文档（http/https 或主页）且已 mounted。
  final bool Function() isDocumentAllowed;

  /// 仅应用主页文档且已 mounted。
  final bool Function() isHomeDocumentAllowed;
  final bool Function() isToolCaptureEnabled;
  final String Function() currentUrl;

  final void Function(String url) onOpenInNewTab;
  final void Function(Object? y, Object? dir) onScroll;
  final BrowserBlobChunkHandler onAddBlobChunk;
  final void Function(String name, Uint8List bytes) onBlobCompleted;
  final void Function(String message) onShowWarning;
  final void Function(Map<String, Object?> payload) onToolFetchPayload;
  final BrowserUserscriptPayloadHandler onUserscriptPayload;

  final Map<String, Object?> Function() onHomeData;
  final void Function() onHomeAddress;
  final void Function(Uri url) onHomeOpen;
  final void Function() onHomeBookmarks;
  final void Function() onHomeHistory;
  final void Function() onHomeSettings;

  bool isValidToken(Object? value) => isValidBridgeToken(value, token);

  /// 注册主页桥与用户脚本桥。注册顺序保持为主页桥在前。
  void register(InAppWebViewController controller) {
    _registerHomeBridge(controller);
    _registerUserscriptBridge(controller);
  }

  void _registerUserscriptBridge(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'gstoreBlobChunk',
      callback: (args) {
        if (!isDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        if (!isValidToken(raw['token'])) return null;
        final id = raw['id']?.toString() ?? '';
        if (id.isEmpty) return null;
        final data = raw['data']?.toString() ?? '';
        final indexRaw = raw['index'];
        final index = indexRaw is num
            ? indexRaw.toInt()
            : int.tryParse('${indexRaw ?? ''}');
        if (index == null || index < 0) return null;
        final result = onAddBlobChunk(
          id: id,
          data: data,
          index: index,
          last: raw['last'] == true,
          name: raw['name']?.toString() ?? '',
          mime: raw['mime']?.toString() ?? '',
        );
        if (result.status == BlobChunkStatus.tooLarge) {
          if (isMounted()) {
            onShowWarning('文件太大，网页直接生成的下载暂只支持 20MB 以内');
          }
          return null;
        }
        if (result.completed && isMounted()) {
          onBlobCompleted(
            (result.name ?? raw['name'])?.toString() ?? '',
            result.bytes ?? Uint8List(0),
          );
        }
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreBlobTooLarge',
      callback: (args) {
        if (!isDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        if (!isValidToken(raw['token'])) return null;
        final size = (raw['size'] as num?)?.toInt();
        if (isMounted()) {
          final mb = size == null
              ? ''
              : '（${(size / 1024 / 1024).toStringAsFixed(1)}MB）';
          onShowWarning('文件太大$mb，网页直接生成的下载暂只支持 20MB 以内');
        }
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreOpenLink',
      callback: (args) {
        if (!isDocumentAllowed()) return null;
        final token = args.length > 1 ? args[1] : null;
        if (!isValidToken(token)) return null;
        final url = parseBridgeOpenUrl(args.isNotEmpty ? args.first : null);
        if (url != null && isMounted()) {
          onOpenInNewTab(url.toString());
        }
        return null;
      },
    );
    // 页面问答的 webView 工具：抓取当前页面的 fetch 请求。
    controller.addJavaScriptHandler(
      handlerName: 'gstoreWebviewRequest',
      callback: (args) {
        if (!isToolCaptureEnabled() || !isMounted()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        final payload =
            raw.map((key, value) => MapEntry(key.toString(), value));
        if (!isValidToken(payload['token'])) return null;
        if (!isDocumentAllowed()) return null;
        onToolFetchPayload(payload);
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreScroll',
      callback: (args) {
        if (!isDocumentAllowed()) return null;
        final token = args.length > 2 ? args[2] : null;
        if (!isValidToken(token)) return null;
        onScroll(
          args.isNotEmpty ? args[0] : null,
          args.length > 1 ? args[1] : null,
        );
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'gstoreUserscript',
      callback: (args) async {
        if (!isMounted()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        final payload =
            raw.map((key, value) => MapEntry(key.toString(), value));
        final scriptId =
            userScripts.scriptIdForToken(payload['token']?.toString() ?? '');
        if (scriptId == null) return null;
        if (!isDocumentAllowed()) return null;
        final script = userScripts.scriptById(scriptId);
        if (!userScripts.isAuthorizedForUrl(script, currentUrl())) {
          return null;
        }
        return onUserscriptPayload(scriptId, payload);
      },
    );
  }

  void _registerHomeBridge(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'gstoreHome',
      callback: (args) {
        // 主页桥只允许主页文档调用（内置伪 origin / 在线主题 / 本地 HTML），
        // 普通网页即使能调用 flutter_inappwebview 也会被来源白名单拒绝。
        if (!isHomeDocumentAllowed()) return null;
        final raw = args.isNotEmpty ? args.first : null;
        if (raw is! Map) return null;
        switch (raw['action']?.toString() ?? '') {
          case 'data':
            return onHomeData();
          case 'address':
            if (isMounted()) onHomeAddress();
            return null;
          case 'open':
            final url = parseBridgeOpenUrl(raw['url']);
            if (url != null && isMounted()) onHomeOpen(url);
            return null;
          case 'bookmarks':
            if (isMounted()) onHomeBookmarks();
            return null;
          case 'history':
            if (isMounted()) onHomeHistory();
            return null;
          case 'settings':
            if (isMounted()) onHomeSettings();
            return null;
        }
        return null;
      },
    );
  }
}
