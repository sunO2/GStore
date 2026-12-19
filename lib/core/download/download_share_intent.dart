import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

/// 接收系统分享/外链进入「添加下载」的 http(s) 链接。
///
/// Android 侧 `MainActivity` 仅在下载管理页监听本通道（EventChannel sink 非空）
/// 时把 `ACTION_VIEW` / `ACTION_SEND` 中的 http(s) 链接推送到
/// [channelName]；未监听时保持原有 `gstore/browser_intent` 行为不变。
class DownloadShareIntent {
  DownloadShareIntent._();

  static const String channelName = 'gstore/download_add_intent';

  static const EventChannel _channel = EventChannel(channelName);

  /// 仅测试：替换真实平台 EventChannel 的事件来源。
  @visibleForTesting
  static Stream<String>? streamOverride;

  /// 懒加载的广播流：错误（如 MissingPlugin / 平台异常）与非 http(s) 事件静默过滤。
  ///
  /// `receiveBroadcastStream()` 返回广播流，多个订阅者共享同一底层订阅，可安全多订阅。
  static Stream<String>? _channelStream;

  /// 监听进入的 http(s) 链接。
  ///
  /// 返回值可安全多订阅；平台通道缺失或事件异常不会向调用方抛错。
  static Stream<String> watch() {
    final override = streamOverride;
    if (override != null) return override;
    return _channelStream ??= _channel
        .receiveBroadcastStream()
        .handleError((Object _) {
          // MissingPluginException / PlatformException 等静默降级。
        })
        .where((event) => event is String && _isHttpUrl(event))
        .map((event) => (event as String).trim())
        .cast<String>();
  }

  static bool _isHttpUrl(String raw) {
    final url = raw.trim();
    return url.startsWith('http://') || url.startsWith('https://');
  }

  /// 仅测试：清理缓存的通道流，避免测试间共享订阅状态。
  @visibleForTesting
  static void resetForTesting() {
    _channelStream = null;
  }
}
