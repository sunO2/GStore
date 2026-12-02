import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/agent/agent_tool_selector.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/tools/agent_file_tools.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late AgentWorkspaceService workspace;
  late AgentService agent;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);

    tmp = await Directory.systemTemp.createTemp('gstore_file_tools_');
    workspace = AgentWorkspaceService(
      workspaceRoot: Directory('${tmp.path}/workspace'),
      supportRoot: Directory('${tmp.path}/support'),
    );
    agent = AgentService(workspaceService: workspace);
    await agent.initialize();
  });

  tearDown(() async {
    agent.dispose();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('默认关闭：文件工具不下发，执行被拒绝', () async {
    expect(agent.fileAccessEnabled.value, isFalse);
    final names = agent.debugSelectableToolNames;
    expect(names, isNot(contains('fileList')));
    expect(names, isNot(contains('fileRead')));
    expect(names, isNot(contains('fileApprove')));
    expect(names, isNot(contains('fileWrite')));

    final result = await agent.runTool('fileList', {});
    expect(result, contains('文件访问未启用'));
  });

  test('开启后：工具下发、读取/列出可用、未审批写入被拒绝', () async {
    await agent.setFileAccessEnabled(true);
    final names = agent.debugSelectableToolNames;
    expect(names, containsAll([
      'fileList',
      'fileRead',
      'fileApprove',
      'fileWrite',
      'fileEdit',
      'fileMkdir',
      'fileDelete',
      'fileMove',
    ]));

    final approval = await workspace.createApproval(
      action: 'write',
      path: 'notes/todo.txt',
      content: 'hello',
    );
    await workspace.write(
      approvalId: approval.id,
      path: 'notes/todo.txt',
      content: 'hello',
    );

    expect(
      await agent.runTool('fileList', {'dir': 'notes'}),
      contains('notes/todo.txt'),
    );
    expect(
      await agent.runTool('fileRead', {'path': 'notes/todo.txt'}),
      contains('hello'),
    );

    final denied = await agent.runTool('fileWrite', {
      'approvalId': 'fake',
      'path': 'a.txt',
      'content': 'x',
    });
    expect(denied, contains('写入文件失败'));
  });

  test('fileEdit 走审批并可精确替换', () async {
    await agent.setFileAccessEnabled(true);
    final writeApproval = await workspace.createApproval(
      action: 'write',
      path: 'edit.txt',
      content: 'hello world',
    );
    await workspace.write(
      approvalId: writeApproval.id,
      path: 'edit.txt',
      content: 'hello world',
    );

    final editApproval = await workspace.createApproval(
      action: 'edit',
      path: 'edit.txt',
      oldText: 'world',
      newText: 'there',
    );
    expect(
      await agent.runTool('fileEdit', {
        'approvalId': editApproval.id,
        'path': 'edit.txt',
        'oldText': 'world',
        'newText': 'there',
      }),
      contains('已修改'),
    );
    expect((await workspace.read('edit.txt')).text, 'hello there');

    expect(
      await agent.runTool('fileEdit', {
        'approvalId': 'fake',
        'path': 'edit.txt',
        'oldText': 'there',
        'newText': 'x',
      }),
      contains('修改文件失败'),
    );
  });

  test('目录/删除/移动工具走审批与路径沙箱', () async {
    await agent.setFileAccessEnabled(true);
    expect(await agent.runTool('fileMkdir', {'path': 'docs'}), contains('已创建目录'));

    await workspace.createApproval(
      action: 'write',
      path: 'docs/a.txt',
      content: 'a',
    ).then((approval) => workspace.write(
          approvalId: approval.id,
          path: 'docs/a.txt',
          content: 'a',
        ));

    final moveApproval = await workspace.createApproval(
      action: 'move',
      path: 'docs/a.txt',
      target: 'docs/b.txt',
    );
    expect(
      await agent.runTool('fileMove', {
        'approvalId': moveApproval.id,
        'path': 'docs/a.txt',
        'target': 'docs/b.txt',
      }),
      contains('已移动'),
    );

    final deleteApproval = await workspace.createApproval(
      action: 'delete',
      path: 'docs/b.txt',
    );
    expect(
      await agent.runTool('fileDelete', {
        'approvalId': deleteApproval.id,
        'path': 'docs/b.txt',
      }),
      contains('已删除'),
    );

    expect(
      await agent.runTool('fileDelete', {
        'approvalId': 'fake',
        'path': 'docs',
      }),
      contains('删除失败'),
    );
  });

  test('文件任务会强制保留文件工具', () {
    final selection = AgentToolSelector.select(
      userText: '帮我读取 notes/todo.txt 文件',
      all: AgentToolCatalog.enabled,
    );
    expect(selection.names, containsAll([
      'fileList',
      'fileRead',
      'fileApprove',
      'fileWrite',
      'fileEdit',
      'fileMkdir',
      'fileDelete',
      'fileMove',
    ]));
  });

  test('文件访问开关持久化', () async {
    await agent.setFileAccessEnabled(true);
    expect(await AgentFileSettings.loadEnabled(), isTrue);
    await agent.setFileAccessEnabled(false);
    expect(await AgentFileSettings.loadEnabled(), isFalse);
  });

  group('AgentFileTools（独立执行体）', () {
    late Directory dir;
    late AgentWorkspaceService workspace;
    late ValueNotifier<bool> enabled;
    late ValueNotifier<AgentWorkspaceInfo?> current;
    late List<String> questions;
    late String answer;
    late String? subdir;
    late AgentFileTools tools;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('gstore_file_tools_unit_');
      workspace = AgentWorkspaceService(workspaceRoot: dir, supportRoot: dir);
      enabled = ValueNotifier<bool>(true);
      current = ValueNotifier<AgentWorkspaceInfo?>(null);
      questions = <String>[];
      answer = '允许';
      subdir = null;
      tools = AgentFileTools(
        workspaceService: () => workspace,
        fileAccessEnabled: enabled,
        currentWorkspace: current,
        requestConfirmation: (question, {options, bool multiSelect = false}) async {
          questions.add(question);
          return answer;
        },
        writeSubdir: () => subdir,
      );
    });

    tearDown(() async {
      enabled.dispose();
      current.dispose();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    test('handles 只认领文件工具', () {
      expect(AgentFileTools.toolNames.length, 8);
      for (final name in AgentFileTools.toolNames) {
        expect(tools.handles(name), isTrue, reason: name);
      }
      expect(tools.handles('scriptList'), isFalse);
      expect(tools.handles('runJsChannel'), isFalse);
    });

    test('fileApprove → fileWrite → fileRead 全链路', () async {
      final approved = await tools.execute('fileApprove', {
        'action': 'write',
        'path': 'scripts/a.user.js',
        'content': 'console.log(1);',
      });
      expect(approved, contains('已通过用户审批'));
      expect(questions.single, contains('AI 请求写入文件'));
      expect(questions.single, contains('scripts/a.user.js'));

      final approvalId =
          RegExp(r'approvalId=(\S+)').firstMatch(approved)?.group(1);
      expect(approvalId, isNotNull);

      final written = await tools.execute('fileWrite', {
        'approvalId': approvalId,
        'path': 'scripts/a.user.js',
        'content': 'console.log(1);',
      });
      expect(written, contains('已写入 scripts/a.user.js'));

      final read = await tools.execute('fileRead', {'path': 'scripts/a.user.js'});
      expect(read, contains('console.log(1);'));

      final list = await tools.execute('fileList', {'dir': 'scripts'});
      expect(list, contains('[F] scripts/a.user.js'));
    });

    test('fileApprove 取消时不创建审批', () async {
      answer = '取消';
      final result = await tools.execute('fileApprove', {
        'action': 'write',
        'path': 'notes.txt',
        'content': 'x',
      });
      expect(result, contains('用户已取消文件操作'));
      expect(await tools.execute('fileRead', {'path': 'notes.txt'}),
          contains('读取文件失败'));
    });

    test('页面问答写入 scope：只允许 scripts/', () async {
      subdir = 'scripts';

      final denied = await tools.execute('fileApprove', {
        'action': 'write',
        'path': 'outside/x.txt',
        'content': 'x',
      });
      expect(denied, contains('页面问答只允许写入「scripts/」目录'));
      expect(questions, isEmpty, reason: '越权请求不应弹确认框');

      final allowed = await tools.execute('fileApprove', {
        'action': 'write',
        'path': 'scripts/x.txt',
        'content': 'ok',
      });
      expect(allowed, contains('已通过用户审批'));
      final approvalId =
          RegExp(r'approvalId=(\S+)').firstMatch(allowed)?.group(1);
      expect(
        await tools.execute('fileWrite', {
          'approvalId': approvalId,
          'path': 'scripts/x.txt',
          'content': 'ok',
        }),
        contains('已写入 scripts/x.txt'),
      );

      // 即使审批来自其它入口，scope 检查仍会拦住越权写入。
      final outsideApproval = await workspace.createApproval(
        action: 'write',
        path: 'outside/x.txt',
        content: 'x',
      );
      final blocked = await tools.execute('fileWrite', {
        'approvalId': outsideApproval.id,
        'path': 'outside/x.txt',
        'content': 'x',
      });
      expect(blocked, contains('页面问答只允许写入「scripts/」目录'));

      // move 的 target 同样受 scope 约束。
      final moveDenied = await tools.execute('fileApprove', {
        'action': 'move',
        'path': 'scripts/x.txt',
        'target': 'outside/x.txt',
      });
      expect(moveDenied, contains('页面问答只允许写入「scripts/」目录'));
    });

    test('writeSubdir 变化立即生效（回调而非快照）', () async {
      subdir = 'scripts';
      expect(
        await tools.execute('fileApprove', {
          'action': 'write',
          'path': 'docs/a.md',
          'content': 'x',
        }),
        contains('页面问答只允许写入'),
      );

      subdir = null;
      expect(
        await tools.execute('fileApprove', {
          'action': 'write',
          'path': 'docs/a.md',
          'content': 'x',
        }),
        contains('已通过用户审批'),
      );
    });

    test('文件访问关闭时 fileList / fileWrite 返回未启用', () async {
      enabled.value = false;
      expect(
        await tools.execute('fileList', {}),
        contains('文件访问未启用'),
      );
      expect(
        await tools.execute('fileWrite', {
          'approvalId': 'fake',
          'path': 'a.txt',
          'content': 'x',
        }),
        contains('文件访问未启用'),
      );
      expect(
        await tools.execute('fileRead', {'path': 'a.txt'}),
        contains('文件访问未启用'),
      );
    });

    test('fileMkdir / fileDelete / fileMove 走审批', () async {
      expect(await tools.execute('fileMkdir', {'path': 'docs'}),
          contains('已创建目录 docs'));

      final writeApproval = await workspace.createApproval(
        action: 'write',
        path: 'docs/a.txt',
        content: 'a',
      );
      await tools.execute('fileWrite', {
        'approvalId': writeApproval.id,
        'path': 'docs/a.txt',
        'content': 'a',
      });

      final moveApproval = await workspace.createApproval(
        action: 'move',
        path: 'docs/a.txt',
        target: 'docs/b.txt',
      );
      expect(
        await tools.execute('fileMove', {
          'approvalId': moveApproval.id,
          'path': 'docs/a.txt',
          'target': 'docs/b.txt',
        }),
        contains('已移动 docs/a.txt → docs/b.txt'),
      );

      final deleteApproval = await workspace.createApproval(
        action: 'delete',
        path: 'docs/b.txt',
      );
      expect(
        await tools.execute('fileDelete', {
          'approvalId': deleteApproval.id,
          'path': 'docs/b.txt',
        }),
        contains('已删除 docs/b.txt'),
      );
    });

    test('未知工具名返回可读文本而非抛异常', () async {
      expect(await tools.execute('fileNope', {}), contains('未知文件工具'));
    });
  });
}
