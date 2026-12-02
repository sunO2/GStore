/// Bundled Agent Skills backed by the standard `SKILL.md` format.
///
/// Genkit's Skills Middleware reads skills from a filesystem directory. Flutter
/// assets are not directly addressable by `dart:io`, so the bundled files are
/// copied into application support storage once per [AgentSkillStore] instance.
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const _assetPrefix = 'assets/skills/';
const _targetDirectoryName = 'agent_skills';
const _profilesDirectoryName = 'agent_skills_profiles';
final _skillNamePattern = RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$');

/// Extracts bundled skills and provides safe, read-only access to them.
class AgentSkillStore {
  AgentSkillStore({
    AssetBundle? bundle,
    Future<Directory> Function()? supportDirectory,
  })  : _bundle = bundle ?? rootBundle,
        _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final AssetBundle _bundle;
  final Future<Directory> Function() _supportDirectory;
  Directory? _directory;
  Future<Directory>? _extraction;
  final Map<String, Future<Directory>> _profileExtractions = {};

  /// 进程内共享的根目录解压任务（key = 目标路径）。
  ///
  /// 主助手与多个子 Agent 会各自 new 一个 [AgentSkillStore]；如果每个实例
  /// 都自己「删除 + 重建」同一个 `agent_skills`，后到的实例会删除已被删掉的
  /// 路径并抛 `PathNotFoundException`。这里按目标路径共享同一个 Future，
  /// 保证同一进程内只解压一次。
  static final Map<String, Future<Directory>> _sharedExtractions = {};

  /// 进程内共享的 Profile 目录构建任务（key = 目标路径）。
  static final Map<String, Future<Directory>> _sharedProfileExtractions = {};

  /// The extracted skills directory. Null until [ensureExtracted] completes.
  Directory? get directory => _directory;

  /// Copies every bundled `SKILL.md` into application support storage.
  ///
  /// The destination is rebuilt on the first call so removed or renamed skills
  /// cannot linger across app updates. Subsequent calls reuse the same result.
  Future<Directory> ensureExtracted() async {
    if (_extraction != null) return _extraction!;
    try {
      return await (_extraction = _extract());
    } catch (_) {
      _extraction = null;
      rethrow;
    }
  }

  Future<Directory> _extract() async {
    final manifest = await AssetManifest.loadFromAssetBundle(_bundle);
    final assets = manifest.listAssets().where((asset) {
      return asset.startsWith(_assetPrefix) && asset.endsWith('/SKILL.md');
    }).toList()
      ..sort();

    if (assets.isEmpty) {
      throw StateError(
          'No bundled Agent Skills were found under $_assetPrefix');
    }

    final support = await _supportDirectory();
    final target = Directory(p.join(support.path, _targetDirectoryName));
    final shared = _sharedExtractions[target.path];
    if (shared != null) {
      _directory = await shared;
      return _directory!;
    }
    final future = _extractInto(target, assets);
    _sharedExtractions[target.path] = future;
    try {
      _directory = await future;
      return _directory!;
    } catch (_) {
      _sharedExtractions.remove(target.path);
      rethrow;
    }
  }

  Future<Directory> _extractInto(
    Directory target,
    List<String> assets,
  ) async {
    await _deleteIfExists(target);
    await target.create(recursive: true);

    for (final asset in assets) {
      final relativePath = asset.substring(_assetPrefix.length);
      final file = File(p.join(target.path, relativePath));
      await file.parent.create(recursive: true);
      await file.writeAsString(await _bundle.loadString(asset), flush: true);
    }

    debugPrint(
        'AgentSkillStore: extracted ${assets.length} skills to ${target.path}');
    return target;
  }

  /// Builds a profile-scoped skill directory.
  ///
  /// Genkit's Skills Middleware scans one directory, so loading a subset means
  /// giving it a directory that contains only the selected skills. Passing
  /// `null` keeps the old behaviour (all bundled skills).
  ///
  /// Missing or invalid skill names are logged and skipped: a profile that asks
  /// for a skill shipped by a newer app version must not break generation.
  Future<Directory> ensureProfileSkills(
    String profileId,
    Iterable<String>? skillIds,
  ) async {
    if (skillIds == null) return ensureExtracted();
    final names = skillIds
        .map((name) => name.trim())
        .where((name) {
          final ok = _skillNamePattern.hasMatch(name);
          if (!ok) {
            debugPrint('AgentSkillStore: 跳过非法 Skill 名 "$name"');
          }
          return ok;
        })
        .toSet()
        .toList()
      ..sort();
    final key = '$profileId:${names.join(',')}';
    final cached = _profileExtractions[key];
    if (cached != null) return cached;
    final future = _extractProfile(profileId, names);
    _profileExtractions[key] = future;
    try {
      return await future;
    } catch (_) {
      _profileExtractions.remove(key);
      rethrow;
    }
  }

  Future<Directory> _extractProfile(
    String profileId,
    Iterable<String> skillIds,
  ) async {
    final all = await ensureExtracted();
    final support = await _supportDirectory();
    final safeProfile = profileId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final target = Directory(
      p.join(support.path, _profilesDirectoryName, safeProfile),
    );
    final shared = _sharedProfileExtractions[target.path];
    if (shared != null) return shared;
    final future = _extractProfileInto(
      target,
      profileId,
      skillIds,
      all,
    );
    _sharedProfileExtractions[target.path] = future;
    try {
      return await future;
    } catch (_) {
      _sharedProfileExtractions.remove(target.path);
      rethrow;
    }
  }

  Future<Directory> _extractProfileInto(
    Directory target,
    String profileId,
    Iterable<String> skillIds,
    Directory all,
  ) async {
    await _deleteIfExists(target);
    await target.create(recursive: true);

    var copied = 0;
    for (final name in skillIds) {
      final source = Directory(p.join(all.path, name));
      if (!await source.exists()) {
        debugPrint('AgentSkillStore: Profile "$profileId" 缺少 Skill "$name"');
        continue;
      }
      await _copyDirectory(source, Directory(p.join(target.path, name)));
      copied++;
    }
    debugPrint(
      'AgentSkillStore: profile "$profileId" prepared $copied skills at '
      '${target.path}',
    );
    return target;
  }

  /// 删除目录；已被并发任务删掉时视为成功。
  static Future<void> _deleteIfExists(Directory target) async {
    try {
      if (await target.exists()) {
        await target.delete(recursive: true);
      }
    } on PathNotFoundException {
      // 另一个 AgentSkillStore 实例已经删掉了同一路径。
    }
  }

  Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final destination = p.join(target.path, p.basename(entity.path));
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(destination));
      } else if (entity is File) {
        await entity.copy(destination);
      }
    }
  }

  /// Reads one skill by its directory name.
  ///
  /// Only lowercase kebab-case names are accepted, preventing path traversal
  /// outside the extracted skills directory.
  Future<String> readSkill(String skillName) async {
    final name = skillName.trim();
    if (!_skillNamePattern.hasMatch(name)) {
      throw ArgumentError('Invalid skill name: $skillName');
    }

    final dir = await ensureExtracted();
    final file = File(p.join(dir.path, name, 'SKILL.md'));
    if (!await file.exists()) {
      throw StateError('Skill not found: $name');
    }
    return file.readAsString();
  }
}
