import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:gstore/core/security/secret_redactor.dart';

/// 日志管理器
/// 用于在整个应用中记录和查看日志
class LogManager {
  static LogManager? _instance;

  static LogManager get instance {
    _instance ??= LogManager._();
    return _instance!;
  }

  LogManager._();

  /// 日志条目（live 列表，仅读；写操作仅发生在类内部）
  ///
  /// 兼容说明：历史调用方会把 `logs` 当作可变 List 直接操作（例如测试中
  /// `logs.clear()`），因此这里仍返回底层列表引用；新代码请使用
  /// [exportToJson]/[exportToText] 或 [logChanges]。
  final List<LogEntry> _logs = [];

  /// 日志变更通知（完整快照，broadcast：新订阅者不重放历史，由消费方自行先取快照）
  ///
  /// 为兼容既有消费者保留；内部按 [logChangeThrottle] 合并通知，且没有监听者时
  /// 不会复制日志列表。新代码（如日志页）优先使用 [logChanges] 增量批次流。
  final _logsController = StreamController<List<LogEntry>>.broadcast();

  /// 增量日志批次流（broadcast）：新增日志 / 清空事件，避免每次写入都复制 2000 条。
  final _changesController = StreamController<LogBatch>.broadcast();

  /// 日志条目（只读访问；兼容历史调用方）
  List<LogEntry> get logs => _logs;

  /// 日志变更流（完整快照，兼容既有 API）
  Stream<List<LogEntry>> get logsStream => _logsController.stream;

  /// 增量日志批次流（新代码优先使用）
  Stream<LogBatch> get logChanges => _changesController.stream;

  /// 日志变更通知合并窗口：窗口内的高频日志合并为一次通知。
  Duration logChangeThrottle = const Duration(milliseconds: 16);

  /// 控制台输出开关：默认仅 debug 模式输出，release 下默认静默以减少开销
  /// 与敏感信息暴露面（日志仍保留在内存日志查看器中）。
  bool consoleOutputEnabled = kDebugMode;

  /// 最大日志数量
  static const int maxLogs = 2000;

  final List<LogEntry> _pendingAdded = [];
  bool _pendingCleared = false;
  Timer? _notifyTimer;
  DateTime? _lastEmitAt;

  /// 添加日志
  ///
  /// 写入即脱敏：`message` / `data` 在构造 [LogEntry] 之前就过一遍
  /// [SecretRedactor]，因此内存 logs、`logsStream`、控制台输出与
  /// `exportToJson` / `exportToText` 全部共用同一份已脱敏内容。
  void log({
    required LogLevel level,
    required String message,
    Map<String, dynamic>? data,
  }) {
    final entry = LogEntry(
      level: level,
      message: _redactMessage(message),
      data: _redactData(data),
      timestamp: DateTime.now(),
    );

    // 添加到日志列表
    _logs.add(entry);

    // 限制日志数量
    if (_logs.length > maxLogs) {
      _logs.removeAt(0);
    }

    _pendingAdded.add(entry);
    // 通知监听者（合并/节流；无监听者时不复制列表）
    _scheduleNotify();

    // 同时输出到控制台
    _printToConsole(entry);
  }

  void _scheduleNotify() {
    if (!_logsController.hasListener && !_changesController.hasListener) {
      _pendingAdded.clear();
      _pendingCleared = false;
      return;
    }

    final now = DateTime.now();
    final last = _lastEmitAt;
    final throttle = logChangeThrottle;
    if (throttle <= Duration.zero ||
        last == null ||
        now.difference(last) >= throttle) {
      _emitNow();
      return;
    }

    if (_notifyTimer != null) return;
    final remaining = throttle - now.difference(last);
    _notifyTimer = Timer(remaining, () {
      _notifyTimer = null;
      if (_pendingAdded.isEmpty && !_pendingCleared) return;
      if (!_logsController.hasListener && !_changesController.hasListener) {
        _pendingAdded.clear();
        _pendingCleared = false;
        return;
      }
      _emitNow();
    });
  }

  void _emitNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;

    final cleared = _pendingCleared;
    final added = _pendingAdded.isEmpty
        ? const <LogEntry>[]
        : List<LogEntry>.unmodifiable(_pendingAdded);
    _pendingCleared = false;
    _pendingAdded.clear();
    _lastEmitAt = DateTime.now();

    if (_logsController.hasListener) {
      _logsController.add(List<LogEntry>.of(_logs));
    }
    if (_changesController.hasListener) {
      _changesController.add(LogBatch(cleared: cleared, added: added));
    }
  }

  /// 便捷方法：调试日志
  void debug(String message, {Map<String, dynamic>? data}) {
    log(level: LogLevel.debug, message: message, data: data);
  }

  /// 便捷方法：信息日志
  void info(String message, {Map<String, dynamic>? data}) {
    log(level: LogLevel.info, message: message, data: data);
  }

  /// 便捷方法：警告日志
  void warning(String message, {Map<String, dynamic>? data}) {
    log(level: LogLevel.warning, message: message, data: data);
  }

  /// 便捷方法：错误日志
  void error(String message, {Map<String, dynamic>? data}) {
    log(level: LogLevel.error, message: message, data: data);
  }

  /// 清空日志
  void clear() {
    _logs.clear();
    _pendingAdded.clear();
    _pendingCleared = true;
    // clear 立即生效（不等待节流窗口），避免旧日志在 UI 上滞留。
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _lastEmitAt = null;
    _scheduleNotify();
    // clear 后的首条「日志已清空」提示同样立即通知，不进入节流等待。
    _lastEmitAt = null;
    info('日志已清空');
  }

  /// 获取指定级别的日志
  List<LogEntry> getLogsByLevel(LogLevel level) {
    if (level == LogLevel.all) {
      return logs.toList();
    }
    return logs.where((log) => log.level == level).toList();
  }

  /// 导出日志为 JSON 字符串
  String exportToJson() {
    final jsonList = logs.map((log) => log.toJson()).toList();
    return const JsonEncoder.withIndent('  ').convert(jsonList);
  }

  /// 导出日志为文本。
  ///
  /// [entries] 显式指定要导出的日志集合（如日志页当前过滤后的结果）；
  /// 缺省（`null`）导出全部日志，保持向后兼容。
  String exportToText({Iterable<LogEntry>? entries}) {
    final buffer = StringBuffer();
    for (final log in entries ?? logs) {
      buffer.writeln(log.toFormattedString());
    }
    return buffer.toString();
  }

  /// 单条字符串脱敏：头行 / `Bearer` / 敏感 `key=value` 交给 [SecretRedactor.redactText]，
  /// URL query（`?token=` 等）交给 [SecretRedactor.redactUrl]。
  static String _redactString(String text) {
    final redacted = SecretRedactor.redactText(text);
    if (!redacted.contains('://')) return redacted;
    return SecretRedactor.redactUrl(redacted);
  }

  static String _redactMessage(String message) {
    try {
      return _redactString(message);
    } catch (_) {
      _warnRedactionFallback('message');
      return message;
    }
  }

  /// `data` 整体脱敏：键名规则 + 字符串值递归，保持 Map 结构不变。
  static Map<String, dynamic>? _redactData(Map<String, dynamic>? data) {
    if (data == null) return null;
    try {
      final redacted = SecretRedactor.redactJson(data, redactStrings: true);
      if (redacted is! Map) return data;
      return Map<String, dynamic>.from(
        _redactUrlsDeep(redacted) as Map,
      );
    } catch (_) {
      _warnRedactionFallback('data');
      return data;
    }
  }

  /// [SecretRedactor.redactJson] 的字符串通道不覆盖 URL query，这里补一遍。
  static Object? _redactUrlsDeep(Object? value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _redactUrlsDeep(entry.value),
      };
    }
    if (value is Iterable) {
      return [for (final item in value) _redactUrlsDeep(item)];
    }
    if (value is String && value.contains('://')) {
      return SecretRedactor.redactUrl(value);
    }
    return value;
  }

  /// 脱敏自身失败时：回退原文（日志系统不能因脱敏崩掉），
  /// 只打印一条不含原文的告警；带重入保护，避免 debugPrint 重定向回
  /// [LogManager] 时无限递归。
  static bool _inRedactionFallback = false;

  static void _warnRedactionFallback(String field) {
    if (_inRedactionFallback) return;
    _inRedactionFallback = true;
    try {
      debugPrint('[LogManager] 敏感信息脱敏失败，已回退原文（field=$field）');
    } finally {
      _inRedactionFallback = false;
    }
  }

  /// 输出到控制台
  void _printToConsole(LogEntry entry) {
    if (!consoleOutputEnabled) return;
    final prefix = _getLevelPrefix(entry.level);
    final timestamp = entry.timeString;

    // 直接输出到标准输出，避免递归调用 debugPrint
    if (entry.data != null) {
      print('$timestamp $prefix ${entry.message} - ${entry.data}');
    } else {
      print('$timestamp $prefix ${entry.message}');
    }
  }

  /// 获取日志级别前缀
  String _getLevelPrefix(LogLevel level) {
    switch (level) {
      case LogLevel.debug:
        return '🔵 [DEBUG]';
      case LogLevel.info:
        return '🟢 [INFO]';
      case LogLevel.warning:
        return '🟡 [WARN]';
      case LogLevel.error:
        return '🔴 [ERROR]';
      default:
        return '⚪ [LOG]';
    }
  }
}

/// 增量日志批次：自上次通知以来发生的清空/新增。
class LogBatch {
  /// 是否发生了清空（应先清空本地快照再追加 [added]）。
  final bool cleared;

  /// 本批次新增的日志（已按时间顺序）。
  final List<LogEntry> added;

  const LogBatch({this.cleared = false, this.added = const <LogEntry>[]});
}

/// 日志级别
enum LogLevel {
  debug('DEBUG'),
  info('INFO'),
  warning('WARN'),
  error('ERROR'),
  all('全部'); // 用于筛选，不作为实际日志级别

  final String label;
  const LogLevel(this.label);
}

/// 日志条目
class LogEntry {
  final LogLevel level;
  final String message;
  final Map<String, dynamic>? data;
  final DateTime timestamp;

  LogEntry({
    required this.level,
    required this.message,
    this.data,
    required this.timestamp,
  });

  /// 格式化的时间字符串
  String get timeString {
    return '${timestamp.hour.toString().padLeft(2, '0')}:'
        '${timestamp.minute.toString().padLeft(2, '0')}:'
        '${timestamp.second.toString().padLeft(2, '0')}';
  }

  /// 格式化的日期时间字符串
  String get dateTimeString {
    return '${timestamp.month.toString().padLeft(2, '0')}-'
        '${timestamp.day.toString().padLeft(2, '0')} '
        '$timeString';
  }

  /// 转换为 JSON
  Map<String, dynamic> toJson() {
    return {
      'level': level.name,
      'message': message,
      'data': data,
      'timestamp': timestamp.toIso8601String(),
    };
  }

  /// 格式化字符串
  String toFormattedString() {
    final buffer = StringBuffer();
    buffer.write('$dateTimeString [${level.name.toUpperCase()}] $message');
    if (data != null) {
      buffer.write(' - $data');
    }
    return buffer.toString();
  }
}

/// 全局便捷访问
final appLog = LogManager.instance;
