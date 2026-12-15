// WS-F: ConfigService batching / shared watch subscription behavior.
//
// Uses the in-memory ConfigApiClient seam (no FFI) to verify:
//  * snapshots() uses the single batch `snapshots` call, keeps key order,
//    preserves unset entries as `value == null`, masks secrets and never
//    caches secret plaintext in the Dart mirror; batch errors propagate.
//  * watchMany/watch share one filtered FFI stream per wire key, deliver only
//    matching keys, and release/recreate the stream after the last cancel.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/rust/config_api.dart';
import 'package:gstore/core/rust/generated/config_api.dart' as generated;

const String _themeModeKey = 'theme.mode';
const String _themeConfigKey = 'theme.config';
const String _downloadConcurrentKey = 'download.max_concurrent';
const String _downloadWifiKey = 'download.wifi_only';
const String _webdavPasswordKey = 'webdav.password';
const String _secretMarker = 'wsf-batch-secret-marker-6a2c';

generated.ConfigEntryDto _entry({
  required String module,
  required String key,
  required String valueType,
  required String defaultJson,
  bool sensitive = false,
}) {
  return generated.ConfigEntryDto(
    module: module,
    key: key,
    wireKey: '$module.$key',
    valueType: valueType,
    valueJson: defaultJson,
    masked: false,
    revision: BigInt.zero,
    sensitive: sensitive,
    agentAccessible: !sensitive,
    visibility: sensitive ? 'secret' : 'owner',
    defaultJson: defaultJson,
    descriptionZh: '$module.$key',
    descriptionEn: '$module.$key',
    category: module,
    enumValues: const <String>[],
  );
}

List<generated.ConfigEntryDto> _entries() => <generated.ConfigEntryDto>[
      _entry(
        module: 'theme',
        key: 'mode',
        valueType: 'int',
        defaultJson: '0',
      ),
      _entry(
        module: 'theme',
        key: 'config',
        valueType: 'json',
        defaultJson: '{}',
      ),
      _entry(
        module: 'download',
        key: 'max_concurrent',
        valueType: 'int',
        defaultJson: '3',
      ),
      _entry(
        module: 'download',
        key: 'wifi_only',
        valueType: 'bool',
        defaultJson: 'false',
      ),
      _entry(
        module: 'webdav',
        key: 'password',
        valueType: 'string',
        defaultJson: '""',
        sensitive: true,
      ),
    ];

class _FakeConfigApiClient implements ConfigApiClient {
  _FakeConfigApiClient(this._entries, this._values);

  final List<generated.ConfigEntryDto> _entries;
  final Map<String, Object?> _values;

  final StreamController<generated.ConfigChangeDto> _changes =
      StreamController<generated.ConfigChangeDto>.broadcast(sync: true);

  int snapshotCalls = 0;
  int snapshotsCalls = 0;
  int listCalls = 0;
  bool failSnapshots = false;
  bool failWatch = false;
  final List<String> watchFilters = <String>[];
  int _revision = 0;

  generated.ConfigEntryDto? _entryFor(String module, String key) {
    for (final entry in _entries) {
      if (entry.module == module && entry.key == key) return entry;
    }
    return null;
  }

  generated.ConfigEntryDto _requireEntry(String module, String key) {
    final entry = _entryFor(module, key);
    if (entry == null) throw StateError('config_unknown: $module.$key');
    return entry;
  }

  generated.ConfigSnapshotDto _snapshotFor(generated.ConfigEntryDto entry) {
    final raw = _values[entry.wireKey];
    return generated.ConfigSnapshotDto(
      module: entry.module,
      key: entry.key,
      wireKey: entry.wireKey,
      valueJson: jsonEncode(entry.sensitive ? '***' : raw),
      masked: entry.sensitive,
      revision: BigInt.from(_revision),
      updatedAt: 0,
      updatedBy: 'test',
    );
  }

  void emit(String module, String key, Object? value) {
    final entry = _requireEntry(module, key);
    _values[entry.wireKey] = value;
    _changes.add(generated.ConfigChangeDto(
      module: module,
      key: key,
      wireKey: entry.wireKey,
      valueJson: jsonEncode(entry.sensitive ? '***' : value),
      oldValueJson: null,
      revision: BigInt.from(++_revision),
      source: 'user',
    ));
  }

  Future<void> close() => _changes.close();

  @override
  Future<List<generated.ConfigEntryDto>> list({String? module}) async {
    listCalls++;
    return _entries
        .where((entry) => module == null || entry.module == module)
        .toList();
  }

  @override
  Future<generated.ConfigSnapshotDto?> snapshot({
    required String module,
    required String key,
  }) async {
    snapshotCalls++;
    final entry = _requireEntry(module, key);
    if (!_values.containsKey(entry.wireKey)) return null;
    return _snapshotFor(entry);
  }

  @override
  Future<List<generated.ConfigSnapshotDto>> snapshots({String? module}) async {
    snapshotsCalls++;
    if (failSnapshots) throw StateError('batch snapshots failed');
    final out = <generated.ConfigSnapshotDto>[];
    // Deliberately return reverse order: ConfigService must still preserve the
    // sorted registry order when merging metadata.
    for (final entry in _entries.reversed) {
      if (module != null && entry.module != module) continue;
      if (_values.containsKey(entry.wireKey)) {
        out.add(_snapshotFor(entry));
      }
    }
    return out;
  }

  @override
  Future<String> get({
    required String module,
    required String key,
    required bool masked,
  }) async {
    final entry = _requireEntry(module, key);
    if (!_values.containsKey(entry.wireKey)) return entry.defaultJson;
    if (masked && entry.sensitive) return jsonEncode('***');
    return jsonEncode(_values[entry.wireKey]);
  }

  @override
  Future<generated.ConfigOpResultDto> set({
    required String module,
    required String key,
    required String valueJson,
    required String source,
  }) async {
    throw UnimplementedError('not used in this test');
  }

  @override
  Future<generated.ConfigOpResultDto> clear({
    required String module,
    required String key,
    required String source,
  }) async {
    throw UnimplementedError('not used in this test');
  }

  @override
  Future<generated.ConfigOpResultDto> reset({
    required String module,
    required String key,
    required String source,
  }) async {
    throw UnimplementedError('not used in this test');
  }

  @override
  Stream<generated.ConfigChangeDto> watch({
    required String module,
    String? key,
  }) {
    watchFilters.add('$module/${key ?? '*'}');
    if (failWatch) {
      return Stream<generated.ConfigChangeDto>.error(
        StateError('watch boom'),
      );
    }
    return _changes.stream.where(
      (change) => change.module == module && (key == null || change.key == key),
    );
  }
}

Future<void> _settle([int ms = 20]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = ConfigService.instance;
  late _FakeConfigApiClient fake;

  setUp(() async {
    await service.resetForTest();
    fake = _FakeConfigApiClient(
      _entries(),
      <String, Object?>{
        _themeModeKey: 2,
        _downloadConcurrentKey: 5,
        _webdavPasswordKey: _secretMarker,
      },
    );
    service.debugSetApi(ConfigRustApi(fake));
    await service.ensureReady();
    fake.snapshotCalls = 0;
    fake.snapshotsCalls = 0;
    fake.listCalls = 0;
    fake.watchFilters.clear();
  });

  tearDown(() async {
    await service.resetForTest();
    await fake.close();
  });

  group('ConfigService.snapshots batch', () {
    test(
        'uses the batch API once, keeps order/null defaults/masking, mirror '
        'never receives secret', () async {
      final shots = await service.snapshots();

      expect(fake.snapshotsCalls, 1,
          reason: 'must use ConfigApi.snapshots() instead of per-key loops');
      expect(fake.snapshotCalls, 0,
          reason: 'must not fall back to serial per-key snapshot calls');
      expect(fake.listCalls, 1,
          reason: 'only the single batch metadata lookup should hit list()');
      expect(
        shots.map((s) => s.key).toList(),
        <String>[
          _downloadConcurrentKey,
          _downloadWifiKey,
          _themeConfigKey,
          _themeModeKey,
          _webdavPasswordKey,
        ],
      );

      final concurrent =
          shots.firstWhere((s) => s.key == _downloadConcurrentKey);
      expect(concurrent.value, 5);
      expect(concurrent.defaultValue, 3);

      final unset = shots.firstWhere((s) => s.key == _downloadWifiKey);
      expect(unset.value, isNull);
      expect(unset.defaultValue, isFalse);

      final themeConfig = shots.firstWhere((s) => s.key == _themeConfigKey);
      expect(themeConfig.value, isNull);

      final secret = shots.firstWhere((s) => s.key == _webdavPasswordKey);
      expect(secret.sensitive, isTrue);
      expect(secret.value, '***');

      // Mirror receives non-sensitive stored values only (C3).
      expect(service.debugMirror[_downloadConcurrentKey], 5);
      expect(service.debugMirror[_themeModeKey], 2);
      expect(service.debugMirror.containsKey(_webdavPasswordKey), isFalse);
      expect(
        jsonEncode(shots.map((s) => s.toJson()).toList()),
        isNot(contains(_secretMarker)),
      );
      expect(
        service.debugMirror.values.toString(),
        isNot(contains(_secretMarker)),
      );
    });

    test('propagates batch errors without falling back to per-key calls',
        () async {
      fake.failSnapshots = true;

      await expectLater(
        service.snapshots(),
        throwsA(isA<StateError>()),
      );
      expect(fake.snapshotCalls, 0);
    });
  });

  group('ConfigService shared key watches', () {
    test(
        'watch/watchMany share one filtered FFI stream per key and isolate '
        'events', () async {
      final first = <String>[];
      final second = <String>[];
      final many = <String>[];

      final firstSub =
          service.watch(_themeModeKey).listen((e) => first.add(e.key));
      final secondSub =
          service.watch(_themeModeKey).listen((e) => second.add(e.key));
      final manySub = service.watchMany(<String>[
        _themeModeKey,
        _themeModeKey,
        _downloadConcurrentKey,
      ]).listen((e) => many.add(e.key));
      await _settle();

      expect(
        fake.watchFilters.where((f) => f == 'theme/mode').length,
        1,
        reason: 'three listeners on theme.mode must share one FFI stream',
      );
      expect(
        fake.watchFilters.where((f) => f == 'download/max_concurrent').length,
        1,
      );
      expect(fake.watchFilters, hasLength(2));

      fake.emit('theme', 'mode', 2);
      fake.emit('download', 'wifi_only', true);
      fake.emit('download', 'max_concurrent', 4);
      await _settle();

      expect(first, <String>[_themeModeKey]);
      expect(second, <String>[_themeModeKey]);
      expect(many, <String>[_themeModeKey, _downloadConcurrentKey]);

      await firstSub.cancel();
      await secondSub.cancel();
      await manySub.cancel();
      await _settle();

      // Last cancel releases the shared FFI stream; a fresh watch re-creates it.
      final before = fake.watchFilters.length;
      final relisten = service.watch(_themeModeKey).listen((_) {});
      await _settle();
      expect(fake.watchFilters, hasLength(before + 1));
      await relisten.cancel();
    });

    test('watch forwards stream errors and closes on invalid wire key',
        () async {
      final errors = <Object>[];
      fake.failWatch = true;
      final sub = service
          .watch(_themeModeKey)
          .listen((_) {}, onError: (Object error) => errors.add(error));
      await _settle();
      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains('watch boom'));
      await sub.cancel();
      fake.failWatch = false;

      final invalidErrors = <Object>[];
      final invalidSub = service
          .watch('not-a-wire-key')
          .listen((_) {}, onError: (Object error) => invalidErrors.add(error));
      await _settle();
      expect(invalidErrors, hasLength(1));
      await invalidSub.cancel();
    });
  });
}
