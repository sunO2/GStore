import 'dart:collection';
import 'dart:typed_data';

/// 图片字节 LRU 内存缓存。
///
/// 基于 [LinkedHashMap]（插入序）手写 LRU：读取/更新命中项时会先移除再重新
/// 插入，使其移动到 MRU 位置；同时受 [maximumEntries] 与 [maxBytes] 约束，
/// 超限时按最久未使用（最旧）顺序淘汰，直到两个上限都满足。
///
/// [maximumEntries] <= 0 或 [maxBytes] <= 0 时，缓存不持有任何条目
/// （[length] 恒为 0，[get] 永远返回 null），即视为禁用缓存。
/// 单条字节数超过 [maxBytes] 时不会缓存该条目（若同 key 已有旧值也会移除）。
class ImageByteCache {
  ImageByteCache({
    this.maximumEntries = 100,
    this.maxBytes = defaultMaxBytes,
  });

  /// 默认总字节上限：32MB。
  static const int defaultMaxBytes = 32 * 1024 * 1024;

  /// 最大缓存条目数。<= 0 表示禁用缓存（不持有任何条目）。
  final int maximumEntries;

  /// 最大缓存总字节数。<= 0 表示禁用缓存。
  final int maxBytes;

  final LinkedHashMap<String, Uint8List> _map =
      LinkedHashMap<String, Uint8List>();

  int _totalBytes = 0;

  /// 当前缓存条目数。
  int get length => _map.length;

  /// 当前缓存占用的总字节数。
  int get totalBytes => _totalBytes;

  /// 当前缓存中的所有 key（按最近使用到最久未使用排序）。
  Iterable<String> get keys => _map.keys;

  bool get _disabled => maximumEntries <= 0 || maxBytes <= 0;

  /// 读取 [key] 对应的字节；命中时移动到 MRU，未命中返回 null。
  Uint8List? get(String key) {
    final bytes = _map.remove(key);
    if (bytes == null) return null;
    _map[key] = bytes;
    return bytes;
  }

  /// 写入/更新 [key] 对应字节并移动到 MRU；超出 [maximumEntries] 或
  /// [maxBytes] 时淘汰最久未用项。
  ///
  /// [maximumEntries] <= 0 或 [maxBytes] <= 0 时不做任何持有；
  /// 单条字节数超过 [maxBytes] 时不缓存。
  void put(String key, Uint8List bytes) {
    if (_disabled) return;
    final previous = _map.remove(key);
    if (previous != null) _totalBytes -= previous.length;
    if (bytes.length > maxBytes) {
      // 超大单条目无法放入缓存：旧值已移除，避免残留过期内容。
      return;
    }
    _map[key] = bytes;
    _totalBytes += bytes.length;
    while (_map.isNotEmpty &&
        (_map.length > maximumEntries || _totalBytes > maxBytes)) {
      final oldestKey = _map.keys.first;
      final removed = _map.remove(oldestKey);
      if (removed != null) _totalBytes -= removed.length;
    }
  }

  /// 移除 [key]，返回是否存在。
  bool remove(String key) {
    final removed = _map.remove(key);
    if (removed == null) return false;
    _totalBytes -= removed.length;
    return true;
  }

  /// 清空缓存。
  void clear() {
    _map.clear();
    _totalBytes = 0;
  }
}
