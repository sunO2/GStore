import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/module/module_manager.dart';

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

/// 页面问答会话存储（兼容 facade）。
///
/// 2.0 起归属统一到 [AgentSessionStore]：
/// `ownerModule=browser.page_qa`、`ownerInstance=tab:<id>`。
/// 旧版 SharedPreferences 数据在首次读取时迁移，写入不再使用旧键。
class WebPageChatStore {
  WebPageChatStore._();

  static final WebPageChatStore instance = WebPageChatStore._();

  /// 旧版上限；统一会话不再裁剪，保留常量供旧调用方编译。
  static const int maxMessages = 60;

  static const String _prefix = 'web_page_chat_v2_';
  static const String _legacyPrefix = 'web_page_chat_v1_';
  static const String _module = 'browser.page_qa';

  AgentSessionStore? _store;

  Future<AgentSessionStore> _ensureStore() async {
    // 优先复用主助手的 store，避免页面问答/会话中心各持一份内存列表。
    final main = ModuleManager.instance.get<AgentService>()?.sessionStore;
    if (main != null) return _store = main;
    return _store ??= await AgentSessionStore.load();
  }

  AgentOwner _owner(int tabId) => AgentOwner(_module, 'tab:$tabId');

  Future<WebPageChatSession?> load(int tabId) async {
    if (tabId <= 0) return null;
    final store = await _ensureStore();
    final owner = _owner(tabId);
    final session = store.currentFor(owner);
    if (session != null && session.messages.isNotEmpty) {
      return _toChatSession(session);
    }

    final legacy = await _loadLegacy(tabId);
    if (legacy != null && legacy.messages.isNotEmpty) {
      await save(tabId, legacy);
      await _removeLegacy(tabId);
    }
    return legacy;
  }

  Future<void> save(int tabId, WebPageChatSession session) async {
    if (tabId <= 0) return;
    final store = await _ensureStore();
    final owner = _owner(tabId);
    var target = store.currentFor(owner);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (target == null) {
      target = await store.createFor(
        owner,
        profileId: _module,
        title: session.title.trim().isEmpty ? '页面问答' : session.title,
        workspaceId: 'ws-tab-$tabId',
        context: {
          'url': session.url,
          'title': session.title,
          'tabId': tabId,
        },
      );
    }
    target.title =
        session.title.trim().isEmpty ? target.title : session.title.trim();
    target.context = {
      'url': session.url,
      'title': session.title,
      'tabId': tabId,
    };
    target.workspaceId ??= 'ws-tab-$tabId';
    target.status = AgentSession.statusActive;
    target.archivedAt = null;
    target.updatedAt = now;
    target.messages = [
      for (var index = 0; index < session.messages.length; index++)
        _toSessionMessage(session.messages[index], index),
    ];
    await store.updateCurrent(target);
    await _removeLegacy(tabId);
  }

  /// 重新开始：把当前会话归档，下次 save 会创建新会话。
  Future<void> remove(int tabId) async {
    if (tabId <= 0) return;
    final store = await _ensureStore();
    await store.archiveOwner(_owner(tabId));
    await _removeLegacy(tabId);
  }

  /// 关闭 tab：归档该 tab 的页面问答会话（完整保留，可在会话中心查看）。
  Future<void> archiveTab(int tabId) async {
    if (tabId <= 0) return;
    final store = await _ensureStore();
    await store.archiveOwner(_owner(tabId));
  }

  /// 撤销关闭 tab：恢复该 tab 的归档会话。
  Future<void> restoreTab(int tabId) async {
    if (tabId <= 0) return;
    final store = await _ensureStore();
    await store.unarchiveOwner(_owner(tabId));
  }

  /// 浏览器关闭：归档全部页面问答会话，不物理删除。
  Future<void> clearAll() async {
    final store = await _ensureStore();
    final owners = <String, AgentOwner>{};
    for (final session in store.sessions) {
      if (session.ownerModule != _module) continue;
      owners[session.ownerInstance] =
          AgentOwner(_module, session.ownerInstance);
    }
    for (final owner in owners.values) {
      await store.archiveOwner(owner);
    }
    await _clearLegacy();
  }

  /// 只保留仍然存在的标签页的会话（启动恢复时清理已关闭窗口的残留）。
  Future<void> retainOnly(Iterable<int> tabIds) async {
    final keep = {for (final id in tabIds) 'tab:$id'};
    final store = await _ensureStore();
    final owners = <String, AgentOwner>{};
    for (final session in store.sessions) {
      if (session.ownerModule != _module) continue;
      if (keep.contains(session.ownerInstance)) continue;
      owners[session.ownerInstance] =
          AgentOwner(_module, session.ownerInstance);
    }
    for (final owner in owners.values) {
      await store.archiveOwner(owner);
    }

    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().toList()) {
      final isNew = key.startsWith(_prefix);
      final isLegacy = key.startsWith(_legacyPrefix);
      if (!isNew && !isLegacy) continue;
      final rawId =
          key.substring(isNew ? _prefix.length : _legacyPrefix.length);
      if (!keep.contains('tab:${int.tryParse(rawId)}')) {
        await prefs.remove(key);
      }
    }
  }

  /// 测试接缝：清空缓存与旧存储，下一次访问重新加载。
  @visibleForTesting
  Future<void> debugReset() async {
    _store = null;
    final prefs = await SharedPreferences.getInstance();
    await _clearLegacy(prefs);
  }

  WebPageChatSession _toChatSession(AgentSession session) {
    final context = session.context ?? const <String, dynamic>{};
    return WebPageChatSession(
      url: context['url']?.toString() ?? '',
      title: context['title']?.toString() ?? session.title,
      messages: [
        for (final message in session.messages) _toChatMessage(message),
      ],
    );
  }

  SessionMessage _toSessionMessage(WebPageChatMessage message, int seq) {
    return SessionMessage(
      isUser: message.fromUser,
      text: message.text,
      isToolResult: message.isTool,
      isError: message.isError,
      toolType: message.toolType,
      toolStatus: message.toolStatus,
      toolDetail: message.toolDetail,
      time: message.timeMs > 0 ? message.timeMs : null,
      seq: seq,
      turnId: message.turnId,
      toolName: message.toolName,
      toolArgs: message.toolArgs == null ? null : jsonEncode(message.toolArgs),
      toolResult: message.toolResult,
      reasoning: message.reasoning.isEmpty ? null : message.reasoning,
    );
  }

  WebPageChatMessage _toChatMessage(SessionMessage message) {
    Map<String, dynamic>? args;
    final rawArgs = message.toolArgs;
    if (rawArgs != null && rawArgs.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawArgs);
        if (decoded is Map) {
          args = decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {
        // 旧数据/半截 JSON：保留原始文本在 toolDetail 里即可。
      }
    }
    return WebPageChatMessage(
      text: message.text,
      fromUser: message.isUser,
      isError: message.isError,
      isTool: message.isToolResult,
      toolName: message.toolName,
      toolType: message.toolType,
      toolStatus: message.toolStatus,
      toolDetail: message.toolDetail,
      toolResult: message.toolResult,
      toolArgs: args,
      reasoning: message.reasoning ?? '',
      reasoningDone: true,
      timeMs: message.time,
      turnId: message.turnId,
    );
  }

  String _key(int tabId) => '$_prefix$tabId';

  Future<WebPageChatSession?> _loadLegacy(int tabId) async {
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
      debugPrint('WebPageChatStore: 解析旧数据失败 - $error');
      return null;
    }
  }

  Future<void> _removeLegacy(int tabId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key(tabId));
    await prefs.remove('$_legacyPrefix$tabId');
  }

  Future<void> _clearLegacy([SharedPreferences? prefs]) async {
    final store = prefs ?? await SharedPreferences.getInstance();
    final keys = [
      for (final key in store.getKeys())
        if (key.startsWith(_prefix) || key.startsWith(_legacyPrefix)) key,
    ];
    for (final key in keys) {
      await store.remove(key);
    }
  }
}
