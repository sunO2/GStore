import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_share_intent.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  const platformChannel = MethodChannel(DownloadShareIntent.channelName);

  setUp(() {
    DownloadShareIntent.streamOverride = null;
    DownloadShareIntent.resetForTesting();
  });

  tearDown(() {
    DownloadShareIntent.streamOverride = null;
    DownloadShareIntent.resetForTesting();
    messenger.setMockMethodCallHandler(platformChannel, null);
  });

  test('streamOverride 返回该流并支持多订阅与独立取消', () async {
    final controller = StreamController<String>.broadcast();
    addTearDown(controller.close);
    DownloadShareIntent.streamOverride = controller.stream;

    final first = <String>[];
    final second = <String>[];
    final sub1 = DownloadShareIntent.watch().listen(first.add);
    final sub2 = DownloadShareIntent.watch().listen(second.add);

    controller.add('https://example.com/a');
    await pumpEventQueue();
    expect(first, ['https://example.com/a']);
    expect(second, ['https://example.com/a']);

    await sub1.cancel();
    controller.add('http://example.com/b');
    await pumpEventQueue();
    expect(first, ['https://example.com/a']);
    expect(second, ['https://example.com/a', 'http://example.com/b']);

    await sub2.cancel();
    controller.add('https://example.com/c');
    await pumpEventQueue();
    expect(second, hasLength(2));
  });

  test('默认通道广播流过滤非 http(s) 与平台异常，并支持多订阅', () async {
    var listenCalls = 0;
    messenger.setMockMethodCallHandler(platformChannel, (call) async {
      if (call.method == 'listen') listenCalls++;
      return null;
    });

    final received = <String>[];
    final second = <String>[];
    final sub1 = DownloadShareIntent.watch().listen(received.add);
    final sub2 = DownloadShareIntent.watch().listen(second.add);
    await pumpEventQueue();
    expect(listenCalls, 1);

    Future<void> pushSuccess(Object? event) async {
      await messenger.handlePlatformMessage(
        DownloadShareIntent.channelName,
        codec.encodeSuccessEnvelope(event),
        (_) {},
      );
    }

    await pushSuccess('https://example.com/download?x=1');
    await pushSuccess('ftp://example.com/ignored');
    await pushSuccess(123);
    // 平台异常静默降级，不终止流
    await messenger.handlePlatformMessage(
      DownloadShareIntent.channelName,
      codec.encodeErrorEnvelope(code: 'E', message: 'boom'),
      (_) {},
    );
    await pushSuccess('http://example.com/second');
    await pumpEventQueue();

    expect(received, [
      'https://example.com/download?x=1',
      'http://example.com/second',
    ]);
    expect(second, received);

    await sub1.cancel();
    await sub2.cancel();
  });

  test('自定义 channelName 与契约一致', () {
    expect(DownloadShareIntent.channelName, 'gstore/download_add_intent');
  });
}
