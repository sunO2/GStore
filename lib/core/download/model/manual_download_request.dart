/// 手动添加下载请求模型。
///
/// 与下载内核 `DownloadStartRequest` 解耦：UI/Provider 只构造本模型，
/// 由 [RustDownloadService.startManualDownload] 负责 URL 校验、文件名清洗、
/// 落盘路径解析与字段映射。
library;

/// 手动下载的保存位置类型。
enum ManualDownloadDestinationKind { appDirectory, safDirectory }

/// 手动下载保存位置。
class ManualDownloadDestination {
  final ManualDownloadDestinationKind kind;

  /// SAF 目录树 URI（`content://...`）；非 SAF 时为空字符串。
  final String treeUri;

  /// 目录显示名（仅 UI 使用）。
  final String label;

  const ManualDownloadDestination.appDirectory()
      : kind = ManualDownloadDestinationKind.appDirectory,
        treeUri = '',
        label = '';

  const ManualDownloadDestination.saf({
    required this.treeUri,
    required this.label,
  }) : kind = ManualDownloadDestinationKind.safDirectory;

  /// 是否已选择一个可用的 SAF 目录。
  bool get isSaf =>
      kind == ManualDownloadDestinationKind.safDirectory &&
      treeUri.trim().isNotEmpty;

  /// 展示文案：应用下载目录 / 文件夹名（空则「已选文件夹」）。
  String get displayLabel {
    if (kind != ManualDownloadDestinationKind.safDirectory) {
      return '应用下载目录';
    }
    final trimmed = label.trim();
    return trimmed.isEmpty ? '已选文件夹' : trimmed;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'kind': kind.name,
        'treeUri': treeUri,
        'label': label,
      };

  factory ManualDownloadDestination.fromJson(Map<String, Object?> json) {
    final rawKind = json['kind']?.toString() ?? '';
    final kind = ManualDownloadDestinationKind.values.firstWhere(
      (value) => value.name == rawKind,
      orElse: () => ManualDownloadDestinationKind.appDirectory,
    );
    final treeUri = json['treeUri']?.toString() ?? '';
    final label = json['label']?.toString() ?? '';
    if (kind == ManualDownloadDestinationKind.safDirectory &&
        treeUri.trim().isNotEmpty) {
      return ManualDownloadDestination.saf(treeUri: treeUri, label: label);
    }
    return const ManualDownloadDestination.appDirectory();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ManualDownloadDestination &&
          other.kind == kind &&
          other.treeUri == treeUri &&
          other.label == label;

  @override
  int get hashCode => Object.hash(kind, treeUri, label);

  @override
  String toString() => 'ManualDownloadDestination(kind: $kind, '
      'treeUri: $treeUri, label: $label)';
}

const Object _unsetManualRequestField = Object();

/// 手动添加下载的完整请求。
class ManualDownloadRequest {
  final String url;
  final String fileName;
  final String? displayName;
  final Map<String, String> headers;
  final String? expectedSha256;
  final bool installAfterDownload;
  final ManualDownloadDestination destination;
  final int priority;
  final int? connections;

  /// 冲突策略：`keep` / `replace` / `append`。
  final String conflict;
  final bool strictDedup;

  /// 是否对 GitHub 链接套用全局自动代理（关闭则直连）。
  final bool applyAutoProxy;

  const ManualDownloadRequest({
    required this.url,
    required this.fileName,
    this.displayName,
    this.headers = const <String, String>{},
    this.expectedSha256,
    this.installAfterDownload = false,
    this.destination = const ManualDownloadDestination.appDirectory(),
    this.priority = 0,
    this.connections,
    this.conflict = 'keep',
    this.strictDedup = false,
    this.applyAutoProxy = true,
  });

  ManualDownloadRequest copyWith({
    String? url,
    String? fileName,
    Object? displayName = _unsetManualRequestField,
    Map<String, String>? headers,
    Object? expectedSha256 = _unsetManualRequestField,
    bool? installAfterDownload,
    ManualDownloadDestination? destination,
    int? priority,
    Object? connections = _unsetManualRequestField,
    String? conflict,
    bool? strictDedup,
    bool? applyAutoProxy,
  }) {
    return ManualDownloadRequest(
      url: url ?? this.url,
      fileName: fileName ?? this.fileName,
      displayName: identical(displayName, _unsetManualRequestField)
          ? this.displayName
          : displayName as String?,
      headers: headers ?? this.headers,
      expectedSha256: identical(expectedSha256, _unsetManualRequestField)
          ? this.expectedSha256
          : expectedSha256 as String?,
      installAfterDownload:
          installAfterDownload ?? this.installAfterDownload,
      destination: destination ?? this.destination,
      priority: priority ?? this.priority,
      connections: identical(connections, _unsetManualRequestField)
          ? this.connections
          : connections as int?,
      conflict: conflict ?? this.conflict,
      strictDedup: strictDedup ?? this.strictDedup,
      applyAutoProxy: applyAutoProxy ?? this.applyAutoProxy,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ManualDownloadRequest &&
          other.url == url &&
          other.fileName == fileName &&
          other.displayName == displayName &&
          _stringMapEquals(other.headers, headers) &&
          other.expectedSha256 == expectedSha256 &&
          other.installAfterDownload == installAfterDownload &&
          other.destination == destination &&
          other.priority == priority &&
          other.connections == connections &&
          other.conflict == conflict &&
          other.strictDedup == strictDedup &&
          other.applyAutoProxy == applyAutoProxy;

  @override
  int get hashCode => Object.hash(
        url,
        fileName,
        displayName,
        expectedSha256,
        installAfterDownload,
        destination,
        priority,
        connections,
        conflict,
        strictDedup,
        applyAutoProxy,
        Object.hashAllUnordered(
          headers.entries.map((entry) => Object.hash(entry.key, entry.value)),
        ),
      );

  @override
  String toString() => 'ManualDownloadRequest(url: $url, fileName: $fileName, '
      'displayName: $displayName, headers: $headers, '
      'expectedSha256: $expectedSha256, '
      'installAfterDownload: $installAfterDownload, '
      'destination: $destination, priority: $priority, '
      'connections: $connections, conflict: $conflict, '
      'strictDedup: $strictDedup, applyAutoProxy: $applyAutoProxy)';
}

bool _stringMapEquals(Map<String, String> a, Map<String, String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}
