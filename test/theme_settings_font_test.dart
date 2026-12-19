import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/theme/app_font_manager.dart';
import 'package:gstore/core/theme/theme_controller.dart';
import 'package:gstore/core/theme/theme_state_store.dart';
import 'package:gstore/page/settings/theme_settings_page.dart';

/// 不访问网络/磁盘的字体管理器替身；通过 [AppFontManager.debugOverride] 注入。
class _FakeFontManager extends AppFontManager {
  final Set<String> installed = <String>{};
  final Set<String> downloading = <String>{};
  final Map<String, double> progress = <String, double>{};
  final Map<String, String> errors = <String, String>{};
  final List<String> downloadCalls = <String>[];
  final List<String> deletedIds = <String>[];

  String failureMessage = '模拟网络错误';
  Completer<bool>? _pendingDownload;

  @override
  bool isInstalled(String fontId) => installed.contains(fontId);

  @override
  bool isDownloading(String fontId) => downloading.contains(fontId);

  @override
  double? downloadProgress(String fontId) => progress[fontId];

  @override
  String? downloadError(String fontId) => errors[fontId];

  @override
  Future<void> initialize() async {}

  @override
  Future<void> ensureFontLoaded(String fontId) async {}

  @override
  Future<bool> downloadFont(String fontId) {
    downloadCalls.add(fontId);
    downloading.add(fontId);
    progress[fontId] = 0.25;
    errors.remove(fontId);
    final completer = Completer<bool>();
    _pendingDownload = completer;
    notifyListeners();
    return completer.future.then((ok) {
      downloading.remove(fontId);
      progress.remove(fontId);
      if (ok) {
        installed.add(fontId);
        errors.remove(fontId);
      } else {
        errors[fontId] = failureMessage;
      }
      notifyListeners();
      return ok;
    });
  }

  @override
  Future<void> deleteFont(String fontId) async {
    deletedIds.add(fontId);
    installed.remove(fontId);
    errors.remove(fontId);
    notifyListeners();
  }

  @override
  Future<void> resetForTest() async {}

  /// 推进下载进度并通知 UI 刷新。
  void updateProgress(String fontId, double value) {
    progress[fontId] = value;
    notifyListeners();
  }

  /// 结束当前挂起的下载（true 成功 / false 失败）。
  void completeDownload(bool success) {
    final pending = _pendingDownload;
    _pendingDownload = null;
    if (pending == null) {
      throw StateError('当前没有挂起的下载任务');
    }
    pending.complete(success);
  }
}

Finder _fontItem(String id) =>
    find.byKey(ValueKey<String>('theme_font_item_$id'));

Finder _downloadButton(String id) =>
    find.byKey(ValueKey<String>('theme_font_download_$id'));

Finder _useButton(String id) =>
    find.byKey(ValueKey<String>('theme_font_use_$id'));

Finder _deleteButton(String id) =>
    find.byKey(ValueKey<String>('theme_font_delete_$id'));

/// 校验字体项的选中态：ListTile.selected + 统一高亮容器 + 左侧指示条 + 无对勾图标。
void _expectFontSelected(
  WidgetTester tester,
  String id, {
  required bool selected,
}) {
  final tile = tester.widget<ListTile>(_fontItem(id));
  expect(
    tile.selected,
    selected,
    reason: '字体项 $id 的 ListTile.selected 应为 $selected',
  );
  expect(
    find.descendant(
      of: _fontItem(id),
      matching: find.byIcon(TablerIcons.check),
    ),
    findsNothing,
    reason: '字体项 $id 不应使用对勾表示选中',
  );

  final wrapperFinder = find
      .ancestor(of: _fontItem(id), matching: find.byType(AnimatedContainer))
      .first;
  final wrapper = tester.widget<AnimatedContainer>(wrapperFinder);
  final decoration = wrapper.decoration! as BoxDecoration;
  final scheme = Theme.of(tester.element(_fontItem(id))).colorScheme;

  if (selected) {
    expect(
      decoration.color,
      scheme.primaryContainer.withValues(
        alpha: AppSelectionStyle.backgroundAlpha,
      ),
      reason: '选中字体项应使用统一背景高亮',
    );
    expect(decoration.border, isNull, reason: '选中字体项不应绘制圆角/细边框');
    expect(decoration.borderRadius, isNull, reason: '选中高亮应直角铺满');
    expect(
      find.descendant(
        of: wrapperFinder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.constraints?.maxWidth == AppSelectionStyle.indicatorWidth,
        ),
      ),
      findsOneWidget,
      reason: '选中字体项应显示左侧 3px 指示条',
    );
  } else {
    expect(decoration.color, Colors.transparent);
    expect(decoration.border, isNull);
    expect(decoration.borderRadius, isNull);
    expect(
      find.descendant(
        of: wrapperFinder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.constraints?.maxWidth == AppSelectionStyle.indicatorWidth,
        ),
      ),
      findsNothing,
    );
  }
}

String _formatExpectedSize(int? bytes) {
  if (bytes == null || bytes <= 0) return '无需下载';
  const kb = 1024;
  const mb = 1024 * kb;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(1)} KB';
  return '$bytes B';
}

Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 8,
  Duration step = const Duration(milliseconds: 50),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

/// 排空 Snackbar 计时器，避免测试结束残留 pending timer。
Future<void> _drainSnackbars(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required _FakeFontManager fake,
  Size size = const Size(1080, 3200),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  AppFontManager.debugOverride = fake;

  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const ThemeSettingsPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    AppFontManager.debugOverride = null;
    ConfigStore.instance.resetForTest();
    ThemeStateStore.instance.resetForTest();
    await ConfigStore.instance.initialize(
      storages: <ConfigStorage>[MemoryConfigStorage(), MemoryConfigStorage()],
    );
    ConfigRegistry.registerAll(ConfigService.instance);
    await ModuleManager.instance.clear();
    ModuleManager.instance.bind<ThemeController>(ThemeController());
  });

  tearDown(() {
    AppFontManager.debugOverride = null;
    ThemeStateStore.instance.resetForTest();
  });

  group('字体选项卡片展示', () {
    testWidgets('紧凑列表展示系统默认 + 4 个在线字体，默认选中 system', (tester) async {
      final fake = _FakeFontManager();
      await _pumpPage(tester, fake: fake);

      // 4 个在线西文字体 + 系统默认
      final onlineOptions = AppFontCatalog.options
          .where((option) => option.downloadable)
          .toList(growable: false);
      expect(onlineOptions.length, 4);
      expect(onlineOptions.map((option) => option.id).toSet(), <String>{
        'ubuntu',
        'jetbrains_mono',
        'roboto',
        'inter',
      });

      // 保留既有「字体风格」区块
      expect(find.text('字体风格'), findsOneWidget);

      final downloadKeys = <String>{};
      for (final option in AppFontCatalog.options) {
        final item = _fontItem(option.id);
        expect(item, findsOneWidget, reason: '字体项 ${option.id} 应渲染');
        expect(
          find.descendant(of: item, matching: find.text(option.displayName)),
          findsOneWidget,
        );
        final expectedMeta = option.id == AppFontCatalog.systemFontId
            ? '使用设备系统字体，无需下载'
            : '${option.licenseName} · ${_formatExpectedSize(option.sizeBytes)}';
        expect(
          find.descendant(of: item, matching: find.text(expectedMeta)),
          findsOneWidget,
        );

        if (option.downloadable) {
          final buttonFinder = _downloadButton(option.id);
          expect(buttonFinder, findsOneWidget);
          final button = tester.widget<IconButton>(buttonFinder);
          expect(button.onPressed, isNotNull);
          expect(button.tooltip, '下载');
          final key = 'theme_font_download_${option.id}';
          expect(downloadKeys.add(key), isTrue, reason: '下载按钮 key 必须唯一');
        } else {
          expect(option.id, AppFontCatalog.systemFontId);
          expect(_downloadButton(option.id), findsNothing);
          expect(_useButton(option.id), findsNothing);
          expect(_deleteButton(option.id), findsNothing);
        }
      }

      // 默认 system 使用中
      for (final option in AppFontCatalog.options) {
        _expectFontSelected(
          tester,
          option.id,
          selected: option.id == AppFontCatalog.systemFontId,
        );
      }
      expect(_useButton(AppFontCatalog.systemFontId), findsNothing);
      expect(find.text('字体许可与来源'), findsOneWidget);
      expect(fake.downloadCalls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已下载字体标题使用本地 family 预览，未下载字体不使用其 family', (tester) async {
      const installedId = 'roboto';
      final fake = _FakeFontManager()..installed.add(installedId);
      await _pumpPage(tester, fake: fake);

      final installedOption = AppFontCatalog.byId(installedId);
      final installedTitle = find.descendant(
        of: _fontItem(installedId),
        matching: find.text(installedOption.displayName),
      );
      expect(
        tester.widget<Text>(installedTitle).style?.fontFamily,
        installedOption.family,
      );

      const uninstalledId = 'ubuntu';
      final uninstalledOption = AppFontCatalog.byId(uninstalledId);
      final uninstalledTitle = find.descendant(
        of: _fontItem(uninstalledId),
        matching: find.text(uninstalledOption.displayName),
      );
      expect(
        tester.widget<Text>(uninstalledTitle).style?.fontFamily,
        isNot(uninstalledOption.family),
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('点击底部许可说明通过统一底部弹层展示许可证与链接', (tester) async {
      final fake = _FakeFontManager();
      await _pumpPage(tester, fake: fake);

      await tester.tap(
        find.byKey(const ValueKey<String>('theme_font_license_info')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('字体许可与来源'), findsWidgets);
      for (final option in AppFontCatalog.options.where(
        (option) => option.downloadable,
      )) {
        if (option.licenseUrl != null && option.licenseUrl!.isNotEmpty) {
          expect(find.text(option.licenseUrl!), findsOneWidget);
        }
      }

      await tester.tap(find.text('知道了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });
  });

  group('字体下载与应用流程', () {
    testWidgets('下载中展示 loading/进度并禁用按钮，成功后自动应用并持久化', (tester) async {
      const id = 'ubuntu';
      final option = AppFontCatalog.byId(id);
      final fake = _FakeFontManager();
      await _pumpPage(tester, fake: fake);

      await tester.tap(_downloadButton(id));
      await tester.pump();

      expect(fake.downloadCalls, <String>[id]);
      expect(_downloadButton(id), findsNothing, reason: '下载中显示 loading 而非下载按钮');

      expect(
        find.descendant(of: _fontItem(id), matching: find.byType(AppLoading)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _fontItem(id), matching: find.text('下载中 25%')),
        findsOneWidget,
      );
      final progressBar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey<String>('theme_font_progress_ubuntu')),
      );
      expect(progressBar.value, closeTo(0.25, 0.001));

      // 下载中再次点击条目不应重复触发下载
      await tester.tap(_fontItem(id));
      await tester.pump();
      expect(fake.downloadCalls.length, 1);

      // 进度更新实时反映
      fake.updateProgress(id, 0.5);
      await tester.pump();
      expect(
        find.descendant(of: _fontItem(id), matching: find.text('下载中 50%')),
        findsOneWidget,
      );

      fake.completeDownload(true);
      await _pumpFrames(tester);

      expect(
        ThemeStateStore.instance.state.value.config.fontId,
        id,
        reason: '下载成功后应自动 setFontId 应用字体',
      );
      final raw =
          await ConfigService.instance.getRaw(ConfigKeys.themeConfig) as Map;
      expect(raw['fontId'], id, reason: '字体选择应持久化到主题配置');

      _expectFontSelected(tester, id, selected: true);
      _expectFontSelected(tester, 'system', selected: false);
      expect(_downloadButton(id), findsNothing);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: _fontItem(id),
                matching: find.text(option.displayName),
              ),
            )
            .style
            ?.fontFamily,
        option.family,
      );
      expect(find.textContaining('已下载并应用'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainSnackbars(tester);
    });

    testWidgets('下载失败展示可读错误与重试按钮，重试成功后可应用', (tester) async {
      const id = 'inter';
      final fake = _FakeFontManager()..failureMessage = '网络连接失败，请检查网络后重试';
      await _pumpPage(tester, fake: fake);

      await tester.tap(_downloadButton(id));
      await tester.pump();
      expect(fake.downloadCalls, <String>[id]);

      fake.completeDownload(false);
      await _pumpFrames(tester);

      expect(
        ThemeStateStore.instance.state.value.config.fontId,
        AppFontCatalog.systemFontId,
      );
      expect(
        find.descendant(
          of: _fontItem(id),
          matching: find.byKey(
            const ValueKey<String>('theme_font_error_inter'),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _fontItem(id),
          matching: find.textContaining('网络连接失败'),
        ),
        findsOneWidget,
        reason: '卡片内应显示可读错误',
      );
      expect(find.textContaining('字体下载失败'), findsOneWidget);
      expect(find.byType(AppLoading), findsNothing);

      // 保持可重试按钮
      final retryButton = tester.widget<IconButton>(_downloadButton(id));
      expect(retryButton.tooltip, '重试');
      expect(retryButton.onPressed, isNotNull);

      await tester.tap(_downloadButton(id));
      await tester.pump();
      expect(fake.downloadCalls, <String>[id, id]);
      expect(
        find.byKey(const ValueKey<String>('theme_font_error_inter')),
        findsNothing,
        reason: '重试时隐藏上一次错误',
      );

      fake.completeDownload(true);
      await _pumpFrames(tester);

      expect(ThemeStateStore.instance.state.value.config.fontId, id);
      _expectFontSelected(tester, id, selected: true);
      expect(find.textContaining('已下载并应用'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainSnackbars(tester);
    });

    testWidgets('已下载未选中显示「使用」，可切换并切回系统默认', (tester) async {
      const id = 'roboto';
      final fake = _FakeFontManager()..installed.add(id);
      await _pumpPage(tester, fake: fake);

      expect(_downloadButton(id), findsNothing);
      expect(_useButton(id), findsOneWidget);
      expect(_deleteButton(id), findsOneWidget);
      _expectFontSelected(tester, id, selected: false);

      await tester.tap(_useButton(id));
      await _pumpFrames(tester);

      expect(ThemeStateStore.instance.state.value.config.fontId, id);
      _expectFontSelected(tester, id, selected: true);
      expect(_useButton(id), findsNothing);
      expect(_useButton('system'), findsOneWidget);
      expect(_deleteButton(id), findsOneWidget);

      await tester.tap(_useButton('system'));
      await _pumpFrames(tester);

      expect(
        ThemeStateStore.instance.state.value.config.fontId,
        AppFontCatalog.systemFontId,
      );
      _expectFontSelected(tester, 'system', selected: true);
      expect(_useButton(id), findsOneWidget);
      expect(find.textContaining('已切换为'), findsWidgets);
      expect(tester.takeException(), isNull);

      await _drainSnackbars(tester);
    });

    testWidgets('删除已下载字体需确认；取消不删除，确认后当前字体切回系统', (tester) async {
      const id = 'ubuntu';
      final fake = _FakeFontManager()..installed.add(id);
      await _pumpPage(tester, fake: fake);

      await tester.tap(_useButton(id));
      await _pumpFrames(tester);
      expect(ThemeStateStore.instance.state.value.config.fontId, id);

      // 打开确认弹层并取消
      await tester.tap(_deleteButton(id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('删除已下载字体？'), findsOneWidget);
      expect(find.textContaining('正在使用中'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(fake.deletedIds, isEmpty);
      expect(ThemeStateStore.instance.state.value.config.fontId, id);

      // 再次打开并确认删除
      await tester.tap(_deleteButton(id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pump();
      await _pumpFrames(tester);

      expect(fake.deletedIds, <String>[id]);
      expect(fake.isInstalled(id), isFalse);
      expect(
        ThemeStateStore.instance.state.value.config.fontId,
        AppFontCatalog.systemFontId,
      );
      _expectFontSelected(tester, 'system', selected: true);
      expect(_downloadButton(id), findsOneWidget);
      expect(find.textContaining('已删除'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _drainSnackbars(tester);
    });
  });

  group('窄屏与大字体布局', () {
    for (final width in <double>[320, 360]) {
      testWidgets('${width.toInt()}dp + 2x 字体不溢出（覆盖使用/下载/进度/错误态）', (
        tester,
      ) async {
        final fake = _FakeFontManager()
          ..installed.add('ubuntu')
          ..downloading.add('inter')
          ..progress['inter'] = 0.5
          ..errors['roboto'] = '网络异常，请重试';

        await _pumpPage(
          tester,
          fake: fake,
          size: Size(width, 3200),
          textScale: 2.0,
        );

        for (final option in AppFontCatalog.options) {
          expect(_fontItem(option.id), findsOneWidget);
        }
        expect(tester.takeException(), isNull);

        // 滚动到卡片底部再验证一次，避免底部操作区溢出被忽略
        await tester.drag(find.byType(ListView), const Offset(0, -160));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
