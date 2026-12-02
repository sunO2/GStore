import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_runtime.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_controller.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/agent_session_tokens.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 测试里需要摸到具体实现（profile 之外的 service 字段）时才解包。
AgentServiceSessionController _adapter(AgentSessionController controller) {
  expect(controller, isA<AgentServiceSessionController>());
  return controller as AgentServiceSessionController;
}

const AgentPageContext _pageContext = AgentPageContext(
  title: '测试页面',
  url: 'https://example.com/article',
  pageText: '页面正文内容',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('gstore_agent_runtime_');
  });

  tearDown(() async {
    if (await support.exists()) {
      await support.delete(recursive: true);
    }
  });

  AgentWorkspaceService createWorkspaceService() => AgentWorkspaceService(
        supportRoot: Directory(p.join(support.path, 'support')),
      );

  group('AgentRuntime.assistant', () {
    test('owner/profile/listenable 符合 AI 助手约定', () {
      final controller = AgentRuntime.instance.assistant();
      addTearDown(controller.dispose);

      expect(controller.owner.module, 'assistant');
      expect(controller.owner.instance, 'main');
      expect(controller.owner.key, 'assistant:main');
      expect(controller.id, 'assistant:main');
      expect(controller.profile.id, 'assistant');

      // UI 依赖的 listenable 必须始终可用（初始化前后都可监听）。
      expect(controller.messages, isNotNull);
      expect(controller.busy, isNotNull);
      expect(controller.sessionTokens, isNotNull);
      expect(controller.currentWorkspace, isNotNull);
      expect(controller.fileAccessEnabled, isNotNull);

      expect(controller.isInitialized, isFalse);
      expect(controller.isBusy, isFalse);
      expect(controller.busy.value, isFalse);
      expect(controller.messages.value, isEmpty);
    });
  });

  group('AgentRuntime.pageQa', () {
    test('owner/profile 按 tab 绑定，写入限制在 scripts、加载脚本 Skill', () {
      final workspaceService = createWorkspaceService();
      final controller = AgentRuntime.instance.pageQa(
        tabId: 7,
        context: _pageContext,
        workspaceId: 'ws-tab-7',
        workspaceService: workspaceService,
      );
      addTearDown(controller.dispose);

      expect(controller.owner.module, 'browser.page_qa');
      expect(controller.owner.instance, 'tab:7');
      expect(controller.owner.key, 'browser.page_qa:tab:7');
      expect(controller.id, 'browser.page_qa:tab:7');
      expect(controller.profile.id, 'browser.page_qa');
      expect(controller.profile.writeSubdir, 'scripts');
      expect(controller.profile.skillIds, contains('browser-userscript'));

      final service = _adapter(controller).service;
      expect(service.profile.id, 'browser.page_qa');
      // ephemeral：旁路会话不读写主助手会话/记忆/追踪存储。
      expect(service.ephemeral, isTrue);
      expect(service.pageContext?.url, _pageContext.url);
      // 传入的工作区服务实例被直接复用，而不是被懒加载替换。
      expect(service.workspaceService, same(workspaceService));
    });

    test('initialize 把显式 workspaceId 绑定为当前工作区并透传文件访问开关', () async {
      final workspaceService = createWorkspaceService();
      final workspace = await workspaceService.createWorkspace(name: 'tab 7');
      final controller = AgentRuntime.instance.pageQa(
        tabId: 7,
        context: _pageContext,
        workspaceId: workspace.id,
        workspaceService: workspaceService,
      );
      addTearDown(controller.dispose);

      // 没有配置模型：initialize 返回 false，但会话级配置已生效。
      expect(await controller.initialize(), isFalse);
      expect(controller.isInitialized, isFalse);
      // ephemeral 会话没有 sessionStore。
      expect(controller.sessionStore, isNull);
      expect(controller.currentSession, isNull);
      expect(controller.currentWorkspace.value?.id, workspace.id);
      // pageQa 默认开启文件访问（writeSubdir = scripts）。
      expect(controller.fileAccessEnabled.value, isTrue);
    });

    test('没有工作区时默认关闭文件访问', () {
      final controller = AgentRuntime.instance.pageQa(
        tabId: 8,
        context: _pageContext,
        workspaceService: createWorkspaceService(),
      );
      addTearDown(controller.dispose);

      expect(controller.owner.key, 'browser.page_qa:tab:8');
      // 尚未 initialize，文件开关保持默认关闭，避免落到全局默认工作区。
      expect(controller.fileAccessEnabled.value, isFalse);
      expect(_adapter(controller).service.ephemeral, isTrue);
    });
  });

  group('AgentRuntime.create', () {
    test('透传 ephemeral/enableFileAccess/writeSubdir/pageContext', () async {
      final workspaceService = createWorkspaceService();
      final controller = AgentRuntime.instance.create(
        profile: AgentProfiles.browserPageQa,
        owner: const AgentOwner('browser.page_qa', 'tab:9'),
        pageContext: _pageContext,
        workspaceId: 'ws-custom',
        enableFileAccess: true,
        writeSubdir: 'scripts',
        ephemeral: true,
        workspaceService: workspaceService,
      );
      addTearDown(controller.dispose);

      final service = _adapter(controller).service;
      expect(controller.owner.key, 'browser.page_qa:tab:9');
      expect(controller.profile.id, 'browser.page_qa');
      expect(service.pageContext, same(_pageContext));
      expect(service.ephemeral, isTrue);
      expect(service.workspaceService, same(workspaceService));

      // enableFileAccess 只在 initialize 时落到 ValueNotifier 上（无模型也会走到）。
      expect(await controller.initialize(), isFalse);
      expect(service.fileAccessEnabled.value, isTrue);

      // writeSubdir 通过文件工具的写入作用域检查间接验证。
      final rejected = await service.runTool('fileWrite', {
        'approvalId': 'fake-approval',
        'path': 'outside/file.txt',
        'content': 'hi',
      });
      expect(rejected, contains('scripts'));

      final allowed = await service.runTool('fileWrite', {
        'approvalId': '',
        'path': 'scripts/file.txt',
        'content': 'hi',
      });
      // 作用域通过后才会因为缺少 approvalId 被拒绝。
      expect(allowed, contains('approvalId'));
    });

    test('未指定 owner 时归属 AI 助手主会话', () {
      final controller = AgentRuntime.instance.create(
        profile: AgentProfiles.assistant,
        ephemeral: true,
      );
      addTearDown(controller.dispose);

      expect(controller.owner, AgentOwner.assistant);
      expect(controller.id, 'assistant:main');
    });
  });

  group('AgentServiceSessionController', () {
    AgentServiceSessionController createController({bool ephemeral = true}) {
      final service = AgentService(
        ephemeral: ephemeral,
        workspaceService: createWorkspaceService(),
      );
      addTearDown(service.dispose);
      return AgentServiceSessionController(service, AgentOwner.assistant);
    }

    test('id/owner/profile/状态字段直接委托 service', () {
      final controller = createController();

      expect(controller.id, 'assistant:main');
      expect(controller.owner, AgentOwner.assistant);
      expect(controller.profile.id, 'assistant');
      expect(controller.isInitialized, isFalse);
      expect(controller.isBusy, isFalse);
      expect(controller.busy.value, isFalse);
      expect(controller.sessionStore, isNull);
      expect(controller.currentSessionId, isNull);
      expect(controller.messages.value, isEmpty);
      expect(controller.sessionTokens.value, isA<AgentSessionTokenStats>());
    });

    test('setFileAccessEnabled 与 restoreConversation/clearConversation 委托', () async {
      final controller = createController();
      final service = controller.service;

      controller.setFileAccessEnabled(true);
      expect(controller.fileAccessEnabled.value, isTrue);
      expect(service.fileAccessEnabled.value, isTrue);
      // 只改会话状态，不应改写全局设置（旁路会话不能污染设置页）。
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('agent_file_access_enabled'), isNull);

      controller.setFileAccessEnabled(false);
      expect(controller.fileAccessEnabled.value, isFalse);

      controller.restoreConversation([
        AgentMessage(isUser: true, text: '你好'),
        AgentMessage(isUser: false, text: '有什么可以帮你'),
      ]);
      expect(controller.messages.value, hasLength(2));
      expect(controller.messages.value.first.text, '你好');

      controller.clearConversation();
      expect(controller.messages.value, isEmpty);
    });

    test('newSession 在无模型/无 sessionStore 时返回空会话而不抛错', () async {
      final controller = createController();

      final session = await controller.newSession();
      expect(session.id, isEmpty);
      expect(controller.currentSession, isNull);
      expect(controller.currentSessionId, isNull);

      // switchSession 同样不应在有/无 store 时抛错。
      await controller.switchSession(session.id);
    });

    test('send 在未配置模型时给出提示且不挂死', () async {
      final controller = createController();

      // 未配置模型时 chat() 在 initialize() 失败后直接返回，不会进入 busy 状态，
      // 也不会等待任何 UI 确认。
      await controller.send('你好');

      expect(controller.isBusy, isFalse);
      expect(controller.busy.value, isFalse);
      expect(controller.messages.value, isNotEmpty);
      expect(
        controller.messages.value.last.text,
        contains('请先在设置中配置 LLM 模型'),
      );
    });

    test('send(addUserMessage: false) 不追加用户气泡', () async {
      final controller = createController();

      // 页面问答恢复被打断的用户消息：文本仍交给 chat()，但不重复加气泡。
      await controller.send('上次被打断的消息', addUserMessage: false);

      expect(controller.messages.value.where((m) => m.isUser), isEmpty);
      expect(controller.isBusy, isFalse);
    });

    test('stop 在空闲时是安全的空操作', () {
      final controller = createController();
      expect(() => controller.stop(), returnsNormally);
      expect(controller.isBusy, isFalse);
    });
  });
}
