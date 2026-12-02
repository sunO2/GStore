import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_page_chat_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebPageChatStore.instance.debugReset();
  });

  test('保存后能按标签页恢复对话', () async {
    await WebPageChatStore.instance.save(
      7,
      const WebPageChatSession(
        url: 'https://example.com/a',
        title: '示例页面',
        messages: [
          WebPageChatMessage(text: '总结这个页面', fromUser: true),
          WebPageChatMessage(text: '要点一', fromUser: false),
          WebPageChatMessage(text: '没有拿到回复', fromUser: false, isError: true),
        ],
      ),
    );

    final session = await WebPageChatStore.instance.load(7);
    expect(session, isNotNull);
    expect(session!.url, 'https://example.com/a');
    expect(session.title, '示例页面');
    expect(session.messages, hasLength(3));
    expect(session.messages[0].fromUser, isTrue);
    expect(session.messages[1].text, '要点一');
    expect(session.messages[2].isError, isTrue);

    // 其它标签页互不影响。
    expect(await WebPageChatStore.instance.load(8), isNull);
  });

  test('不同标签页各自独立', () async {
    await WebPageChatStore.instance.save(
      1,
      const WebPageChatSession(
        url: 'https://a.com',
        title: 'A',
        messages: [WebPageChatMessage(text: 'a', fromUser: true)],
      ),
    );
    await WebPageChatStore.instance.save(
      2,
      const WebPageChatSession(
        url: 'https://b.com',
        title: 'B',
        messages: [WebPageChatMessage(text: 'b', fromUser: true)],
      ),
    );

    expect((await WebPageChatStore.instance.load(1))!.messages.single.text, 'a');
    expect((await WebPageChatStore.instance.load(2))!.messages.single.text, 'b');
  });

  test('统一会话完整保留，不再按 60 条裁剪', () async {
    await WebPageChatStore.instance.save(
      3,
      WebPageChatSession(
        url: 'https://a.com',
        title: 'A',
        messages: [
          for (var i = 0; i < WebPageChatStore.maxMessages + 5; i++)
            WebPageChatMessage(text: 'm$i', fromUser: i.isEven),
        ],
      ),
    );

    final session = await WebPageChatStore.instance.load(3);
    expect(session!.messages, hasLength(WebPageChatStore.maxMessages + 5));
    expect(session.messages.first.text, 'm0');
  });

  test('remove / retainOnly / clearAll 清理会话', () async {
    for (final id in [1, 2, 3]) {
      await WebPageChatStore.instance.save(
        id,
        WebPageChatSession(
          url: 'https://$id.com',
          title: '$id',
          messages: [WebPageChatMessage(text: '$id', fromUser: true)],
        ),
      );
    }

    await WebPageChatStore.instance.remove(1);
    expect(await WebPageChatStore.instance.load(1), isNull);

    await WebPageChatStore.instance.retainOnly([2]);
    expect(await WebPageChatStore.instance.load(2), isNotNull);
    expect(await WebPageChatStore.instance.load(3), isNull);

    await WebPageChatStore.instance.clearAll();
    expect(await WebPageChatStore.instance.load(2), isNull);
  });

  test('tabId 0 不落盘', () async {
    await WebPageChatStore.instance.save(
      0,
      const WebPageChatSession(
        url: 'https://a.com',
        title: 'A',
        messages: [WebPageChatMessage(text: 'a', fromUser: true)],
      ),
    );
    expect(await WebPageChatStore.instance.load(0), isNull);
  });
}
