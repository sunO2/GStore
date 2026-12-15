import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/image/image_byte_cache.dart';

void main() {
  group('ImageByteCache', () {
    Uint8List bytesOf(int seed) =>
        Uint8List.fromList([seed, seed + 1, seed + 2]);

    test('put then get returns the same bytes', () {
      final cache = ImageByteCache();
      final bytes = bytesOf(1);
      cache.put('a', bytes);
      expect(cache.get('a'), same(bytes));
    });

    test('get on missing key returns null', () {
      final cache = ImageByteCache();
      expect(cache.get('nope'), isNull);
    });

    test('get refreshes LRU order (MRU semantics)', () {
      final cache = ImageByteCache(maximumEntries: 3);
      cache.put('A', bytesOf(1));
      cache.put('B', bytesOf(2));
      cache.put('C', bytesOf(3));
      // A is now most recently used.
      expect(cache.get('A'), isNotNull);
      // Adding D must evict B (least recently used), not A.
      cache.put('D', bytesOf(4));
      expect(cache.get('A'), isNotNull, reason: 'A was touched, must survive');
      expect(cache.get('B'), isNull, reason: 'B was least recently used');
      expect(cache.get('C'), isNotNull);
      expect(cache.get('D'), isNotNull);
    });

    test('put overflow evicts the least recently used entry', () {
      final cache = ImageByteCache(maximumEntries: 2);
      cache.put('A', bytesOf(1));
      cache.put('B', bytesOf(2));
      cache.put('C', bytesOf(3));
      expect(cache.length, 2);
      expect(cache.get('A'), isNull);
      expect(cache.get('B'), isNotNull);
      expect(cache.get('C'), isNotNull);
    });

    test('put existing key updates bytes and moves to MRU', () {
      final cache = ImageByteCache(maximumEntries: 2);
      cache.put('A', bytesOf(1));
      cache.put('B', bytesOf(2));
      // Update A: makes it MRU so C evicts B.
      final newA = bytesOf(9);
      cache.put('A', newA);
      cache.put('C', bytesOf(3));
      expect(cache.get('A'), same(newA));
      expect(cache.get('B'), isNull);
      expect(cache.get('C'), isNotNull);
    });

    test('remove returns true for existing key and removes it', () {
      final cache = ImageByteCache();
      cache.put('A', bytesOf(1));
      expect(cache.remove('A'), isTrue);
      expect(cache.get('A'), isNull);
      expect(cache.length, 0);
    });

    test('remove returns false for missing key', () {
      final cache = ImageByteCache();
      expect(cache.remove('missing'), isFalse);
    });

    test('clear empties the cache', () {
      final cache = ImageByteCache();
      cache.put('A', bytesOf(1));
      cache.put('B', bytesOf(2));
      cache.clear();
      expect(cache.length, 0);
      expect(cache.keys, isEmpty);
      expect(cache.get('A'), isNull);
      expect(cache.get('B'), isNull);
    });

    test('length and keys reflect current contents', () {
      final cache = ImageByteCache(maximumEntries: 3);
      expect(cache.length, 0);
      cache.put('A', bytesOf(1));
      cache.put('B', bytesOf(2));
      expect(cache.length, 2);
      expect(cache.keys.toSet(), {'A', 'B'});
    });

    test('maximumEntries=0 keeps no entries (length always 0)', () {
      final cache = ImageByteCache(maximumEntries: 0);
      cache.put('A', bytesOf(1));
      expect(cache.length, 0);
      expect(cache.get('A'), isNull);
      expect(cache.keys, isEmpty);
    });

    test('maximumEntries<0 keeps no entries (length always 0)', () {
      final cache = ImageByteCache(maximumEntries: -1);
      cache.put('A', bytesOf(1));
      expect(cache.length, 0);
      expect(cache.get('A'), isNull);
    });

    test('default maxBytes is 32MB', () {
      expect(ImageByteCache().maxBytes, 32 * 1024 * 1024);
      expect(ImageByteCache().totalBytes, 0);
    });

    test('single entry larger than maxBytes is not cached', () {
      final cache = ImageByteCache(maximumEntries: 10, maxBytes: 4);
      cache.put('big', Uint8List(5));
      expect(cache.get('big'), isNull);
      expect(cache.length, 0);
      expect(cache.totalBytes, 0);

      // 同 key 更新为超大条目时旧值也应被移除。
      cache.put('A', Uint8List(2));
      expect(cache.totalBytes, 2);
      cache.put('A', Uint8List(5));
      expect(cache.get('A'), isNull);
      expect(cache.length, 0);
      expect(cache.totalBytes, 0);
    });

    test('multiple entries are evicted by total byte limit (LRU)', () {
      final cache = ImageByteCache(maximumEntries: 100, maxBytes: 10);
      cache.put('A', Uint8List(4));
      cache.put('B', Uint8List(4));
      expect(cache.totalBytes, 8);

      cache.put('C', Uint8List(4));
      expect(cache.get('A'), isNull, reason: 'A is oldest and over byte limit');
      expect(cache.get('B'), isNotNull);
      expect(cache.get('C'), isNotNull);
      expect(cache.length, 2);
      expect(cache.totalBytes, 8);
    });

    test('hit refreshes LRU order under byte limit', () {
      final cache = ImageByteCache(maximumEntries: 100, maxBytes: 9);
      cache.put('A', Uint8List(3));
      cache.put('B', Uint8List(3));
      cache.put('C', Uint8List(3));
      expect(cache.totalBytes, 9);

      // 命中 A 后 A 变为 MRU，字节数不变。
      expect(cache.get('A'), isNotNull);
      expect(cache.totalBytes, 9);

      cache.put('D', Uint8List(3));
      expect(cache.get('B'), isNull, reason: 'B is now least recently used');
      expect(cache.get('A'), isNotNull);
      expect(cache.get('C'), isNotNull);
      expect(cache.get('D'), isNotNull);
      expect(cache.totalBytes, 9);
    });

    test('updating existing key adjusts total bytes and keeps both limits', () {
      final cache = ImageByteCache(maximumEntries: 10, maxBytes: 8);
      cache.put('A', Uint8List(6));
      cache.put('B', Uint8List(2));
      expect(cache.totalBytes, 8);

      // A 缩小后腾出空间，C 可以与 A/B 共存。
      cache.put('A', Uint8List(2));
      cache.put('C', Uint8List(4));
      expect(cache.get('A'), isNotNull);
      expect(cache.get('B'), isNotNull);
      expect(cache.get('C'), isNotNull);
      expect(cache.totalBytes, 8);
    });

    test('remove and clear keep totalBytes accurate', () {
      final cache = ImageByteCache(maximumEntries: 10, maxBytes: 100);
      cache.put('A', Uint8List(4));
      cache.put('B', Uint8List(5));
      expect(cache.totalBytes, 9);

      expect(cache.remove('A'), isTrue);
      expect(cache.totalBytes, 5);

      cache.clear();
      expect(cache.length, 0);
      expect(cache.totalBytes, 0);
    });

    test('maxBytes=0 or negative disables cache', () {
      for (final maxBytes in [0, -1]) {
        final cache = ImageByteCache(maxBytes: maxBytes);
        cache.put('A', Uint8List(1));
        expect(cache.length, 0);
        expect(cache.totalBytes, 0);
        expect(cache.get('A'), isNull);
        expect(cache.keys, isEmpty);
      }
    });
  });
}
