import 'dart:convert';

// Todo 18: theme call sites read/write the grouped `theme.*` keys through
// ConfigService, with Riverpod remaining the runtime authority.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/rust/config_api.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_provider.dart';
import 'package:gstore/core/theme/theme_state_store.dart';

import 'package:gstore/core/rust/generated/config_api.dart' as generated;

import 'support/grouped_config_fake.dart';

Future<void> _settle() => Future<void>.delayed(
      const Duration(milliseconds: 20),
    );

/// Models cold start before Core/Config is initialized: list/get fail until
/// [ready] becomes true, then expose the persisted values.
class _ColdStartConfigApiClient extends GroupedConfigApiClient {
  _ColdStartConfigApiClient(this.seeded);

  final Map<String, Object?> seeded;
  bool ready = false;

  @override
  Future<List<generated.ConfigEntryDto>> list({String? module}) async {
    if (!ready) throw StateError('CORE_E_NOT_INITIALIZED');
    return super.list(module: module);
  }

  @override
  Future<String> get({
    required String module,
    required String key,
    required bool masked,
  }) async {
    if (!ready) throw StateError('CORE_E_NOT_INITIALIZED');
    final wireKey = '$module.$key';
    if (seeded.containsKey(wireKey)) return jsonEncode(seeded[wireKey]);
    return super.get(module: module, key: key, masked: masked);
  }
}

/// Reads the current value, then deliberately delays the response: this models
/// a startup load that returns a stale snapshot after a newer write landed.
class _StaleReadConfigApiClient extends GroupedConfigApiClient {
  static const Duration _delay = Duration(milliseconds: 30);

  @override
  Future<String> get({
    required String module,
    required String key,
    required bool masked,
  }) async {
    final value = await super.get(module: module, key: key, masked: masked);
    await Future<void>.delayed(_delay);
    return value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = ConfigService.instance;
  late GroupedConfigApiClient fake;

  setUp(() async {
    ThemeStateStore.instance.resetForTest();
    await service.resetForTest();
    fake = GroupedConfigApiClient();
    service.debugSetApi(ConfigRustApi(fake));
    await service.ensureReady();
  });

  tearDown(() async {
    ThemeStateStore.instance.resetForTest();
    await service.resetForTest();
    await fake.close();
  });

  group('theme grouped config', () {
    test('default theme uses standard font and light border', () async {
      const defaults = AppThemeConfig.default_;
      expect(defaults.fontStyle, AppFontStyle.standard);
      expect(defaults.fontId, 'system');
      expect(defaults.radiusStyle, AppRadiusStyle.default_);
      expect(defaults.borderStyle, AppBorderStyle.light);

      final parsed = AppThemeConfig.fromJson(<String, dynamic>{});
      expect(parsed.fontStyle, AppFontStyle.standard);
      expect(parsed.fontId, 'system');
      expect(parsed.borderStyle, AppBorderStyle.light);
      expect(parsed.fontScale, 1.0);
      expect(parsed.borderWidth, 0.5);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await _settle();
      expect(
        container.read(themeProvider).config.fontStyle,
        AppFontStyle.standard,
      );
      expect(
        container.read(themeProvider).config.borderStyle,
        AppBorderStyle.light,
      );
      expect(container.read(themeProvider).config.fontId, 'system');
    });

    test('fontId defaults/normalizes to system and round-trips through config',
        () {
      expect(AppThemeConfig.fromJson(<String, dynamic>{}).fontId, 'system');
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{'fontId': 'unknown_font'})
            .fontId,
        'system',
      );
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{'fontId': 123}).fontId,
        'system',
      );
      expect(
        AppThemeConfig.fromJson(<String, dynamic>{'fontId': 'ubuntu'})
            .fontId,
        'ubuntu',
      );

      const config = AppThemeConfig(fontId: 'inter');
      expect(config.toJson()['fontId'], 'inter');
      final copied = config.copyWith(fontStyle: AppFontStyle.large);
      expect(copied.fontId, 'inter');
      expect(copied == config, isFalse);
      expect(
        config == const AppThemeConfig(fontId: 'inter'),
        isTrue,
      );
      expect(
        config.hashCode,
        const AppThemeConfig(fontId: 'inter').hashCode,
      );
    });

    test('theme mode uses theme.mode wire key and survives reload', () async {
      expect(ConfigKeys.themeMode, 'theme.mode');
      expect(ConfigKeys.themeConfig, 'theme.config');

      final first = ProviderContainer();
      expect(first.read(themeProvider).mode, AppThemeMode.system);
      await _settle();

      await first.read(themeProvider.notifier).setThemeMode(AppThemeMode.dark);
      await _settle();

      expect(first.read(themeProvider).mode, AppThemeMode.dark);
      expect(await service.getRaw(ConfigKeys.themeMode), 2);
      expect(fake.raw(ConfigKeys.themeMode), 2);
      first.dispose();

      // Restart: a fresh container must load the persisted dark mode.
      final second = ProviderContainer();
      addTearDown(second.dispose);
      second.read(themeProvider);
      await _settle();
      expect(second.read(themeProvider).mode, AppThemeMode.dark);
    });

    test('external write immediately after build wins over stale startup load',
        () async {
      await service.resetForTest();
      final stale = _StaleReadConfigApiClient();
      service.debugSetApi(ConfigRustApi(stale));
      await service.ensureReady();
      addTearDown(stale.close);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(themeProvider); // starts the delayed startup load

      await service.set(
        ConfigKeys.themeMode,
        AppThemeMode.light.index,
        source: ConfigChangeSource.agent,
      );
      await service.set(
        ConfigKeys.themeConfig,
        <String, dynamic>{'fontStyle': AppFontStyle.large.index},
        source: ConfigChangeSource.agent,
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final state = container.read(themeProvider);
      expect(state.mode, AppThemeMode.light);
      expect(state.config.fontStyle, AppFontStyle.large);
    });

    test('theme config JSON round-trips through ConfigService', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(themeProvider);
      await _settle();

      final notifier = container.read(themeProvider.notifier);
      await notifier.setFontStyle(AppFontStyle.large);
      await notifier.setFontId('roboto');
      await notifier.setRadiusStyle(AppRadiusStyle.circular);
      await notifier.toggleCustomColors();
      await _settle();

      final raw = await service.getRaw(ConfigKeys.themeConfig) as Map;
      expect(raw['fontStyle'], AppFontStyle.large.index);
      expect(raw['fontId'], 'roboto');
      expect(raw['radiusStyle'], AppRadiusStyle.circular.index);
      expect(raw['useCustomColors'], isTrue);

      final reloaded = ProviderContainer();
      addTearDown(reloaded.dispose);
      reloaded.read(themeProvider);
      await _settle();
      final config = reloaded.read(themeProvider).config;
      expect(config.fontStyle, AppFontStyle.large);
      expect(config.fontId, 'roboto');
      expect(config.radiusStyle, AppRadiusStyle.circular);
      expect(config.useCustomColors, isTrue);
    });

    test('cold start before config ready retries persisted theme + font', () async {
      await service.resetForTest();
      final cold = _ColdStartConfigApiClient(<String, Object?>{
        'theme.mode': AppThemeMode.dark.index,
        'theme.config': <String, dynamic>{'fontId': 'roboto'},
      });
      service.debugSetApi(ConfigRustApi(cold));
      addTearDown(cold.close);

      final store = ThemeStateStore.instance;
      store.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      // Config not ready yet: stays default, no crash.
      expect(store.state.value.mode, AppThemeMode.system);
      expect(store.state.value.config.fontId, 'system');

      // Core/Config becomes ready; later initialize() retry must hydrate
      // persisted mode + font.
      cold.ready = true;
      store.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(store.state.value.mode, AppThemeMode.dark);
      expect(store.state.value.config.fontId, 'roboto');
    });

    test('malformed theme JSON keeps the previous state', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(themeProvider);
      await _settle();

      final notifier = container.read(themeProvider.notifier);
      await notifier.setFontStyle(AppFontStyle.large);
      await _settle();
      final before = container.read(themeProvider).config.fontStyle;
      expect(before, AppFontStyle.large);

      // Valid JSON shape but invalid enum index -> AppThemeConfig.fromJson throws.
      final result = await service.set(
        ConfigKeys.themeConfig,
        <String, dynamic>{'fontStyle': 99},
      );
      expect(result.success, isTrue);
      await _settle();

      expect(container.read(themeProvider).config.fontStyle, before);

      // Malformed JSON text is rejected before it can reach listeners.
      final rejected = await service.set(ConfigKeys.themeConfig, '{not-json');
      expect(rejected.success, isFalse);
      await _settle();
      expect(container.read(themeProvider).config.fontStyle, before);
    });
  });
}
