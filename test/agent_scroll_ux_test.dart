// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/module/app_modules.dart';
import 'package:gstore/page/agent/logic.dart';
import 'package:gstore/page/agent/view.dart';
import 'package:gstore/page/agent/widgets/scroll_to_bottom_button.dart';

/// P0-2 / P0-3 / P1-7 回归测试：
/// - 回底按钮状态提示（AI 正在回复… / 有新内容）与阶段通知；
/// - 回底按钮平滑显隐动画；
/// - 输入草稿/焦点在流式 chunk 与 isGenerating 切换时保持。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> setupModules() async {
    SharedPreferences.setMockInitialValues({});
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);

    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(
      storages: [MemoryConfigStorage(), MemoryConfigStorage()],
    );
    ConfigRegistry.registerAll(ConfigService.instance);

    final manager = ModuleManager.instance;
    manager.injectContext(
      ModuleContext(
        config: ConfigService.instance,
        bindService: (type, impl) => manager.bindByType(type, impl),
        unbindService: (type) => manager.unbindByType(type),
        manager: manager,
      ),
    );
    await manager.registerModule(_StubModule('config'));
    await manager.registerModule(_StubModule('channel'));
    await manager.registerModule(AgentToolsModule());
    await manager.initializeModule('agent_tools');
  }

  Widget wrapButton({
    required bool visible,
    required AgentScrollStatus status,
    VoidCallback? onTap,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ScrollToBottomButton(
              visible: visible,
              status: status,
              onTap: onTap ?? () {},
            ),
          ),
        ),
      ),
    );
  }

  double fadeOpacity(WidgetTester tester) {
    final fade = tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(AnimatedOpacity),
        matching: find.byType(FadeTransition),
      ),
    );
    return fade.opacity.value;
  }

  group('P0-2/P0-3 回底按钮状态与显隐动画', () {
    testWidgets('状态文案/圆点随阶段切换，空闲仅显示箭头圆钮', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        wrapButton(
          visible: true,
          status: AgentScrollStatus.idle,
          onTap: () => taps++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(ScrollToBottomButton.buttonKey), findsOneWidget);
      expect(find.byIcon(TablerIcons.arrow_down), findsOneWidget);
      expect(find.byKey(ScrollToBottomButton.labelKey), findsNothing);
      expect(find.byKey(ScrollToBottomButton.dotKey), findsNothing);

      await tester.pumpWidget(
        wrapButton(
          visible: true,
          status: AgentScrollStatus.generating,
          onTap: () => taps++,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('AI 正在回复…'), findsOneWidget);
      expect(find.byKey(ScrollToBottomButton.dotKey), findsOneWidget);

      await tester.tap(find.byKey(ScrollToBottomButton.buttonKey));
      expect(taps, 1);

      await tester.pumpWidget(
        wrapButton(
          visible: true,
          status: AgentScrollStatus.newContent,
          onTap: () => taps++,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('有新内容'), findsOneWidget);
      expect(find.text('AI 正在回复…'), findsNothing);
      expect(find.byKey(ScrollToBottomButton.dotKey), findsOneWidget);
    });

    testWidgets('出现/消失使用平滑动画，隐藏时忽略点击', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        wrapButton(
          visible: false,
          status: AgentScrollStatus.idle,
          onTap: () => taps++,
        ),
      );
      await tester.pumpAndSettle();

      final opacity = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity),
      );
      expect(opacity.opacity, 0);
      expect(fadeOpacity(tester), 0);
      final ignore = tester.widget<IgnorePointer>(
        find.byKey(ScrollToBottomButton.ignorePointerKey),
      );
      expect(ignore.ignoring, isTrue);

      // 出现：中间帧透明度/缩放处于过渡态
      await tester.pumpWidget(
        wrapButton(
          visible: true,
          status: AgentScrollStatus.generating,
          onTap: () => taps++,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midAppear = fadeOpacity(tester);
      expect(midAppear, greaterThan(0));
      expect(midAppear, lessThan(1));
      final midScale = tester.widget<ScaleTransition>(
        find.descendant(
          of: find.byType(AnimatedScale),
          matching: find.byType(ScaleTransition),
        ),
      );
      expect(midScale.scale.value, lessThan(1));
      expect(midScale.scale.value, greaterThan(0.86));

      await tester.pumpAndSettle();
      expect(fadeOpacity(tester), 1);
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        1,
      );

      await tester.tap(find.byKey(ScrollToBottomButton.buttonKey));
      expect(taps, 1);

      // 消失：中间帧处于过渡态，结束后完全隐藏
      await tester.pumpWidget(
        wrapButton(
          visible: false,
          status: AgentScrollStatus.newContent,
          onTap: () => taps++,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midHide = fadeOpacity(tester);
      expect(midHide, greaterThan(0));
      expect(midHide, lessThan(1));
      await tester.pumpAndSettle();
      expect(fadeOpacity(tester), 0);
      expect(
        tester
            .widget<IgnorePointer>(
              find.byKey(ScrollToBottomButton.ignorePointerKey),
            )
            .ignoring,
        isTrue,
      );
      // 隐藏态点击不触发
      await tester.tap(
        find.byKey(ScrollToBottomButton.buttonKey),
        warnIfMissed: false,
      );
      expect(taps, 1);
    });
  });

  group('P0-2 挂起期间状态通知与积攒内容', () {
    setUp(setupModules);

    testWidgets('挂起+生成中 → AI 正在回复；生成结束有新内容 → 有新内容；回底复位', (tester) async {
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AgentPage()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final n = container.read(agentProvider.notifier);
      expect(n.scrollStatusListenable.value, AgentScrollStatus.idle);

      var notifications = 0;
      void listener() => notifications++;
      n.scrollStatusListenable.addListener(listener);
      addTearDown(() => n.scrollStatusListenable.removeListener(listener));

      svc.busy.value = true;
      await tester.pump();

      // 手指按下挂起：生成中提示
      n.onPointerDown();
      expect(n.uiPaused, isTrue);
      expect(n.scrollStatusListenable.value, AgentScrollStatus.generating);
      expect(notifications, 1);

      // 挂起期间流式 chunk 持续到达：阶段仍是 generating，不重复通知
      svc.messages.value = [AgentMessage(isUser: false, text: 'A')];
      await tester.pump();
      svc.messages.value = [AgentMessage(isUser: false, text: 'AB')];
      await tester.pump();
      expect(n.scrollStatusListenable.value, AgentScrollStatus.generating);
      expect(notifications, 1, reason: '每 chunk 只更新内容，不重复通知状态');

      // 生成结束：积攒了新内容 → 有新内容
      svc.busy.value = false;
      await tester.pump();
      expect(n.scrollStatusListenable.value, AgentScrollStatus.newContent);
      expect(notifications, 2);

      // 等待查看期间再有消息更新：仍是 newContent，不重复通知
      svc.messages.value = [AgentMessage(isUser: false, text: 'ABC')];
      await tester.pump();
      expect(n.scrollStatusListenable.value, AgentScrollStatus.newContent);
      expect(notifications, 2);

      // 点击回底/回底动作：解除挂起并复位为普通状态
      n.jumpToLatest();
      await tester.pump();
      expect(n.uiPaused, isFalse);
      expect(n.scrollStatusListenable.value, AgentScrollStatus.idle);
      expect(notifications, 3);

      // 清理本次按下遗留的检测定时器
      n.onPointerCancel();
    });

    testWidgets('挂起但无新输出且未生成 → 保持普通回底状态', (tester) async {
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AgentPage()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final n = container.read(agentProvider.notifier);
      n.onPointerDown();
      expect(n.uiPaused, isTrue);
      expect(n.scrollStatusListenable.value, AgentScrollStatus.idle);

      svc.busy.value = true;
      await tester.pump();
      expect(n.scrollStatusListenable.value, AgentScrollStatus.generating);
      svc.busy.value = false;
      await tester.pump();
      // 没有任何新输出积攒 → 回到普通样式
      expect(n.scrollStatusListenable.value, AgentScrollStatus.idle);
      n.onPointerCancel();
    });

    testWidgets('上翻后按钮平滑出现，点击回底并隐藏', (tester) async {
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      svc.messages.value = [
        for (var i = 0; i < 30; i++)
          AgentMessage(isUser: i.isEven, text: '历史消息 $i ${'内容' * 8}'),
      ];

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AgentPage()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final n = container.read(agentProvider.notifier);
      expect(n.scrollController.hasClients, isTrue);
      expect(
        n.scrollController.position.maxScrollExtent,
        greaterThan(kReattachTolerance * 2),
      );

      ScrollToBottomButton button() => tester.widget<ScrollToBottomButton>(
        find.byType(ScrollToBottomButton),
      );
      expect(button().visible, isFalse);

      // 上翻超过容差 → 显示
      n.scrollController.jumpTo(300);
      await tester.pump();
      expect(button().visible, isTrue);

      // 回落到中间区间（> slop 且 < 容差）保持显示（滞后阈值）
      n.scrollController.jumpTo(20);
      await tester.pump();
      expect(button().visible, isTrue);

      // 再次上翻，点击按钮 → 解除挂起/隐藏按钮并平滑回底
      n.scrollController.jumpTo(300);
      await tester.pump();
      expect(button().visible, isTrue);
      await tester.tap(find.byKey(ScrollToBottomButton.buttonKey));
      await tester.pump();
      expect(button().visible, isFalse);
      expect(n.userScrolledAway, isFalse);
      await tester.pump(const Duration(milliseconds: 250));
      expect(n.scrollController.position.pixels, closeTo(0, 0.5));

      final animatedOpacity = tester.widget<AnimatedOpacity>(
        find.descendant(
          of: find.byType(ScrollToBottomButton),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(animatedOpacity.opacity, 0);
    });
  });

  group('P1-7 流式期间输入草稿与焦点保护', () {
    setUp(setupModules);

    testWidgets('isGenerating 切换与流式 chunk 不清空草稿/不失焦，生成中可继续编辑', (tester) async {
      final svc = ModuleManager.instance.get<AgentService>()!;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AgentPage()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final fieldFinder = find.byKey(const Key('agent-input-field'));
      expect(fieldFinder, findsOneWidget);
      await tester.enterText(fieldFinder, '第一轮草稿');
      await tester.pump();

      final controllerBefore = tester
          .widget<TextField>(fieldFinder)
          .controller!;
      final focusBefore = tester.widget<TextField>(fieldFinder).focusNode!;
      expect(controllerBefore.text, '第一轮草稿');
      expect(focusBefore.hasFocus, isTrue);

      // 进入生成中：发送按钮切换为停止按钮，草稿/焦点/控制器不变
      svc.busy.value = true;
      await tester.pump();
      expect(find.byKey(const Key('agent-stop-button')), findsOneWidget);
      expect(find.byKey(const Key('agent-send-button')), findsNothing);
      var field = tester.widget<TextField>(fieldFinder);
      expect(identical(field.controller, controllerBefore), isTrue);
      expect(identical(field.focusNode, focusBefore), isTrue);
      expect(controllerBefore.text, '第一轮草稿');
      expect(focusBefore.hasFocus, isTrue);

      // 流式消息 chunk 更新期间：草稿与焦点保持
      svc.messages.value = [AgentMessage(isUser: false, text: '流式中…')];
      await tester.pump();
      svc.messages.value = [AgentMessage(isUser: false, text: '流式中…继续输出')];
      await tester.pump();
      expect(controllerBefore.text, '第一轮草稿');
      expect(focusBefore.hasFocus, isTrue);
      field = tester.widget<TextField>(fieldFinder);
      expect(identical(field.controller, controllerBefore), isTrue);
      expect(identical(field.focusNode, focusBefore), isTrue);

      // 生成中仍可编辑下一轮草稿，停止按钮保持不变
      await tester.enterText(fieldFinder, '下一轮草稿');
      await tester.pump();
      expect(controllerBefore.text, '下一轮草稿');
      expect(focusBefore.hasFocus, isTrue);
      expect(find.byKey(const Key('agent-stop-button')), findsOneWidget);
      expect(find.byKey(const Key('agent-send-button')), findsNothing);

      // 生成结束：草稿与焦点仍保留
      svc.busy.value = false;
      await tester.pump();
      expect(controllerBefore.text, '下一轮草稿');
      expect(focusBefore.hasFocus, isTrue);
      field = tester.widget<TextField>(fieldFinder);
      expect(identical(field.controller, controllerBefore), isTrue);
      expect(identical(field.focusNode, focusBefore), isTrue);
      expect(find.byKey(const Key('agent-send-button')), findsOneWidget);
    });
  });
}

/// 无依赖桩模块（补齐 agent_tools 的 config/channel 依赖声明）
class _StubModule extends AppModule {
  _StubModule(this.moduleName);

  @override
  final String moduleName;
}
