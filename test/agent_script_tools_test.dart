import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:gstore/core/agent/tools/agent_script_tools.dart';
import 'package:gstore/core/webview/browser_script_repository.dart';

const String _validScript = '''
// ==UserScript==
// @name GStore 测试脚本
// @namespace gstore.test
// @version 1.2.3
// @match https://example.com/*
// @grant none
// ==/UserScript==
console.log('hello from userscript');
''';

const String _scriptWithoutMatch = '''
// ==UserScript==
// @name 没有匹配规则的脚本
// @namespace gstore.test
// @version 1.0.0
// ==/UserScript==
console.log('no match');
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late BrowserScriptRepository repository;
  late ValueNotifier<bool> fileAccessEnabled;
  late AgentScriptTools tools;
  late List<String> confirmQuestions;
  late String confirmAnswer;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('gstore_script_tools_');
    repository = BrowserScriptRepository(
      supportDirectory: () async => Directory('${tmp.path}/support'),
    );
    fileAccessEnabled = ValueNotifier<bool>(true);
    confirmQuestions = <String>[];
    confirmAnswer = '安装';
    tools = AgentScriptTools(
      repository: repository,
      fileAccessEnabled: fileAccessEnabled,
      workspaceService: () => AgentWorkspaceService(
        workspaceRoot: Directory('${tmp.path}/workspace'),
        supportRoot: Directory('${tmp.path}/support'),
      ),
      requestConfirmation: (question, {options, bool multiSelect = false}) async {
        confirmQuestions.add(question);
        return confirmAnswer;
      },
    );
  });

  tearDown(() async {
    fileAccessEnabled.dispose();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('handles 只认领脚本工具', () {
    expect(tools.handles('scriptList'), isTrue);
    expect(tools.handles('scriptInstall'), isTrue);
    expect(tools.handles('fileRead'), isFalse);
    expect(tools.handles('unknown'), isFalse);
    expect(AgentScriptTools.toolNames.length, 5);
  });

  test('校验通过 → 安装 → 列表包含 → 读取 → 卸载', () async {
    final validated = await tools.execute('scriptValidate', {
      'code': _validScript,
    });
    expect(validated, contains('校验通过'));
    expect(validated, contains('GStore 测试脚本'));
    expect(validated, contains('https://example.com/*'));
    expect(confirmQuestions, isEmpty, reason: '校验不需要用户确认');

    final installed = await tools.execute('scriptInstall', {
      'code': _validScript,
    });
    expect(installed, contains('已安装'));
    expect(installed, contains('GStore 测试脚本'));
    expect(confirmQuestions.single, contains('AI 请求安装用户脚本'));

    final id = repository.scripts.single.id;

    final list = await tools.execute('scriptList', {});
    expect(list, contains('用户脚本 1 个'));
    expect(list, contains('GStore 测试脚本'));
    expect(list, contains('id=$id'));

    final read = await tools.execute('scriptRead', {'id': id});
    expect(read, contains('hello from userscript'));
    expect(read, contains('脚本 $id'));

    confirmAnswer = '卸载';
    final removed = await tools.execute('scriptUninstall', {'id': id});
    expect(removed, contains('已卸载'));
    expect(repository.scripts, isEmpty);

    expect(await tools.execute('scriptList', {}), contains('还没有安装用户脚本'));
  });

  test('缺少 @match 的脚本校验失败', () async {
    final result = await tools.execute('scriptValidate', {
      'code': _scriptWithoutMatch,
    });
    expect(result, contains('校验失败'));
    expect(result, contains('缺少 @match'));

    final install = await tools.execute('scriptInstall', {
      'code': _scriptWithoutMatch,
    });
    expect(install, contains('安装失败'));
    expect(repository.scripts, isEmpty);
  });

  test('用户取消安装/卸载时不落库', () async {
    confirmAnswer = '取消';
    final install = await tools.execute('scriptInstall', {
      'code': _validScript,
    });
    expect(install, contains('用户已取消安装'));
    expect(repository.scripts, isEmpty);

    confirmAnswer = '安装';
    await tools.execute('scriptInstall', {'code': _validScript});
    final id = repository.scripts.single.id;

    confirmAnswer = '取消';
    final uninstall = await tools.execute('scriptUninstall', {'id': id});
    expect(uninstall, contains('用户已取消卸载'));
    expect(repository.scripts.single.id, id);
  });

  test('scriptInstall 更新同名脚本而非重复安装', () async {
    await tools.execute('scriptInstall', {'code': _validScript});
    final updated = await tools.execute('scriptInstall', {
      'code': _validScript.replaceFirst('1.2.3', '1.2.4'),
    });
    expect(updated, contains('已更新'));
    expect(repository.scripts.length, 1);
    expect(repository.scripts.single.version, '1.2.4');
  });

  test('文件访问关闭时按 path 读取工作区脚本被拒', () async {
    fileAccessEnabled.value = false;
    final result = await tools.execute('scriptValidate', {
      'path': 'scripts/a.user.js',
    });
    expect(result, contains('校验失败'));
    expect(result, contains('文件访问未启用'));
  });
}
