import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';

void main() {
  final agent = AgentService();

  group('流式中断判定', () {
    test('连接被关闭 / 重置 / 超时都算可重试', () {
      for (final message in [
        'Error in streaming: ClientException: Connection closed while receiving data, uri=https://api.example.com/v1/chat/completions',
        'SocketException: Connection reset by peer',
        'Connection terminated during response',
        'Broken pipe',
        'Read timed out',
        'HTTP 503 Service Unavailable',
        'error 502 from gateway',
      ]) {
        expect(
          agent.debugIsTransientStreamFailure(message),
          isTrue,
          reason: message,
        );
      }
    });

    test('业务错误不重试', () {
      for (final message in [
        '内容被安全策略拦截',
        'Invalid API key',
        'context length exceeded',
      ]) {
        expect(
          agent.debugIsTransientStreamFailure(message),
          isFalse,
          reason: message,
        );
      }
      expect(agent.debugIsTransientStreamFailure(null), isFalse);
      expect(agent.debugIsTransientStreamFailure(''), isFalse);
    });
  });

  group('用户可见错误文案', () {
    test('断流给明确提示', () {
      final text = agent.debugFriendlyError(
        StateError(
          '模型生成失败（failed）：Error in streaming: '
          'ClientException: Connection closed while receiving data',
        ),
      );
      expect(text, contains('网络连接被网关中断'));
      expect(text, contains('自动重试'));
    });

    test('不再只显示 Bad state', () {
      final text = agent.debugFriendlyError(
        StateError('模型生成失败（failed）：内容被安全策略拦截'),
      );
      expect(text, isNot(startsWith('Bad state')));
      expect(text, contains('模型生成失败'));
    });

    test('429 与超长上下文有专门文案', () {
      expect(
        agent.debugFriendlyError(Exception('HTTP 429 rate limit')),
        contains('请求太频繁'),
      );
      expect(
        agent.debugFriendlyError(Exception('context length exceeded')),
        contains('对话太长'),
      );
    });
  });
}
