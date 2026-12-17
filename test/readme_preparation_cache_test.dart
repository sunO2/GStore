import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/detail/readme_blocks.dart';
import 'package:gstore/page/detail/readme_preparation_cache.dart';

/// 构造长度超过短文本阈值的 raw（避免在常量位置构造大字符串）。
String _longRaw([String unit = 'a']) {
  return List<String>.filled(
    ReadmePreparationCache.shortReadmeSyncThreshold + 1,
    unit,
  ).join();
}

ReadmePreparedDocument _doc(String converted) {
  return ReadmePreparedDocument(converted: converted, chunks: <String>[converted]);
}

void main() {
  group('ReadmePreparationCache', () {
    test('空串：同步与异步均返回空文档且不调用 preparer', () async {
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (raw) async {
          asyncCalls++;
          return _doc(raw);
        },
      );

      expect(ReadmePreparationCache.shortReadmeSyncThreshold, 16 * 1024);

      final syncDoc = cache.prepareSyncIfSmall('');
      expect(syncDoc, isNotNull);
      expect(syncDoc!.converted, '');
      expect(syncDoc.chunks, isEmpty);

      final asyncDoc = await cache.prepare('');
      expect(asyncDoc.converted, '');
      expect(asyncDoc.chunks, isEmpty);

      expect(asyncCalls, 0);
      expect(cache.debugPrepareCallCount, 0);
      expect(cache.debugCacheHitCount, 0);
    });

    test('短文本同步快路径 preparer 不参与，第二次命中缓存', () async {
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (raw) async {
          asyncCalls++;
          return _doc(raw);
        },
      );
      const raw = 'hello readme';

      final first = cache.prepareSyncIfSmall(raw);
      expect(first, isNotNull);
      expect(first!.converted, raw);
      expect(first.chunks.join(), first.converted);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);
      expect(asyncCalls, 0);

      // 同步再次读取：缓存命中，不再真正执行 prepare。
      final second = cache.prepareSyncIfSmall(raw);
      expect(identical(second, first), isTrue);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 1);

      // 异步入口同样复用缓存。
      final third = await cache.prepare(raw);
      expect(identical(third, first), isTrue);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 2);
      expect(asyncCalls, 0);
    });

    test('短文本直接通过 prepare 走同步准备并缓存', () async {
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (raw) async {
          asyncCalls++;
          return _doc(raw);
        },
      );
      const raw = 'short body';

      final prepared = await cache.prepare(raw);
      expect(prepared.converted, raw);
      expect(prepared.chunks.join(), prepared.converted);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);
      expect(asyncCalls, 0);

      final sync = cache.prepareSyncIfSmall(raw);
      expect(identical(sync, prepared), isTrue);
      expect(cache.debugCacheHitCount, 1);
      expect(cache.debugPrepareCallCount, 1);
    });

    test('超过阈值的 raw：prepareSyncIfSmall 返回 null，prepare 走 asyncPreparer', () async {
      final raw = _longRaw();
      expect(raw.length, greaterThan(ReadmePreparationCache.shortReadmeSyncThreshold));

      final received = <String>[];
      final cache = ReadmePreparationCache(
        asyncPreparer: (input) async {
          received.add(input);
          return _doc('converted:${input.length}');
        },
      );

      expect(cache.prepareSyncIfSmall(raw), isNull);
      expect(cache.debugPrepareCallCount, 0);

      final doc = await cache.prepare(raw);
      expect(doc.converted, 'converted:${raw.length}');
      expect(received, <String>[raw]);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);

      // 完成后进入缓存，再次 prepare 不再调用 asyncPreparer。
      final cached = await cache.prepare(raw);
      expect(identical(cached, doc), isTrue);
      expect(received.length, 1);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 1);
    });

    test('阈值边界（length == shortReadmeSyncThreshold）走同步快路径', () {
      final raw = List<String>.filled(
        ReadmePreparationCache.shortReadmeSyncThreshold,
        'b',
      ).join();
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (raw) async {
          asyncCalls++;
          return _doc(raw);
        },
      );

      final doc = cache.prepareSyncIfSmall(raw);
      expect(doc, isNotNull);
      expect(doc!.converted, raw);
      expect(asyncCalls, 0);
      expect(cache.debugPrepareCallCount, 1);
    });

    test('LRU：超过 maxEntries 淘汰最久未使用项，命中会更新最近使用顺序', () {
      final cache = ReadmePreparationCache(maxEntries: 2);

      cache.prepareSyncIfSmall('doc-a');
      expect(cache.debugPrepareCallCount, 1);
      cache.prepareSyncIfSmall('doc-b');
      expect(cache.debugPrepareCallCount, 2);
      expect(cache.debugCacheHitCount, 0);

      // 访问 a，使顺序变为：b（最旧）、a（最新）。
      expect(cache.prepareSyncIfSmall('doc-a'), isNotNull);
      expect(cache.debugCacheHitCount, 1);

      // 插入 c，淘汰最旧的 b。
      cache.prepareSyncIfSmall('doc-c');
      expect(cache.debugPrepareCallCount, 3);
      expect(cache.debugCacheHitCount, 1);

      // a 和 c 仍在缓存。
      expect(cache.prepareSyncIfSmall('doc-a'), isNotNull);
      expect(cache.prepareSyncIfSmall('doc-c'), isNotNull);
      expect(cache.debugPrepareCallCount, 3);
      expect(cache.debugCacheHitCount, 3);

      // b 已被淘汰，需要重新准备；此时最旧的 a 被淘汰。
      cache.prepareSyncIfSmall('doc-b');
      expect(cache.debugPrepareCallCount, 4);
      expect(cache.debugCacheHitCount, 3);

      // c 仍命中，a 已被淘汰需要重新准备。
      expect(cache.prepareSyncIfSmall('doc-c'), isNotNull);
      expect(cache.debugCacheHitCount, 4);
      cache.prepareSyncIfSmall('doc-a');
      expect(cache.debugPrepareCallCount, 5);
    });

    test('LRU 默认容量为 8', () {
      final cache = ReadmePreparationCache();
      for (var i = 0; i < 8; i++) {
        cache.prepareSyncIfSmall('doc-$i');
      }
      expect(cache.debugPrepareCallCount, 8);
      expect(cache.debugCacheHitCount, 0);

      // 8 项仍全部命中。
      for (var i = 0; i < 8; i++) {
        expect(cache.prepareSyncIfSmall('doc-$i'), isNotNull);
      }
      expect(cache.debugCacheHitCount, 8);
      expect(cache.debugPrepareCallCount, 8);

      // 插入第 9 项，淘汰最旧的 doc-0。
      cache.prepareSyncIfSmall('doc-8');
      expect(cache.debugPrepareCallCount, 9);
      expect(cache.prepareSyncIfSmall('doc-0'), isNotNull);
      expect(cache.debugPrepareCallCount, 10);
      expect(cache.debugCacheHitCount, 8);
    });

    test('单飞：同一 raw 并发 prepare 只调用一次 asyncPreparer 并返回同一 Future', () async {
      final raw = _longRaw();
      final completers = <Completer<ReadmePreparedDocument>>[];
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (input) {
          asyncCalls++;
          final completer = Completer<ReadmePreparedDocument>();
          completers.add(completer);
          return completer.future;
        },
      );

      final future1 = cache.prepare(raw);
      final future2 = cache.prepare(raw);
      final future3 = cache.prepare(raw);

      expect(asyncCalls, 1);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);
      expect(identical(future1, future2), isTrue);
      expect(identical(future2, future3), isTrue);

      final expected = _doc('async-result');
      completers.single.complete(expected);

      final results = await Future.wait<ReadmePreparedDocument>(<Future<ReadmePreparedDocument>>[
        future1,
        future2,
        future3,
      ]);
      expect(results.length, 3);
      for (final result in results) {
        expect(identical(result, expected), isTrue);
      }
      expect(asyncCalls, 1);
      expect(cache.debugPrepareCallCount, 1);
      expect(completers.length, 1);
    });

    test('失败不缓存也不残留进行中记录，可重试成功', () async {
      final raw = _longRaw();
      var asyncCalls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (input) async {
          asyncCalls++;
          if (asyncCalls == 1) {
            throw StateError('prepare failed');
          }
          return _doc('ok');
        },
      );

      await expectLater(cache.prepare(raw), throwsStateError);
      expect(asyncCalls, 1);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);

      // 重试会重新调用 asyncPreparer（未缓存失败，也未卡在旧 in-flight）。
      final doc = await cache.prepare(raw);
      expect(doc.converted, 'ok');
      expect(asyncCalls, 2);
      expect(cache.debugPrepareCallCount, 2);

      // 成功结果已缓存。
      final cached = await cache.prepare(raw);
      expect(identical(cached, doc), isTrue);
      expect(asyncCalls, 2);
      expect(cache.debugCacheHitCount, 1);
    });

    test('异步 preparer 同步抛出异常也能清理 in-flight 并允许重试', () async {
      final raw = _longRaw();
      var calls = 0;
      final cache = ReadmePreparationCache(
        asyncPreparer: (input) {
          calls++;
          if (calls == 1) {
            throw StateError('sync throw');
          }
          return Future<ReadmePreparedDocument>.value(_doc('retry-ok'));
        },
      );

      await expectLater(cache.prepare(raw), throwsStateError);
      final doc = await cache.prepare(raw);
      expect(doc.converted, 'retry-ok');
      expect(calls, 2);
    });

    test('不同 raw 的异步准备可并行，首个完成不影响另一个', () async {
      final rawA = _longRaw('x');
      final rawB = _longRaw('y');
      final pending = <String, Completer<ReadmePreparedDocument>>{};
      var calls = 0;

      final cache = ReadmePreparationCache(
        asyncPreparer: (input) {
          calls++;
          final completer = Completer<ReadmePreparedDocument>();
          pending[input] = completer;
          return completer.future;
        },
      );

      final futureA = cache.prepare(rawA);
      final futureB = cache.prepare(rawB);
      expect(calls, 2);
      expect(cache.debugPrepareCallCount, 2);
      expect(pending.length, 2);

      final docA = _doc('A');
      pending[rawA]!.complete(docA);
      expect(identical(await futureA, docA), isTrue);
      expect(pending[rawB]!.isCompleted, isFalse);

      final docB = _doc('B');
      pending[rawB]!.complete(docB);
      expect(identical(await futureB, docB), isTrue);
      expect(calls, 2);
    });

    test('clearForTest 清空缓存与计数，再次准备会重新执行', () async {
      const raw = 'cache me';
      final cache = ReadmePreparationCache();

      final first = cache.prepareSyncIfSmall(raw);
      expect(first, isNotNull);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);

      cache.clearForTest();
      expect(cache.debugPrepareCallCount, 0);
      expect(cache.debugCacheHitCount, 0);

      // 缓存已清空：重新执行 prepare 且计数从 0 重新累计。
      final second = cache.prepareSyncIfSmall(raw);
      expect(second, isNotNull);
      expect(identical(second, first), isFalse);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 0);
    });

    test('clearForTest 后旧 in-flight 结果不得写回新缓存/覆盖新单飞', () async {
      final raw = _longRaw();
      final completers = <Completer<ReadmePreparedDocument>>[];
      var calls = 0;

      final cache = ReadmePreparationCache(
        asyncPreparer: (input) {
          calls++;
          final completer = Completer<ReadmePreparedDocument>();
          completers.add(completer);
          return completer.future;
        },
      );

      final oldFuture = cache.prepare(raw);
      expect(calls, 1);
      expect(completers.length, 1);

      cache.clearForTest();
      expect(cache.debugPrepareCallCount, 0);
      expect(cache.debugCacheHitCount, 0);

      // 新代际重新发起同一 raw 的准备。
      final newFuture = cache.prepare(raw);
      expect(calls, 2);
      expect(completers.length, 2);
      expect(identical(oldFuture, newFuture), isFalse);
      expect(cache.debugPrepareCallCount, 1);

      // 旧代际完成：调用方仍能拿到旧结果，但不得污染新缓存与新 in-flight。
      final oldDoc = _doc('old-doc');
      completers[0].complete(oldDoc);
      expect(identical(await oldFuture, oldDoc), isTrue);

      // 新代际仍在进行中，仍返回同一个新 Future（未被旧结果命中/覆盖）。
      final stillNewFuture = cache.prepare(raw);
      expect(identical(stillNewFuture, newFuture), isTrue);
      expect(calls, 2);
      expect(cache.debugCacheHitCount, 0);

      final newDoc = _doc('new-doc');
      completers[1].complete(newDoc);
      expect(identical(await newFuture, newDoc), isTrue);

      // 新结果已缓存，命中返回 newDoc 而非 oldDoc。
      final cached = await cache.prepare(raw);
      expect(identical(cached, newDoc), isTrue);
      expect(cache.debugPrepareCallCount, 1);
      expect(cache.debugCacheHitCount, 1);
      expect(calls, 2);
    });
  });
}
