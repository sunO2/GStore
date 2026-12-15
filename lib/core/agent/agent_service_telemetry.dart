// AgentService 日志/轨迹/上下文诊断辅助（AIAgentResponse 日志、trace 落库、截断与原始响应探测）。
// 本文件是 agent_service.dart 的 part，仅承载 AgentService 私有实现拆分，
// 共享库内状态以保持公开 API/行为/测试接缝不变。
part of 'agent_service.dart';

/// AgentService 日志/轨迹/上下文诊断辅助（AIAgentResponse 日志、trace 落库、截断与原始响应探测）。
extension _AgentServiceTelemetryPart on AgentService {
  void _logAi(String event, {Map<String, dynamic>? data}) {
    final safe = data == null
        ? null
        : SecretRedactor.redactJson(data, redactStrings: true);
    appLog.info(
      '[${AgentService.aiResponseLogTag}] $event',
      data: safe is Map ? Map<String, dynamic>.from(safe) : null,
    );
  }
  /// 落库一回合的 trace（P3-1）。
  ///
  /// 只做诊断，失败只打日志；不阻塞回合收尾。
  void _persistTurnTrace(AgentTurnTrace trace) {
    final store = _traceStore;
    if (store == null) return;
    final record = AgentTurnRecord.fromTrace(
      trace,
      sessionId: _sessionStore?.current?.id,
    );
    unawaited(store.record(record).catchError((Object error) {
      appLog.error('AgentService: 保存回合记录失败 - $error');
    }));
  }
  /// 日志用截断（保留头部并标注截断量，避免超长内容刷屏）
  String _briefLog(Object? value, {int max = 600}) {
    final s = value?.toString() ?? '';
    if (s.length <= max) return s;
    return '${s.substring(0, max)}…<截断${s.length - max}字>';
  }

  /// 单个 Part 的日志摘要
  String _partLog(Part p) {
    if (p.isReasoning) return '[思考]${p.reasoning ?? ''}';
    if (p.isText) return p.text ?? '';
    if (p.isToolRequest) {
      final r = p.toolRequest;
      return '[调用工具]${r?.name ?? ''}(${r?.input ?? ''})';
    }
    if (p.isToolResponse) return '[工具结果]${p.toolResponse?.name ?? ''}';
    return '[其他]';
  }

  /// 请求消息摘要（role + 内容）
  List<String> _dumpMessagesLog(List<Message> msgs) => [
        for (final m in msgs)
          '${m.role?.value ?? '?'}: '
              '${_briefLog(m.content.map(_partLog).join(''), max: 800)}',
      ];

  /// 探测最终响应里是否携带**原生**思考内容
  ///
  /// 这是判断"思考内容丢失在哪一层"的关键证据：
  /// - customModel=true 且 reasoningChunks>0 → 自建模型的流式生效；
  /// - reasoningContentLen>0 但 reasoningLen==0 → 端点确实返回了思维链，
  ///   但既没进流式分片、也没被补取（问题在解析）；
  /// - 两者都为 0 → 该模型/端点本次就没有返回思维链。
  Map<String, dynamic> _probeRawReasoning(dynamic response) {
    final out = <String, dynamic>{};
    try {
      final raw = response?.raw;
      out['hasRaw'] = raw is Map;
      if (raw is Map) {
        final choices = raw['choices'];
        if (choices is List && choices.isNotEmpty && choices.first is Map) {
          final message = (choices.first as Map)['message'];
          out['hasMessage'] = message is Map;
          if (message is Map) {
            out['messageKeys'] = message.keys.map((e) => e.toString()).toList();
            out['reasoningContentLen'] =
                (message['reasoning_content']?.toString() ?? '').length;
            out['reasoningLen'] =
                (message['reasoning']?.toString() ?? '').length;
          }
        }
      }
    } catch (e) {
      out['probeError'] = e.toString();
    }
    return out;
  }
  void _accumulateUsage(AgentTurnTrace trace, GenerateResult<dynamic> result) {
    final usage = result.usage;
    if (usage == null) return;
    int? sum(int? a, int? b) =>
        (a == null && b == null) ? null : (a ?? 0) + (b ?? 0);
    trace.inputTokens = sum(trace.inputTokens, usage.inputTokens);
    trace.outputTokens = sum(trace.outputTokens, usage.outputTokens);
    trace.totalTokens = sum(trace.totalTokens, usage.totalTokens);
    _recordSessionUsage(usage);
  }
}
