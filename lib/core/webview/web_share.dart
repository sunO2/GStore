import 'package:flutter/services.dart';

/// 调起系统分享面板（`gstore/system_intent` 的 `shareText`）。
class WebShare {
  WebShare._();

  static const MethodChannel _channel = MethodChannel('gstore/system_intent');

  static Future<bool> shareText(
    String text, {
    String? subject,
    String title = '分享',
  }) async {
    if (text.trim().isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('shareText', {
            'text': text,
            'title': title,
            if (subject != null && subject.isNotEmpty) 'subject': subject,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
