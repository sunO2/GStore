import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/sub_agent_orchestrator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 让已排队的 microtask/事件跑完（worker 循环推进）。
Future<void> _pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

SubAgentTask _task(String name, {String agent = 'researcher'}) =>
    SubAgentTask(agent: agent, task: '任务：$name', name: name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SubAgentOrchestrator 并行/限流', () {
    test('maxConcurrency=2 时最多 2 个任务同时执行，且确实并行', () async {
      final started = <String>[];
      final completers = <String, Completer<SubAgentRunResult>>{};
      var active = 0;
      var maxActive = 0;

      final orchestrator = SubAgentOrchestrator(
        maxConcurrency: 2,
        runner: (task, {required cancelled}) async {
          started.add(task.name!);
          active++;
          if (active > maxActive) maxActive = active;
          final completer = Completer<SubAgentRunResult>();
          completers[task.name!] = completer;
          try {
            return await completer.future;
          } finally {
            active--;
          }
        },
      );

      final future = orchestrator.run([_task('a'), _task('b'), _task('c')]);
      await _pump();

      // 只有前两个被启动（并行），第三个在排队。
      expect(started, ['a', 'b']);
      expect(maxActive, 2);
      expect(active, 2);

      completers['a']!.complete(const SubAgentRunResult(output: 'A'));
      await _pump();
      expect(started, ['a', 'b', 'c']);

      completers['b']!.complete(const SubAgentRunResult(output: 'B'));
      completers['c']!.complete(const SubAgentRunResult(output: 'C'));

      final batch = await future;
      expect(maxActive, 2);
      expect(batch.results.length, 3);
      expect(batch.successCount, 3);
      expect(batch.failureCount, 0);
    });

    test('结果顺序与输入一致（即使完成顺序不同）', () async {
      final completers = <String, Completer<SubAgentRunResult>>{};
      final orchestrator = SubAgentOrchestrator(
        maxConcurrency: 3,
        runner: (task, {required cancelled}) {
          final completer = Completer<SubAgentRunResult>();
          completers[task.name!] = completer;
          return completer.future;
        },
      );

      final future = orchestrator.run([_task('a'), _task('b'), _task('c')]);
      await _pump();

      completers['c']!.complete(const SubAgentRunResult(output: 'C'));
      await _pump();
      completers['a']!.complete(const SubAgentRunResult(output: 'A'));
      await _pump();
      completers['b']!.complete(const SubAgentRunResult(output: 'B'));

      final batch = await future;
      expect(batch.results.map((r) => r.task.name).toList(), ['a', 'b', 'c']);
      expect(batch.results.map((r) => r.output).toList(), ['A', 'B', 'C']);
    });
  });

  group('SubAgentOrchestrator 失败隔离', () {
    test('单个任务抛异常/超时不影响其他任务', () async {
      final never = Completer<SubAgentRunResult>();
      final orchestrator = SubAgentOrchestrator(
        maxConcurrency: 3,
        defaultTimeout: const Duration(milliseconds: 30),
        runner: (task, {required cancelled}) async {
          switch (task.name) {
            case 'boom':
              throw StateError('boom');
            case 'slow':
              return never.future;
            default:
              return const SubAgentRunResult(output: 'ok');
          }
        },
      );

      final batch = await orchestrator.run([
        _task('boom'),
        _task('slow'),
        _task('fine'),
      ]);

      expect(batch.results.length, 3);
      final boom = batch.results[0];
      expect(boom.ok, isFalse);
      expect(boom.error, isNotNull);

      final slow = batch.results[1];
      expect(slow.ok, isFalse);
      expect(slow.error, '超时');

      final fine = batch.results[2];
      expect(fine.ok, isTrue);
      expect(fine.output, 'ok');
      expect(batch.successCount, 1);
      expect(batch.failureCount, 2);
    });

    test('未知 agent 返回错误，不调用 runner', () async {
      var calls = 0;
      final orchestrator = SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          calls++;
          return const SubAgentRunResult(output: 'x');
        },
      );

      final batch = await orchestrator.run([
        const SubAgentTask(agent: 'unknown', task: '做点什么'),
      ]);

      expect(calls, 0);
      expect(batch.results.single.ok, isFalse);
      expect(batch.results.single.error, contains('未知子 Agent'));
    });
  });

  group('SubAgentOrchestrator 取消', () {
    test('cancelled=true 时任务标记已取消且不执行 runner', () async {
      var calls = 0;
      final orchestrator = SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          calls++;
          return const SubAgentRunResult(output: 'x');
        },
      );

      final batch = await orchestrator.run(
        [_task('a'), _task('b')],
        cancelled: () => true,
      );

      expect(calls, 0);
      expect(batch.cancelled, isTrue);
      expect(batch.results.every((r) => !r.ok), isTrue);
      expect(batch.results.map((r) => r.error).toList(), ['已取消', '已取消']);
    });

    test('取消信号透传给 runner', () async {
      final seen = <bool>[];
      final orchestrator = SubAgentOrchestrator(
        runner: (task, {required cancelled}) async {
          seen.add(cancelled());
          return const SubAgentRunResult(output: 'x');
        },
      );

      var cancelled = false;
      final batch = await orchestrator.run(
        [_task('a')],
        cancelled: () => cancelled,
      );

      expect(seen, [false]);
      expect(batch.results.single.ok, isTrue);

      cancelled = true;
      final second = await orchestrator.run(
        [_task('b')],
        cancelled: () => cancelled,
      );
      expect(second.cancelled, isTrue);
      expect(second.results.single.error, '已取消');
    });
  });

  group('SubAgentBatchResult.toText', () {
    test('包含 agent/name 与成功失败计数', () {
      final batch = SubAgentBatchResult(
        results: [
          SubAgentTaskResult(
            task: _task('sources'),
            ok: true,
            output: '结论 A',
            durationMs: 12,
          ),
          SubAgentTaskResult(
            task: _task('compare', agent: 'app_analyst'),
            ok: false,
            output: '',
            error: '超时',
            durationMs: 30,
          ),
        ],
      );

      final text = batch.toText();
      expect(text, contains('[子 Agent] 2 个任务，成功 1，失败 1'));
      expect(text, contains('researcher / sources'));
      expect(text, contains('app_analyst / compare'));
      expect(text, contains('结论 A'));
      expect(text, contains('失败：超时'));
    });

    test('单条输出截断到 1200 字符', () {
      final longOutput = 'x' * 3000;
      final batch = SubAgentBatchResult(
        results: [
          SubAgentTaskResult(
            task: _task('long'),
            ok: true,
            output: longOutput,
            durationMs: 1,
          ),
        ],
      );

      final text = batch.toText();
      expect(text, contains('x' * 1200));
      expect(text, isNot(contains('x' * 1201)));
      expect(text.length, lessThan(SubAgentBatchResult.maxTotalChars + 1));
    });

    test('总长不超过 6000 字符', () {
      final batch = SubAgentBatchResult(
        results: [
          for (var i = 0; i < 10; i++)
            SubAgentTaskResult(
              task: _task('t$i'),
              ok: true,
              output: 'y' * 1200,
              durationMs: 1,
            ),
        ],
      );

      final text = batch.toText();
      expect(text.length, lessThanOrEqualTo(SubAgentBatchResult.maxTotalChars));
      expect(text, contains('省略'));
    });

    test('空任务列表返回空结果文本', () {
      const batch = SubAgentBatchResult(results: []);
      expect(batch.toText(), '[子 Agent] 0 个任务');
      expect(batch.results, isEmpty);
    });

    test('includeSessions 追加子会话索引且默认不输出', () {
      final batch = SubAgentBatchResult(
        results: [
          SubAgentTaskResult(
            task: _task('sources'),
            ok: true,
            output: '结论 A',
            sessionId: 'ses_a',
            durationMs: 12,
          ),
          SubAgentTaskResult(
            task: _task('compare', agent: 'app_analyst'),
            ok: true,
            output: '结论 B',
            durationMs: 30,
          ),
        ],
      );

      expect(batch.toText(), isNot(contains('[子 Agent 会话]')));
      final text = batch.toText(includeSessions: true);
      expect(text, contains('[子 Agent 会话]'));
      expect(text, contains('#0: ses_a'));
      expect(text, isNot(contains('#1:')));
    });

    test('结果很长时子会话索引仍保留', () {
      final batch = SubAgentBatchResult(
        results: [
          for (var i = 0; i < 10; i++)
            SubAgentTaskResult(
              task: _task('t$i'),
              ok: true,
              output: 'y' * 1200,
              sessionId: 'ses_$i',
              durationMs: 1,
            ),
        ],
      );

      final text = batch.toText(includeSessions: true);
      expect(text, contains('[子 Agent 会话]'));
      expect(text, contains('#0: ses_0'));
      expect(text, contains('#9: ses_9'));
      expect(text.length, lessThanOrEqualTo(SubAgentBatchResult.maxTotalChars));
    });
  });

  group('SubAgentOrchestrator 会话落库', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('任务开始即创建子会话并回报 ID，不必等执行结束', () async {
      final store = AgentSessionStore(sessions: []);
      final started = Completer<void>();
      final release = Completer<void>();
      String? preparedId;
      final orchestrator = SubAgentOrchestrator(
        sessionStore: store,
        runner: (task, {required cancelled}) async {
          started.complete();
          await release.future;
          return const SubAgentRunResult(output: 'ok');
        },
      );

      final running = orchestrator.run(
        [_task('sources')],
        onSessionPrepared: (index, id) {
          expect(index, 0);
          preparedId = id;
        },
      );
      await started.future;

      expect(preparedId, isNotNull);
      final session = store.sessions.single;
      expect(session.id, preparedId);
      expect(session.messages.single.isUser, isTrue);
      expect(session.messages.single.text, contains('任务：sources'));

      release.complete();
      final batch = await running;
      expect(batch.results.single.sessionId, preparedId);
      // 预创建 + 结束落库必须复用同一条会话。
      expect(store.sessions.length, 1);
    });

    test('子会话带 parentId/rootId，消息脱敏后落库', () async {
      final store = AgentSessionStore(sessions: []);
      final orchestrator = SubAgentOrchestrator(
        sessionStore: store,
        runner: (task, {required cancelled}) async {
          return SubAgentRunResult(
            output: '结论',
            messages: [
              AgentMessage(isUser: true, text: 'Authorization: Bearer abc123'),
              AgentMessage(
                isUser: false,
                text: '结论',
                reasoning: '思考 api_key=secret-value',
              ),
              AgentMessage(
                isUser: false,
                text: '',
                isToolResult: true,
                toolType: AgentToolType.web,
                toolStatus: AgentToolStatus.done,
                toolName: 'webFetch',
                toolDetail: 'cookie: a=1; b=2',
                toolArgs: const {'cookie': 'a=1; b=2', 'url': 'https://x.dev'},
                toolResult: 'Cookie: a=1; b=2',
              ),
            ],
          );
        },
      );

      final batch = await orchestrator.run(
        [_task('sources')],
        parentSessionId: 'parent-1',
        rootId: 'root-1',
      );

      final result = batch.results.single;
      expect(result.ok, isTrue);
      expect(result.sessionId, isNotNull);

      final session = store.sessions.single;
      expect(session.id, result.sessionId);
      expect(session.ownerModule, 'assistant.subagent');
      expect(session.ownerInstance, startsWith('task:'));
      expect(session.profileId, 'assistant.subagent.researcher');
      expect(session.parentId, 'parent-1');
      expect(session.rootId, 'root-1');
      expect(session.title, 'sources');
      expect(session.context?['agent'], 'researcher');

      final messages = session.messages;
      expect(messages.length, 3);
      expect(messages.first.isUser, isTrue);
      expect(messages.first.text, isNot(contains('abc123')));
      expect(messages.first.text, contains('<redacted>'));
      expect(messages[1].reasoning, isNot(contains('secret-value')));
      expect(messages[2].isToolResult, isTrue);
      expect(messages[2].toolType, 'web');
      expect(messages[2].toolStatus, 'done');
      expect(messages[2].toolDetail, isNot(contains('a=1')));
      expect(messages[2].toolResult, isNot(contains('a=1')));
      final toolArgs = jsonDecode(messages[2].toolArgs!) as Map;
      expect(toolArgs['cookie'], '<redacted>');
      expect(toolArgs['url'], 'https://x.dev');

      final owned = store.sessionsFor(
        AgentOwner('assistant.subagent', session.ownerInstance),
        includeArchived: true,
      );
      expect(owned.length, 1);
      expect(owned.single.id, result.sessionId);
    });

    test('store 写入异常不影响子任务结果', () async {
      final orchestrator = SubAgentOrchestrator(
        sessionStore: _FailingSessionStore(),
        runner: (task, {required cancelled}) async =>
            const SubAgentRunResult(output: 'ok'),
      );

      final batch = await orchestrator.run([_task('a')]);
      expect(batch.results.single.ok, isTrue);
      expect(batch.results.single.output, 'ok');
      expect(batch.results.single.sessionId, isNull);
    });
  });
}

/// 会话写入必然失败的 store（验证落库异常被吞掉）。
class _FailingSessionStore extends AgentSessionStore {
  _FailingSessionStore() : super(sessions: const []);

  @override
  Future<AgentSession> createFor(
    AgentOwner owner, {
    String? id,
    String? title,
    String? profileId,
    String? parentId,
    String? rootId,
    String? workspaceId,
    Map<String, dynamic>? context,
  }) async {
    throw StateError('store down');
  }
}
