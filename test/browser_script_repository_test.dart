import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_script_repository.dart';
import 'package:gstore/core/webview/web_userscript.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

String _userScript({
  required String name,
  String namespace = 'gstore.ai',
  String version = '1.0.0',
  String match = 'https://example.com/*',
  String body = "document.body.dataset.gstore = '1';",
}) =>
    '''
// ==UserScript==
// @name         $name
// @namespace    $namespace
// @version      $version
// @description  demo script
// @match        $match
// @grant        GM_addStyle
// ==/UserScript==
(function () {
  $body
})();
''';

WebUserScript _parse({
  required String name,
  String namespace = 'gstore.ai',
  String version = '1.0.0',
}) =>
    parseWebUserScript(
      _userScript(name: name, namespace: namespace, version: version),
    ).script!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  var sequence = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('gstore_script_repo_test_');
    sequence = 0;
  });

  tearDown(() async {
    if (await support.exists()) {
      await support.delete(recursive: true);
    }
  });

  Directory nextDirectory() =>
      Directory(p.join(support.path, 'lib${sequence++}'))..createSync();

  BrowserScriptRepository repository([Directory? directory]) =>
      BrowserScriptRepository(
        supportDirectory: () async => directory ?? nextDirectory(),
      );

  Future<Directory> repoRoot(BrowserScriptRepository repo) =>
      repo.rootDirectory();

  group('SP 迁移', () {
    test('旧 SharedPreferences 脚本迁移成文件后删除 key', () async {
      final legacy = parseWebUserScript(_userScript(name: '旧脚本')).script!;
      SharedPreferences.setMockInitialValues({
        'web_userscripts_v1': jsonEncode([legacy.toJson()]),
      });

      final directory = nextDirectory();
      final repo = repository(directory);
      await repo.ensureLoaded();

      expect(repo.scripts, hasLength(1));
      expect(repo.scripts.single.name, '旧脚本');
      expect(repo.scripts.single.values, isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('web_userscripts_v1'), isNull);

      final root = await repoRoot(repo);
      final indexFile = File(p.join(root.path, 'index.json'));
      expect(await indexFile.exists(), isTrue);
      final index =
          jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
      expect(index['version'], 1);
      final entries = index['scripts'] as List;
      expect(entries, hasLength(1));
      expect((entries.single as Map)['id'], legacy.id);
      expect(
        await File(p.join(root.path, 'scripts', '${legacy.id}.user.js'))
            .exists(),
        isTrue,
      );

      // 迁移后重新加载不应重复迁移。
      final reopened = repository(directory);
      await reopened.ensureLoaded();
      expect(reopened.scripts, hasLength(1));
    });

    test('旧存储内容损坏时保留 key，不清空用户数据', () async {
      SharedPreferences.setMockInitialValues({
        'web_userscripts_v1': '{broken',
      });

      final repo = repository();
      await repo.ensureLoaded();
      expect(repo.scripts, isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('web_userscripts_v1'), '{broken');
    });
  });

  group('安装 / 更新', () {
    test('install 生成时间戳与来源，更新时保留 id/启用状态/存储值', () async {
      final directory = nextDirectory();
      final repo = repository(directory);
      final first = await repo.install(
        _parse(name: '隐藏侧边栏'),
        sourcePath: 'workspace://tab-12/scripts/hide-sidebar.user.js',
      );

      expect(first.id, isNotEmpty);
      expect(first.installedAt, greaterThan(0));
      expect(first.updatedAt, greaterThan(0));
      expect(first.sourceUrl, startsWith('workspace://'));
      expect(first.enabled, isTrue);

      await repo.setEnabled(first.id, false);
      await repo.setValue(first.id, 'count', 3);

      final updated =
          await repo.install(_parse(name: '隐藏侧边栏', version: '2.0.0'));

      expect(repo.scripts, hasLength(1));
      expect(updated.id, first.id);
      expect(updated.version, '2.0.0');
      expect(updated.enabled, isFalse);
      expect(updated.values['count'], 3);
      expect(updated.installedAt, first.installedAt);
      // 传入空 sourceUrl 时保留旧来源。
      expect(updated.sourceUrl, first.sourceUrl);

      final reopened = repository(directory);
      await reopened.ensureLoaded();
      expect(reopened.scripts.single.id, first.id);
      expect(reopened.scripts.single.enabled, isFalse);
      expect(reopened.scripts.single.values['count'], 3);
    });

    test('namespace 为空时按 local::name 去重，不同 id 不会串味', () async {
      final repo = repository();
      final local = await repo.install(_parse(name: '同名脚本', namespace: ''));
      final namespaced = await repo.install(_parse(name: '同名脚本'));

      expect(local.key, 'local::同名脚本');
      expect(namespaced.key, 'gstore.ai::同名脚本');
      expect(local.id, isNot(namespaced.id));
      expect(repo.scripts, hasLength(2));

      final again = await repo.install(
        _parse(name: '同名脚本', namespace: '', version: '2.0.0'),
      );
      expect(again.id, local.id);
      expect(repo.scripts, hasLength(2));
      expect(repo.scriptById(again.id)!.version, '2.0.0');
    });
  });

  group('状态 / 存储值', () {
    test('setEnabled / readCode / setValue / deleteValue / remove', () async {
      final repo = repository();
      final script = await repo.install(_parse(name: '操作测试'));

      expect(await repo.readCode(script.id), contains('==UserScript=='));

      await repo.setEnabled(script.id, false);
      expect(repo.scriptById(script.id)!.enabled, isFalse);
      await repo.reload();
      expect(repo.scriptById(script.id)!.enabled, isFalse);

      final root = await repoRoot(repo);
      final valuesFile = File(p.join(root.path, 'values', '${script.id}.json'));

      await repo.setValue(script.id, 'token', 'abc');
      expect(jsonDecode(await valuesFile.readAsString()), {'token': 'abc'});

      await repo.deleteValue(script.id, 'token');
      expect(await valuesFile.exists(), isFalse);
      expect(repo.scriptById(script.id)!.values, isEmpty);

      await repo.remove(script.id);
      expect(repo.scripts, isEmpty);
      expect(
        await File(p.join(root.path, 'scripts', '${script.id}.user.js'))
            .exists(),
        isFalse,
      );

      await repo.reload();
      expect(repo.scripts, isEmpty);
    });

    test('移除后 index 不再包含该脚本', () async {
      final repo = repository();
      final a = await repo.install(_parse(name: 'A'));
      final b = await repo.install(_parse(name: 'B'));
      await repo.remove(a.id);

      final root = await repoRoot(repo);
      final index = jsonDecode(
        await File(p.join(root.path, 'index.json')).readAsString(),
      ) as Map<String, dynamic>;
      final ids = [
        for (final entry in index['scripts'] as List)
          (entry as Map)['id'] as String,
      ];
      expect(ids, [b.id]);
    });
  });

  group('导入 / 导出', () {
    test('exportZip(ids) 只导出选中脚本，且能被 importZip 还原', () async {
      final repo = repository();
      final a = await repo.install(_parse(name: '脚本 A'));
      final b = await repo.install(_parse(name: '脚本 B'));
      await repo.setValue(a.id, 'token', 'x');

      final zip = await repo.exportZip(ids: [a.id]);
      final archive = ZipDecoder().decodeBytes(zip);
      final names = {
        for (final file in archive.files)
          if (file.isFile) file.name,
      };
      expect(
        names,
        containsAll([
          'index.json',
          'scripts/${a.id}.user.js',
          'values/${a.id}.json',
        ]),
      );
      expect(names.any((name) => name.contains(b.id)), isFalse);

      final indexFile = archive.files.firstWhere(
        (file) => file.name == 'index.json',
      );
      final index = jsonDecode(utf8.decode(indexFile.content as List<int>))
          as Map<String, dynamic>;
      final entries = index['scripts'] as List;
      expect(entries, hasLength(1));
      expect((entries.single as Map)['id'], a.id);

      final target = repository();
      expect(await target.importZip(zip), 1);
      expect(target.scripts.single.name, '脚本 A');
      expect(target.scripts.single.values['token'], 'x');
      expect(
        await target.importZip(zip, overwrite: false),
        0,
      );
      expect(target.scripts, hasLength(1));
    });

    test('全量 exportZip 可还原全部脚本与存储值', () async {
      final repo = repository();
      await repo.install(_parse(name: 'A'));
      final b = await repo.install(_parse(name: 'B'));
      await repo.setValue(b.id, 'flag', true);

      final zip = await repo.exportZip();
      final target = repository();
      expect(await target.importZip(zip), 2);
      expect(target.scripts.map((script) => script.name), ['A', 'B']);
      expect(target.scripts.last.values['flag'], true);
    });

    test('importFiles 接受备份包里的 userscripts/ 前缀', () async {
      final repo = repository();
      final script = await repo.install(_parse(name: '备份脚本'));
      final files = await repo.exportFiles();
      final prefixed = {
        for (final entry in files.entries)
          'userscripts/${entry.key}': entry.value,
      };

      final target = repository();
      expect(await target.importFiles(prefixed), 1);
      expect(target.scripts.single.id, script.id);
      expect(target.scripts.single.name, '备份脚本');
    });

    test('overwrite=false 时同 key 不覆盖，overwrite=true 覆盖并保留本地启用状态', () async {
      final repo = repository();
      final local = await repo.install(_parse(name: '同名', version: '1.0.0'));
      await repo.setEnabled(local.id, false);

      final zip = await repo.exportZip();
      final update = await repo.install(_parse(name: '同名', version: '2.0.0'));
      expect(update.version, '2.0.0');

      expect(await repo.importZip(zip, overwrite: false), 0);
      expect(repo.scripts.single.version, '2.0.0');

      expect(await repo.importZip(zip), 1);
      expect(repo.scripts.single.version, '1.0.0');
      expect(repo.scripts.single.id, local.id);
      expect(repo.scripts.single.enabled, isFalse);
    });

    test('importFiles preserveLocalState=false 还原备份的启用状态与存储值', () async {
      final repo = repository();
      final local = await repo.install(_parse(name: '备份脚本', version: '1.0.0'));
      await repo.setEnabled(local.id, false);
      await repo.setValue(local.id, 'localOnly', 'old');

      final source = repository();
      final backedUp = await source.install(
        _parse(name: '备份脚本', version: '2.0.0'),
      );
      await source.setValue(backedUp.id, 'fromBackup', true);
      final files = {
        for (final entry in (await source.exportFiles()).entries)
          'userscripts/${entry.key}': entry.value,
      };

      expect(
        await repo.importFiles(
          files,
          overwrite: true,
          preserveLocalState: false,
        ),
        1,
      );
      final restored = repo.scripts.single;
      expect(restored.version, '2.0.0');
      expect(restored.enabled, isTrue);
      expect(restored.values, {'fromBackup': true});
    });

    test('脚本库变更通知监听者（导入/启停/删除）', () async {
      final repo = repository();
      var notifications = 0;
      repo.addListener(() => notifications++);

      final script = await repo.install(_parse(name: '通知测试'));
      expect(notifications, 1);
      await repo.setEnabled(script.id, false);
      expect(notifications, 2);

      final files = await repo.exportFiles();
      await repo.importFiles(files, overwrite: true);
      expect(notifications, 3);

      await repo.remove(script.id);
      expect(notifications, 4);
    });

    test('importFiles 忽略越界路径与缺失的脚本体', () async {
      final repo = repository();
      final bad = jsonEncode({
        'version': 1,
        'scripts': [
          {'id': 'evil', 'name': 'evil', 'file': '../../etc/passwd'},
          {'id': 'ghost', 'name': 'ghost', 'file': 'scripts/ghost.user.js'},
        ],
      });

      final imported = await repo.importFiles({
        'index.json': utf8.encode(bad),
        '../../etc/passwd': utf8.encode('x'),
      });
      expect(imported, 0);
      expect(repo.scripts, isEmpty);
    });
  });

  group('index 损坏', () {
    test('备份损坏 index 并从脚本文件恢复', () async {
      final directory = nextDirectory();
      final repo = repository(directory);
      final script = await repo.install(_parse(name: '损坏测试'));
      await repo.setValue(script.id, 'k', 'v');

      final root = await repoRoot(repo);
      final indexFile = File(p.join(root.path, 'index.json'));
      await indexFile.writeAsString('{ this is not json');

      final reopened = repository(directory);
      await reopened.ensureLoaded();

      expect(reopened.scripts, hasLength(1));
      expect(reopened.scripts.single.name, '损坏测试');
      expect(reopened.scripts.single.id, script.id);
      expect(reopened.scripts.single.values['k'], 'v');

      final backups = root
          .listSync()
          .whereType<File>()
          .where((file) => p.basename(file.path).contains('.corrupt-'))
          .toList();
      expect(backups, hasLength(1));

      // 恢复后会重建一份可解析的 index。
      final rebuilt =
          jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
      expect((rebuilt['scripts'] as List), hasLength(1));
    });

    test('index 指向缺失脚本体时跳过该条，其余脚本正常加载', () async {
      final directory = nextDirectory();
      final repo = repository(directory);
      final alive = await repo.install(_parse(name: '存活'));
      final gone = await repo.install(_parse(name: '丢失'));

      final root = await repoRoot(repo);
      await File(p.join(root.path, 'scripts', '${gone.id}.user.js')).delete();

      final reopened = repository(directory);
      await reopened.ensureLoaded();
      expect(reopened.scripts.map((script) => script.id), [alive.id]);
    });
  });
}
