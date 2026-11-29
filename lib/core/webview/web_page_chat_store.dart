import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 页面问答里的一条消息（可持久化）。
///
/// 既覆盖普通用户/助手文本，也覆盖工具调用卡片（网页问答会用到
/// webView / httpRequest 等工具）。
class WebPageChatMessage {
  const WebPageChatMessage({
    required this.text,
    required this.fromUser,
    this.isError = false,
    this.isTool = false,
    this.toolName,
    this.toolType,
    this.toolStatus,
    this.toolDetail,
    this.toolResult,
    this.toolArgs,
    this.reasoning = '',
    this.reasoningDone = false,
    this.timeMs = 0,
    this.turnId,
  });

  final String text;
  final bool fromUser;
  final bool isError;
  final bool isTool;
  final String? toolName;
  final String? toolType;
  final String? toolStatus;
  final String? toolDetail;
  final String? toolResult;
  final Map<String, dynamic>? toolArgs;
  final String reasoning;
  final bool reasoningDone;
  final int timeMs;
  final String? turnId;

  Map<String, Object?> toJson() => {
        'text': text,
        'user': fromUser,
        if (isError) 'error': true,
        if (isTool) 'tool': true,
        if (toolName != null) 'toolName': toolName,
        if (toolType != null) 'toolType': toolType,
        if (toolStatus != null) 'toolStatus': toolStatus,
        if (toolDetail != null) 'toolDetail': toolDetail,
        if (toolResult != null) 'toolResult': toolResult,
        if (toolArgs != null) 'toolArgs': toolArgs,
        if (reasoning.isNotEmpty) 'reasoning': reasoning,
        if (reasoningDone) 'reasoningDone': true,
        if (timeMs > 0) 'time': timeMs,
        if (turnId != null) 'turnId': turnId,
      };

  factory WebPageChatMessage.fromJson(Map<String, Object?> json) {
    Map<String, dynamic>? args;
    final rawArgs = json['toolArgs'];
    if (rawArgs is Map) {
      args = rawArgs.map((key, value) => MapEntry(key.toString(), value));
    }
    return WebPageChatMessage(
      text: json['text']?.toString() ?? '',
      fromUser: json['user'] == true,
      isError: json['error'] == true,
      isTool: json['tool'] == true,
      toolName: json['toolName']?.toString(),
      toolType: json['toolType']?.toString(),
      toolStatus: json['toolStatus']?.toString(),
      toolDetail: json['toolDetail']?.toString(),
      toolResult: json['toolResult']?.toString(),
      toolArgs: args,
      reasoning: json['reasoning']?.toString() ?? '',
      reasoningDone: json['reasoningDone'] == true,
      timeMs: (json['time'] as num?)?.toInt() ?? 0,
      turnId: json['turnId']?.toString(),
    );
  }
}

/// 一个标签页的页面问答会话。
class WebPageChatSession {
  const WebPageChatSession({
    required this.url,
    required this.title,
    required this.messages,
  });

  /// 会话开始时浏览的页面；页面变了就重新开始，避免上下文错位。
  final String url;
  final String title;
  final List<WebPageChatMessage> messages;

  bool get isEmpty => messages.isEmpty;
}

/// 按标签页 id 保存页面问答会话。
///
/// 浏览器标签页本身会跨重启恢复，所以这里也把对话存进 prefs，让同一个
/// 窗口再次打开「AI 问答」时接着上次聊，而不是从零总结。
class WebPageChatStore {
  WebPageChatStore._();

  static final WebPageChatStore instance = WebPageChatStore._();

  /// 每个窗口最多保留的消息数；更早的对话模型也拿不到（只带最近若干条）。
  static const int maxMessages = 60;

  static const String _prefix = 'web_page_chat_v2_';

  /// 旧版（纯文本）前缀：读取时兼容，写入不再使用。
  static const String _legacyPrefix = 'web_page_chat_v1_';

  String _key(int tabId) => '$_prefix$tabId';

  Future<WebPageChatSession?> load(int tabId) async {
    if (tabId <= 0) return null;
    final prefs = await SharedPreferences.getInstance();
    final raw =
        prefs.getString(_key(tabId)) ?? prefs.getString('$_legacyPrefix$tabId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final messages = <WebPageChatMessage>[];
      final list = decoded['messages'];
      if (list is List) {
        for (final item in list) {
          if (item is Map) {
            messages.add(
              WebPageChatMessage.fromJson(
                item.map((key, value) => MapEntry(key.toString(), value)),
              ),
            );
          }
        }
      }
      return WebPageChatSession(
        url: decoded['url']?.toString() ?? '',
        title: decoded['title']?.toString() ?? '',
        messages: messages,
      );
    } catch (error) {
      debugPrint('WebPageChatStore: 解析失败 - $error');
      return null;
    }
  }

  Future<void> save(int tabId, WebPageChatSession session) async {
    if (tabId <= 0) return;
    final messages = session.messages.length > maxMessages
        ? session.messages.sublist(session.messages.length - maxMessages)
        : session.messages;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(tabId),
        jsonEncode({
          'version': 2,
          'url': session.url,
          'title': session.title,
          'savedAt': DateTime.now().millisecondsSinceEpoch,
          'messages': [for (final message in messages) message.toJson()],
        }),
      );
      // 迁移完成后清掉旧键，避免下次又读回旧文本。
      await prefs.remove('$_legacyPrefix$tabId');
    } catch (error) {
      // 单条工具参数不可序列化等极端情况不能影响对话本身。
      debugPrint('WebPageChatStore: 保存失败 - $error');
    }
  }

  Future<void> remove(int tabId) async {
    if (tabId <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(tabId));
    await prefs.remove('$_legacyPrefix$tabId');
  }

  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = [
      for (final key in prefs.getKeys())
        if (key.startsWith(_prefix) || key.startsWith(_legacyPrefix)) key,
    ];
    for (final key in keys) {
      await prefs.remove(key);
    }
  }

  /// 只保留仍然存在的标签页的会话（启动恢复时清理已关闭窗口的残留）。
  Future<void> retainOnly(Iterable<int> tabIds) async {
    final keep = {for (final id in tabIds) id};
    final prefs = await SharedPreferences.getInstance();
    final stale = <String>[];
    for (final key in prefs.getKeys()) {
      final isNew = key.startsWith(_prefix);
      final isLegacy = key.startsWith(_legacyPrefix);
      if (!isNew && !isLegacy) continue;
      final rawId =
          key.substring(isNew ? _prefix.length : _legacyPrefix.length);
      if (!keep.contains(int.tryParse(rawId))) stale.add(key);
    }
    for (final key in stale) {
      await prefs.remove(key);
    }
  }
}
