import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gstore/page/detail/readme_blocks.dart';

/// 异步预处理实现：生产环境走 `compute` isolate，测试可注入自定义实现。
typedef ReadmeAsyncPreparer = Future<ReadmePreparedDocument> Function(String raw);

/// README 预处理控制器：有界 LRU 缓存 + 单飞 + 短文本同步快路径。
///
/// 只缓存不可变的 [ReadmePreparedDocument]，不缓存 Widget 或 BuildContext。
class ReadmePreparationCache {
  ReadmePreparationCache({
    int maxEntries = 8,
    ReadmeAsyncPreparer? asyncPreparer,
  }) : assert(maxEntries > 0, 'maxEntries must be positive'),
       _maxEntries = maxEntries,
       // 公开命名参数为 asyncPreparer，字段为私有，无法使用 initializing formal。
       // ignore: prefer_initializing_formals
       _asyncPreparer = asyncPreparer;

  /// 进程级默认实例。
  static final ReadmePreparationCache instance = ReadmePreparationCache();

  /// 短文本阈值（默认 16KB）：`raw.length <= shortReadmeSyncThreshold` 时
  /// 可在 UI 线程同步准备，避免 isolate 调度与 loading 闪烁。
  static const int shortReadmeSyncThreshold = 16 * 1024;

  /// 空文档规范值，无需进入缓存或调用 preparer。
  static const ReadmePreparedDocument _emptyDocument = ReadmePreparedDocument(
    converted: '',
    chunks: <String>[],
  );

  final int _maxEntries;
  final ReadmeAsyncPreparer? _asyncPreparer;

  /// key 为 raw 原文（直接使用字符串相等，不存在 hash 碰撞误命中），
  /// 通过 remove + 重新插入维护 LRU 顺序（末尾为最近使用）。
  final Map<String, ReadmePreparedDocument> _cache =
      <String, ReadmePreparedDocument>{};

  /// 同一 raw 的进行中异步准备（单飞）。
  final Map<String, Future<ReadmePreparedDocument>> _inFlight =
      <String, Future<ReadmePreparedDocument>>{};

  /// 代际号：`clearForTest` 递增，防止旧 in-flight 结果写回新缓存。
  int _epoch = 0;

  int _prepareCallCount = 0;
  int _cacheHitCount = 0;

  static Future<ReadmePreparedDocument> _computePrepare(String raw) {
    return compute(prepareReadmeDocument, raw);
  }

  /// 若 raw 为空返回空文档；`raw.length <= shortReadmeSyncThreshold` 时
  /// 同步调用 [prepareReadmeDocument] 并纳入缓存；否则返回 null（调用方走 [prepare]）。
  ///
  /// 空 raw 直接短路，不计入 prepare / cacheHit 计数。
  ReadmePreparedDocument? prepareSyncIfSmall(String raw) {
    if (raw.isEmpty) return _emptyDocument;
    if (raw.length > shortReadmeSyncThreshold) return null;

    final cached = _lookup(raw);
    if (cached != null) {
      _cacheHitCount++;
      return cached;
    }
    final doc = _prepareSync(raw);
    return doc;
  }

  /// 异步准备：
  /// - 空 raw 返回空文档（不调用 preparer）；
  /// - 缓存命中直接复用；
  /// - 同一 raw 已有进行中的异步准备时返回同一个 Future（单飞）；
  /// - 短文本同步准备并缓存；
  /// - 长文本通过注入的 [ReadmeAsyncPreparer] 或 `compute(prepareReadmeDocument, raw)`。
  ///
  /// 失败不会写入缓存，且会清理进行中记录，调用方可重试。
  Future<ReadmePreparedDocument> prepare(String raw) {
    if (raw.isEmpty) return Future<ReadmePreparedDocument>.value(_emptyDocument);

    final cached = _lookup(raw);
    if (cached != null) {
      _cacheHitCount++;
      return Future<ReadmePreparedDocument>.value(cached);
    }

    final existing = _inFlight[raw];
    if (existing != null) return existing;

    if (raw.length <= shortReadmeSyncThreshold) {
      return Future<ReadmePreparedDocument>.value(_prepareSync(raw));
    }

    final epoch = _epoch;
    _prepareCallCount++;
    final completer = Completer<ReadmePreparedDocument>();
    final future = completer.future;
    _inFlight[raw] = future;
    _runAsync(raw, epoch, completer);
    return future;
  }

  /// 清空缓存、进行中单飞记录与测试计数，并递增代际号。
  ///
  /// 注意：旧代际仍在执行的异步准备完成后不会写回本实例缓存。
  /// 计数（[debugPrepareCallCount] / [debugCacheHitCount]）会一并清零。
  void clearForTest() {
    _epoch++;
    _cache.clear();
    _inFlight.clear();
    _prepareCallCount = 0;
    _cacheHitCount = 0;
  }

  /// 实际执行 preparer（非缓存命中、非单飞复用）的次数。
  @visibleForTesting
  int get debugPrepareCallCount => _prepareCallCount;

  /// 缓存命中次数（含 [prepareSyncIfSmall] 与 [prepare] 的缓存命中）。
  @visibleForTesting
  int get debugCacheHitCount => _cacheHitCount;

  ReadmePreparedDocument _prepareSync(String raw) {
    _prepareCallCount++;
    final doc = prepareReadmeDocument(raw);
    _store(raw, doc);
    return doc;
  }

  void _runAsync(
    String raw,
    int epoch,
    Completer<ReadmePreparedDocument> completer,
  ) {
    Future<ReadmePreparedDocument>.sync(() {
      final preparer = _asyncPreparer ?? _computePrepare;
      return preparer(raw);
    }).then(
      (doc) {
        if (epoch == _epoch) {
          _inFlight.remove(raw);
          _store(raw, doc);
        }
        if (!completer.isCompleted) completer.complete(doc);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (epoch == _epoch) {
          _inFlight.remove(raw);
        }
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    );
  }

  ReadmePreparedDocument? _lookup(String raw) {
    final existing = _cache.remove(raw);
    if (existing == null) return null;
    // 重新插入到末尾，标记为最近使用。
    _cache[raw] = existing;
    return existing;
  }

  void _store(String raw, ReadmePreparedDocument doc) {
    _cache.remove(raw);
    _cache[raw] = doc;
    while (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}
