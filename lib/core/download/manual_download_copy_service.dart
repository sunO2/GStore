/// 手动下载完成后复制到自选 SAF 文件夹的服务。
///
/// - 下载本体仍落应用私有目录；完成后流式复制一份到所选 SAF 目录，
///   重名编号与流式写入复用 [WebDownloadSaver.saveFileTo]。
/// - 持久化未完成记录（pending/copying/failed），成功复制后从持久化移除但
///   内存保留 completed 记录供详情页展示。
/// - 仅在有 pending 记录时订阅下载任务流，避免常驻订阅。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'model/download_task.dart';
import 'model/manual_download_request.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:gstore/core/webview/web_download_saver.dart';

enum ManualCopyStatus { pending, copying, completed, failed }

const Object _unsetManualCopyField = Object();

class ManualCopyRecord {
  final int taskId;
  final ManualDownloadDestination destination;
  final String fileName;
  final String sourcePath;
  final ManualCopyStatus status;
  final String? error;
  final String? copiedName;

  const ManualCopyRecord({
    required this.taskId,
    required this.destination,
    required this.fileName,
    required this.sourcePath,
    required this.status,
    this.error,
    this.copiedName,
  });

  ManualCopyRecord copyWith({
    int? taskId,
    ManualDownloadDestination? destination,
    String? fileName,
    String? sourcePath,
    ManualCopyStatus? status,
    Object? error = _unsetManualCopyField,
    Object? copiedName = _unsetManualCopyField,
  }) {
    return ManualCopyRecord(
      taskId: taskId ?? this.taskId,
      destination: destination ?? this.destination,
      fileName: fileName ?? this.fileName,
      sourcePath: sourcePath ?? this.sourcePath,
      status: status ?? this.status,
      error: identical(error, _unsetManualCopyField)
          ? this.error
          : error as String?,
      copiedName: identical(copiedName, _unsetManualCopyField)
          ? this.copiedName
          : copiedName as String?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'taskId': taskId,
        'destination': destination.toJson(),
        'fileName': fileName,
        'sourcePath': sourcePath,
        'status': status.name,
        'error': error,
        'copiedName': copiedName,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ManualCopyRecord &&
          other.taskId == taskId &&
          other.destination == destination &&
          other.fileName == fileName &&
          other.sourcePath == sourcePath &&
          other.status == status &&
          other.error == error &&
          other.copiedName == copiedName;

  @override
  int get hashCode => Object.hash(
        taskId,
        destination,
        fileName,
        sourcePath,
        status,
        error,
        copiedName,
      );

  @override
  String toString() => 'ManualCopyRecord(taskId: $taskId, '
      'destination: $destination, fileName: $fileName, '
      'sourcePath: $sourcePath, status: $status, error: $error, '
      'copiedName: $copiedName)';

  factory ManualCopyRecord.fromJson(Map<String, Object?> json) {
    final rawTaskId = json['taskId'];
    final taskId = rawTaskId is num
        ? rawTaskId.toInt()
        : int.tryParse(rawTaskId?.toString() ?? '');
    if (taskId == null) {
      throw const FormatException('ManualCopyRecord: invalid taskId');
    }
    final rawDestination = json['destination'];
    final destinationMap = rawDestination is Map
        ? <String, Object?>{
            for (final entry in rawDestination.entries)
              entry.key.toString(): entry.value,
          }
        : const <String, Object?>{};
    final statusName = json['status']?.toString() ?? '';
    final status = ManualCopyStatus.values.firstWhere(
      (value) => value.name == statusName,
      orElse: () => ManualCopyStatus.pending,
    );
    return ManualCopyRecord(
      taskId: taskId,
      destination: ManualDownloadDestination.fromJson(destinationMap),
      fileName: json['fileName']?.toString() ?? '',
      sourcePath: json['sourcePath']?.toString() ?? '',
      status: status,
      error: json['error']?.toString(),
      copiedName: json['copiedName']?.toString(),
    );
  }
}

class _ManualCopyPendingStore {
  static const String key = 'manual_download_pending_copies_v1';
}

class ManualDownloadCopyService extends ChangeNotifier {
  ManualDownloadCopyService();

  static final ManualDownloadCopyService instance =
      ManualDownloadCopyService();

  /// 测试注入接缝：返回复制后的文件名；null/抛异常视为失败。
  @visibleForTesting
  static Future<String?> Function(
    ManualDownloadDestination dest,
    String sourcePath,
    String fileName,
  )? copyOverride;

  final Map<int, ManualCopyRecord> _records = <int, ManualCopyRecord>{};
  Future<void>? _startFuture;
  IDownloadService? _service;
  StreamSubscription<DownloadTask>? _subscription;
  bool _disposed = false;

  Map<int, ManualCopyRecord> get records =>
      Map<int, ManualCopyRecord>.unmodifiable(_records);

  ManualCopyRecord? recordFor(int taskId) => _records[taskId];

  bool get _hasPending =>
      _records.values.any((record) => record.status == ManualCopyStatus.pending);

  /// 幂等启动：加载持久化 pending 记录，仅在存在 pending 时订阅任务流。
  Future<void> start(IDownloadService service) {
    _service = service;
    final existing = _startFuture;
    if (existing != null) {
      _ensureSubscription();
      return existing;
    }
    final future = _startInternal();
    _startFuture = future;
    return future;
  }

  Future<void> _startInternal() async {
    await _loadPersisted();
    _notify();
    _ensureSubscription();
  }

  /// 登记一个待复制任务（仅 SAF 目标生效）。
  Future<void> track({
    required int taskId,
    required ManualDownloadDestination destination,
    required String fileName,
    required String sourcePath,
  }) async {
    if (_disposed) return;
    if (!destination.isSaf) return;
    final existing = _records[taskId];
    if (existing != null &&
        (existing.status == ManualCopyStatus.completed ||
            existing.status == ManualCopyStatus.copying)) {
      return;
    }
    _records[taskId] = ManualCopyRecord(
      taskId: taskId,
      destination: destination,
      fileName: fileName.trim().isEmpty ? 'download' : fileName,
      sourcePath: sourcePath,
      status: ManualCopyStatus.pending,
    );
    _notify();
    await _persist();
    _ensureSubscription();
  }

  /// 重试失败的复制。
  Future<bool> retryCopy(int taskId) async {
    final record = _records[taskId];
    if (record == null) return false;
    if (record.status != ManualCopyStatus.failed) return false;
    return _copyRecord(record);
  }

  @visibleForTesting
  Future<void> resetForTest() async {
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    _records.clear();
    _service = null;
    _startFuture = null;
    copyOverride = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_ManualCopyPendingStore.key);
    } catch (error) {
      debugPrint('ManualDownloadCopyService: 清理持久化失败 - $error');
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _ensureSubscription() {
    if (_disposed) return;
    final service = _service;
    if (service == null) return;
    if (!_hasPending) {
      _maybeUnsubscribe();
      return;
    }
    if (_subscription != null) return;
    _subscription = service.watchAll().listen(
      (task) {
        unawaited(_handleTask(task));
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('ManualDownloadCopyService: watchAll 错误 - $error');
      },
      onDone: () {
        _subscription = null;
      },
    );
  }

  void _maybeUnsubscribe() {
    final subscription = _subscription;
    if (subscription == null) return;
    if (_hasPending) return;
    _subscription = null;
    unawaited(subscription.cancel());
  }

  Future<void> _handleTask(DownloadTask task) async {
    final taskId = task.id ?? int.tryParse(task.moduleTaskId ?? '');
    if (taskId == null) return;
    final record = _records[taskId];
    if (record == null) return;
    // Duplicate-event / retry protection: only pending records are processed once.
    if (record.status != ManualCopyStatus.pending) return;

    switch (task.status) {
      case DownloadStatusEnum.completed:
        final sourcePath = record.sourcePath.trim().isNotEmpty
            ? record.sourcePath
            : task.filePath;
        final fileName = record.fileName.trim().isNotEmpty
            ? record.fileName
            : (task.fileName.trim().isNotEmpty ? task.fileName : 'download');
        await _copyRecord(
          record.copyWith(sourcePath: sourcePath, fileName: fileName),
        );
        break;
      case DownloadStatusEnum.failed:
        _records[taskId] = record.copyWith(
          status: ManualCopyStatus.failed,
          error: (task.error != null && task.error!.trim().isNotEmpty)
              ? task.error
              : '下载失败',
        );
        _notify();
        await _persist();
        _maybeUnsubscribe();
        break;
      case DownloadStatusEnum.cancelled:
        _records[taskId] = record.copyWith(
          status: ManualCopyStatus.failed,
          error: '下载已取消',
        );
        _notify();
        await _persist();
        _maybeUnsubscribe();
        break;
      default:
        break;
    }
  }

  Future<bool> _copyRecord(ManualCopyRecord record) async {
    final taskId = record.taskId;
    _records[taskId] = record.copyWith(
      status: ManualCopyStatus.copying,
      error: null,
      copiedName: null,
    );
    _notify();
    await _persist();

    String? copiedName;
    String? failure;
    try {
      final override = copyOverride;
      if (override != null) {
        copiedName =
            await override(record.destination, record.sourcePath, record.fileName);
      } else {
        copiedName = await WebDownloadSaver.instance.saveFileTo(
          WebDownloadLocation(
            target: WebDownloadTarget.safDirectory,
            treeUri: record.destination.treeUri,
            label: record.destination.label,
          ),
          sourcePath: record.sourcePath,
          fileName: record.fileName,
        );
      }
      if (copiedName == null || copiedName.trim().isEmpty) {
        failure = '复制失败';
      }
    } catch (error) {
      failure = error.toString();
      debugPrint('ManualDownloadCopyService: 复制失败 - $error');
    }

    if (_disposed) return false;
    if (failure == null) {
      _records[taskId] = record.copyWith(
        status: ManualCopyStatus.completed,
        copiedName: copiedName,
        error: null,
      );
    } else {
      _records[taskId] = record.copyWith(
        status: ManualCopyStatus.failed,
        error: failure,
        copiedName: null,
      );
    }
    _notify();
    await _persist();
    _maybeUnsubscribe();
    return failure == null;
  }

  Future<void> _loadPersisted() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_ManualCopyPendingStore.key);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final map = <String, Object?>{
            for (final entry in item.entries)
              entry.key.toString(): entry.value,
          };
          var record = ManualCopyRecord.fromJson(map);
          if (record.status == ManualCopyStatus.completed) continue;
          // A copy interrupted by process death is resumed as pending.
          if (record.status == ManualCopyStatus.copying) {
            record = record.copyWith(status: ManualCopyStatus.pending);
          }
          if (_records.containsKey(record.taskId)) continue;
          _records[record.taskId] = record;
        } catch (error) {
          debugPrint('ManualDownloadCopyService: 忽略损坏记录 - $error');
        }
      }
    } catch (error) {
      debugPrint('ManualDownloadCopyService: 读取持久化失败 - $error');
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = _records.values
          .where((record) => record.status != ManualCopyStatus.completed)
          .toList(growable: false)
        ..sort((a, b) => a.taskId.compareTo(b.taskId));
      if (pending.isEmpty) {
        await prefs.remove(_ManualCopyPendingStore.key);
        return;
      }
      await prefs.setString(
        _ManualCopyPendingStore.key,
        jsonEncode(pending.map((record) => record.toJson()).toList()),
      );
    } catch (error) {
      debugPrint('ManualDownloadCopyService: 持久化失败 - $error');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }
}
