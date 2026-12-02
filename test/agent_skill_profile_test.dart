import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_skills.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support =
        await Directory.systemTemp.createTemp('gstore_agent_skill_profile_');
  });

  tearDown(() async {
    if (await support.exists()) {
      await support.delete(recursive: true);
    }
  });

  AgentSkillStore createStore() => AgentSkillStore(
        supportDirectory: () async => support,
      );

  group('AgentSkillStore profile scoping', () {
    test('null keeps the full bundled skill directory', () async {
      final store = createStore();
      final all = await store.ensureProfileSkills('assistant', null);
      expect(all.path, (await store.ensureExtracted()).path);
      expect(
        all.listSync().whereType<Directory>(),
        isNotEmpty,
      );
    });

    test('copies only the requested skills into a profile directory', () async {
      final store = createStore();
      final dir = await store.ensureProfileSkills(
        'browser.page_qa',
        const {'app-recommendation'},
      );

      expect(dir.path, contains('agent_skills_profiles'));
      expect(
        await File(p.join(dir.path, 'app-recommendation', 'SKILL.md')).exists(),
        isTrue,
      );
      expect(
        await Directory(p.join(dir.path, 'troubleshooting')).exists(),
        isFalse,
      );
    });

    test('empty set produces an empty profile directory', () async {
      final store = createStore();
      final dir = await store.ensureProfileSkills('empty-profile', const {});
      expect(dir.listSync(), isEmpty);
    });

    test('missing or invalid skill names are skipped', () async {
      final store = createStore();
      final dir = await store.ensureProfileSkills(
        'missing-profile',
        const {'not-a-real-skill', '../app-recommendation'},
      );
      expect(dir.listSync(), isEmpty);
    });

    test('repeated calls reuse the same profile directory', () async {
      final store = createStore();
      final first = await store.ensureProfileSkills(
        'cache-profile',
        const {'app-recommendation'},
      );
      final second = await store.ensureProfileSkills(
        'cache-profile',
        const {'app-recommendation'},
      );
      expect(second.path, first.path);
    });

    test('多个 store 并发解压根目录/Profile 不会因删除竞态失败', () async {
      // 预置旧内容，让「删除 + 重建」路径真的发生竞态。
      final stale = File(
        p.join(support.path, 'agent_skills', 'stale', 'SKILL.md'),
      );
      await stale.parent.create(recursive: true);
      await stale.writeAsString('stale');
      final staleProfile = File(
        p.join(support.path, 'agent_skills_profiles', 'researcher', 'old.txt'),
      );
      await staleProfile.parent.create(recursive: true);
      await staleProfile.writeAsString('old');

      final stores = [createStore(), createStore(), createStore()];
      await Future.wait([
        for (final store in stores)
          Future.wait([
            store.ensureExtracted(),
            store.ensureProfileSkills('researcher', const {}),
          ]),
      ]);

      expect(
        await File(
          p.join(
            support.path,
            'agent_skills',
            'app-recommendation',
            'SKILL.md',
          ),
        ).exists(),
        isTrue,
      );
      final profile = Directory(
        p.join(support.path, 'agent_skills_profiles', 'researcher'),
      );
      expect(profile.existsSync(), isTrue);
      expect(await File(p.join(profile.path, 'old.txt')).exists(), isFalse);
    });
  });
}
