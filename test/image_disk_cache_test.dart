import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/image/image_disk_cache.dart';

void main() {
  late Directory dir;
  late ImageDiskCache cache;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('imgcache');
    cache = ImageDiskCache(directory: dir);
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  const urlA = 'https://example.com/a.png';
  const urlB = 'https://example.com/b.png';
  const urlC = 'https://example.com/c.png';
  final bytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]);

  test('put 后 get 命中（同实例）', () async {
    await cache.put(urlA, bytes);

    final result = await cache.get(urlA);

    expect(result, bytes);
  });

  test('同目录新建实例 → get 仍命中（跨实例磁盘持久化）', () async {
    await cache.put(urlA, bytes);

    final another = ImageDiskCache(directory: dir);
    final result = await another.get(urlA);

    expect(result, bytes);
  });

  test('未 put 的 key → null', () async {
    final result = await cache.get(urlA);

    expect(result, isNull);
  });

  test('TTL 过期（ttl: Duration.zero）→ null', () async {
    final zeroCache = ImageDiskCache(directory: dir, ttl: Duration.zero);
    await zeroCache.put(urlA, bytes);

    final result = await zeroCache.get(urlA);

    expect(result, isNull);
  });

  test('TTL 过期（手动改文件 mtime 到过去）→ null 且文件被删', () async {
    await cache.put(urlA, bytes);
    final file = dir.listSync().whereType<File>().single;
    await file.setLastModified(
      DateTime.now().subtract(const Duration(days: 8)),
    );

    final result = await cache.get(urlA);

    expect(result, isNull);
    expect(file.existsSync(), isFalse, reason: '过期文件应被删除');
  });

  test('clear → 全空', () async {
    await cache.put(urlA, bytes);
    await cache.put(urlB, bytes);

    await cache.clear();

    expect(await cache.get(urlA), isNull);
    expect(await cache.get(urlB), isNull);
  });

  test('目录不存在（已删除）→ get null 不抛异常', () async {
    await dir.delete(recursive: true);

    final result = await cache.get(urlA);

    expect(result, isNull);
  });

  test('默认容量上限为 200MB / 500 文件', () {
    expect(ImageDiskCache.defaultMaxBytes, 200 * 1024 * 1024);
    expect(ImageDiskCache.defaultMaxFiles, 500);
    expect(cache.maxBytes, ImageDiskCache.defaultMaxBytes);
    expect(cache.maxFiles, ImageDiskCache.defaultMaxFiles);
  });

  test('超过 maxBytes 时按 modified 淘汰最旧文件', () async {
    final limited = ImageDiskCache(directory: dir, maxBytes: 16);
    final chunk = Uint8List(8);

    await limited.put(urlA, chunk);
    await _ageAllFiles(dir, const Duration(minutes: 3));
    await limited.put(urlB, chunk);
    await _ageAllFiles(dir, const Duration(minutes: 1));
    await limited.put(urlC, chunk);

    expect(await limited.get(urlA), isNull, reason: '最旧文件应被淘汰');
    expect(await limited.get(urlB), chunk);
    expect(await limited.get(urlC), chunk);
    final remaining = dir.listSync().whereType<File>().toList();
    expect(remaining.length, 2);
    var totalSize = 0;
    for (final file in remaining) {
      totalSize += await file.length();
    }
    expect(totalSize, lessThanOrEqualTo(16));
  });

  test('超过 maxFiles 时按 modified 淘汰最旧文件', () async {
    final limited = ImageDiskCache(directory: dir, maxFiles: 2);
    final chunk = Uint8List.fromList([1, 2, 3]);

    await limited.put(urlA, chunk);
    await _ageAllFiles(dir, const Duration(minutes: 3));
    await limited.put(urlB, chunk);
    await _ageAllFiles(dir, const Duration(minutes: 1));
    await limited.put(urlC, chunk);

    expect(await limited.get(urlA), isNull, reason: '最旧文件应被淘汰');
    expect(await limited.get(urlB), chunk);
    expect(await limited.get(urlC), chunk);
    expect(dir.listSync().whereType<File>().length, 2);
  });

  test('单条超过 maxBytes 时不保留文件且不影响已有条目', () async {
    final limited = ImageDiskCache(directory: dir, maxBytes: 8);
    await limited.put(urlA, Uint8List(4));
    await limited.put(urlB, Uint8List(9));

    expect(await limited.get(urlB), isNull, reason: '超大单条不应缓存');
    expect(await limited.get(urlA), Uint8List(4));

    // 同 URL 旧值被超大新值替换时也应移除。
    await limited.put(urlA, Uint8List(9));
    expect(await limited.get(urlA), isNull);
  });

  test('maxBytes/maxFiles 为 0 时不保留缓存', () async {
    final zeroBytes = ImageDiskCache(directory: dir, maxBytes: 0);
    await zeroBytes.put(urlA, bytes);
    expect(await zeroBytes.get(urlA), isNull);

    final zeroFiles = ImageDiskCache(directory: dir, maxFiles: 0);
    await zeroFiles.put(urlA, bytes);
    expect(await zeroFiles.get(urlA), isNull);
  });
}

Future<void> _ageAllFiles(Directory dir, Duration age) async {
  final target = DateTime.now().subtract(age);
  for (final entity in dir.listSync()) {
    if (entity is File) {
      await entity.setLastModified(target);
    }
  }
}
