// 浏览器打开请求：跨分支传递 URL，消费后清空，监听者只处理一次。
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/browser/browser_open_requests.dart';

void main() {
  setUp(BrowserOpenRequests.clear);
  tearDown(BrowserOpenRequests.clear);

  test('push → consume 返回一次后清空', () {
    BrowserOpenRequests.push(const BrowserOpenRequest(
      url: 'https://example.com/a',
      title: 'example.com',
    ));
    expect(BrowserOpenRequests.pending?.url, 'https://example.com/a');

    final first = BrowserOpenRequests.consume();
    expect(first?.url, 'https://example.com/a');
    expect(first?.title, 'example.com');
    expect(BrowserOpenRequests.consume(), isNull);
  });

  test('监听者在 push 时被通知，消费后不再重复', () {
    var calls = 0;
    void listener() => calls++;
    BrowserOpenRequests.addListener(listener);
    addTearDown(() => BrowserOpenRequests.removeListener(listener));

    BrowserOpenRequests.push(
      const BrowserOpenRequest(url: 'https://example.com/b'),
    );
    expect(calls, 1);
    expect(BrowserOpenRequests.consume()?.url, 'https://example.com/b');
    // consume 清空会再触发一次通知，但再次 consume 为 null，不会重复打开。
    expect(BrowserOpenRequests.consume(), isNull);
  });

  test('后到的请求覆盖未消费请求', () {
    BrowserOpenRequests.push(
      const BrowserOpenRequest(url: 'https://example.com/1'),
    );
    BrowserOpenRequests.push(
      const BrowserOpenRequest(url: 'https://example.com/2'),
    );
    expect(BrowserOpenRequests.consume()?.url, 'https://example.com/2');
  });
}
