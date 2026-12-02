// PoC：验证 genkit_middleware 1.0.3 的 agents() 子 Agent 委派能力。
//
// 覆盖：
//   1. AgentsPlugin() + agents(agents: [...]) 注入 delegate_to_<agent> 与
//      <sub-agents> 系统提示块；
//   2. 同步委派：主模型发 delegate_to_researcher，tool response 带子 Agent 回复；
//   3. 异步并行：同一轮两个 background: true 委派真正并行（Completer 屏障 +
//      maxActive 高水位），wait_for_background_tasks(waitFor: 'all') 收集结果；
//   4. maxDelegations 上限；
//   5. 缺少 AgentsPlugin() 时直接 not found（生产接入必须注册插件）。
//
// 全部使用 in-process fake model，无网络。所有 flutter/dart 命令须用
// flutter-3.50.1 工具链。
//
// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:genkit/experimental.dart';
import 'package:genkit/genkit.dart';
import 'package:genkit_middleware/agents.dart';

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

/// 把 tool response 的 output 统一成 map：in-process 下带 output schema 的
/// tool 会直接返回类型化对象（[AgentDelegationResult] / [BackgroundTasksResult]）。
Map<String, dynamic> _asMap(Object? output) {
  if (output is AgentDelegationResult) return output.toJson();
  if (output is BackgroundTasksResult) return output.toJson();
  if (output is Map<String, dynamic>) return output;
  if (output is Map) return output.cast<String, dynamic>();
  if (output is String) {
    final decoded = jsonDecode(output);
    return decoded is Map<String, dynamic>
        ? decoded
        : decoded.cast<String, dynamic>();
  }
  throw StateError('Unexpected tool output type: ${output.runtimeType}');
}

ModelResponse _text(String text) => ModelResponse(
      finishReason: FinishReason.stop,
      message: Message(role: Role.model, content: [TextPart(text: text)]),
    );

ModelResponse _toolCall(String tool, Map<String, dynamic> input) =>
    ModelResponse(
      finishReason: FinishReason.stop,
      message: Message(
        role: Role.model,
        content: [
          ToolRequestPart(
            toolRequest: ToolRequest(name: tool, input: input),
          ),
        ],
      ),
    );

/// 同一轮里发多个工具调用（顺序即 tool 执行顺序，但 background 委派会立即返回）。
ModelResponse _toolCalls(List<(String, Map<String, dynamic>)> calls) =>
    ModelResponse(
      finishReason: FinishReason.stop,
      message: Message(
        role: Role.model,
        content: [
          for (final (name, input) in calls)
            ToolRequestPart(toolRequest: ToolRequest(name: name, input: input)),
        ],
      ),
    );

/// 按消息顺序返回某个工具名的所有 tool response（可重复）。
List<Map<String, dynamic>> _toolOutputs(List<Message> messages, String name) {
  final out = <Map<String, dynamic>>[];
  for (final m in messages.where((m) => m.role == Role.tool)) {
    for (final p in m.content) {
      final tr = p.toolResponse;
      if (tr != null && tr.name == name) out.add(_asMap(tr.output));
    }
  }
  return out;
}

Map<String, dynamic>? _toolOutput(List<Message> messages, String name) {
  final all = _toolOutputs(messages, name);
  return all.isEmpty ? null : all.first;
}

/// 收集 JSON Schema 里的属性名（schemantic 会包一层 `$ref` + `$defs`）。
Set<String> _schemaProperties(Map<String, dynamic>? schema) {
  final props = <String>{};
  if (schema == null) return props;
  void visit(Map<String, dynamic> node) {
    final p = node['properties'];
    if (p is Map) props.addAll(p.keys.cast<String>());
    final defs = node[r'$defs'];
    if (defs is Map) {
      for (final def in defs.values) {
        if (def is Map<String, dynamic>) visit(def);
        if (def is Map) visit(def.cast<String, dynamic>());
      }
    }
  }

  visit(schema);
  return props;
}

/// 系统消息里的全部文本（middleware 会把 <sub-agents> 追加到 system 消息）。
String _systemText(List<Message> messages) => messages
    .where((m) => m.role == Role.system)
    .expand((m) => m.content)
    .map((p) => p.text ?? '')
    .join('\n');

/// 定义一个 server-managed（带 store ⇒ 可 detach/可后台）的 echo 子 Agent。
void _defineEchoAgent(
  Genkit ai, {
  required String name,
  required String reply,
  String? description,
  void Function(ModelRequest request)? onRequest,
}) {
  ai.defineModel(
    name: '$name-model',
    fn: (req, ctx) async {
      onRequest?.call(req);
      return _text(reply);
    },
  );
  ai.defineAgent(
    name: name,
    description: description,
    model: modelRef('$name-model'),
    system: 'You are $name.',
    store: InMemorySessionStore(),
  );
}

/// 并行探针：两个后台子 Agent 必须同时在跑才能通过它的屏障。
///
/// 串行执行时先启动的那个永远等不到兄弟启动（5s 后抛错，测试失败而不是挂死），
/// 因此它比时间戳断言更确定，不受机器负载影响。
class _ConcurrencyProbe {
  /// 期望同时在跑的子 Agent 数（本 PoC 固定两个）。
  static const int expected = 2;

  final Stopwatch _clock = Stopwatch()..start();
  final Completer<void> _barrier = Completer<void>();
  final List<String> events = [];

  int _active = 0;
  int _started = 0;
  int maxActive = 0;

  int get startedCount => _started;

  Future<void> enter(String name) async {
    _active++;
    if (_active > maxActive) maxActive = _active;
    _started++;
    events.add('start:$name@${_clock.elapsedMilliseconds}ms');
    if (_started >= expected && !_barrier.isCompleted) _barrier.complete();
    await _barrier.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => throw StateError(
        '$name 等了 5s 也没等到其他子 Agent 启动：委派不是并行执行的',
      ),
    );
  }

  void leave(String name) {
    _active--;
    events.add('end:$name@${_clock.elapsedMilliseconds}ms');
  }
}

/// 一个"慢"子 Agent：进入探针屏障 → 保持 [hold] → 离开 → 回复。
void _defineSlowAgent(
  Genkit ai, {
  required String name,
  required String reply,
  required _ConcurrencyProbe probe,
  Duration hold = const Duration(milliseconds: 150),
}) {
  ai.defineModel(
    name: '$name-model',
    fn: (req, ctx) async {
      await probe.enter(name);
      await Future<void>.delayed(hold);
      probe.leave(name);
      return _text(reply);
    },
  );
  ai.defineAgent(
    name: name,
    description: '$name 子 Agent',
    model: modelRef('$name-model'),
    system: 'You are $name.',
    store: InMemorySessionStore(),
  );
}

void main() {
  late Genkit ai;

  setUp(() {
    // isDevEnv: false ⇒ 不启 reflection server；promptDir: null ⇒ 不扫 ./prompts。
    ai = Genkit(isDevEnv: false, plugins: [AgentsPlugin()], promptDir: null);
  });

  tearDown(() async {
    await ai.shutdown();
  });

  test('1) agents() 注入 delegate_to_<agent> 工具与 <sub-agents> 系统提示', () async {
    _defineEchoAgent(
      ai,
      name: 'researcher',
      description: '只读的页面资料研究员',
      reply: 'research done',
    );

    var toolNames = <String>{};
    Map<String, dynamic>? delegateToolSchema;
    var systemFirst = false;
    var system = '';

    ai.defineModel(
      name: 'main-inject',
      fn: (req, ctx) async {
        toolNames = {...?req.tools?.map((t) => t.name)};
        delegateToolSchema = req.tools
            ?.where((t) => t.name == 'delegate_to_researcher')
            .map((t) => t.inputSchema)
            .firstOrNull;
        systemFirst =
            req.messages.isNotEmpty && req.messages.first.role == Role.system;
        system = _systemText(req.messages);
        return _text('done');
      },
    );

    final result = await ai.generate(
      model: modelRef('main-inject'),
      prompt: '随便问点东西',
      use: [
        agents(agents: ['researcher']),
      ],
    );

    // 每个子 Agent 一个委派工具；continue_task 总是注册；后台工具只在 async 时才有。
    expect(toolNames, contains('delegate_to_researcher'));
    expect(toolNames, contains('continue_task'));
    expect(toolNames, isNot(contains('check_background_tasks')));
    expect(toolNames, isNot(contains('wait_for_background_tasks')));
    expect(toolNames, isNot(contains('abort_background_tasks')));

    // 同步委派的入参 schema 只有 task/name，没有 background 字段。
    expect(delegateToolSchema, isNotNull);
    expect(
      _schemaProperties(delegateToolSchema),
      containsAll(<String>['task', 'name']),
    );
    expect(
        _schemaProperties(delegateToolSchema), isNot(contains('background')));

    // <sub-agents> 块 + 工具名 + 自动发现的 description。
    expect(system, contains('<sub-agents>'));
    expect(system, contains('</sub-agents>'));
    expect(system, contains('delegate_to_researcher'));
    expect(system, contains('只读的页面资料研究员'));

    // 调用方没有 system 消息时，middleware 会把它插到第 0 条。
    expect(systemFirst, isTrue);
    expect(result.text, 'done');
  });

  test('2) 同步委派：tool response 带子 Agent 回复与 taskId', () async {
    final subRequests = <ModelRequest>[];
    _defineEchoAgent(
      ai,
      name: 'researcher',
      description: '只读的页面资料研究员',
      reply: 'quantum computing uses qubits',
      onRequest: subRequests.add,
    );

    var turn = 0;
    Map<String, dynamic>? delegation;

    ai.defineModel(
      name: 'main-sync',
      fn: (req, ctx) async {
        turn++;
        if (turn == 1) {
          return _toolCall('delegate_to_researcher', {
            'task': '用一句话解释量子计算',
            'name': 'explain-quantum',
          });
        }
        delegation = _toolOutput(req.messages, 'delegate_to_researcher');
        return _text('基于调研的回答：${delegation?['response']}');
      },
    );

    final result = await ai.generate(
      model: modelRef('main-sync'),
      prompt: '给我讲讲量子计算',
      maxTurns: 10,
      use: [
        agents(agents: ['researcher']),
      ],
    );

    expect(delegation, isNotNull);
    expect(delegation!['response'], contains('quantum computing uses qubits'));
    // server-managed 子 Agent 的同步委派也会留下可续的 handle。
    expect(delegation!['taskId'], startsWith('researcher:'));
    expect(delegation!['status'], 'completed');
    expect(delegation!['name'], 'explain-quantum');

    // 子 Agent 真的收到了委派任务文本（以及自己的 system）。
    final subText = subRequests
        .expand((r) => r.messages)
        .expand((m) => m.content)
        .map((p) => p.text ?? '')
        .join('\n');
    expect(subText, contains('用一句话解释量子计算'));
    expect(subText, contains('You are researcher.'));

    expect(result.text, contains('quantum computing uses qubits'));
  });

  test('3) 异步并行：同轮两个 background 委派真正并行，waitFor all 收集结果', () async {
    final probe = _ConcurrencyProbe();
    _defineSlowAgent(
      ai,
      name: 'a',
      reply: 'A 的调研结果',
      probe: probe,
    );
    _defineSlowAgent(
      ai,
      name: 'b',
      reply: 'B 的调研结果',
      probe: probe,
    );

    var turn = 0;
    var toolNames = <String>{};
    var delegateSchemas = <String, Set<String>>{};
    Map<String, dynamic>? launchA;
    Map<String, dynamic>? launchB;
    Map<String, dynamic>? waited;
    var startedWhenWaiting = -1;

    ai.defineModel(
      name: 'orchestrator-async',
      fn: (req, ctx) async {
        turn++;
        if (turn == 1) {
          toolNames = {...?req.tools?.map((t) => t.name)};
          for (final t in req.tools ?? const <ToolDefinition>[]) {
            if (t.name.startsWith('delegate_to_')) {
              delegateSchemas[t.name] = _schemaProperties(t.inputSchema);
            }
          }
          // 同一轮发两个后台委派：tool 循环顺序执行，但 detach 立即返回。
          return _toolCalls([
            (
              'delegate_to_a',
              {'task': '调研来源 A', 'background': true, 'name': 'sweep-a'},
            ),
            (
              'delegate_to_b',
              {'task': '调研来源 B', 'background': true, 'name': 'sweep-b'},
            ),
          ]);
        }
        if (turn == 2) {
          launchA = _toolOutput(req.messages, 'delegate_to_a');
          launchB = _toolOutput(req.messages, 'delegate_to_b');
          startedWhenWaiting = probe.startedCount;
          return _toolCall('wait_for_background_tasks', {
            'taskIds': [launchA!['taskId'], launchB!['taskId']],
            'waitFor': 'all',
          });
        }
        waited = _toolOutput(req.messages, 'wait_for_background_tasks');
        return _text('汇总完成');
      },
    );

    final result = await ai.generate(
      model: modelRef('orchestrator-async'),
      prompt: '并行调研 A 和 B',
      maxTurns: 10,
      use: [
        agents(agents: ['a', 'b'], async: true),
      ],
    );

    // async: true ⇒ 委派工具接受 background；后台收集工具齐备。
    expect(
        toolNames,
        containsAll([
          'delegate_to_a',
          'delegate_to_b',
          'check_background_tasks',
          'wait_for_background_tasks',
          'abort_background_tasks',
          'continue_task',
        ]));
    expect(
        delegateSchemas.keys, containsAll(['delegate_to_a', 'delegate_to_b']));
    expect(delegateSchemas['delegate_to_a'], contains('background'));

    // 两个 launch 都立即返回 pending + 自包含 taskId（"<agent>:<snapshot>"）。
    expect(launchA, isNotNull);
    expect(launchB, isNotNull);
    expect(launchA!['status'], 'pending');
    expect(launchB!['status'], 'pending');
    expect(launchA!['taskId'], startsWith('a:'));
    expect(launchB!['taskId'], startsWith('b:'));
    expect(launchA!['name'], 'sweep-a');
    expect(launchB!['name'], 'sweep-b');
    expect(launchA!['response'], contains('Background task'));

    // 关键并行断言：两个子 Agent 同时在跑（屏障只有在两者都进入后才放行）。
    expect(
      probe.maxActive,
      2,
      reason: '两个后台子 Agent 必须并发执行，实际最高并发 ${probe.maxActive}',
    );
    expect(probe.events.take(2).every((e) => e.startsWith('start:')), isTrue,
        reason: '两个 start 事件必须都早于任何 end 事件：${probe.events}');
    expect(startedWhenWaiting, greaterThanOrEqualTo(0));

    // wait_for_background_tasks(waitFor: all) 收集到两份结果。
    expect(waited, isNotNull);
    expect(waited!['timedOut'], isNot(true));
    final tasks = (waited!['tasks'] as List).cast<Map<String, dynamic>>();
    expect(tasks, hasLength(2));
    expect(tasks.map((t) => t['taskId']).toList(), [
      launchA!['taskId'],
      launchB!['taskId'],
    ]);
    expect(tasks.map((t) => t['status']).toList(), ['completed', 'completed']);
    final responses =
        tasks.map((t) => t['response'] as String? ?? '').join('\n');
    expect(responses, contains('A 的调研结果'));
    expect(responses, contains('B 的调研结果'));
    expect(tasks.map((t) => t['name']).toList(), ['sweep-a', 'sweep-b']);
    expect(tasks.any((t) => t['error'] != null), isFalse);

    expect(result.text, '汇总完成');
  });

  test('4) maxDelegations：超出上限的委派被拒绝且不执行子 Agent', () async {
    var subRuns = 0;
    _defineEchoAgent(
      ai,
      name: 'worker',
      reply: 'sub result',
      onRequest: (_) => subRuns++,
    );

    var turn = 0;
    ai.defineModel(
      name: 'main-limit',
      fn: (req, ctx) async {
        turn++;
        if (turn <= 3) {
          return _toolCall('delegate_to_worker', {'task': 'task $turn'});
        }
        return _text('final');
      },
    );

    final result = await ai.generate(
      model: modelRef('main-limit'),
      prompt: '连续委派三次',
      maxTurns: 10,
      use: [
        agents(agents: ['worker'], maxDelegations: 2),
      ],
    );

    final outputs = _toolOutputs(result.messages, 'delegate_to_worker');
    expect(outputs, hasLength(3));
    expect(outputs[0]['response'], contains('sub result'));
    expect(outputs[1]['response'], contains('sub result'));
    // 第三次被拒：固定文案 + 无 taskId。
    expect(outputs[2]['response'], contains('Delegation limit reached (2)'));
    expect(outputs[2]['taskId'], isNull);
    expect(subRuns, 2, reason: '被拒的委派不应该真的跑子 Agent');
    expect(result.text, 'final');
  });

  test('5) 未注册 AgentsPlugin() 时 agents() 直接 not found', () async {
    final bare = Genkit(isDevEnv: false, promptDir: null);
    addTearDown(bare.shutdown);
    bare.defineModel(
      name: 'bare-model',
      fn: (req, ctx) async => _text('noop'),
    );

    await expectLater(
      bare.generate(
        model: modelRef('bare-model'),
        prompt: 'hi',
        use: [
          agents(agents: ['researcher']),
        ],
      ),
      throwsA(
        isA<GenkitException>()
            .having((e) => e.status, 'status', StatusCode.notFound)
            .having((e) => e.message, 'message', contains('agents')),
      ),
    );
  });
}
