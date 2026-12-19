// ignore_for_file: deprecated_member_use
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/download/download_link_utils.dart';
import 'package:gstore/core/download/download_paths.dart';
import 'package:gstore/core/download/download_preview_service.dart';
import 'package:gstore/core/download/manual_download_preferences.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart'
    show formatBytes;

/// 打开统一「添加下载」弹层。
///
/// [initialUrl] 用于系统分享/外链预填链接。
Future<void> showDownloadAddSheet(BuildContext context, {String? initialUrl}) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (_) => DownloadAddSheet(initialUrl: initialUrl),
  );
}

/// 请求头编辑行状态（控制器归弹层状态所有，随弹层销毁释放）。
class _HeaderEntry {
  _HeaderEntry({String name = '', String value = ''})
    : nameController = TextEditingController(text: name),
      valueController = TextEditingController(text: value);

  final TextEditingController nameController;
  final TextEditingController valueController;

  /// 敏感请求头默认隐藏值；用户可点眼睛切换显示。
  bool hideValue = true;
  String? error;

  void dispose() {
    nameController.dispose();
    valueController.dispose();
  }
}

/// 添加下载表单弹层（统一 [AppSheetScaffold] 骨架）。
class DownloadAddSheet extends ConsumerStatefulWidget {
  const DownloadAddSheet({super.key, this.initialUrl});

  final String? initialUrl;

  // -------------------------------------------------------------------------
  // 测试接缝（测试注入，避免真实网络 / 平台通道 / 磁盘依赖）
  // -------------------------------------------------------------------------

  /// 链接预览注入：参数为规范化 URL 与有效请求头。
  @visibleForTesting
  static Future<DownloadPreviewInfo?> Function(
    String url,
    Map<String, String> headers,
  )?
  previewOverride;

  /// SAF 目录选择器注入。
  @visibleForTesting
  static Future<({String uri, String name})?> Function()? pickDirectoryOverride;

  /// 应用内同名文件存在性检查注入。
  @visibleForTesting
  static Future<bool> Function(String fileName)? stagingFileExistsOverride;

  /// 剪贴板读取注入。
  @visibleForTesting
  static Future<String?> Function()? clipboardReadOverride;

  /// 保存位置偏好读取/写入注入（默认走 [ManualDownloadPreferences]）。
  @visibleForTesting
  static Future<ManualDownloadDestination> Function()? loadDestinationOverride;
  @visibleForTesting
  static Future<void> Function(ManualDownloadDestination destination)?
  saveDestinationOverride;

  /// 清理全部测试接缝。
  @visibleForTesting
  static void resetTestOverrides() {
    previewOverride = null;
    pickDirectoryOverride = null;
    stagingFileExistsOverride = null;
    clipboardReadOverride = null;
    loadDestinationOverride = null;
    saveDestinationOverride = null;
  }

  @override
  ConsumerState<DownloadAddSheet> createState() => _DownloadAddSheetState();
}

class _DownloadAddSheetState extends ConsumerState<DownloadAddSheet> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _fileNameController = TextEditingController();
  final TextEditingController _shaController = TextEditingController();
  final TextEditingController _priorityController = TextEditingController(
    text: '0',
  );

  final List<_HeaderEntry> _headers = <_HeaderEntry>[];

  bool _fileNameEdited = false;
  bool _updatingFileName = false;

  ManualDownloadDestinationKind _destinationKind =
      ManualDownloadDestinationKind.appDirectory;
  ManualDownloadDestination? _safDestination;
  bool _pickingDirectory = false;
  String? _destinationError;

  /// 高级选项状态
  bool _installAfterDownload = false;
  int? _connections;
  String _conflict = 'keep';
  bool _strictDedup = false;
  bool _applyAutoProxy = true;

  /// 校验与异步状态
  String? _urlError;
  String? _fileNameError;
  String? _shaError;
  String? _priorityError;
  String? _submitError;
  bool _submitting = false;

  bool _previewing = false;
  DownloadPreviewInfo? _previewInfo;
  String? _previewError;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl?.trim() ?? '';
    if (initial.isNotEmpty) {
      final extracted = _safeExtractUrl(initial);
      final url = extracted ?? initial;
      _urlController.text = url;
      final derived = _deriveFileNameFromUrl(url);
      if (derived != null && derived.isNotEmpty) {
        _setFileNameProgrammatic(derived);
      }
    }
    unawaited(_loadSavedDestination());
  }

  @override
  void dispose() {
    _urlController.dispose();
    _fileNameController.dispose();
    _shaController.dispose();
    _priorityController.dispose();
    for (final entry in _headers) {
      entry.dispose();
    }
    _headers.clear();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // 基础解析/清洗工具
  // -------------------------------------------------------------------------

  String? _safeExtractUrl(String text) {
    try {
      return DownloadLinkUtils.extractFirstUrl(text);
    } catch (e) {
      debugPrint('DownloadAddSheet: 提取链接失败 - $e');
      return null;
    }
  }

  String? _normalizeUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final direct = DownloadLinkUtils.validateHttpUrl(trimmed);
    if (direct != null) return direct;
    final extracted = DownloadLinkUtils.extractFirstUrl(trimmed);
    if (extracted == null) return null;
    return DownloadLinkUtils.validateHttpUrl(extracted);
  }

  String? _urlValidationMessage(String raw) {
    if (raw.trim().isEmpty) return '请输入下载链接';
    final normalized = _normalizeUrl(raw);
    if (normalized == null) {
      return '请输入有效的 http/https 下载链接';
    }
    final path = Uri.tryParse(normalized)?.path.toLowerCase() ?? '';
    if (path.endsWith('.m3u8')) {
      return '暂不支持 HLS (m3u8) 流媒体下载';
    }
    return null;
  }

  String? _deriveFileNameFromUrl(String rawUrl) {
    final direct = DownloadLinkUtils.validateHttpUrl(rawUrl.trim());
    String? url = direct;
    if (url == null) {
      final extracted = _safeExtractUrl(rawUrl);
      if (extracted != null) {
        url = DownloadLinkUtils.validateHttpUrl(extracted);
      }
    }
    if (url == null) return null;
    try {
      final derived = DownloadLinkUtils.deriveFileNameFromUrl(url);
      return derived.trim().isEmpty ? null : derived;
    } catch (e) {
      debugPrint('DownloadAddSheet: 推导文件名失败 - $e');
      return null;
    }
  }

  String _sanitizeFileNameOrFallback(String raw) {
    try {
      return DownloadLinkUtils.sanitizeFileName(raw);
    } catch (e) {
      debugPrint('DownloadAddSheet: 清洗文件名失败 - $e');
      return raw.trim();
    }
  }

  bool get _isCurrentApk {
    final raw = _fileNameController.text.trim();
    if (raw.isEmpty) return false;
    final sanitized = _sanitizeFileNameOrFallback(raw);
    return DownloadLinkUtils.isApkFileName(sanitized);
  }

  void _setFileNameProgrammatic(String value) {
    _updatingFileName = true;
    _fileNameController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _updatingFileName = false;
  }

  void _setControllerText(TextEditingController controller, String value) {
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  Map<String, String> _sanitizeHeadersForFill(Map<String, String> raw) {
    try {
      final sanitized = DownloadLinkUtils.sanitizeHeaders(raw);
      if (sanitized.isNotEmpty) return sanitized;
    } catch (e) {
      debugPrint('DownloadAddSheet: 清理请求头失败 - $e');
    }
    return Map<String, String>.of(raw);
  }

  // -------------------------------------------------------------------------
  // 保存位置偏好
  // -------------------------------------------------------------------------

  Future<void> _loadSavedDestination() async {
    ManualDownloadDestination destination;
    try {
      final override = DownloadAddSheet.loadDestinationOverride;
      destination = override != null
          ? await override()
          : await ManualDownloadPreferences.load();
    } catch (e) {
      debugPrint('DownloadAddSheet: 读取保存位置偏好失败 - $e');
      destination = const ManualDownloadDestination.appDirectory();
    }
    if (!mounted) return;
    if (destination.isSaf && destination.treeUri.trim().isNotEmpty) {
      setState(() {
        _destinationKind = ManualDownloadDestinationKind.safDirectory;
        _safDestination = destination;
      });
    }
  }

  Future<void> _persistDestination(
    ManualDownloadDestination destination,
  ) async {
    try {
      final override = DownloadAddSheet.saveDestinationOverride;
      if (override != null) {
        await override(destination);
      } else {
        await ManualDownloadPreferences.save(destination);
      }
    } catch (e) {
      debugPrint('DownloadAddSheet: 保存保存位置偏好失败 - $e');
    }
  }

  ManualDownloadDestination get _effectiveDestination {
    if (_destinationKind == ManualDownloadDestinationKind.safDirectory) {
      return _safDestination ??
          const ManualDownloadDestination.saf(treeUri: '', label: '');
    }
    return const ManualDownloadDestination.appDirectory();
  }

  void _selectDestinationKind(ManualDownloadDestinationKind kind) {
    if (_submitting || _destinationKind == kind) return;
    setState(() {
      _destinationKind = kind;
      _destinationError = null;
    });
  }

  Future<void> _pickDirectory() async {
    if (_pickingDirectory || _submitting) return;
    setState(() => _pickingDirectory = true);
    try {
      final override = DownloadAddSheet.pickDirectoryOverride;
      final picked = override != null
          ? await override()
          : await SafWorkspaceFs.pickDirectory();
      if (!mounted) return;
      if (picked == null || picked.uri.trim().isEmpty) {
        setState(() => _pickingDirectory = false);
        return;
      }
      setState(() {
        _pickingDirectory = false;
        _destinationKind = ManualDownloadDestinationKind.safDirectory;
        _safDestination = ManualDownloadDestination.saf(
          treeUri: picked.uri,
          label: picked.name.trim(),
        );
        _destinationError = null;
      });
    } catch (e) {
      debugPrint('DownloadAddSheet: 选择文件夹失败 - $e');
      if (!mounted) return;
      setState(() => _pickingDirectory = false);
      AppDialogs.showError('选择文件夹失败：$e');
    }
  }

  void _clearPickedDirectory() {
    if (_submitting) return;
    setState(() {
      _safDestination = null;
      _destinationError = null;
    });
  }

  // -------------------------------------------------------------------------
  // URL / 文件名 / 粘贴 / cURL / 预览
  // -------------------------------------------------------------------------

  void _onUrlChanged(String value) {
    final trimmed = value.trim();
    if (!_fileNameEdited) {
      if (trimmed.isEmpty) {
        if (_fileNameController.text.isNotEmpty) {
          _setFileNameProgrammatic('');
        }
      } else {
        final derived = _deriveFileNameFromUrl(trimmed);
        if (derived != null &&
            derived.isNotEmpty &&
            derived != _fileNameController.text) {
          _setFileNameProgrammatic(derived);
        }
      }
    }
    final isApk = _isCurrentApk;
    setState(() {
      _urlError = null;
      _previewInfo = null;
      _previewError = null;
      if (!isApk) _installAfterDownload = false;
    });
  }

  void _onFileNameChanged(String value) {
    if (_updatingFileName) return;
    final sanitized = value.trim().isEmpty
        ? ''
        : _sanitizeFileNameOrFallback(value);
    final isApk =
        sanitized.isNotEmpty && DownloadLinkUtils.isApkFileName(sanitized);
    setState(() {
      _fileNameEdited = true;
      _fileNameError = null;
      if (!isApk) _installAfterDownload = false;
    });
  }

  String? _fileNameHelperText() {
    final raw = _fileNameController.text.trim();
    if (raw.isEmpty) return '留空时将根据链接自动推导';
    final sanitized = _sanitizeFileNameOrFallback(raw);
    if (sanitized != raw) {
      return '文件名包含非法字符，将保存为：$sanitized';
    }
    return '将保存为：$sanitized';
  }

  void _applyUrl(String url, {Map<String, String>? headers}) {
    _setControllerText(_urlController, url);
    if (!_fileNameEdited) {
      final derived = _deriveFileNameFromUrl(url);
      if (derived != null && derived.isNotEmpty) {
        _setFileNameProgrammatic(derived);
      }
    }
    if (headers != null && headers.isNotEmpty) {
      _replaceHeaders(headers);
    }
    _revalidateHeaders();
    final isApk = _isCurrentApk;
    setState(() {
      _urlError = null;
      _previewInfo = null;
      _previewError = null;
      if (!isApk) _installAfterDownload = false;
    });
  }

  Future<String?> _readClipboardText() async {
    final override = DownloadAddSheet.clipboardReadOverride;
    if (override != null) return override();
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  Future<void> _pasteFromClipboard() async {
    if (_submitting) return;
    String? text;
    try {
      text = await _readClipboardText();
    } catch (e) {
      debugPrint('DownloadAddSheet: 读取剪贴板失败 - $e');
      if (!mounted) return;
      AppDialogs.showError('读取剪贴板失败：$e');
      return;
    }
    if (!mounted) return;
    final raw = text?.trim() ?? '';
    if (raw.isEmpty) {
      AppDialogs.showInfo('剪贴板为空，未找到下载链接');
      return;
    }
    final parsedCurl = _tryParseCurlSafely(raw);
    if (parsedCurl != null) {
      _handleParsedCurl(parsedCurl, successMessage: '已从剪贴板识别 cURL 并填入链接与请求头');
      return;
    }
    final extracted = _safeExtractUrl(raw);
    if (extracted == null) {
      AppDialogs.showWarning('未从剪贴板识别到下载链接');
      return;
    }
    final normalized = DownloadLinkUtils.validateHttpUrl(extracted);
    if (normalized == null) {
      AppDialogs.showWarning('剪贴板中的链接不是有效的 http/https 地址');
      return;
    }
    _applyUrl(normalized);
  }

  CurlParseResult? _tryParseCurlSafely(String raw) {
    try {
      return DownloadLinkUtils.tryParseCurl(raw);
    } catch (e) {
      debugPrint('DownloadAddSheet: 解析 cURL 失败 - $e');
      return null;
    }
  }

  void _handleParsedCurl(
    CurlParseResult parsed, {
    required String successMessage,
  }) {
    final error = parsed.error?.trim() ?? '';
    if (error.isNotEmpty) {
      AppDialogs.showError(error, title: 'cURL 解析失败');
      return;
    }
    final rawUrl = parsed.url?.trim() ?? '';
    if (rawUrl.isEmpty) {
      AppDialogs.showError('cURL 中未找到有效链接', title: 'cURL 解析失败');
      return;
    }
    final normalized = DownloadLinkUtils.validateHttpUrl(rawUrl);
    if (normalized == null) {
      AppDialogs.showError('cURL 中的链接不是有效的 http/https 地址', title: 'cURL 解析失败');
      return;
    }
    final headers = _sanitizeHeadersForFill(parsed.headers);
    _applyUrl(normalized, headers: headers);
    final warnings = parsed.warnings.where((w) => w.trim().isNotEmpty).toList();
    if (warnings.isNotEmpty) {
      AppDialogs.showInfo('$successMessage（${warnings.join('；')}）');
    } else {
      AppDialogs.showInfo(successMessage);
    }
  }

  Future<void> _showCurlImportDialog() async {
    if (_submitting) return;
    var input = '';
    final result = await AppDialogs.showContentSheet<String>(
      context: context,
      title: '导入 cURL',
      icon: const Icon(TablerIcons.code),
      content: _CurlInputField(onChanged: (value) => input = value),
      actions: [
        TextButton(
          key: const Key('download_curl_cancel_button'),
          onPressed: () => Navigator.of(context).pop<String>(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('download_curl_confirm_button'),
          onPressed: () => Navigator.of(context).pop<String>(input),
          child: const Text('导入'),
        ),
      ],
    );
    if (!mounted) return;
    final raw = result?.trim() ?? '';
    if (raw.isEmpty) return;
    final parsed = _tryParseCurlSafely(raw);
    if (parsed == null) {
      AppDialogs.showWarning('无法识别 cURL 命令');
      return;
    }
    _handleParsedCurl(parsed, successMessage: '已导入 cURL 并填入链接与请求头');
  }

  Future<void> _previewLink() async {
    if (_previewing || _submitting) return;
    final rawUrl = _urlController.text;
    final urlError = _urlValidationMessage(rawUrl);
    if (urlError != null) {
      setState(() {
        _urlError = urlError;
        _previewInfo = null;
        _previewError = null;
      });
      return;
    }
    final normalized = _normalizeUrl(rawUrl)!;
    final headers = _collectHeadersForPreview();
    setState(() {
      _previewing = true;
      _urlError = null;
      _previewInfo = null;
      _previewError = null;
    });

    DownloadPreviewInfo? info;
    try {
      final override = DownloadAddSheet.previewOverride;
      if (override != null) {
        info = await override(normalized, headers);
      } else {
        info = await DownloadPreviewService.instance.preview(
          url: normalized,
          headers: headers,
        );
      }
    } catch (e) {
      debugPrint('DownloadAddSheet: 解析链接失败 - $e');
      info = null;
    }
    if (!mounted) return;

    String? suggestedName;
    if (info != null && !_fileNameEdited) {
      final rawSuggested = info.suggestedFileName?.trim() ?? '';
      if (rawSuggested.isNotEmpty) {
        final fallback = _fileNameController.text.trim().isEmpty
            ? 'download'
            : _fileNameController.text.trim();
        try {
          final sanitized = DownloadLinkUtils.sanitizeFileName(
            rawSuggested,
            fallback: fallback,
          );
          if (sanitized.trim().isNotEmpty) {
            suggestedName = sanitized;
          }
        } catch (e) {
          debugPrint('DownloadAddSheet: 清洗预览文件名失败 - $e');
        }
      }
    }

    setState(() {
      _previewing = false;
      if (info == null) {
        _previewError = '无法解析链接信息，仍可直接添加下载';
      } else {
        _previewInfo = info;
        if (suggestedName != null) {
          _setFileNameProgrammatic(suggestedName);
          if (!DownloadLinkUtils.isApkFileName(suggestedName)) {
            _installAfterDownload = false;
          }
        }
      }
    });
  }

  // -------------------------------------------------------------------------
  // 请求头
  // -------------------------------------------------------------------------

  void _addHeader() {
    if (_submitting) return;
    setState(() {
      _headers.add(_HeaderEntry());
    });
  }

  void _removeHeader(_HeaderEntry entry) {
    if (_submitting) return;
    setState(() {
      _headers.remove(entry);
    });
    // 等待旧行卸载后再释放控制器，避免重建期 TextField 仍持有旧控制器。
    WidgetsBinding.instance.addPostFrameCallback((_) => entry.dispose());
  }

  void _replaceHeaders(Map<String, String> headers) {
    final old = List<_HeaderEntry>.of(_headers);
    _headers.clear();
    headers.forEach((name, value) {
      _headers.add(_HeaderEntry(name: name, value: value));
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final entry in old) {
        entry.dispose();
      }
    });
  }

  String? _validateHeaderEntry(_HeaderEntry entry) {
    final name = entry.nameController.text.trim();
    final value = entry.valueController.text;
    if (name.isEmpty && value.trim().isEmpty) return null;
    if (name.isEmpty) return '请填写请求头名称';
    try {
      if (!DownloadLinkUtils.isValidHeaderName(name)) {
        return '请求头名称包含非法字符';
      }
      if (DownloadLinkUtils.isReservedHeaderName(name)) {
        return '不允许覆盖系统保留请求头';
      }
      if (!DownloadLinkUtils.isValidHeaderValue(value)) {
        return '请求头值不能包含换行或控制字符';
      }
    } catch (e) {
      debugPrint('DownloadAddSheet: 校验请求头失败 - $e');
      return '请求头格式无效';
    }
    return null;
  }

  void _onHeaderChanged(_HeaderEntry entry) {
    final error = _validateHeaderEntry(entry);
    setState(() {
      entry.error = error;
    });
  }

  void _revalidateHeaders() {
    for (final entry in _headers) {
      entry.error = _validateHeaderEntry(entry);
    }
  }

  bool _validateAllHeaders() {
    var ok = true;
    for (final entry in _headers) {
      final error = _validateHeaderEntry(entry);
      entry.error = error;
      if (error != null) ok = false;
    }
    return ok;
  }

  Map<String, String> _collectValidHeaders() {
    final map = <String, String>{};
    for (final entry in _headers) {
      final name = entry.nameController.text.trim();
      final value = entry.valueController.text.trim();
      if (name.isEmpty) continue;
      if (_validateHeaderEntry(entry) != null) continue;
      map[name] = value;
    }
    try {
      final sanitized = DownloadLinkUtils.sanitizeHeaders(map);
      if (sanitized.isNotEmpty || map.isEmpty) return sanitized;
    } catch (e) {
      debugPrint('DownloadAddSheet: 清理请求头失败 - $e');
    }
    return map;
  }

  Map<String, String> _collectHeadersForPreview() {
    final map = <String, String>{};
    for (final entry in _headers) {
      final name = entry.nameController.text.trim();
      final value = entry.valueController.text.trim();
      if (name.isEmpty) continue;
      try {
        if (!DownloadLinkUtils.isValidHeaderName(name)) continue;
        if (DownloadLinkUtils.isReservedHeaderName(name)) continue;
        if (!DownloadLinkUtils.isValidHeaderValue(value)) continue;
      } catch (_) {
        continue;
      }
      map[name] = value;
    }
    try {
      final sanitized = DownloadLinkUtils.sanitizeHeaders(map);
      if (sanitized.isNotEmpty || map.isEmpty) return sanitized;
    } catch (_) {}
    return map;
  }

  // -------------------------------------------------------------------------
  // 提交
  // -------------------------------------------------------------------------

  List<DownloadTask> _currentTasks() {
    final state = ref.read(downloadManagerProvider);
    final source = state.latestGroups.isNotEmpty
        ? state.latestGroups
        : state.groups;
    return <DownloadTask>[for (final group in source) ...group];
  }

  bool _sameUrl(String a, String b) {
    final na = DownloadLinkUtils.validateHttpUrl(a.trim()) ?? a.trim();
    final nb = DownloadLinkUtils.validateHttpUrl(b.trim()) ?? b.trim();
    return na == nb;
  }

  Future<bool> _checkStagingFileExists(String fileName) async {
    final override = DownloadAddSheet.stagingFileExistsOverride;
    if (override != null) return override(fileName);
    try {
      final path = await DownloadPaths.resolveSavePath(fileName: fileName);
      return await File(path).exists();
    } catch (e) {
      debugPrint('DownloadAddSheet: 检查同名文件失败 - $e');
      return false;
    }
  }

  void _finishSubmit({String? error}) {
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _submitError = error;
    });
  }

  Future<void> _onSubmit() async {
    if (_submitting) return;

    final rawUrl = _urlController.text.trim();
    final urlError = _urlValidationMessage(rawUrl);
    final normalizedUrl = urlError == null ? _normalizeUrl(rawUrl) : null;

    final rawFileName = _fileNameController.text.trim();
    final sanitizedName = rawFileName.isEmpty
        ? ''
        : _sanitizeFileNameOrFallback(rawFileName);
    final fileNameError = rawFileName.isEmpty || sanitizedName.isEmpty
        ? '请输入文件名'
        : null;

    final rawSha = _shaController.text.trim();
    final normalizedSha = rawSha.isEmpty
        ? null
        : DownloadLinkUtils.normalizeSha256(rawSha);
    final shaError = rawSha.isNotEmpty && normalizedSha == null
        ? '请输入 64 位十六进制 SHA-256'
        : null;

    final rawPriority = _priorityController.text.trim();
    final parsedPriority = rawPriority.isEmpty ? 0 : int.tryParse(rawPriority);
    final priorityError =
        parsedPriority == null || parsedPriority < -100 || parsedPriority > 100
        ? '优先级需为 -100 到 100 的整数'
        : null;

    final destinationError =
        _destinationKind == ManualDownloadDestinationKind.safDirectory &&
            (_safDestination == null || _safDestination!.treeUri.trim().isEmpty)
        ? '请选择保存文件夹'
        : null;

    final headersValid = _validateAllHeaders();

    setState(() {
      _urlError = urlError;
      _fileNameError = fileNameError;
      _shaError = shaError;
      _priorityError = priorityError;
      _destinationError = destinationError;
      _submitError = null;
    });

    if (urlError != null ||
        fileNameError != null ||
        shaError != null ||
        priorityError != null ||
        destinationError != null ||
        !headersValid) {
      return;
    }

    // 提交前把规范化后的 URL / 清洗后的文件名回写到输入框，便于用户确认。
    if (normalizedUrl != null && _urlController.text.trim() != normalizedUrl) {
      _setControllerText(_urlController, normalizedUrl);
    }
    if (_fileNameController.text.trim() != sanitizedName) {
      _setFileNameProgrammatic(sanitizedName);
    }

    setState(() {
      _submitting = true;
      _submitError = null;
    });

    var replaceExisting = false;
    var overwriteStaging = false;
    try {
      // 1) 同链接任务冲突检查（活动任务阻止；非活动记录确认后覆盖重下）
      final sameUrlTasks = _currentTasks()
          .where((task) => _sameUrl(task.url, normalizedUrl!))
          .toList(growable: false);
      final activeTask = sameUrlTasks
          .where((task) => task.isActive)
          .firstOrNull;
      if (activeTask != null) {
        await AppDialogs.showAlertSheet(
          context: context,
          title: '已有相同链接任务',
          message: '已有相同链接任务正在进行，请等待完成或在下载列表中查看。',
          confirmText: '知道了',
        );
        _finishSubmit();
        return;
      }
      final existingTask = sameUrlTasks.isEmpty ? null : sameUrlTasks.first;
      if (existingTask != null) {
        final confirmed = await AppDialogs.showConfirmSheet(
          context: context,
          title: '已有下载记录',
          message: '已有相同链接的下载记录，是否重新下载并覆盖已有记录？',
          confirmText: '覆盖重下',
          cancelText: '取消',
        );
        if (confirmed != true) {
          _finishSubmit();
          return;
        }
        replaceExisting = true;
      }
      if (!mounted) return;

      // 2) 应用内 staging 同名文件检查（确认覆盖）
      final stagingExists = await _checkStagingFileExists(sanitizedName);
      if (!mounted) return;
      if (stagingExists) {
        final confirmed = await AppDialogs.showConfirmSheet(
          context: context,
          title: '文件已存在',
          message: '应用下载目录中已存在同名文件「$sanitizedName」，是否覆盖？',
          confirmText: '覆盖',
          cancelText: '取消',
          isDangerous: true,
        );
        if (confirmed != true) {
          _finishSubmit();
          return;
        }
        overwriteStaging = true;
      }
      if (!mounted) return;

      // 3) 组装请求并提交
      final destination = _effectiveDestination;
      final request = ManualDownloadRequest(
        url: normalizedUrl!,
        fileName: sanitizedName,
        headers: _collectValidHeaders(),
        expectedSha256: normalizedSha,
        installAfterDownload:
            DownloadLinkUtils.isApkFileName(sanitizedName) &&
            _installAfterDownload,
        destination: destination,
        priority: parsedPriority!,
        connections: _connections,
        conflict: overwriteStaging ? 'replace' : _conflict,
        strictDedup: _strictDedup,
        applyAutoProxy: _applyAutoProxy,
      );
      final task = await ref
          .read(downloadManagerProvider.notifier)
          .addManualDownload(request, replaceExisting: replaceExisting);
      if (!mounted) return;
      if (task == null) {
        _finishSubmit(error: '添加下载失败，请检查链接或稍后重试');
        return;
      }

      await _persistDestination(destination);
      if (!mounted) return;
      final addedName = task.fileName.trim().isNotEmpty
          ? task.fileName.trim()
          : sanitizedName;
      setState(() {
        _submitting = false;
        _submitError = null;
      });
      Navigator.of(context).pop();
      AppDialogs.showSuccess('已添加下载：$addedName');
    } catch (e, st) {
      appLog.error('添加下载弹层: 提交失败 - $e', data: {'stack': '$st'});
      _finishSubmit(error: '添加下载失败：$e');
    }
  }

  // -------------------------------------------------------------------------
  // UI 构建
  // -------------------------------------------------------------------------

  Widget _sectionTitle(BuildContext context, String title) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.sm),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.72),
              borderRadius: AppRadius.allXS,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurface,
              fontWeight: AppTypography.weightSemiBold,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AppSheetScaffold(
      title: '添加下载',
      subtitle: '输入下载链接并选择保存位置',
      icon: const Icon(TablerIcons.link),
      actions: [
        TextButton(
          key: const Key('download_add_cancel_button'),
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('download_add_submit_button'),
          onPressed: _submitting ? null : () => unawaited(_onSubmit()),
          child: _submitting
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppLoading(
                      size: AppLoadingSize.small,
                      color: scheme.onPrimary,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    const Text('开始下载'),
                  ],
                )
              : const Text('开始下载'),
        ),
      ],
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_submitError != null) ...[
              Container(
                key: const Key('download_submit_error'),
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: AppRadius.allMD,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      TablerIcons.alert_circle,
                      size: AppTypography.iconSM,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        _submitError!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            _buildUrlSection(context),
            const SizedBox(height: AppSpacing.md),
            _buildFileNameSection(context),
            const SizedBox(height: AppSpacing.lg),
            _buildDestinationSection(context),
            const SizedBox(height: AppSpacing.sm),
            _buildAdvancedSection(context),
          ],
        ),
      ),
    );
  }

  Widget _buildUrlSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final buttonStyle = ButtonStyle(
      visualDensity: VisualDensity.compact,
      padding: WidgetStateProperty.all(
        const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
      ),
      shape: WidgetStateProperty.all(const StadiumBorder()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('download_url_field'),
          controller: _urlController,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          minLines: 1,
          maxLines: 4,
          onChanged: _onUrlChanged,
          decoration: _sheetInputDecoration(
            context,
            labelText: '下载链接',
            hintText: 'https://example.com/file.zip',
            errorText: _urlError,
            errorMaxLines: 2,
            helperText: '仅支持 HTTP(S) 单文件下载；可粘贴分享文本或 cURL',
            helperMaxLines: 2,
            prefixIcon: TablerIcons.link,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: [
            OutlinedButton.icon(
              key: const Key('download_paste_button'),
              style: buttonStyle,
              onPressed: _submitting
                  ? null
                  : () => unawaited(_pasteFromClipboard()),
              icon: const Icon(
                TablerIcons.clipboard,
                size: AppTypography.iconSM,
              ),
              label: const Text('粘贴'),
            ),
            OutlinedButton.icon(
              key: const Key('download_curl_import_button'),
              style: buttonStyle,
              onPressed: _submitting
                  ? null
                  : () => unawaited(_showCurlImportDialog()),
              icon: const Icon(TablerIcons.code, size: AppTypography.iconSM),
              label: const Text('导入 cURL'),
            ),
            FilledButton.tonalIcon(
              key: const Key('download_preview_button'),
              style: buttonStyle,
              onPressed: (_previewing || _submitting)
                  ? null
                  : () => unawaited(_previewLink()),
              icon: _previewing
                  ? AppLoading(
                      size: AppLoadingSize.small,
                      color: scheme.primary,
                    )
                  : const Icon(TablerIcons.search, size: AppTypography.iconSM),
              label: Text(_previewing ? '解析中…' : '解析链接'),
            ),
          ],
        ),
        if (_previewError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _previewError!,
            key: const Key('download_preview_error'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        if (_previewInfo != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _buildPreviewResult(context, _previewInfo!),
        ],
      ],
    );
  }

  Widget _buildPreviewResult(BuildContext context, DownloadPreviewInfo info) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final finalUrl = info.finalUrl?.trim() ?? '';
    final contentType = info.contentType?.trim() ?? '';
    final contentLength = info.contentLength;
    return Container(
      key: const Key('download_preview_result'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allMD,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                TablerIcons.info_circle,
                size: AppTypography.iconSM,
                color: scheme.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '链接预览',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: AppTypography.weightSemiBold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (finalUrl.isNotEmpty) ...[
            _previewRow(context, '最终地址', finalUrl, maxLines: 2),
            const SizedBox(height: AppSpacing.xs),
          ],
          _previewRow(
            context,
            '大小',
            contentLength != null && contentLength >= 0
                ? formatBytes(contentLength)
                : '未知',
          ),
          const SizedBox(height: AppSpacing.xs),
          _previewRow(context, '类型', contentType.isEmpty ? '未知' : contentType),
          const SizedBox(height: AppSpacing.xs),
          _previewRow(context, 'Range', info.supportsRange ? '支持分段' : '不支持分段'),
        ],
      ),
    );
  }

  Widget _previewRow(
    BuildContext context,
    String label,
    String value, {
    int maxLines = 1,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label：',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
          ),
        ),
      ],
    );
  }

  Widget _buildFileNameSection(BuildContext context) {
    return TextField(
      key: const Key('download_file_name_field'),
      controller: _fileNameController,
      textInputAction: TextInputAction.next,
      minLines: 1,
      maxLines: 2,
      onChanged: _onFileNameChanged,
      decoration: _sheetInputDecoration(
        context,
        labelText: '文件名',
        hintText: '下载后保存的文件名',
        errorText: _fileNameError,
        errorMaxLines: 2,
        helperText: _fileNameHelperText(),
        helperMaxLines: 2,
        prefixIcon: TablerIcons.file_text,
      ),
    );
  }

  Widget _buildDestinationSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final saf = _safDestination;
    final hasPickedSaf = saf != null && saf.treeUri.trim().isNotEmpty;
    final isSafSelected =
        _destinationKind == ManualDownloadDestinationKind.safDirectory;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(context, '保存位置'),
        _buildDestinationOption(
          context,
          key: const Key('download_destination_app'),
          label: '应用下载目录',
          subtitle: '推荐，支持应用内管理、安装与打开',
          icon: TablerIcons.download,
          selected: !isSafSelected,
          onTap: () => _selectDestinationKind(
            ManualDownloadDestinationKind.appDirectory,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        _buildDestinationOption(
          context,
          key: const Key('download_destination_saf'),
          label: '自选文件夹',
          subtitle: '完成后自动复制副本到指定文件夹',
          icon: TablerIcons.folder_open,
          selected: isSafSelected,
          onTap: () => _selectDestinationKind(
            ManualDownloadDestinationKind.safDirectory,
          ),
        ),
        if (isSafSelected) ...[
          const SizedBox(height: AppSpacing.sm),
          if (hasPickedSaf)
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: scheme.surfaceRaised,
                borderRadius: AppRadius.allMD,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        TablerIcons.folder,
                        size: AppTypography.iconMD,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '已选文件夹',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xs / 2),
                            Text(
                              saf.displayLabel,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurface,
                                fontWeight: AppTypography.weightMedium,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: [
                      TextButton.icon(
                        key: const Key('download_pick_folder_button'),
                        onPressed: (_pickingDirectory || _submitting)
                            ? null
                            : () => unawaited(_pickDirectory()),
                        icon: const Icon(
                          TablerIcons.refresh,
                          size: AppTypography.iconSM,
                        ),
                        label: const Text('更换'),
                      ),
                      TextButton.icon(
                        key: const Key('download_clear_folder_button'),
                        onPressed: _submitting ? null : _clearPickedDirectory,
                        icon: const Icon(
                          TablerIcons.x,
                          size: AppTypography.iconSM,
                        ),
                        label: const Text('清除'),
                      ),
                    ],
                  ),
                ],
              ),
            )
          else
            OutlinedButton.icon(
              key: const Key('download_pick_folder_button'),
              onPressed: (_pickingDirectory || _submitting)
                  ? null
                  : () => unawaited(_pickDirectory()),
              icon: _pickingDirectory
                  ? AppLoading(
                      size: AppLoadingSize.small,
                      color: scheme.primary,
                    )
                  : const Icon(
                      TablerIcons.folder_open,
                      size: AppTypography.iconSM,
                    ),
              label: Text(_pickingDirectory ? '选择中…' : '选择文件夹'),
            ),
          if (_destinationError != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _destinationError!,
              key: const Key('download_destination_error'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
          const SizedBox(height: AppSpacing.xs),
          Text(
            '下载完成后自动复制副本到该文件夹，应用内保留用于管理/安装',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDestinationOption(
    BuildContext context, {
    required Key key,
    required String label,
    required String subtitle,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        key: key,
        borderRadius: AppRadius.allMD,
        onTap: _submitting ? null : onTap,
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primaryContainer.withValues(alpha: 0.35)
                : scheme.surfaceRaised,
            borderRadius: AppRadius.allMD,
            border: Border.all(
              color: selected
                  ? scheme.primary.withValues(alpha: 0.52)
                  : scheme.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                icon,
                size: AppTypography.iconMD,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: selected ? scheme.primary : scheme.onSurface,
                        fontWeight: AppTypography.weightMedium,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs / 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAdvancedSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ExpansionTile(
      key: const Key('download_advanced_expansion'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      leading: Icon(
        TablerIcons.adjustments,
        size: AppTypography.iconMD,
        color: scheme.onSurfaceVariant,
      ),
      title: Text(
        '高级选项',
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: AppTypography.weightSemiBold,
        ),
      ),
      subtitle: Text(
        '请求头、SHA-256、安装与传输选项',
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      children: [
        _sectionTitle(context, '请求头'),
        Text(
          '支持自定义请求头；敏感请求头值默认隐藏，系统保留头不可覆盖',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (var i = 0; i < _headers.length; i++)
          _buildHeaderRow(context, i, _headers[i]),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('download_header_add'),
            onPressed: _submitting ? null : _addHeader,
            icon: const Icon(TablerIcons.plus, size: AppTypography.iconSM),
            label: const Text('添加请求头'),
          ),
        ),
        const Divider(),
        TextField(
          key: const Key('download_sha256_field'),
          controller: _shaController,
          keyboardType: TextInputType.text,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) {
            final raw = _shaController.text.trim();
            String? error;
            if (raw.isNotEmpty) {
              final normalized = DownloadLinkUtils.normalizeSha256(raw);
              if (normalized == null) {
                error = '请输入 64 位十六进制 SHA-256';
              }
            }
            setState(() => _shaError = error);
          },
          minLines: 1,
          maxLines: 2,
          decoration: _sheetInputDecoration(
            context,
            labelText: 'SHA-256 校验（可选）',
            hintText: '64 位十六进制',
            errorText: _shaError,
            errorMaxLines: 2,
            helperText: '下载完成后校验文件完整性',
            helperMaxLines: 2,
            prefixIcon: TablerIcons.shield_check,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_isCurrentApk)
          SwitchListTile(
            key: const Key('download_auto_install_switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('下载完成后自动安装'),
            subtitle: const Text('仅 APK 文件可安装'),
            value: _installAfterDownload,
            onChanged: _submitting
                ? null
                : (value) => setState(() => _installAfterDownload = value),
          ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('download_priority_field'),
          controller: _priorityController,
          keyboardType: const TextInputType.numberWithOptions(signed: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[-0-9]')),
          ],
          onChanged: (_) {
            final raw = _priorityController.text.trim();
            final parsed = raw.isEmpty ? 0 : int.tryParse(raw);
            String? error;
            if (parsed == null || parsed < -100 || parsed > 100) {
              error = '优先级需为 -100 到 100 的整数';
            }
            setState(() => _priorityError = error);
          },
          decoration: _sheetInputDecoration(
            context,
            labelText: '优先级（-100 ~ 100）',
            errorText: _priorityError,
            errorMaxLines: 2,
            helperText: '数值越高越优先，默认 0',
            helperMaxLines: 2,
            prefixIcon: TablerIcons.arrows_sort,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<int>(
          key: const Key('download_connections_dropdown'),
          initialValue: _connections ?? 0,
          isExpanded: true,
          decoration: _sheetInputDecoration(
            context,
            labelText: '连接数（分段）',
            helperText: '默认跟随全局设置',
            helperMaxLines: 2,
            prefixIcon: TablerIcons.route,
          ),
          items: const [
            DropdownMenuItem<int>(value: 0, child: Text('跟随全局')),
            DropdownMenuItem<int>(value: 1, child: Text('1')),
            DropdownMenuItem<int>(value: 2, child: Text('2')),
            DropdownMenuItem<int>(value: 4, child: Text('4')),
            DropdownMenuItem<int>(value: 8, child: Text('8')),
            DropdownMenuItem<int>(value: 16, child: Text('16')),
          ],
          onChanged: _submitting
              ? null
              : (value) {
                  setState(() {
                    _connections = (value == null || value == 0) ? null : value;
                  });
                },
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<String>(
          key: const Key('download_conflict_dropdown'),
          initialValue: _conflict,
          isExpanded: true,
          decoration: _sheetInputDecoration(
            context,
            labelText: '冲突策略',
            helperText: '同名文件或已有任务时的处理方式',
            helperMaxLines: 2,
            prefixIcon: TablerIcons.git_merge,
          ),
          items: const [
            DropdownMenuItem<String>(value: 'keep', child: Text('保持已有')),
            DropdownMenuItem<String>(value: 'replace', child: Text('重新下载')),
            DropdownMenuItem<String>(value: 'append', child: Text('另存一份')),
          ],
          onChanged: _submitting
              ? null
              : (value) {
                  if (value == null) return;
                  setState(() => _conflict = value);
                },
        ),
        const SizedBox(height: AppSpacing.sm),
        SwitchListTile(
          key: const Key('download_strict_dedup_switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('严格判重'),
          subtitle: const Text('相同链接与保存路径已有记录时提示'),
          value: _strictDedup,
          onChanged: _submitting
              ? null
              : (value) => setState(() => _strictDedup = value),
        ),
        SwitchListTile(
          key: const Key('download_auto_proxy_switch'),
          contentPadding: EdgeInsets.zero,
          title: const Text('GitHub 自动代理'),
          subtitle: const Text('GitHub 链接使用全局代理（关闭则直连）'),
          value: _applyAutoProxy,
          onChanged: _submitting
              ? null
              : (value) => setState(() => _applyAutoProxy = value),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  Widget _buildHeaderRow(BuildContext context, int index, _HeaderEntry entry) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = entry.nameController.text.trim();
    var sensitive = false;
    if (name.isNotEmpty) {
      try {
        sensitive = DownloadLinkUtils.isSensitiveHeaderName(name);
      } catch (_) {
        sensitive = false;
      }
    }
    return Padding(
      key: ValueKey('download_header_row_$index'),
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  key: Key('download_header_name_$index'),
                  controller: entry.nameController,
                  enabled: !_submitting,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => _onHeaderChanged(entry),
                  decoration: _sheetInputDecoration(
                    context,
                    labelText: '名称',
                    hintText: 'Referer',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                flex: 3,
                child: TextField(
                  key: Key('download_header_value_$index'),
                  controller: entry.valueController,
                  enabled: !_submitting,
                  obscureText: sensitive && entry.hideValue,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => _onHeaderChanged(entry),
                  decoration: _sheetInputDecoration(
                    context,
                    labelText: '值',
                    hintText: '值',
                    isDense: true,
                    suffixIcon: sensitive
                        ? IconButton(
                            key: Key('download_header_visibility_$index'),
                            tooltip: entry.hideValue ? '显示请求头值' : '隐藏请求头值',
                            icon: Icon(
                              entry.hideValue
                                  ? TablerIcons.eye
                                  : TablerIcons.eye_off,
                              size: AppTypography.iconSM,
                            ),
                            onPressed: () {
                              setState(
                                () => entry.hideValue = !entry.hideValue,
                              );
                            },
                          )
                        : null,
                  ),
                ),
              ),
              IconButton(
                key: Key('download_header_delete_$index'),
                tooltip: '删除请求头',
                onPressed: _submitting ? null : () => _removeHeader(entry),
                icon: Icon(
                  TablerIcons.trash,
                  size: AppTypography.iconSM,
                  color: scheme.error,
                ),
              ),
            ],
          ),
          if (entry.error != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                entry.error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
        ],
      ),
    );
  }
}

/// cURL 多行输入框（自管理控制器生命周期，随弹层路由销毁释放）。
class _CurlInputField extends StatefulWidget {
  const _CurlInputField({required this.onChanged});

  final ValueChanged<String> onChanged;

  @override
  State<_CurlInputField> createState() => _CurlInputFieldState();
}

class _CurlInputFieldState extends State<_CurlInputField> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '粘贴浏览器「复制为 cURL」的内容（仅支持 GET 请求）',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('download_curl_input_field'),
          controller: _controller,
          minLines: 5,
          maxLines: 10,
          keyboardType: TextInputType.multiline,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: widget.onChanged,
          decoration: _sheetInputDecoration(
            context,
            hintText: "curl 'https://example.com/file.zip' -H 'Referer: ...'",
            helperText: '最多显示 10 行，超出后内部滚动',
            helperMaxLines: 1,
          ),
        ),
      ],
    );
  }
}

/// 弹层内统一的输入框装饰：低对比度边框 + 柔和填充，避免默认黑色边线过强。
InputDecoration _sheetInputDecoration(
  BuildContext context, {
  String? labelText,
  String? hintText,
  String? errorText,
  String? helperText,
  int? errorMaxLines,
  int? helperMaxLines,
  IconData? prefixIcon,
  Widget? suffixIcon,
  bool isDense = false,
}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  OutlineInputBorder border(Color color, double width) =>
      AppBorders.inputBorder(
        context,
        borderRadius: AppRadius.allMD,
        color: color,
        width: width,
      );
  final softBorder = AppBorders.inputBorderColor(context);
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    errorText: errorText,
    errorMaxLines: errorMaxLines ?? 2,
    helperText: helperText,
    helperMaxLines: helperMaxLines ?? 2,
    filled: true,
    fillColor: scheme.inputFill.withValues(alpha: 0.5),
    isDense: isDense,
    contentPadding: EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: isDense ? AppSpacing.sm : AppSpacing.md,
    ),
    prefixIcon: prefixIcon == null
        ? null
        : Icon(
            prefixIcon,
            size: AppTypography.iconSM,
            color: scheme.onSurfaceVariant,
          ),
    prefixIconConstraints: prefixIcon == null
        ? null
        : const BoxConstraints(minWidth: 40, minHeight: 0),
    suffixIcon: suffixIcon,
    border: border(softBorder, 1),
    enabledBorder: border(softBorder, 1),
    focusedBorder: border(scheme.primary.withValues(alpha: 0.68), 1.5),
    disabledBorder: border(softBorder.withValues(alpha: 0.38), 1),
    errorBorder: border(scheme.error.withValues(alpha: 0.65), 1),
    focusedErrorBorder: border(scheme.error.withValues(alpha: 0.8), 1.5),
  );
}
