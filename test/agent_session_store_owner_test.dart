import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/agent_store_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 内存 backend：会话按 id 存储，meta 原样保存（store 会带 `meta:` 前缀）。
class _FakeBackend implements AgentStoreBackend {
  final Map<String, Map<String, dynamic>> _sessions = {};
  final Map<String, String> _meta = {};
  String? _currentId;

  /// 记录写调用，便于断言「归档/恢复确实落库」。
  final List<String> upsertedIds = [];
  final List<String> deletedIds = [];

  String get _sessionsJson => jsonEncode(_sessions.values.toList());

  String? meta(String key) => _meta['meta:$key'];

  @override
  Future<String> sessionsJson() async => _sessionsJson;

  @override
  Future<void> replaceSessionsJson(String json) async {
    _sessions.clear();
    for (final item in jsonDecode(json) as List) {
      final map = Map<String, dynamic>.from(item as Map);
      _sessions[map['id'] as String] = map;
    }
  }

  @override
  Future<void> upsertSessionJson(String json) async {
    final map = jsonDecode(json) as Map<String, dynamic>;
    upsertedIds.add(map['id'] as String);
    _sessions[map['id'] as String] = map;
  }

  @override
  Future<void> deleteSession(String id) async {
    deletedIds.add(id);
    _sessions.remove(id);
  }

  @override
  Future<void> clearSessions() async {
    _sessions.clear();
    _currentId = null;
  }

  @override
  Future<String?> currentSessionId() async => _currentId;

  @override
  Future<void> setCurrentSessionId(String? id) async => _currentId = id;

  @override
  Future<String> memoriesJson() async => '[]';

  @override
  Future<String> searchMemoriesJson(String query, {int limit = 12}) async =>
      '[]';

  @override
  Future<String> addMemory(String text) async => '{}';

  @override
  Future<int> removeMemory(String idOrText) async => 0;

  @override
  Future<void> clearMemories() async {}

  @override
  Future<void> replaceMemoriesJson(String json) async {}

  @override
  Future<void> insertTraceJson(String json) async {}

  @override
  Future<String> tracesJson({int limit = 50}) async => '[]';

  @override
  Future<int> pruneTraces({int keep = 500}) async => 0;

  @override
  Future<void> clearTraces() async {}

  @override
  Future<String?> readMeta(String key) async => _meta[key];

  @override
  Future<void> writeMeta(String key, String? value) async {
    if (value == null) {
      _meta.remove(key);
    } else {
      _meta[key] = value;
    }
  }
}

Map<String, dynamic> _sessionJson(
  String id, {
  String module = 'assistant',
  String instance = 'main',
  String status = 'active',
  String? profileId,
  int updatedAt = 1000,
  String text = '',
  String? parentId,
  String? rootId,
}) {
  return {
    'id': id,
    'title': id,
    'createdAt': 500,
    'updatedAt': updatedAt,
    'profileId': profileId ?? module,
    'ownerModule': module,
    'ownerInstance': instance,
    'status': status,
    if (parentId != null) 'parentId': parentId,
    if (rootId != null) 'rootId': rootId,
    'messages': [
      {'isUser': true, 'text': text.isEmpty ? '内容 $id' : text, 'seq': 0},
    ],
  };
}

Future<AgentSessionStore> _storeWith(
    List<Map<String, dynamic>> sessions) async {
  final backend = _FakeBackend();
  await backend.replaceSessionsJson(jsonEncode(sessions));
  return AgentSessionStore.loadWithBackend(backend);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AgentSession 归属字段', () {
    test('旧 JSON（无归属字段）默认 assistant/main/active', () {
      final session = AgentSession.fromJson({
        'id': 'old',
        'title': '旧会话',
        'createdAt': 100,
        'updatedAt': 200,
        'messages': [
          {'isUser': true, 'text': '你好'},
        ],
      });

      expect(session.profileId, 'assistant');
      expect(session.ownerModule, 'assistant');
      expect(session.ownerInstance, 'main');
      expect(session.status, AgentSession.statusActive);
      expect(session.parentId, isNull);
      expect(session.rootId, isNull);
      expect(session.workspaceId, isNull);
      expect(session.context, isNull);
      expect(session.archivedAt, isNull);
      expect(session.deletedAt, isNull);
      expect(session.owner, AgentOwner.assistant);
      expect(session.messages.single.text, '你好');
    });

    test('新字段 camelCase 序列化往返，context 落为 contextJson 字符串', () {
      final session = AgentSession(
        id: 'page-1',
        profileId: 'browser.page_qa',
        ownerModule: 'browser.page_qa',
        ownerInstance: 'tab:7',
        parentId: 'root',
        rootId: 'root',
        workspaceId: 'ws-1',
        context: {'url': 'https://example.com', 'title': '示例'},
      );

      final json = session.toJson();
      expect(json['profileId'], 'browser.page_qa');
      expect(json['ownerModule'], 'browser.page_qa');
      expect(json['ownerInstance'], 'tab:7');
      expect(json['status'], 'active');
      expect(json['parentId'], 'root');
      expect(json['rootId'], 'root');
      expect(json['workspaceId'], 'ws-1');
      expect(json['contextJson'], isA<String>());
      expect(jsonEncode(json).contains('contextJson'), isTrue);

      final restored = AgentSession.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(restored.owner, const AgentOwner('browser.page_qa', 'tab:7'));
      expect(restored.context, {'url': 'https://example.com', 'title': '示例'});
    });
  });

  group('Owner 过滤与 currentFor', () {
    test('sessionsFor 只返回本归属会话并按更新时间倒序', () async {
      final store = await _storeWith([
        _sessionJson('a1', updatedAt: 100),
        _sessionJson('p1',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 300),
        _sessionJson('p2',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 400),
        _sessionJson('p3',
            module: 'browser.page_qa', instance: 'tab:2', updatedAt: 500),
      ]);

      final page = store.sessionsFor(
        const AgentOwner('browser.page_qa', 'tab:1'),
      );
      expect(page.map((s) => s.id), ['p2', 'p1']);

      final assistant = store.sessionsFor(AgentOwner.assistant);
      expect(assistant.map((s) => s.id), ['a1']);

      final all = store.sessionsFor(
        const AgentOwner('browser.page_qa', 'tab:1'),
        includeArchived: true,
      );
      expect(all.map((s) => s.id), ['p2', 'p1']);
    });

    test('currentFor：assistant 走 currentSessionId，其它归属取最近 active', () async {
      final store = await _storeWith([
        _sessionJson('a1', updatedAt: 100),
        _sessionJson('a2', updatedAt: 200),
        _sessionJson('p1',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 300),
        _sessionJson('p2',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 400),
      ]);
      store.currentSessionId = 'a2';

      expect(store.current?.id, 'a2', reason: '旧接口保持 assistant/main 语义');
      expect(store.currentFor(AgentOwner.assistant)?.id, 'a2');
      expect(
        store.currentFor(const AgentOwner('browser.page_qa', 'tab:1'))?.id,
        'p2',
        reason: '没有指针时回退到最近 active 会话',
      );
    });

    test('selectFor 持久化指针，重新加载后仍是同一会话', () async {
      final backend = _FakeBackend();
      await backend.replaceSessionsJson(jsonEncode([
        _sessionJson('p1',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 100),
        _sessionJson('p2',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 200),
      ]));
      final store = await AgentSessionStore.loadWithBackend(backend);

      await store.selectFor(const AgentOwner('browser.page_qa', 'tab:1'), 'p1');
      expect(store.currentFor(const AgentOwner('browser.page_qa', 'tab:1'))?.id,
          'p1');
      expect(
        backend.meta('current_session:browser.page_qa:tab:1'),
        'p1',
        reason: '指针写入 agent_meta（current_session:<module>:<instance>）',
      );

      final reloaded = await AgentSessionStore.loadWithBackend(backend);
      expect(
        reloaded.currentFor(const AgentOwner('browser.page_qa', 'tab:1'))?.id,
        'p1',
      );
    });
  });

  group('归档 / 恢复 / 彻底删除', () {
    test('archiveOwner 归档全部 active 并落库，unarchiveOwner 还原', () async {
      final store = await _storeWith([
        _sessionJson('p1',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 100),
        _sessionJson('p2',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 200),
        _sessionJson('p3',
            module: 'browser.page_qa', instance: 'tab:2', updatedAt: 300),
      ]);
      const owner = AgentOwner('browser.page_qa', 'tab:1');

      expect(await store.archiveOwner(owner), 2);
      expect(store.sessionsFor(owner), isEmpty, reason: '默认只查 active');
      final archived = store.sessionsFor(owner, includeArchived: true);
      expect(archived.length, 2);
      expect(archived.every((s) => s.isArchived), isTrue);
      expect(archived.every((s) => s.archivedAt != null), isTrue);

      // 另一个 tab 不受影响
      expect(
        store
            .sessionsFor(const AgentOwner('browser.page_qa', 'tab:2'))
            .map((s) => s.id),
        ['p3'],
      );

      expect(await store.unarchiveOwner(owner), 2);
      final restored = store.sessionsFor(owner);
      expect(restored.map((s) => s.id), ['p2', 'p1']);
      expect(restored.every((s) => s.archivedAt == null), isTrue);
    });

    test('归档状态经 backend 往返（JSON status 持久化）', () async {
      final backend = _FakeBackend();
      await backend.replaceSessionsJson(jsonEncode([
        _sessionJson('p1', module: 'browser.page_qa', instance: 'tab:1'),
      ]));
      final store = await AgentSessionStore.loadWithBackend(backend);
      await store.archiveOwner(const AgentOwner('browser.page_qa', 'tab:1'));

      final raw = jsonDecode(await backend.sessionsJson()) as List;
      expect((raw.single as Map)['status'], 'archived');

      final reloaded = await AgentSessionStore.loadWithBackend(backend);
      expect(
        reloaded.sessionsFor(const AgentOwner('browser.page_qa', 'tab:1')),
        isEmpty,
      );
      expect(
        reloaded
            .sessionsFor(
              const AgentOwner('browser.page_qa', 'tab:1'),
              includeArchived: true,
            )
            .single
            .isArchived,
        isTrue,
      );
    });

    test('deleteForever 物理删除会话并清理当前指针', () async {
      final store = await _storeWith([
        _sessionJson('a1', updatedAt: 100),
        _sessionJson('p1', module: 'browser.page_qa', instance: 'tab:1'),
      ]);
      const owner = AgentOwner('browser.page_qa', 'tab:1');
      await store.selectFor(owner, 'p1');
      expect(store.currentFor(owner)?.id, 'p1');

      await store.deleteForever('p1');
      expect(store.currentFor(owner), isNull);
      expect(store.sessions.any((s) => s.id == 'p1'), isFalse);
      expect(store.sessions.any((s) => s.id == 'a1'), isTrue);
    });
  });

  group('createFor', () {
    test('按 owner 创建会话：profile 缺省取模块，rootId 继承父会话', () async {
      final store = await _storeWith([
        _sessionJson('root-1', module: 'browser.page_qa', instance: 'tab:1'),
      ]);
      const owner = AgentOwner('browser.page_qa', 'tab:1');

      final child = await store.createFor(
        owner,
        id: 'child-1',
        title: '子任务',
        parentId: 'root-1',
        workspaceId: 'ws-1',
        context: {'url': 'https://example.com'},
      );

      expect(child.owner, owner);
      expect(child.profileId, 'browser.page_qa');
      expect(child.parentId, 'root-1');
      expect(child.rootId, 'root-1', reason: '父会话没有 rootId 时沿用父 id');
      expect(child.workspaceId, 'ws-1');
      expect(child.context, {'url': 'https://example.com'});
      expect(child.status, AgentSession.statusActive);
      expect(store.currentFor(owner)?.id, 'child-1');
      expect(store.sessionsFor(owner).map((s) => s.id), ['child-1', 'root-1']);
    });
  });

  group('backend 过滤兜底', () {
    test('未实现推送接口的 backend 用 sessionsJson 在内存过滤', () async {
      final backend = _FakeBackend();
      await backend.replaceSessionsJson(jsonEncode([
        _sessionJson('a1'),
        _sessionJson('p1',
            module: 'browser.page_qa', instance: 'tab:1', updatedAt: 200),
        _sessionJson(
          'p2',
          module: 'browser.page_qa',
          instance: 'tab:1',
          status: 'archived',
          updatedAt: 300,
        ),
      ]));

      final active = jsonDecode(await backend.sessionsJsonFiltered(
        ownerModule: 'browser.page_qa',
        ownerInstance: 'tab:1',
      )) as List;
      expect(active.map((e) => (e as Map)['id']), ['p1']);

      final all = jsonDecode(await backend.sessionsJsonFiltered(
        ownerModule: 'browser.page_qa',
        ownerInstance: 'tab:1',
        status: 'all',
      )) as List;
      expect(all.map((e) => (e as Map)['id']), ['p2', 'p1']);

      final hits = jsonDecode(
        await backend.searchSessionsJson('内容 p2'),
      ) as List;
      expect(hits, ['p2']);
    });
  });
}
