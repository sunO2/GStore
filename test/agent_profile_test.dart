import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';

void main() {
  group('AgentProfiles', () {
    test('assistant keeps full tool/skill access', () {
      const profile = AgentProfiles.assistant;
      expect(profile.id, 'assistant');
      expect(profile.promptMode, AgentPromptMode.assistant);
      expect(profile.toolNames, isNull);
      expect(profile.skillIds, isNull);
      expect(profile.allowFileTools, isFalse);
      expect(profile.workspacePolicy, AgentWorkspacePolicy.session);
    });

    test('browser page QA has an independent tool/skill set', () {
      const profile = AgentProfiles.browserPageQa;
      expect(profile.id, 'browser.page_qa');
      expect(profile.promptMode, AgentPromptMode.pageQa);
      expect(profile.toolNames, isNotNull);
      expect(profile.toolNames, contains('webView'));
      expect(profile.toolNames, contains('webSearch'));
      expect(profile.toolNames, isNot(contains('downloadApp')));
      expect(profile.toolNames, isNot(contains('installApp')));
      expect(profile.skillIds, {'browser-userscript'});
      expect(profile.allowFileTools, isTrue);
      expect(profile.writeSubdir, 'scripts');
      expect(profile.workspacePolicy, AgentWorkspacePolicy.tab);
    });

    test('unknown profile falls back to assistant', () {
      expect(AgentProfiles.byId('missing').id, 'assistant');
      expect(AgentProfiles.byId('browser.page_qa').id, 'browser.page_qa');
    });

    test('page QA tool names resolve against the catalog', () {
      final names = AgentToolCatalog.enabledNamed(
        AgentProfiles.browserPageQa.toolNames,
      ).map((spec) => spec.name).toSet();
      expect(names, contains('webView'));
      expect(names, contains('fileWrite'));
      expect(names, contains('scriptInstall'));
      expect(names, isNot(contains('downloadApp')));
      expect(names, isNot(contains('installApp')));
      expect(AgentToolCatalog.byName('scriptInstall')!.alwaysSensitive, isTrue);
      expect(AgentToolCatalog.byName('scriptValidate')!.readOnly, isTrue);
    });
  });

  group('AgentProfile.buildSystemPrompt', () {
    test('assistant prompt does not leak page text', () {
      final prompt = AgentProfiles.assistant.buildSystemPrompt(
        platformDescription: 'platform',
        toolNames: const ['searchApp'],
      );
      expect(prompt, contains('GStore'));
      expect(prompt, contains('searchApp'));
      expect(prompt, isNot(contains('SECRET_PAGE_TEXT')));
    });

    test('page QA prompt carries page context and page tools', () {
      final prompt = AgentProfiles.browserPageQa.buildSystemPrompt(
        platformDescription: 'platform',
        toolNames: const ['webView', 'webSearch'],
        pageContext: const AgentPageContext(
          title: 'Example',
          url: 'https://example.com/a',
          pageText: 'SECRET_PAGE_TEXT',
        ),
      );
      expect(prompt, contains('网页阅读助手'));
      expect(prompt, contains('Example'));
      expect(prompt, contains('https://example.com/a'));
      expect(prompt, contains('SECRET_PAGE_TEXT'));
      expect(prompt, contains('webView'));
      expect(prompt, isNot(contains('installApp')));
    });
  });
}
