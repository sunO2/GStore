import 'package:flutter/foundation.dart' show ValueListenable;
// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_controller.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/agent_session_tokens.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:gstore/page/agent/agent_surface.dart';
import 'package:gstore/page/agent/widgets/agent_capsule_input.dart';

/// [AgentSurface] 行为测试：
/// 1. 消息列表渲染用户/助手文本；
/// 2. 输入 → 发送走 controller.send；
/// 3. 生成中发送按钮变停止按钮，点击走 controller.stop；
/// 4. showInput=false 不渲染输入胶囊；
/// 5. showHeader=true 渲染 header；
/// 6. initialized 覆盖控制器状态（宿主初始化完成后没有 notifier）。
void main() {
  group('消息与发送', () {
    testWidgets('渲染用户/助手消息文本', (tester) async {
      final controller = FakeAgentSessionController(messages: [
        _userMsg('帮我找个截图工具'),
        _agentMsg('好的，我先搜一下。'),
      ]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      expect(
        find.byKey(AgentSurface.messageListKey),
        findsOneWidget,
        reason: '消息列表应使用稳定 key 便于宿主/测试定位',
      );
      expect(find.text('帮我找个截图工具'), findsOneWidget);
      expect(find.text('好的，我先搜一下。'), findsOneWidget);
    });

    testWidgets('输入文字点发送 → fake 收到文本', (tester) async {
      final controller = FakeAgentSessionController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      await tester.enterText(find.byType(TextField), '  查一下 Termux  ');
      await tester.pump();

      await tester.tap(find.byKey(AgentSurface.sendButtonKey));
      await tester.pump();

      expect(controller.sent, ['查一下 Termux']);
      // 发送后清空输入
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty);
    });

    testWidgets('未初始化时不发送（输入禁用）', (tester) async {
      final controller = FakeAgentSessionController(initialized: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isFalse);
      expect(field.decoration?.hintText, AgentSurface.unconfiguredHint);
    });
  });

  group('生成中停止', () {
    testWidgets('busy=true 时按钮变停止，点击调用 controller.stop', (tester) async {
      final controller = FakeAgentSessionController(
        messages: [_userMsg('继续')],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      controller.busyNotifier.value = true;
      await tester.pump();

      expect(find.byKey(AgentSurface.stopButtonKey), findsOneWidget);
      expect(find.byKey(AgentSurface.sendButtonKey), findsNothing);

      await tester.tap(find.byKey(AgentSurface.stopButtonKey));
      await tester.pump();

      expect(controller.stopCalls, 1);

      // 生成结束后恢复发送按钮
      controller.busyNotifier.value = false;
      await tester.pump();
      expect(find.byKey(AgentSurface.sendButtonKey), findsOneWidget);
    });
  });

  group('插槽开关', () {
    testWidgets('showInput=false 不渲染输入胶囊', (tester) async {
      final controller = FakeAgentSessionController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(AgentSurface(controller: controller, showInput: false)),
      );
      await tester.pump();

      expect(find.byType(AgentCapsuleInput), findsNothing);
      expect(find.byType(TextField), findsNothing);
      // 消息列表仍在
      expect(find.byKey(AgentSurface.messageListKey), findsOneWidget);
    });

    testWidgets('showHeader=true 渲染 header，默认不渲染', (tester) async {
      final controller = FakeAgentSessionController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(AgentSurface(
          controller: controller,
          header: const Text('页面问答'),
        )),
      );
      await tester.pump();
      expect(find.text('页面问答'), findsNothing, reason: 'showHeader 默认 false');

      await tester.pumpWidget(
        _wrap(AgentSurface(
          controller: controller,
          showHeader: true,
          header: const Text('页面问答'),
        )),
      );
      await tester.pump();
      expect(find.text('页面问答'), findsOneWidget);
    });

    testWidgets('showHeader=true 但 header 为 null 时不渲染空占位', (tester) async {
      final controller = FakeAgentSessionController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(AgentSurface(controller: controller, showHeader: true)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(AgentCapsuleInput), findsOneWidget);
    });
  });

  group('initialized 覆盖（宿主显式传入优先）', () {
    testWidgets('initialized=false 显示配置提示并禁用输入', (tester) async {
      // 控制器本身已初始化，但宿主传入 false（设置页返回前/初始化中）
      final controller = FakeAgentSessionController(initialized: true);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(AgentSurface(
          controller: controller,
          initialized: false,
          onOpenSettings: () {},
        )),
      );
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isFalse);
      expect(field.decoration?.hintText, AgentSurface.unconfiguredHint);
      expect(find.byKey(AgentSurface.settingsButtonKey), findsOneWidget);
    });

    testWidgets('initialized=true 时控制器未初始化也能输入并发送', (tester) async {
      final controller = FakeAgentSessionController(initialized: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrap(AgentSurface(controller: controller, initialized: true)),
      );
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isTrue);
      expect(field.decoration?.hintText, AgentSurface.defaultInputHint);
      expect(find.byKey(AgentSurface.settingsButtonKey), findsNothing);

      await tester.enterText(find.byType(TextField), '你好');
      await tester.pump();
      await tester.tap(find.byKey(AgentSurface.sendButtonKey));
      await tester.pump();

      expect(controller.sent, ['你好']);
    });

    testWidgets('initialized=null 回退 controller.isInitialized', (tester) async {
      final controller = FakeAgentSessionController(initialized: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration?.hintText,
        AgentSurface.unconfiguredHint,
      );
    });

    testWidgets('onOpenSettings 点击触发宿主设置入口', (tester) async {
      final controller = FakeAgentSessionController(initialized: false);
      addTearDown(controller.dispose);
      var opened = 0;

      await tester.pumpWidget(
        _wrap(AgentSurface(
          controller: controller,
          onOpenSettings: () => opened++,
        )),
      );
      await tester.pump();

      await tester.tap(find.byKey(AgentSurface.settingsButtonKey));
      await tester.pump();

      expect(opened, 1);
    });

    testWidgets('确认卡片通过 controller.resolveConfirmation 解析', (tester) async {
      final confirm = AgentMessage(
        isUser: false,
        text: '确认写入 scripts/demo.user.js？',
        isToolResult: true,
        toolType: AgentToolType.confirm,
        toolStatus: AgentToolStatus.running,
        toolDetail: '确认写入 scripts/demo.user.js？',
        confirmOptions: const ['允许', '取消'],
        seq: 3,
      );
      final controller = FakeAgentSessionController(messages: [confirm]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(AgentSurface(controller: controller)));
      await tester.pump();

      await tester.tap(find.text('取消'));
      await tester.pump();

      expect(controller.resolved, contains('${confirm.id}:取消'));
    });
  });
}

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: child),
    );

AgentMessage _userMsg(String text) =>
    AgentMessage(isUser: true, text: text, seq: 1);

AgentMessage _agentMsg(String text) => AgentMessage(
      isUser: false,
      text: text,
      seq: 2,
      turnId: 'turn-1',
    );

/// 手写 fake：ValueNotifier 提供 messages/busy，记录 send/stop 调用。
class FakeAgentSessionController implements AgentSessionController {
  FakeAgentSessionController({
    bool initialized = true,
    List<AgentMessage>? messages,
  })  : _initialized = initialized,
        messagesNotifier = ValueNotifier<List<AgentMessage>>(
          messages ?? <AgentMessage>[],
        );

  final ValueNotifier<List<AgentMessage>> messagesNotifier;
  final ValueNotifier<bool> busyNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<AgentSessionTokenStats> tokensNotifier =
      ValueNotifier<AgentSessionTokenStats>(AgentSessionTokenStats.empty);
  final ValueNotifier<AgentWorkspaceInfo?> workspaceNotifier =
      ValueNotifier<AgentWorkspaceInfo?>(null);
  final ValueNotifier<bool> fileAccessNotifier = ValueNotifier<bool>(false);

  final List<String> sent = [];
  final List<String> resolved = [];
  int stopCalls = 0;

  bool _initialized;
  bool _disposed = false;

  @override
  String get id => owner.key;

  @override
  AgentProfile get profile => AgentProfiles.assistant;

  @override
  String? get lastInitializeError => null;

  @override
  AgentOwner get owner => const AgentOwner('assistant', 'fake');

  @override
  ValueListenable<List<AgentMessage>> get messages => messagesNotifier;

  @override
  ValueListenable<bool> get busy => busyNotifier;

  @override
  ValueListenable<AgentSessionTokenStats> get sessionTokens => tokensNotifier;

  @override
  ValueListenable<AgentWorkspaceInfo?> get currentWorkspace =>
      workspaceNotifier;

  @override
  ValueListenable<bool> get fileAccessEnabled => fileAccessNotifier;

  @override
  AgentSession? get currentSession => null;

  @override
  String? get currentSessionId => null;

  @override
  AgentSessionStore? get sessionStore => null;

  @override
  AgentWorkspaceService get workspaceService => AgentWorkspaceService();

  @override
  bool get isInitialized => _initialized;

  @override
  bool get isBusy => busyNotifier.value;

  @override
  Future<bool> initialize() async {
    _initialized = true;
    return true;
  }

  @override
  Future<void> send(
    String text, {
    String? displayText,
    bool addUserMessage = true,
  }) async {
    sent.add(text);
    messagesNotifier.value = [
      ...messagesNotifier.value,
      if (addUserMessage) AgentMessage(isUser: true, text: displayText ?? text),
    ];
  }

  @override
  void stop() {
    stopCalls++;
    busyNotifier.value = false;
  }

  @override
  void resolveConfirmation(String msgId, String choice) {
    resolved.add('$msgId:$choice');
  }

  @override
  Future<AgentSession> newSession() async => throw UnimplementedError();

  @override
  Future<void> switchSession(String id) async {}

  @override
  Future<bool> compactSession() async => false;

  @override
  void setFileAccessEnabled(bool enabled) {
    fileAccessNotifier.value = enabled;
  }

  @override
  void restoreConversation(List<AgentMessage> messages) {
    messagesNotifier.value = List<AgentMessage>.of(messages);
  }

  @override
  void clearConversation() {
    messagesNotifier.value = <AgentMessage>[];
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    messagesNotifier.dispose();
    busyNotifier.dispose();
    tokensNotifier.dispose();
    workspaceNotifier.dispose();
    fileAccessNotifier.dispose();
  }
}
