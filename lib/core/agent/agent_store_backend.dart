/// Agent session/memory storage backend (P2: SQLite + FTS5 in the Rust core).
///
/// The Rust `AgentStoreApi` owns the tables; this interface keeps the Dart
/// stores testable and allows a SharedPreferences fallback when the native
/// bridge is unavailable (unit tests / desktop tooling).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:gstore/core/rust/RustBridge.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;

abstract class AgentStoreBackend {
  Future<String> sessionsJson();
  Future<void> replaceSessionsJson(String json);
  Future<void> upsertSessionJson(String json);
  Future<void> deleteSession(String id);
  Future<void> clearSessions();
  Future<String?> currentSessionId();
  Future<void> setCurrentSessionId(String? id);

  Future<String> memoriesJson();
  Future<String> searchMemoriesJson(String query, {int limit = 12});
  Future<String> addMemory(String text);
  Future<int> removeMemory(String idOrText);
  Future<void> clearMemories();
  Future<void> replaceMemoriesJson(String json);

  /// Turn traces (P3-1 observability).
  Future<void> insertTraceJson(String json);
  Future<String> tracesJson({int limit = 50});
  Future<int> pruneTraces({int keep = 500});
  Future<void> clearTraces();

  /// Generic `agent_meta` small state (rolling context summary).
  Future<String?> readMeta(String key);
  Future<void> writeMeta(String key, String? value);
}

/// Owner/status filtered session listing and conversation search.
///
/// This is a *separate* optional interface on purpose: every backend keeps
/// implementing [AgentStoreBackend], and a backend that can push the filter into
/// SQLite (currently [RustAgentStoreBackend]) additionally implements this one.
/// Call sites always use the [AgentStoreBackendQueries] extension below, which
/// picks the pushdown when available and otherwise filters the full JSON in
/// memory.
abstract class AgentSessionQueryBackend {
  /// Sessions for one owner/status, newest-updated first.
  ///
  /// `status` null → `active` only; `all`/`*` → every status; otherwise an exact
  /// `active` / `archived` / `deleted` match (same semantics as Rust
  /// `AgentStore::sessions_for`).
  Future<String> sessionsJsonFiltered({
    String? ownerModule,
    String? ownerInstance,
    String? status,
    int limit = 100,
    int offset = 0,
  });

  /// Conversation full-text search; returns the matching session ids as JSON.
  Future<String> searchSessionsJson(String query, {int limit = 50});
}

/// In-memory implementation of the filtered listing/search (JSON in → JSON out).
///
/// Mirrors `AgentStore::sessions_for` / `AgentStore::search_sessions` closely
/// enough for the SharedPreferences fallback and for fake backends in tests.
String filterSessionsJson(
  String raw, {
  String? ownerModule,
  String? ownerInstance,
  String? status,
  int limit = 100,
  int offset = 0,
}) {
  final filtered = _sessionsMatching(
    raw,
    ownerModule: ownerModule,
    ownerInstance: ownerInstance,
    status: status,
  );
  final start = offset < 0 ? 0 : offset;
  if (start >= filtered.length) return '[]';
  final end =
      (start + limit) < filtered.length ? start + limit : filtered.length;
  return jsonEncode(filtered.sublist(start, end));
}

/// Session ids whose message text contains [query], newest-updated first.
String searchSessionsInJson(String raw, String query, {int limit = 50}) {
  final trimmed = query.trim().toLowerCase();
  if (trimmed.isEmpty) return '[]';
  final matched = <Map<String, dynamic>>[];
  for (final session in _sortedDecoded(raw)) {
    final hit = (session['messages'] as List? ?? []).any((message) {
      final map = message is Map ? message : const {};
      return (map['text'] as String? ?? '').toLowerCase().contains(trimmed);
    });
    if (hit) matched.add(session);
  }
  return jsonEncode([
    for (final session in matched.take(limit < 1 ? 1 : limit)) session['id'],
  ]);
}

List<Map<String, dynamic>> _sessionsMatching(
  String raw, {
  String? ownerModule,
  String? ownerInstance,
  String? status,
}) {
  final all = _sortedDecoded(raw);
  final wantAllStatuses = status == 'all' || status == '*';
  final wantStatus = wantAllStatuses ? null : (status ?? 'active');
  return [
    for (final session in all)
      if ((ownerModule == null || session['ownerModule'] == ownerModule) &&
          (ownerInstance == null ||
              session['ownerInstance'] == ownerInstance) &&
          (wantStatus == null || session['status'] == wantStatus))
        session,
  ];
}

List<Map<String, dynamic>> _sortedDecoded(String raw) {
  if (raw.isEmpty) return [];
  final List decoded;
  try {
    decoded = jsonDecode(raw) as List;
  } catch (_) {
    return [];
  }
  final sessions = [
    for (final item in decoded)
      if (item is Map) Map<String, dynamic>.from(item),
  ];
  sessions.sort((a, b) {
    final byTime = ((b['updatedAt'] as num?) ?? 0)
        .compareTo((a['updatedAt'] as num?) ?? 0);
    if (byTime != 0) return byTime;
    return (a['id'] as String? ?? '').compareTo(b['id'] as String? ?? '');
  });
  return sessions;
}

/// Call-site helpers for the optional [AgentSessionQueryBackend] pushdown.
extension AgentStoreBackendQueries on AgentStoreBackend {
  /// Owner/status filtered sessions (see [AgentSessionQueryBackend]).
  Future<String> sessionsJsonFiltered({
    String? ownerModule,
    String? ownerInstance,
    String? status,
    int limit = 100,
    int offset = 0,
  }) {
    final self = this;
    if (self is AgentSessionQueryBackend) {
      return self.sessionsJsonFiltered(
        ownerModule: ownerModule,
        ownerInstance: ownerInstance,
        status: status,
        limit: limit,
        offset: offset,
      );
    }
    return sessionsJson().then(
      (raw) => filterSessionsJson(
        raw,
        ownerModule: ownerModule,
        ownerInstance: ownerInstance,
        status: status,
        limit: limit,
        offset: offset,
      ),
    );
  }

  /// Conversation search; matches session ids as JSON (see
  /// [AgentSessionQueryBackend]).
  Future<String> searchSessionsJson(String query, {int limit = 50}) {
    final self = this;
    if (self is AgentSessionQueryBackend) {
      return self.searchSessionsJson(query, limit: limit);
    }
    return sessionsJson().then(
      (raw) => searchSessionsInJson(raw, query, limit: limit),
    );
  }
}

/// Production backend: Rust core SQLite (`agent_session` / `agent_memory` + FTS5).
class RustAgentStoreBackend
    implements AgentStoreBackend, AgentSessionQueryBackend {
  RustAgentStoreBackend._(this._api);

  final rust.AgentStoreApi _api;

  /// Opens the same core DB used by catalog/update (`<support>/gstore_core/data`).
  static Future<RustAgentStoreBackend?> create() async {
    try {
      await RustBridge.ensureInitialized();
      final support = await getApplicationSupportDirectory();
      final dataDir = '${support.path}/gstore_core/data';
      final api = await rust.AgentStoreApi.init(dataDir: dataDir);
      return RustAgentStoreBackend._(api);
    } catch (error) {
      debugPrint('RustAgentStoreBackend: 不可用，回退 SharedPreferences - $error');
      return null;
    }
  }

  @override
  Future<String> sessionsJson() => _api.sessionsJson();

  @override
  Future<void> replaceSessionsJson(String json) =>
      _api.replaceSessionsJson(json: json);

  // Schema v9 filtered listing/search run in SQLite via
  // `AgentStoreApi::sessions_json_filtered` / `search_sessions_json`.
  @override
  Future<String> sessionsJsonFiltered({
    String? ownerModule,
    String? ownerInstance,
    String? status,
    int limit = 100,
    int offset = 0,
  }) {
    return _api.sessionsJsonFiltered(
      ownerModule: ownerModule,
      ownerInstance: ownerInstance,
      status: status,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<String> searchSessionsJson(String query, {int limit = 50}) =>
      _api.searchSessionsJson(query: query, limit: limit);

  @override
  Future<void> upsertSessionJson(String json) =>
      _api.upsertSessionJson(json: json);

  @override
  Future<void> deleteSession(String id) => _api.deleteSession(id: id);

  @override
  Future<void> clearSessions() => _api.clearSessions();

  @override
  Future<String?> currentSessionId() => _api.currentSessionId();

  @override
  Future<void> setCurrentSessionId(String? id) =>
      _api.setCurrentSessionId(id: id);

  @override
  Future<String> memoriesJson() => _api.memoriesJson();

  @override
  Future<String> searchMemoriesJson(String query, {int limit = 12}) =>
      _api.searchMemoriesJson(query: query, limit: limit);

  @override
  Future<String> addMemory(String text) => _api.addMemory(text: text);

  @override
  Future<int> removeMemory(String idOrText) async {
    final removed = await _api.removeMemory(idOrText: idOrText);
    return removed.toInt();
  }

  @override
  Future<void> clearMemories() => _api.clearMemories();

  @override
  Future<void> replaceMemoriesJson(String json) =>
      _api.replaceMemoriesJson(json: json);

  @override
  Future<void> insertTraceJson(String json) =>
      _api.insertTraceJson(json: json);

  @override
  Future<String> tracesJson({int limit = 50}) =>
      _api.tracesJson(limit: limit);

  @override
  Future<int> pruneTraces({int keep = 500}) async {
    final removed = await _api.pruneTraces(keep: keep);
    return removed.toInt();
  }

  @override
  Future<void> clearTraces() => _api.clearTraces();

  @override
  Future<String?> readMeta(String key) => _api.readMeta(key: key);

  @override
  Future<void> writeMeta(String key, String? value) =>
      _api.writeMeta(key: key, value: value);
}
