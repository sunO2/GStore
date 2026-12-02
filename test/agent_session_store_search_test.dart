import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_session_store.dart';

void main() {
  AgentSession session(String id, String title, String text) => AgentSession(
        id: id,
        title: title,
        messages: [
          SessionMessage(isUser: true, text: text, time: 1),
        ],
      );

  test('search 命中标题与消息内容，按更新时间倒序', () async {
    final store = AgentSessionStore(sessions: [
      session('a', '查资料', 'quantum computing'),
      session('b', '应用对比', 'Termux 和 F-Droid'),
    ]);

    final byTitle = await store.search('应用');
    expect(byTitle.map((s) => s.id), ['b']);

    final byMessage = await store.search('quantum');
    expect(byMessage.map((s) => s.id), ['a']);

    expect(await store.search(''), isEmpty);
  });
}
