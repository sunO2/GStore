import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_conversation_export.dart';
import 'package:gstore/core/agent/agent_session_store.dart';

/// 构造一个「用户 → 助手（带思考 + 工具调用）→ 工具结果」的会话，
/// 覆盖导出需要保留的全部字段。
AgentSession _buildSession() {
  return AgentSession(
    id: 'session-export-1',
    title: '查一下天气 / 北京:今天',
    createdAt: 1767225600000,
    updatedAt: 1767225660000,
    profileId: 'browser.page_qa',
    ownerModule: 'browser.page_qa',
    ownerInstance: 'tab:42',
    parentId: 'session-parent',
    rootId: 'session-root',
    workspaceId: 'ws-default',
    status: AgentSession.statusArchived,
    archivedAt: 1767225670000,
    context: const {
      'url': 'https://example.com/weather',
      'tabId': 'tab:42',
    },
    messages: [
      SessionMessage(
        isUser: true,
        text: '北京今天天气怎么样？',
        time: 1767225601000,
        seq: 1,
        turnId: 'turn-1',
      ),
      SessionMessage(
        isUser: false,
        text: '我查一下天气工具。',
        time: 1767225602000,
        seq: 2,
        turnId: 'turn-1',
        reasoning: '用户想知道北京天气，需要调用天气工具。\n先确认城市。',
      ),
      SessionMessage(
        isUser: false,
        text: '调用天气工具',
        isToolResult: true,
        toolType: 'weather',
        toolStatus: 'success',
        toolDetail: '北京',
        toolName: 'getWeather',
        toolArgs: '{"city":"北京"}',
        toolResult: '晴，26℃，空气质量良',
        time: 1767225603000,
        seq: 3,
        turnId: 'turn-1',
      ),
      SessionMessage(
        isUser: false,
        text: '北京今天晴，26℃。',
        time: 1767225604000,
        seq: 4,
        turnId: 'turn-1',
      ),
    ],
  );
}

void main() {
  group('exportConversationJson', () {
    test('完整 JSON 可被 AgentSession.fromJson 还原关键字段', () {
      final session = _buildSession();
      final raw = exportConversationJson(session);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;

      // 导出标记 + 归属三元组 + 内联上下文
      expect(decoded['format'], conversationExportFormat);
      expect(decoded['version'], conversationExportVersion);
      expect(decoded['owner'], {
        'module': 'browser.page_qa',
        'instance': 'tab:42',
        'key': 'browser.page_qa:tab:42',
      });
      expect(decoded['context'], {
        'url': 'https://example.com/weather',
        'tabId': 'tab:42',
      });
      expect(decoded['messageCount'], 4);

      final restored = AgentSession.fromJson(decoded);
      expect(restored.id, session.id);
      expect(restored.title, session.title);
      expect(restored.profileId, 'browser.page_qa');
      expect(restored.ownerModule, 'browser.page_qa');
      expect(restored.ownerInstance, 'tab:42');
      expect(restored.parentId, 'session-parent');
      expect(restored.rootId, 'session-root');
      expect(restored.workspaceId, 'ws-default');
      expect(restored.status, AgentSession.statusArchived);
      expect(restored.createdAt, 1767225600000);
      expect(restored.updatedAt, 1767225660000);
      expect(restored.archivedAt, 1767225670000);
      expect(restored.context,
          {'url': 'https://example.com/weather', 'tabId': 'tab:42'});

      expect(restored.messages, hasLength(4));
      final assistant = restored.messages[1];
      expect(assistant.isUser, isFalse);
      expect(assistant.reasoning, contains('天气工具'));
      expect(assistant.turnId, 'turn-1');

      final tool = restored.messages[2];
      expect(tool.isToolResult, isTrue);
      expect(tool.toolName, 'getWeather');
      expect(tool.toolStatus, 'success');
      expect(tool.toolType, 'weather');
      expect(tool.toolArgs, '{"city":"北京"}');
      expect(tool.toolResult, '晴，26℃，空气质量良');
    });

    test('导出结果稳定（同一会话两次导出完全一致）', () {
      final session = _buildSession();
      expect(
        exportConversationJson(session),
        exportConversationJson(session),
      );
    });
  });

  group('exportConversationMarkdown', () {
    test('包含标题、归属、工具名、思考过程与正文', () {
      final markdown = exportConversationMarkdown(_buildSession());

      expect(markdown, startsWith('# 查一下天气 / 北京:今天'));
      expect(markdown, contains('## 概览'));
      expect(markdown, contains('browser.page_qa'));
      expect(markdown, contains('tab:42'));
      expect(markdown, contains('已归档'));
      expect(markdown, contains('`session-export-1`'));
      expect(markdown, contains('## 上下文'));
      expect(markdown, contains('https://example.com/weather'));

      expect(markdown, contains('## 消息（4）'));
      expect(markdown, contains('### 1. 用户'));
      expect(markdown, contains('北京今天天气怎么样？'));
      expect(markdown, contains('### 2. 助手'));
      expect(markdown, contains('我查一下天气工具。'));

      // 思考过程用引用块
      expect(markdown, contains('思考过程：'));
      expect(markdown, contains('> 用户想知道北京天气，需要调用天气工具。'));

      // 工具消息：工具名 / 状态 / 参数 / 结果
      expect(markdown, contains('### 3. 工具'));
      expect(markdown, contains('`getWeather`'));
      expect(markdown, contains('success'));
      expect(markdown, contains('```json\n{"city":"北京"}\n```'));
      expect(markdown, contains('晴，26℃，空气质量良'));

      expect(markdown, contains('### 4. 助手'));
      expect(markdown, contains('北京今天晴，26℃。'));
    });

    test('空会话导出仍是合法 Markdown', () {
      final session = AgentSession(
        id: 'session-empty',
        title: '',
        createdAt: 1767225600000,
        updatedAt: 1767225600000,
      );
      final markdown = exportConversationMarkdown(session);
      expect(markdown, startsWith('# 未命名会话'));
      expect(markdown, contains('_（无消息）_'));
      expect(markdown, contains('进行中'));
    });

    test('消息正文自带 ``` 时自动加长围栏，不会提前闭合代码块', () {
      final session = AgentSession(
        id: 'session-fence',
        title: '围栏',
        messages: [
          SessionMessage(
            isUser: true,
            text: '帮我看看这段代码',
            time: 1767225600000,
          ),
          SessionMessage(
            isUser: false,
            text: '结果如下',
            isToolResult: true,
            toolName: 'readFile',
            toolResult: '```dart\nfinal a = 1;\n```',
            time: 1767225601000,
          ),
        ],
      );
      final markdown = exportConversationMarkdown(session);
      expect(markdown, contains('````\n```dart\nfinal a = 1;\n```\n````'));
    });
  });

  group('conversationExportFileName', () {
    test('去掉路径/时间等非法字符并带会话更新时间', () {
      final name = conversationExportFileName(
        _buildSession(),
        extension: 'md',
      );
      expect(name, startsWith('会话-查一下天气-北京-今天-'));
      expect(name, endsWith('.md'));
      expect(name, isNot(contains('/')));
      expect(name, isNot(contains(':')));
      // 时间戳按本地时区格式化：期望值用同一规则算出来，避免时区差异。
      final updated =
          DateTime.fromMillisecondsSinceEpoch(1767225660000).toLocal();
      String two(int value) => value.toString().padLeft(2, '0');
      expect(
        name,
        contains(
          '${updated.year}${two(updated.month)}${two(updated.day)}'
          '-${two(updated.hour)}${two(updated.minute)}${two(updated.second)}',
        ),
      );
    });

    test('扩展名不带点也可以，空标题回退为未命名会话', () {
      final session = AgentSession(
        id: 'session-name',
        title: '   ',
        updatedAt: 1767225600000,
      );
      final name = conversationExportFileName(session, extension: '.json');
      expect(name, startsWith('会话-未命名会话-'));
      expect(name, endsWith('.json'));
    });
  });

  test('状态与角色标签', () {
    expect(conversationStatusLabel(AgentSession.statusActive), '进行中');
    expect(conversationStatusLabel(AgentSession.statusArchived), '已归档');
    expect(conversationStatusLabel(AgentSession.statusDeleted), '已删除');
    expect(conversationStatusLabel('weird'), 'weird');
    expect(
      conversationMessageRoleLabel(SessionMessage(isUser: true, text: '')),
      '用户',
    );
    expect(
      conversationMessageRoleLabel(
        SessionMessage(isUser: false, text: '', isToolResult: true),
      ),
      '工具',
    );
    expect(
      conversationMessageRoleLabel(SessionMessage(isUser: false, text: '')),
      '助手',
    );
  });
}
