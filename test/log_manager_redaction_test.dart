import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/logger/LogManager.dart';

/// 日志写入期脱敏：内存 logs / logsStream / 导出都不应出现 Cookie、
/// Authorization、password、URL token 的原文。

const _secrets = <String>[
  'SUPER_SECRET',
  'TOPSECRET',
  'sid=ABC',
  'p@ss',
  'QUERY',
];

/// 单例是全局的：每个用例先清空，结束后再清空（addTearDown）。
LogManager _freshLogger() {
  final logger = LogManager.instance;
  logger.clear();
  addTearDown(logger.clear);
  return logger;
}

void main() {
  group('LogManager 写入期脱敏', () {
    test('message 中的 Cookie 原文不会进入内存日志', () {
      final logger = _freshLogger();

      logger.info('Cookie: sid=SUPER_SECRET');

      final entry = logger.logs.last;
      expect(entry.message, isNot(contains('SUPER_SECRET')));
      // 键名保留，便于定位问题来源
      expect(entry.message.toLowerCase(), contains('cookie'));
      expect(logger.exportToText(), isNot(contains('SUPER_SECRET')));
      expect(logger.exportToJson(), isNot(contains('SUPER_SECRET')));
    });

    test('data 中的头/密码/URL token 在内存、导出与实时流中都被脱敏', () async {
      final logger = _freshLogger();

      final snapshots = <List<LogEntry>>[];
      final sub = logger.logsStream.listen(snapshots.add);
      addTearDown(sub.cancel);

      logger.info('HTTP 请求', data: {
        'headers': {
          'Authorization': 'Bearer TOPSECRET',
          'Cookie': 'sid=ABC',
        },
        'password': 'p@ss',
        'url': 'https://x.test/?token=QUERY',
      });

      // broadcast 流是异步投递，等事件到达
      await pumpEventQueue();
      expect(snapshots, isNotEmpty);

      final entry = logger.logs.last;
      final data = entry.data!;
      final json = logger.exportToJson();
      final text = logger.exportToText();
      final streamEntry = snapshots.last.last;

      // 1) 任何出口都不含原文
      for (final output in <String>[
        data.toString(),
        json,
        text,
        streamEntry.message,
        streamEntry.data.toString(),
        entry.toFormattedString(),
      ]) {
        for (final secret in _secrets) {
          expect(output, isNot(contains(secret)),
              reason: '“$secret” 泄漏到输出：$output');
        }
      }

      // 2) 结构与键名保留（方便排查“这里有一个 Cookie/Token”）
      expect(data.containsKey('headers'), isTrue);
      final headers = data['headers'] as Map;
      final headerKeys =
          headers.keys.map((k) => k.toString().toLowerCase()).toList();
      expect(headerKeys, containsAll(<String>['authorization', 'cookie']));
      expect(data.containsKey('password'), isTrue);
      expect(data.containsKey('url'), isTrue);

      // 3) 占位符可见
      expect(json, contains('redacted'));
      expect(text.toLowerCase(), contains('authorization'));
      expect(text.toLowerCase(), contains('cookie'));
      expect(streamEntry.data.toString(), contains('redacted'));

      // 4) 实时流快照与内存日志一致（写入时已脱敏，不是导出时补救）
      expect(streamEntry.data.toString(), data.toString());
    });

    test('普通日志保持原样', () {
      final logger = _freshLogger();

      logger.info('下载完成', data: {
        'app': 'GStore',
        'count': 3,
        'url': 'https://x.test/home',
      });

      final entry = logger.logs.last;
      expect(entry.message, '下载完成');
      expect(entry.data, {
        'app': 'GStore',
        'count': 3,
        'url': 'https://x.test/home',
      });
      expect(logger.exportToText(), contains('下载完成'));
      expect(logger.exportToText(), contains('https://x.test/home'));
    });

    test('data 为 null 时不报错也不影响 message', () {
      final logger = _freshLogger();

      logger.debug('无附加数据');

      final entry = logger.logs.last;
      expect(entry.data, isNull);
      expect(entry.message, '无附加数据');
    });
  });
}
