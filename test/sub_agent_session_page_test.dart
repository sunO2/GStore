// 子 Agent 会话查看页：完整消息用正常聊天列表渲染，缺失会话给出空态。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/page/agent/sub_agent_session_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AgentSession buildSession() {
    return AgentSession(
      id: 'ses_child_1',
      title: '调研子会话',
      ownerModule: 'assistant.subagent',
      ownerInstance: 'task:1',
      profileId: 'assistant.subagent.researcher',
      messages: [
        SessionMessage(isUser: true, text: '查一下 Genkit 工具调用', seq: 0),
        SessionMessage(
          isUser: false,
          text: '结论：先定义 tool，再在 generate 里传 toolNames。',
          reasoning: '先回忆文档结构',
          seq: 1,
        ),
        SessionMessage(
          isUser: false,
          text: '已搜索',
          isToolResult: true,
          toolType: 'webSearch',
          toolStatus: 'done',
          toolDetail: 'Genkit 工具调用',
          toolName: 'webSearch',
          toolResult: '搜索结果正文',
          seq: 2,
        ),
      ],
    );
  }

  testWidgets('用聊天列表渲染子会话的用户/助手/工具消息', (tester) async {
    final session = buildSession();
    await tester.pumpWidget(MaterialApp(
      home: SubAgentSessionPage(
        sessionId: session.id,
        session: session,
        store: AgentSessionStore(sessions: [session]),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('调研子会话'), findsOneWidget);
    expect(find.text('查一下 Genkit 工具调用'), findsOneWidget);
    expect(find.textContaining('先定义 tool'), findsOneWidget);
    expect(find.text('子 Agent 执行记录 · 只读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('会话不存在时显示空态而不崩溃', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: SubAgentSessionPage(
        sessionId: 'ses_missing',
        store: AgentSessionStore(sessions: const []),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('子 Agent 会话不存在或已删除'), findsOneWidget);
    expect(find.textContaining('ses_missing'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('live 模式轮询 store，运行中增量消息自动出现', (tester) async {
    final session = buildSession();
    final store = AgentSessionStore(sessions: [session]);
    await tester.pumpWidget(MaterialApp(
      home: SubAgentSessionPage(
        sessionId: session.id,
        session: session,
        store: store,
        live: true,
      ),
    ));
    await tester.pump();
    expect(find.text('查一下 Genkit 工具调用'), findsOneWidget);
    expect(find.text('运行中新增的中间结论'), findsNothing);

    session.messages.add(SessionMessage(
      isUser: false,
      text: '运行中新增的中间结论',
      seq: 3,
    ));
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.text('运行中新增的中间结论'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
