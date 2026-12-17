import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gstore/core/webview/web_userscript.dart';

/// 用户脚本库（文件化）。
///
/// 为什么落文件而不是 SharedPreferences：
/// - 单个脚本上限 8MB，SP 是全量预读，体积大会拖慢启动；
/// - 备份可以直接复制目录，不必 base64 膨胀；
/// - 用户可以用文件管理器查看 / 手工导出脚本库；
/// - GM 存储值和 `@require` 预载内容可以按脚本分文件保存。
///
/// 目录布局：
/// ```text
/// <support>/browser/userscripts/
///   index.json                # 元数据索引（version + scripts[]）
///   scripts/<id>.user.js      # 脚本体（含元数据块）
///   prelude/<id>.js           # @require 缓存（可选）
///   values/<id>.json          # GM_setValue 数据（可选）
/// ```
///
/// 所有写操作都经过同一条串行链（[_enqueueWrite]），并采用
/// 「写临时文件 → rename」的方式落盘，避免中途崩溃留下半截文件。
/// `index.json` 最后写，因此即使写入中断，旧索引仍然可用。
class BrowserScriptRepository extends ChangeNotifier {
  BrowserScriptRepository({
    Future<Directory> Function()? supportDirectory,
  }) : _supportDirectory = supportDirectory ?? _defaultSupportDirectory;

  static final BrowserScriptRepository instance = BrowserScriptRepository();

  /// 旧版 [WebUserScriptStore] 使用的 SharedPreferences key（只读迁移用）。
  static const String _legacyPrefsKey = 'web_userscripts_v1';
  static const String _indexFileName = 'index.json';
  static const int _indexVersion = 1;
  static const String _scriptsDirName = 'scripts';
  static const String _preludeDirName = 'prelude';
  static const String _valuesDirName = 'values';

  final Future<Directory> Function() _supportDirectory;
  final List<WebUserScript> _scripts = <WebUserScript>[];
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writeChain = Future<void>.value();
  Directory? _root;
  int _idSequence = 0;

  /// flutter_test / 未注册插件的宿主拿不到 path_provider，退化到临时目录，
  /// 让脚本库在测试和桌面预览里仍然可用（正式设备不会走到这里）。
  static Future<Directory> _defaultSupportDirectory() async {
    try {
      return await getApplicationSupportDirectory();
    } catch (error) {
      // flutter_test 默认 PathProviderPlatform 未实现会抛 UnimplementedError；
      // 缺少插件时抛 MissingPluginException。两者都降级到临时目录。
      debugPrint('BrowserScriptRepository: 缺少 path_provider，改用临时目录 - $error');
      return Directory(p.join(Directory.systemTemp.path, 'gstore-support'));
    }
  }

  List<WebUserScript> get scripts => List.unmodifiable(_scripts);
  bool get isLoaded => _loaded;

  List<WebUserScript> get enabledScripts => [
        for (final script in _scripts)
          if (script.enabled) script
      ];

  /// 当前 URL 命中的脚本（含已停用的，用于「本页使用的脚本」面板）。
  List<WebUserScript> scriptsForUrl(String? url) {
    if (url == null || url.isEmpty) return const [];
    return [
      for (final script in _scripts)
        if (script.matchesUrl(url)) script,
    ];
  }

  WebUserScript? scriptById(String id) {
    for (final script in _scripts) {
      if (script.id == id) return script;
    }
    return null;
  }

  /// 脚本库根目录（`<support>/browser/userscripts`）。
  Future<Directory> rootDirectory() => _rootDir();

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    final active = _loading;
    if (active != null) return active;
    final future = _load().whenComplete(() => _loading = null);
    _loading = future;
    return future;
  }

  /// 读取脚本库，返回当前快照。[force] 会重新读盘。
  Future<List<WebUserScript>> load({bool force = false}) async {
    if (force) {
      // 让进行中的加载先结束，避免并发读同一份 index。
      try {
        await _loading;
      } catch (_) {
        // 上一次加载失败不影响这次强制重读。
      }
      _loaded = false;
    }
    await ensureLoaded();
    return scripts;
  }

  Future<void> reload() => load(force: true);

  Future<void> _load() async {
    final root = await _rootDir();
    final indexFile = File(p.join(root.path, _indexFileName));
    if (!await indexFile.exists()) {
      // 首次启动：优先迁移旧 SharedPreferences，其次尝试从散落的脚本文件恢复。
      final migrated = await _migrateFromPrefs(root);
      if (!migrated) await _recoverFromDisk(root);
      _loaded = true;
      return;
    }

    List<Map<String, Object?>> entries;
    try {
      entries = _decodeIndex(await indexFile.readAsString());
    } catch (error) {
      debugPrint('BrowserScriptRepository: index 损坏，已备份并降级 - $error');
      await _backupCorruptIndex(indexFile);
      await _recoverFromDisk(root);
      _loaded = true;
      return;
    }

    final loaded = <WebUserScript>[];
    final seenIds = <String>{};
    for (final entry in entries) {
      try {
        final script = await _readEntry(root, entry);
        if (script.id.isEmpty || !seenIds.add(script.id)) continue;
        loaded.add(script);
      } catch (error) {
        debugPrint('BrowserScriptRepository: 跳过损坏脚本 ${entry['id']} - $error');
      }
    }
    _scripts
      ..clear()
      ..addAll(loaded);
    _loaded = true;
    debugPrint('BrowserScriptRepository: loaded ${_scripts.length} scripts');
  }

  Future<WebUserScript> _readEntry(
    Directory root,
    Map<String, Object?> entry,
  ) async {
    final id = entry['id']?.toString().trim() ?? '';
    if (id.isEmpty) throw const FormatException('index 条目缺少 id');

    final codePath =
        _safeRelativePath(entry['file']) ?? _scriptRelativePath(id);
    final code = await _readText(root, codePath);
    if (code == null) throw StateError('脚本文件不存在: $codePath');

    final preludePath =
        _safeRelativePath(entry['preludeFile']) ?? _preludeRelativePath(id);
    final valuesPath =
        _safeRelativePath(entry['valuesFile']) ?? _valuesRelativePath(id);

    return WebUserScript.fromJson({
      ...entry,
      'id': id,
      'code': code,
      'prelude': await _readText(root, preludePath) ?? '',
      'values': _decodeValues(await _readText(root, valuesPath), id),
    });
  }

  /// 从旧 SharedPreferences 迁移。返回是否「已处理」旧数据（成功迁移或无需迁移
  /// 但已清理）；写入文件失败时保留 key，下次启动重试。
  Future<bool> _migrateFromPrefs(Directory root) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_legacyPrefsKey);
    if (raw == null) return false;
    if (raw.trim().isEmpty) {
      await prefs.remove(_legacyPrefsKey);
      return false;
    }

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error) {
      // 内容损坏：保留 key，避免把用户数据直接丢掉。
      debugPrint('BrowserScriptRepository: 旧存储损坏，保留待下次重试 - $error');
      return false;
    }
    if (decoded is! List) {
      debugPrint('BrowserScriptRepository: 旧存储格式不认识，保留待下次重试');
      return false;
    }
    if (decoded.isEmpty) {
      await prefs.remove(_legacyPrefsKey);
      return false;
    }

    final seenKeys = <String>{};
    final seenIds = <String>{};
    final migrated = <WebUserScript>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      try {
        final script = WebUserScript.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (!seenKeys.add(script.key)) continue;
        migrated.add(_withUniqueId(script, seenIds));
      } catch (error) {
        debugPrint('BrowserScriptRepository: 旧脚本解析失败 - $error');
      }
    }
    if (migrated.isEmpty) {
      debugPrint('BrowserScriptRepository: 旧存储里没有可用脚本，保留待下次重试');
      return false;
    }

    _scripts
      ..clear()
      ..addAll(migrated);
    try {
      await _persistAll(root);
    } catch (error) {
      // 内存里已迁移，但磁盘失败：保留 key，下次启动再写一次。
      debugPrint('BrowserScriptRepository: 迁移写入失败，保留旧存储 - $error');
      return true;
    }
    await prefs.remove(_legacyPrefsKey);
    debugPrint(
      'BrowserScriptRepository: 已迁移 ${migrated.length} 个脚本到文件库',
    );
    return true;
  }

  /// index 丢失/损坏时的兜底：扫描 `scripts/*.user.js`，按文件名恢复 id，
  /// 重新解析元数据块，并重建索引。启用状态无法恢复（默认启用）。
  Future<void> _recoverFromDisk(Directory root) async {
    final recovered = <WebUserScript>[];
    final seenKeys = <String>{};
    try {
      final dir = Directory(p.join(root.path, _scriptsDirName));
      if (await dir.exists()) {
        final candidates = <File>[];
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File && entity.path.endsWith('.user.js')) {
            candidates.add(entity);
          }
        }
        candidates.sort((a, b) => a.path.compareTo(b.path));
        for (final file in candidates) {
          try {
            final fileName = p.basename(file.path);
            final id =
                fileName.substring(0, fileName.length - '.user.js'.length);
            final parsed = parseWebUserScript(
              await file.readAsString(),
              id: id,
            );
            final script = parsed.script;
            if (script == null) {
              debugPrint(
                'BrowserScriptRepository: 恢复时跳过非法脚本 $fileName - ${parsed.error}',
              );
              continue;
            }
            if (!seenKeys.add(script.key)) continue;
            final prelude = await _readText(root, _preludeRelativePath(id));
            final values = _decodeValues(
              await _readText(root, _valuesRelativePath(id)),
              id,
            );
            recovered.add(
              script.copyWith(prelude: prelude ?? '', values: values),
            );
          } catch (error) {
            debugPrint('BrowserScriptRepository: 恢复脚本失败 ${file.path} - $error');
          }
        }
      }
    } catch (error) {
      debugPrint('BrowserScriptRepository: 扫描脚本目录失败 - $error');
    }

    _scripts
      ..clear()
      ..addAll(recovered);
    if (recovered.isNotEmpty) {
      try {
        await _persistAll(root);
      } catch (error) {
        debugPrint('BrowserScriptRepository: 恢复后重建 index 失败 - $error');
      }
    }
    debugPrint('BrowserScriptRepository: 从磁盘恢复 ${recovered.length} 个脚本');
  }

  Future<void> _backupCorruptIndex(File indexFile) async {
    try {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await indexFile.rename('${indexFile.path}.corrupt-$stamp');
    } catch (_) {
      // 只读目录不应阻塞启动。
    }
  }

  Future<String?> _readText(Directory root, String? relative) async {
    if (relative == null || relative.isEmpty) return null;
    final file = File(p.join(root.path, relative));
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  Map<String, Object?> _decodeValues(String? raw, String id) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            entry.key.toString(): entry.value,
        };
      }
    } catch (error) {
      debugPrint('BrowserScriptRepository: values 解析失败 $id - $error');
    }
    return const {};
  }

  /// 安装 / 更新。同 `namespace + name` 视为同一个脚本：保留 id、启用状态、
  /// 安装时间和 GM 存储值。
  Future<({WebUserScript script, bool updated})> installWithResult(
    WebUserScript incoming, {
    String? sourcePath,
  }) async {
    await ensureLoaded();
    final now = DateTime.now().millisecondsSinceEpoch;
    final normalized = _applySourcePath(incoming, sourcePath);
    final index = _scripts.indexWhere((item) => item.key == normalized.key);

    if (index < 0) {
      final script = normalized.copyWith(
        id: _reserveId(
          normalized.id,
          {for (final item in _scripts) item.id},
        ),
        installedAt: normalized.installedAt > 0 ? normalized.installedAt : now,
        updatedAt: now,
      );
      _scripts.add(script);
      await _persistAll(await _rootDir());
      notifyListeners();
      return (script: script, updated: false);
    }

    final old = _scripts[index];
    final merged = normalized.copyWith(
      id: old.id,
      enabled: old.enabled,
      values: old.values,
      installedAt: old.installedAt > 0 ? old.installedAt : now,
      updatedAt: now,
      sourceUrl: normalized.sourceUrl.trim().isEmpty
          ? old.sourceUrl
          : normalized.sourceUrl,
    );
    _scripts[index] = merged;
    await _persistAll(await _rootDir());
    notifyListeners();
    return (script: merged, updated: true);
  }

  /// 安装或更新，返回落库后的脚本（更新时保留 id/启用状态/存储值）。
  Future<WebUserScript> install(
    WebUserScript incoming, {
    String? sourcePath,
  }) async {
    final result = await installWithResult(incoming, sourcePath: sourcePath);
    return result.script;
  }

  /// 按 id 覆盖写入（编辑脚本内容时用），保留安装时间和启用状态。
  Future<WebUserScript> update(String id, WebUserScript incoming) async {
    await ensureLoaded();
    final index = _scripts.indexWhere((item) => item.id == id);
    if (index < 0) throw StateError('脚本不存在: $id');

    final old = _scripts[index];
    final merged = incoming.copyWith(
      id: old.id,
      enabled: old.enabled,
      installedAt: old.installedAt > 0 ? old.installedAt : incoming.installedAt,
      values: incoming.values.isEmpty ? old.values : incoming.values,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _scripts[index] = merged;
    await _persistAll(await _rootDir());
    notifyListeners();
    return merged;
  }

  Future<void> setEnabled(String id, bool enabled) async {
    await ensureLoaded();
    final index = _scripts.indexWhere((script) => script.id == id);
    if (index < 0) return;
    if (_scripts[index].enabled == enabled) return;
    _scripts[index] = _scripts[index].copyWith(enabled: enabled);
    await _persistAll(await _rootDir());
    notifyListeners();
  }

  Future<void> remove(String id) async {
    await ensureLoaded();
    final index = _scripts.indexWhere((script) => script.id == id);
    if (index < 0) return;
    _scripts.removeAt(index);
    final root = await _rootDir();
    await _deleteIfExists(root, _scriptRelativePath(id));
    await _deleteIfExists(root, _preludeRelativePath(id));
    await _deleteIfExists(root, _valuesRelativePath(id));
    await _persistAll(root);
    notifyListeners();
  }

  Future<String> readCode(String id) async {
    await ensureLoaded();
    final script = scriptById(id);
    if (script != null) return script.code;
    return await _readText(await _rootDir(), _scriptRelativePath(id)) ?? '';
  }

  Future<void> setValue(String id, String key, Object? value) async {
    await ensureLoaded();
    final index = _scripts.indexWhere((script) => script.id == id);
    if (index < 0) return;
    final script = _scripts[index];
    final values = Map<String, Object?>.from(script.values)..[key] = value;
    _scripts[index] = script.copyWith(values: values);
    await _persistAll(await _rootDir());
  }

  Future<void> deleteValue(String id, String key) async {
    await ensureLoaded();
    final index = _scripts.indexWhere((script) => script.id == id);
    if (index < 0) return;
    final script = _scripts[index];
    if (!script.values.containsKey(key)) return;
    final values = Map<String, Object?>.from(script.values)..remove(key);
    _scripts[index] = script.copyWith(values: values);
    await _persistAll(await _rootDir());
  }

  /// 返回恢复脚本库所需的全部文件，key 相对于 `userscripts/` 目录。
  ///
  /// [ids] 非空时只导出选中的脚本，`index.json` 也只包含这些脚本（保证
  /// [importZip] 能完整还原）。
  Future<Map<String, List<int>>> exportFiles({Iterable<String>? ids}) async {
    await ensureLoaded();
    final selected = _select(ids);
    final files = <String, List<int>>{
      _indexFileName: utf8.encode(_encodeIndex(selected)),
    };
    for (final script in selected) {
      files[_scriptRelativePath(script.id)] = utf8.encode(script.code);
      if (script.prelude.isNotEmpty) {
        files[_preludeRelativePath(script.id)] = utf8.encode(script.prelude);
      }
      if (script.values.isNotEmpty) {
        files[_valuesRelativePath(script.id)] = utf8.encode(
          jsonEncode(script.values),
        );
      }
    }
    return files;
  }

  /// 从解开的文件集合（key 可带 `userscripts/` 前缀）导入，返回导入条数。
  Future<int> importFiles(
    Map<String, List<int>> files, {
    bool overwrite = true,
    bool preserveLocalState = true,
  }) async {
    final normalized = <String, List<int>>{};
    for (final entry in files.entries) {
      final name = _normalizeRelative(entry.key, stripUserscripts: true);
      if (name == null) continue;
      normalized[name] = entry.value;
    }

    final indexBytes = normalized[_indexFileName];
    if (indexBytes == null) {
      debugPrint('BrowserScriptRepository: 导入包缺少 $_indexFileName');
      return 0;
    }

    List<Map<String, Object?>> entries;
    try {
      entries = _decodeIndex(utf8.decode(indexBytes, allowMalformed: true));
    } catch (error) {
      debugPrint('BrowserScriptRepository: 导入 index 解析失败 - $error');
      return 0;
    }

    await ensureLoaded();
    final now = DateTime.now().millisecondsSinceEpoch;
    var imported = 0;

    for (final entry in entries) {
      try {
        final id = entry['id']?.toString().trim() ?? '';
        if (id.isEmpty) continue;

        final codePath =
            _safeRelativePath(entry['file']) ?? _scriptRelativePath(id);
        final codeBytes = normalized[codePath];
        if (codeBytes == null) {
          debugPrint('BrowserScriptRepository: 导入包缺少脚本体 $codePath');
          continue;
        }
        final preludeBytes = normalized[
            _safeRelativePath(entry['preludeFile']) ??
                _preludeRelativePath(id)];
        final valuesBytes = normalized[
            _safeRelativePath(entry['valuesFile']) ?? _valuesRelativePath(id)];

        final script = WebUserScript.fromJson({
          ...entry,
          'id': id,
          'code': utf8.decode(codeBytes, allowMalformed: true),
          'prelude': preludeBytes == null
              ? ''
              : utf8.decode(preludeBytes, allowMalformed: true),
          'values': _decodeValues(
            valuesBytes == null
                ? null
                : utf8.decode(valuesBytes, allowMalformed: true),
            id,
          ),
        });

        final existing = _scripts.indexWhere((item) => item.key == script.key);
        if (existing >= 0) {
          if (!overwrite) continue;
          final old = _scripts[existing];
          _scripts[existing] = preserveLocalState
              ? script.copyWith(
                  id: old.id,
                  enabled: old.enabled,
                  installedAt:
                      old.installedAt > 0 ? old.installedAt : script.installedAt,
                  // 包里没带 values 时保留本地值，避免恢复旧备份把新数据清空。
                  values: script.values.isEmpty ? old.values : script.values,
                  updatedAt: now,
                )
              : script.copyWith(
                  id: old.id,
                  installedAt: script.installedAt,
                  updatedAt: script.updatedAt,
                );
        } else {
          _scripts.add(
            script.copyWith(
              id: _reserveId(
                script.id,
                {for (final item in _scripts) item.id},
              ),
              updatedAt: now,
            ),
          );
        }
        imported++;
      } catch (error) {
        debugPrint('BrowserScriptRepository: 导入脚本失败 ${entry['id']} - $error');
      }
    }

    if (imported > 0) {
      await _persistAll(await _rootDir());
      notifyListeners();
    }
    return imported;
  }

  /// 导出 zip。[ids] 非空时只导出选中脚本（索引同步裁剪，可被 [importZip]
  /// 还原）。
  Future<Uint8List> exportZip({Iterable<String>? ids}) async {
    final files = await exportFiles(ids: ids);
    final archive = Archive();
    files.forEach((name, bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) throw StateError('导出压缩包失败');
    return Uint8List.fromList(encoded);
  }

  /// 导入 [exportZip] 产出的 zip（也接受备份包里 `userscripts/` 段）。
  Future<int> importZip(Uint8List bytes, {bool overwrite = true}) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (error) {
      debugPrint('BrowserScriptRepository: zip 解析失败 - $error');
      return 0;
    }
    final files = <String, List<int>>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final content = file.content;
      if (content is List<int>) files[file.name] = content;
    }
    return importFiles(files, overwrite: overwrite);
  }

  /// 清空脚本库（测试与「重置设置」用）。
  Future<void> debugReset() async {
    try {
      await _writeChain;
    } catch (_) {
      // 之前的写失败不影响重置。
    }
    _scripts.clear();
    _loaded = false;
    _loading = null;
    _idSequence = 0;
    final support = await _supportDirectory();
    final root = Directory(p.join(support.path, 'browser', 'userscripts'));
    if (await root.exists()) await root.delete(recursive: true);
    _root = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_legacyPrefsKey);
    notifyListeners();
  }

  List<WebUserScript> _select(Iterable<String>? ids) {
    if (ids == null) return List<WebUserScript>.of(_scripts);
    final wanted =
        ids.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet();
    return [
      for (final script in _scripts)
        if (wanted.contains(script.id)) script,
    ];
  }

  WebUserScript _applySourcePath(WebUserScript script, String? sourcePath) {
    final trimmed = sourcePath?.trim() ?? '';
    if (trimmed.isEmpty) return script;
    return script.copyWith(sourceUrl: trimmed);
  }

  WebUserScript _withUniqueId(WebUserScript script, Set<String> taken) =>
      script.copyWith(id: _reserveId(script.id, taken));

  String _reserveId(String preferred, Set<String> taken) {
    var id = preferred.trim();
    if (id.isEmpty || taken.contains(id)) {
      id = _newId();
      while (taken.contains(id)) {
        id = _newId();
      }
    }
    taken.add(id);
    return id;
  }

  String _newId() {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final suffix = (_idSequence++).toRadixString(36);
    return 'us-$stamp-$suffix';
  }

  String _encodeIndex(Iterable<WebUserScript> scripts) => jsonEncode({
        'version': _indexVersion,
        'scripts': [for (final script in scripts) _metadataJson(script)],
      });

  List<Map<String, Object?>> _decodeIndex(String raw) {
    final decoded = jsonDecode(raw);
    final list = decoded is Map ? decoded['scripts'] : decoded;
    if (list is! List) throw const FormatException('index.json 缺少 scripts 数组');
    return [
      for (final item in list)
        if (item is Map)
          item.map((key, value) => MapEntry(key.toString(), value)),
    ];
  }

  Map<String, Object?> _metadataJson(WebUserScript script) => {
        'id': script.id,
        'name': script.name,
        'namespace': script.namespace,
        'version': script.version,
        'description': script.description,
        'author': script.author,
        'icon': script.icon,
        'matches': script.matches,
        'includes': script.includes,
        'excludes': script.excludes,
        'requires': script.requires,
        'grants': script.grants,
        'runAt': script.runAt,
        'sourceUrl': script.sourceUrl,
        'enabled': script.enabled,
        'installedAt': script.installedAt,
        'updatedAt': script.updatedAt,
        'file': _scriptRelativePath(script.id),
        'preludeFile': _preludeRelativePath(script.id),
        'valuesFile': _valuesRelativePath(script.id),
        'hash': 'sha256:${sha256.convert(utf8.encode(script.code))}',
      };

  Future<void> _persistAll(Directory root) {
    // 快照在入队时确定，保证落盘顺序与内存变更顺序一致。
    final snapshot = List<WebUserScript>.of(_scripts);
    final index = _encodeIndex(snapshot);
    return _enqueueWrite(() async {
      for (final script in snapshot) {
        await _writeText(root, _scriptRelativePath(script.id), script.code);
        if (script.prelude.isEmpty) {
          await _deleteIfExists(root, _preludeRelativePath(script.id));
        } else {
          await _writeText(
              root, _preludeRelativePath(script.id), script.prelude);
        }
        if (script.values.isEmpty) {
          await _deleteIfExists(root, _valuesRelativePath(script.id));
        } else {
          await _writeText(
            root,
            _valuesRelativePath(script.id),
            jsonEncode(script.values),
          );
        }
      }
      // index 最后写：中途崩溃时旧索引仍然自洽。
      await _writeText(root, _indexFileName, index);
    });
  }

  Future<void> _enqueueWrite(Future<void> Function() action) {
    final next = _writeChain.then((_) => action());
    _writeChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writeText(
    Directory root,
    String relative,
    String text,
  ) async {
    final file = File(p.join(root.path, relative));
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(text, flush: true);
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      // Windows 上 rename 不能覆盖已有文件。
      await _deleteIfExists(root, relative);
      await temp.rename(file.path);
    }
  }

  Future<void> _deleteIfExists(Directory root, String relative) async {
    if (relative.isEmpty) return;
    final file = File(p.join(root.path, relative));
    if (await file.exists()) await file.delete();
  }

  Future<Directory> _rootDir() async {
    final cached = _root;
    if (cached != null) {
      await cached.create(recursive: true);
      return cached;
    }
    final support = await _supportDirectory();
    final root = Directory(p.join(support.path, 'browser', 'userscripts'));
    await root.create(recursive: true);
    _root = root;
    return root;
  }

  String _scriptRelativePath(String id) =>
      '$_scriptsDirName/${_safeId(id)}.user.js';
  String _preludeRelativePath(String id) =>
      '$_preludeDirName/${_safeId(id)}.js';
  String _valuesRelativePath(String id) =>
      '$_valuesDirName/${_safeId(id)}.json';

  String _safeId(String id) {
    final safe = id.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return safe.isEmpty ? 'unnamed' : safe;
  }

  String? _safeRelativePath(Object? raw) {
    if (raw is! String) return null;
    return _normalizeRelative(raw);
  }

  String? _normalizeRelative(String raw, {bool stripUserscripts = false}) {
    final text = raw.replaceAll('\\', '/').trim();
    if (text.isEmpty) return null;
    final segments = <String>[];
    for (final segment in text.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') return null;
      segments.add(segment);
    }
    if (stripUserscripts &&
        segments.isNotEmpty &&
        segments.first == 'userscripts') {
      segments.removeAt(0);
    }
    if (segments.isEmpty) return null;
    return segments.join('/');
  }
}
