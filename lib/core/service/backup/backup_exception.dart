/// 备份模块共享异常类型。
///
/// 独立成文件以避免 archive codec 与 [BackupService] 之间的循环依赖；
/// [backup_service.dart] 会重新导出该类型，保持既有导入兼容。
library;

/// 备份异常
class BackupException implements Exception {
  final String message;
  BackupException(this.message);

  @override
  String toString() => message;
}
