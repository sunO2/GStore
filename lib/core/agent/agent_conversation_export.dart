/// 会话导出（P4 会话中心）：把 [AgentSession] 转成可长期保存/检索的文本。
///
/// 这里只做**纯函数**转换，不依赖 Flutter UI、不读写文件，便于单测与复用：
/// - [exportConversationJson]：完整结构化快照（可被 `AgentSession.fromJson`
///   还原），用于备份、迁移、问题排查。
/// - [exportConversationMarkdown]：人类可读的对话记录，用于归档、分享。
/// - [conversationExportFileName]：建议文件名（去掉非法字符、带会话时间戳）。
///
/// 页面侧的复制/另存动作见 `lib/page/agent/agent_conversations_page.dart`。
library;

import 'dart:convert';

import 'package:gstore/core/security/secret_redactor.dart';

import 'agent_session_store.dart';

/// 导出 JSON 的格式标记（便于外部工具识别）。
const String conversationExportFormat = 'gstore.agent.conversation';

/// 导出 JSON 的格式版本；字段只增不改时递增。
const int conversationExportVersion = 1;

/// 会话状态的中文标签（未知状态原样返回）。
String conversationStatusLabel(String status) {
  return switch (status) {
    AgentSession.statusActive => '进行中',
    AgentSession.statusArchived => '已归档',
    AgentSession.statusDeleted => '已删除',
    _ => status,
  };
}

/// 单条消息的角色标签（用户 / 助手 / 工具）。
String conversationMessageRoleLabel(SessionMessage message) {
  if (message.isUser) return '用户';
  if (message.isToolResult) return '工具';
  return '助手';
}

/// 导出完整 JSON（缩进 2 空格，便于 diff / 阅读）。
///
/// 顶层直接展开 `AgentSession.toJson()` 的字段（因此
/// `AgentSession.fromJson(jsonDecode(...))` 可无损还原），另外补充：
/// - `format` / `version`：导出格式标记；
/// - `owner`：`module / instance / key` 三元组，方便按归属检索；
/// - `context`：与 `contextJson` 同源的**内联**上下文，方便阅读；
/// - `statusLabel` / `messageCount`：便于人工核对。
///
/// 不含导出时刻等易变字段，同一会话多次导出结果一致。
String exportConversationJson(AgentSession session) {
  final context = session.context;
  final payload = <String, dynamic>{
    'format': conversationExportFormat,
    'version': conversationExportVersion,
    ...session.toJson(),
    'owner': <String, dynamic>{
      'module': session.ownerModule,
      'instance': session.ownerInstance,
      'key': session.owner.key,
    },
    if (context != null) 'context': context,
    'statusLabel': conversationStatusLabel(session.status),
    'messageCount': session.messages.length,
  };
  final safe = SecretRedactor.redactJson(payload, redactStrings: true);
  return const JsonEncoder.withIndent('  ').convert(safe);
}

/// 导出人类可读的 Markdown 对话记录。
///
/// 结构：标题 → 概览（归属/Profile/工作区/状态/时间/ID）→ 上下文 →
/// 逐条消息（角色、工具名/状态、正文、工具参数/结果、思考过程）。
String exportConversationMarkdown(AgentSession session) {
  final buffer = StringBuffer()
    ..writeln('# ${_sessionTitle(session)}')
    ..writeln()
    ..writeln('> 由 GStore 会话中心导出')
    ..writeln()
    ..writeln('## 概览')
    ..writeln()
    ..writeln('- 会话 ID：`${session.id}`')
    ..writeln(
      '- 归属：`${session.ownerModule}` / `${session.ownerInstance}`'
      '（`${session.owner.key}`）',
    )
    ..writeln('- Profile：`${session.profileId}`')
    ..writeln(
      '- 状态：${conversationStatusLabel(session.status)}'
      '（`${session.status}`）',
    );

  if (session.workspaceId != null && session.workspaceId!.isNotEmpty) {
    buffer.writeln('- 工作区：`${session.workspaceId}`');
  }
  if (session.parentId != null && session.parentId!.isNotEmpty) {
    buffer.writeln('- 父会话：`${session.parentId}`');
  }
  if (session.rootId != null && session.rootId!.isNotEmpty) {
    buffer.writeln('- 根会话：`${session.rootId}`');
  }
  buffer
    ..writeln('- 创建时间：${formatConversationTime(session.createdAt)}')
    ..writeln('- 更新时间：${formatConversationTime(session.updatedAt)}');
  if (session.archivedAt != null) {
    buffer.writeln('- 归档时间：${formatConversationTime(session.archivedAt!)}');
  }
  if (session.deletedAt != null) {
    buffer.writeln('- 删除时间：${formatConversationTime(session.deletedAt!)}');
  }
  buffer
    ..writeln('- 消息数：${session.messages.length}')
    ..writeln();

  final context = session.context;
  if (context != null && context.isNotEmpty) {
    final safeContext =
        SecretRedactor.redactJson(context, redactStrings: true);
    buffer
      ..writeln('## 上下文')
      ..writeln()
      ..writeln(_fenced(
          const JsonEncoder.withIndent('  ').convert(safeContext),
          language: 'json'))
      ..writeln();
  }

  buffer
    ..writeln('## 消息（${session.messages.length}）')
    ..writeln();

  if (session.messages.isEmpty) {
    buffer
      ..writeln('_（无消息）_')
      ..writeln();
    return buffer.toString();
  }

  for (var index = 0; index < session.messages.length; index++) {
    final message = session.messages[index];
    buffer
      ..writeln(
        '### ${index + 1}. ${conversationMessageRoleLabel(message)}'
        ' · ${formatConversationTime(message.time)}',
      )
      ..writeln();

    final meta = <String>[];
    if (message.isToolResult) meta.add('工具结果');
    if (message.toolName != null && message.toolName!.isNotEmpty) {
      meta.add('工具：`${message.toolName}`');
    }
    if (message.toolType != null) meta.add('工具类型：`${message.toolType}`');
    if (message.toolStatus != null) meta.add('状态：`${message.toolStatus}`');
    if (message.toolDetail != null && message.toolDetail!.isNotEmpty) {
      meta.add('说明：${SecretRedactor.redactText(message.toolDetail!)}');
    }
    if (message.isError) meta.add('错误：**是**');
    if (message.turnId != null) meta.add('回合：`${message.turnId}`');
    for (final item in meta) {
      buffer.writeln('- $item');
    }
    if (meta.isNotEmpty) buffer.writeln();

    final text = SecretRedactor.redactText(message.text.trim());
    if (text.isNotEmpty) {
      buffer
        ..writeln(text)
        ..writeln();
    }

    final reasoning = message.reasoning == null
        ? null
        : SecretRedactor.redactText(message.reasoning!.trim());
    if (reasoning != null && reasoning.isNotEmpty) {
      buffer
        ..writeln('思考过程：')
        ..writeln()
        ..writeln(_quote(reasoning))
        ..writeln();
    }

    final args = message.toolArgs == null
        ? null
        : SecretRedactor.redactText(message.toolArgs!.trim());
    if (args != null && args.isNotEmpty) {
      buffer
        ..writeln('工具参数：')
        ..writeln()
        ..writeln(_fenced(args, language: _looksLikeJson(args) ? 'json' : ''))
        ..writeln();
    }

    final result = message.toolResult == null
        ? null
        : SecretRedactor.redactText(message.toolResult!.trim());
    if (result != null && result.isNotEmpty && result != text) {
      buffer
        ..writeln('工具结果：')
        ..writeln()
        ..writeln(_fenced(result))
        ..writeln();
    }
  }

  return buffer.toString().trimRight();
}

/// 建议的导出文件名（不含目录，已去掉文件系统非法字符）。
///
/// 形如 `会话-查一下天气-20260101-100500.md`；[extension] 可带可不带点。
String conversationExportFileName(
  AgentSession session, {
  required String extension,
}) {
  final dot = extension.startsWith('.') ? '' : '.';
  final stamp = _fileNameStamp(session.updatedAt);
  final title = _sanitizeFileName(_sessionTitle(session));
  return '会话-$title-$stamp$dot$extension';
}

/// 时间戳转 `yyyy-MM-dd HH:mm:ss`（本地时区）。
String formatConversationTime(int milliseconds) {
  final time = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

// ---------------------------------------------------------------------------
// 内部工具
// ---------------------------------------------------------------------------

String _sessionTitle(AgentSession session) {
  final title = SecretRedactor.redactText(session.title.trim());
  return title.isEmpty ? '未命名会话' : title;
}

String _fileNameStamp(int milliseconds) {
  final time = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}${two(time.month)}${two(time.day)}'
      '-${two(time.hour)}${two(time.minute)}${two(time.second)}';
}

String _sanitizeFileName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '-')
      .replaceAll(RegExp(r'\s+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[-.]+|[-.]+$'), '');
  final safe = cleaned.isEmpty ? '未命名会话' : cleaned;
  // 文件名过长在 SAF/桌面端都会出问题，按字符（非字节）截断。
  final runes = safe.runes.toList();
  if (runes.length <= 48) return safe;
  return String.fromCharCodes(runes.take(48));
}

bool _looksLikeJson(String raw) {
  final trimmed = raw.trimLeft();
  return trimmed.startsWith('{') || trimmed.startsWith('[');
}

/// 代码块围栏：内容自带 ``` 时自动加长，避免提前闭合。
String _fenced(String content, {String language = ''}) {
  var fence = '```';
  while (content.contains(fence)) {
    fence = '$fence`';
  }
  return '$fence$language\n$content\n$fence';
}

/// 引用块（思考过程）：逐行加 `> `，保留空行的段落感。
String _quote(String content) {
  return content
      .split('\n')
      .map((line) => line.isEmpty ? '>' : '> $line')
      .join('\n');
}
