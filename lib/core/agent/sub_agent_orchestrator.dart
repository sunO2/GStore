/// 子 Agent 编排器（P6 并行 MVP）
///
/// 主助手把一批子任务交给 [SubAgentOrchestrator]，这里负责：
/// - 按 [SubAgentOrchestrator.maxConcurrency] 限流并行执行，结果顺序与输入一致；
/// - 单任务超时/异常/取消都折成 [SubAgentTaskResult]，绝不向上抛异常；
/// - 每个子任务可选落一条子会话（`assistant.subagent/task:<id>`），
///   消息落库前统一过 [SecretRedactor]；
/// - 把结果压成给模型看的紧凑文本 [SubAgentBatchResult.toText]。
///
/// 子 Agent 的确认请求通过 [SubAgentOrchestrator.requestConfirmation]
/// 冒泡给父会话；`script_author` 安装脚本时由父会话 UI 统一确认。
///
/// 主 Agent 只需要构造 [SubAgentTask] 列表并调用 [SubAgentOrchestrator.run]，
/// 不需要关心模型/工具/会话细节。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_prompt.dart';
import 'package:gstore/core/agent/agent_runtime.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_session_controller.dart';
import 'package:gstore/core/agent/agent_session_store.dart';
import 'package:gstore/core/agent/platform_arch.dart';
import 'package:gstore/core/security/secret_redactor.dart';

/// 一个子任务。
class SubAgentTask {
  const SubAgentTask({
    required this.agent,
    required this.task,
    this.name,
  });

  /// 子 Agent 类型：`researcher` | `app_analyst` | `script_author`。
  final String agent;

  /// 分配给子 Agent 的任务描述。
  final String task;

  /// 展示名（用于标题/结果文本）；null 时用任务前 30 字。
  final String? name;
}

/// 子 Agent 一次执行的结果（runner 返回值）。
class SubAgentRunResult {
  const SubAgentRunResult({
    required this.output,
    this.error,
    this.messages = const [],
  });

  /// 最终文本输出（给主 Agent 的结论）。
  final String output;

  /// 错误描述；非 null 表示本次执行失败。
  final String? error;

  /// 本次执行的完整消息流（用于会话落库）。
  final List<AgentMessage> messages;
}

/// 单个子任务的最终结果。
class SubAgentTaskResult {
  const SubAgentTaskResult({
    required this.task,
    required this.ok,
    required this.output,
    this.error,
    this.sessionId,
    required this.durationMs,
  });

  final SubAgentTask task;

  /// 是否成功。
  final bool ok;

  /// 输出文本（失败时为空串）。
  final String output;

  /// 失败原因（超时 / 已取消 / 未初始化 / 未知子 Agent 等）。
  final String? error;

  /// 落库后的子会话 ID（未启用 sessionStore 时为 null）。
  final String? sessionId;

  /// 执行耗时（毫秒）。
  final int durationMs;
}

/// 一批子任务的汇总结果。
class SubAgentBatchResult {
  const SubAgentBatchResult({
    required this.results,
    this.cancelled = false,
  });

  final List<SubAgentTaskResult> results;

  /// 是否因为取消信号而中止（含部分任务被标记已取消）。
  final bool cancelled;

  /// 单条输出截断长度。
  static const int maxOutputChars = 1200;

  /// 整体文本上限。
  static const int maxTotalChars = 6000;

  int get successCount => results.where((r) => r.ok).length;

  int get failureCount => results.length - successCount;

  /// 给模型看的紧凑文本。
  ///
  /// [includeSessions] 为 true 时追加机器可读的子会话索引块，供聊天卡片
  /// 逐任务跳转到对应子会话（`#0: ses_xxx`）；默认保持纯结果文本。
  String toText({bool includeSessions = false}) {
    final header = results.isEmpty
        ? '[子 Agent] 0 个任务'
        : '[子 Agent] ${results.length} 个任务，成功 $successCount，失败 $failureCount';
    if (results.isEmpty) return header;

    final sessionLines = <String>[];
    if (includeSessions) {
      final sessions = <String>[
        for (var i = 0; i < results.length; i++)
          if ((results[i].sessionId ?? '').trim().isNotEmpty)
            '#$i: ${results[i].sessionId!.trim()}',
      ];
      if (sessions.isNotEmpty) {
        sessionLines
          ..add('')
          ..add('[子 Agent 会话]')
          ..addAll(sessions);
      }
    }
    // 给会话索引块预留空间，避免结果正文过长时把索引截掉。
    final reserve =
        sessionLines.isEmpty ? 0 : sessionLines.join('\n').length + 1;
    final budget = maxTotalChars - reserve;

    final lines = <String>[header];
    var used = header.length;
    var omitted = 0;
    for (var i = 0; i < results.length; i++) {
      final result = results[i];
      final body = _bodyOf(result);
      final clipped = body.length > maxOutputChars
          ? '${body.substring(0, maxOutputChars)}…'
          : body;
      final line = '- ${_labelOf(result.task)}: $clipped';
      // +1 为换行符
      if (used + 1 + line.length > budget) {
        omitted = results.length - i;
        break;
      }
      lines.add(line);
      used += 1 + line.length;
    }
    if (omitted > 0) {
      lines.add('- …（其余 $omitted 个任务省略）');
    }
    final bodyText = lines.join('\n');
    final text = bodyText.length <= budget
        ? bodyText
        : '${bodyText.substring(0, budget - 1)}…';
    if (sessionLines.isEmpty) return text;
    return '$text\n${sessionLines.join('\n')}';
  }

  static String _bodyOf(SubAgentTaskResult result) {
    if (!result.ok) {
      final error = result.error?.trim();
      return '失败：${error == null || error.isEmpty ? '未知错误' : error}';
    }
    final output = result.output.trim();
    return output.isEmpty ? '未返回内容' : output;
  }

  static String _labelOf(SubAgentTask task) {
    final name = task.name?.trim();
    return name == null || name.isEmpty ? task.agent : '${task.agent} / $name';
  }
}

/// 子 Agent 执行器：默认走 [AgentRuntime]，测试可注入 fake。
typedef SubAgentRunner = Future<SubAgentRunResult> Function(
  SubAgentTask task, {
  required bool Function() cancelled,
});

/// 子 Agent 并行编排器。
class SubAgentOrchestrator {
  SubAgentOrchestrator({
    AgentRuntime? runtime,
    AgentSessionStore? sessionStore,
    SubAgentRunner? runner,
    AgentConfirmationHandler? requestConfirmation,
    int maxConcurrency = 2,
    Duration defaultTimeout = const Duration(seconds: 120),
  })  : _runtime = runtime ?? AgentRuntime.instance,
        _sessionStore = sessionStore,
        _runner = runner,
        _requestConfirmation = requestConfirmation,
        _maxConcurrency = maxConcurrency < 1 ? 1 : maxConcurrency,
        _defaultTimeout = defaultTimeout;

  final AgentRuntime _runtime;
  final AgentSessionStore? _sessionStore;
  final SubAgentRunner? _runner;
  final AgentConfirmationHandler? _requestConfirmation;
  final int _maxConcurrency;
  final Duration _defaultTimeout;

  /// 子 Agent 名称 → Profile。
  static const Map<String, AgentProfile> _profiles = {
    'researcher': AgentProfiles.subAgentResearcher,
    'app_analyst': AgentProfiles.subAgentAppAnalyst,
    'script_author': AgentProfiles.subAgentScriptAuthor,
  };

  /// 子 Agent 会话归属模块。
  static const String ownerModule = 'assistant.subagent';

  static int _idSeq = 0;

  /// 并行执行一批子任务。
  ///
  /// 结果顺序与 [tasks] 一致；空列表直接返回空结果。任何单个任务失败
  /// （未知 agent / 超时 / 异常 / 取消）都不会影响其他任务，也不会抛出。
  Future<SubAgentBatchResult> run(
    List<SubAgentTask> tasks, {
    String? parentSessionId,
    String? rootId,
    Duration? timeout,
    bool Function()? cancelled,
    void Function(int index, String sessionId)? onSessionPrepared,
  }) async {
    if (tasks.isEmpty) {
      return const SubAgentBatchResult(results: []);
    }

    final effectiveTimeout = timeout ?? _defaultTimeout;
    final isCancelled = cancelled ?? _neverCancelled;
    final results = List<SubAgentTaskResult?>.filled(tasks.length, null);
    var nextIndex = 0;
    var wasCancelled = false;

    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= tasks.length) return;
        final task = tasks[index];
        if (_safeCancelled(isCancelled)) {
          wasCancelled = true;
          results[index] = _failed(task, '已取消', 0);
          continue;
        }
        try {
          results[index] = await _runTask(
            index,
            task,
            timeout: effectiveTimeout,
            cancelled: isCancelled,
            parentSessionId: parentSessionId,
            rootId: rootId,
            onSessionPrepared: onSessionPrepared,
          );
        } catch (error) {
          // 兜底：编排器自身绝不把异常抛给主 Agent。
          results[index] = _failed(task, '执行失败：$error', 0);
        }
      }
    }

    final workerCount = math.min(_maxConcurrency, tasks.length);
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);

    final resolved = [
      for (var i = 0; i < tasks.length; i++)
        results[i] ?? _failed(tasks[i], '执行失败', 0),
    ];
    return SubAgentBatchResult(
      results: resolved,
      // runner 自己按取消信号收尾时（error = 已取消）也算本批被取消。
      cancelled: wasCancelled || resolved.any((r) => r.error == '已取消'),
    );
  }

  Future<SubAgentTaskResult> _runTask(
    int index,
    SubAgentTask task, {
    required Duration timeout,
    required bool Function() cancelled,
    String? parentSessionId,
    String? rootId,
    void Function(int index, String sessionId)? onSessionPrepared,
  }) async {
    final startedAt = DateTime.now();
    final profile = _profiles[task.agent];
    if (profile == null) {
      return _failed(
        task,
        '未知子 Agent：${task.agent}（可用：researcher、app_analyst、script_author）',
        0,
      );
    }

    // 先创建子会话再执行：卡片在任务运行中就能拿到会话 ID 并进入查看。
    final store = _sessionStore;
    AgentSession? prepared;
    if (store != null) {
      try {
        prepared = await _createSession(
          store,
          task: task,
          profile: profile,
          parentSessionId: parentSessionId,
          rootId: rootId,
        );
        onSessionPrepared?.call(index, prepared.id);
      } catch (error) {
        // 会话落库失败不影响子任务执行。
        debugPrint('SubAgentOrchestrator: 子会话预创建失败 - $error');
        prepared = null;
      }
    }

    // 运行中节流落库，用户进入会话页可以看到当前进度。
    var saving = false;
    var lastWriteAt = DateTime.fromMillisecondsSinceEpoch(0);
    void onMessages(List<AgentMessage> messages) {
      final session = prepared;
      final target = store;
      if (session == null || target == null) return;
      if (saving) return;
      final now = DateTime.now();
      if (now.difference(lastWriteAt) < const Duration(milliseconds: 700)) {
        return;
      }
      lastWriteAt = now;
      saving = true;
      unawaited(() async {
        try {
          await _writeLiveSession(target, session, messages);
        } catch (error) {
          debugPrint('SubAgentOrchestrator: 子会话增量落库失败 - $error');
        } finally {
          saving = false;
        }
      }());
    }

    SubAgentRunResult run;
    try {
      run = await _execute(
        task,
        timeout: timeout,
        cancelled: cancelled,
        onMessages: onMessages,
      );
    } on TimeoutException {
      run = const SubAgentRunResult(output: '', error: '超时');
    } catch (error) {
      run = SubAgentRunResult(output: '', error: '执行失败：$error');
    }

    String? sessionId;
    if (store != null) {
      try {
        sessionId = await _persistSession(
          store,
          task: task,
          profile: profile,
          run: run,
          prepared: prepared,
          parentSessionId: parentSessionId,
          rootId: rootId,
        );
      } catch (error) {
        sessionId = prepared?.id;
        // 会话落库失败不影响子任务结果。
        debugPrint('SubAgentOrchestrator: 子会话落库失败 - $error');
      }
    }

    final ok = run.error == null;
    return SubAgentTaskResult(
      task: task,
      ok: ok,
      output: ok ? run.output : '',
      error: run.error,
      sessionId: sessionId,
      durationMs: DateTime.now().difference(startedAt).inMilliseconds,
    );
  }

  /// 执行单个任务：注入的 runner 优先，否则走默认 [AgentRuntime] 实现。
  Future<SubAgentRunResult> _execute(
    SubAgentTask task, {
    required Duration timeout,
    required bool Function() cancelled,
    void Function(List<AgentMessage>)? onMessages,
  }) {
    final runner = _runner;
    if (runner != null) {
      return runner(task, cancelled: cancelled).timeout(timeout);
    }
    return _defaultRunner(
      task,
      cancelled: cancelled,
      onMessages: onMessages,
    ).timeout(timeout);
  }

  /// 默认 runner：创建临时子 Agent 会话，跑完即销毁。
  Future<SubAgentRunResult> _defaultRunner(
    SubAgentTask task, {
    required bool Function() cancelled,
    void Function(List<AgentMessage>)? onMessages,
  }) async {
    final profile = _profiles[task.agent];
    if (profile == null) {
      return SubAgentRunResult(
        output: '',
        error: '未知子 Agent：${task.agent}',
      );
    }
    final displayName = _displayNameOf(task, profile);
    final skillIds = profile.skillIds;
    final skillHint = skillIds == null || skillIds.isEmpty
        ? ''
        : '\n\n本任务可用技能：${skillIds.join('、')}。'
            '动手前先调用 use_skill 读取对应技能规范。';
    final systemPrompt = '你是主助手的子 Agent「$displayName」，'
        '只完成分配任务，输出结论/要点，不要向用户提问。$skillHint\n\n'
        '${AgentPrompt.build(PlatformArch.platformDescription, toolNames: profile.toolNames)}';

    final AgentSessionController controller = _runtime.create(
      profile: profile,
      owner: AgentOwner(ownerModule, 'task:${_uniqueTaskId()}'),
      ephemeral: true,
      toolAllowlist: profile.toolNames,
      systemPromptOverride: systemPrompt,
      confirmationHandler: _requestConfirmation,
    );
    void Function()? listener;
    try {
      final initialized = await controller.initialize();
      if (!initialized) {
        final detail = controller.lastInitializeError?.trim();
        return SubAgentRunResult(
          output: '',
          error: detail == null || detail.isEmpty
              ? '子 Agent 未初始化（可能未配置模型）'
              : '子 Agent 初始化失败：${_briefError(detail)}',
        );
      }
      if (_safeCancelled(cancelled)) {
        return const SubAgentRunResult(output: '', error: '已取消');
      }
      final sink = onMessages;
      if (sink != null) {
        listener = () => sink(List<AgentMessage>.of(controller.messages.value));
        controller.messages.addListener(listener);
      }
      await controller.send(task.task);
      final messages = List<AgentMessage>.of(controller.messages.value);
      final output = _lastAssistantText(messages);
      return SubAgentRunResult(
        output: output.isEmpty ? '未返回内容' : output,
        messages: messages,
      );
    } finally {
      final stop = listener;
      if (stop != null) controller.messages.removeListener(stop);
      controller.dispose();
    }
  }

  /// 先建一条子会话并写入用户任务，供运行中查看。
  Future<AgentSession> _createSession(
    AgentSessionStore store, {
    required SubAgentTask task,
    required AgentProfile profile,
    String? parentSessionId,
    String? rootId,
  }) async {
    final session = await store.createFor(
      AgentOwner(ownerModule, 'task:${_uniqueTaskId()}'),
      profileId: profile.id,
      parentId: parentSessionId,
      rootId: rootId,
      title: _titleOf(task),
      context: {'agent': task.agent, 'task': task.task},
    );
    session.messages = [
      SessionMessage(
        isUser: true,
        text: SecretRedactor.redactText(task.task),
        time: DateTime.now().millisecondsSinceEpoch,
        seq: 0,
      ),
    ];
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    await store.updateCurrent(session);
    return session;
  }

  /// 运行中增量写入子会话（节流由调用方控制）。
  Future<void> _writeLiveSession(
    AgentSessionStore store,
    AgentSession session,
    List<AgentMessage> messages,
  ) async {
    session.messages = _toSessionMessages(messages);
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    await store.updateCurrent(session);
  }

  /// 落一条子会话：`assistant.subagent/task:<id>`。
  Future<String> _persistSession(
    AgentSessionStore store, {
    required SubAgentTask task,
    required AgentProfile profile,
    required SubAgentRunResult run,
    AgentSession? prepared,
    String? parentSessionId,
    String? rootId,
  }) async {
    final session = prepared ??
        await _createSession(
          store,
          task: task,
          profile: profile,
          parentSessionId: parentSessionId,
          rootId: rootId,
        );
    // 失败/取消且没有新消息时，保留预创建时的用户任务，避免会话变空。
    if (run.messages.isNotEmpty || session.messages.isEmpty) {
      session.messages = _toSessionMessages(run.messages);
    }
    session.updatedAt = DateTime.now().millisecondsSinceEpoch;
    await store.updateCurrent(session);
    return session.id;
  }

  /// [AgentMessage] → [SessionMessage]，落库前统一脱敏。
  static List<SessionMessage> _toSessionMessages(List<AgentMessage> messages) {
    final out = <SessionMessage>[];
    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      out.add(SessionMessage(
        isUser: message.isUser,
        text: SecretRedactor.redactText(message.text),
        isToolResult: message.isToolResult,
        toolType: message.toolType?.name,
        toolStatus: message.toolStatus?.name,
        toolDetail: message.toolDetail == null
            ? null
            : SecretRedactor.redactText(message.toolDetail!),
        toolName: message.toolName,
        toolArgs: message.toolArgs == null
            ? null
            : jsonEncode(
                SecretRedactor.redactJson(
                  message.toolArgs,
                  redactStrings: true,
                ),
              ),
        toolResult: message.toolResult == null
            ? null
            : SecretRedactor.redactText(message.toolResult!),
        reasoning: message.reasoning.isEmpty
            ? null
            : SecretRedactor.redactText(message.reasoning),
        time: message.time.millisecondsSinceEpoch,
        seq: i,
        turnId: message.turnId,
      ));
    }
    return out;
  }

  /// 最后一条「非用户、非工具、非空」消息文本。
  static String _lastAssistantText(List<AgentMessage> messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final message = messages[i];
      if (message.isUser || message.isToolResult) continue;
      final text = message.text.trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  static String _briefError(String error) {
    final text = error.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length <= 240 ? text : '${text.substring(0, 240)}…';
  }

  static String _displayNameOf(SubAgentTask task, AgentProfile profile) {
    final name = task.name?.trim();
    return name == null || name.isEmpty ? profile.name : name;
  }

  static String _titleOf(SubAgentTask task) {
    final name = task.name?.trim();
    if (name != null && name.isNotEmpty) return name;
    final text = task.task.trim().replaceAll(RegExp(r'\s+'), ' ');
    return text.length <= 30 ? text : text.substring(0, 30);
  }

  static String _uniqueTaskId() {
    final seq = _idSeq++;
    return '${DateTime.now().microsecondsSinceEpoch}-$seq';
  }

  static bool _neverCancelled() => false;

  static bool _safeCancelled(bool Function() cancelled) {
    try {
      return cancelled();
    } catch (_) {
      return false;
    }
  }

  static SubAgentTaskResult _failed(
    SubAgentTask task,
    String error,
    int durationMs,
  ) {
    return SubAgentTaskResult(
      task: task,
      ok: false,
      output: '',
      error: error,
      durationMs: durationMs,
    );
  }
}
