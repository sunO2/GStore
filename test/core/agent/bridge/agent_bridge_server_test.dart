import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_event.dart';
import 'package:gstore/core/agent/agent_model_store.dart';
import 'package:gstore/core/agent/agent_profile.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_backend.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_server.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_settings.dart';

/// 假后端：不触碰 Genkit/Flutter 插件，只验证 HTTP 层。
class _FakeBackend implements AgentBridgeBackend {
  final StreamController<AgentEvent> _events =
      StreamController<AgentEvent>.broadcast(sync: true);
  final AgentModel _model = AgentModel(
    id: 'fake-model',
    name: 'Fake',
    model: 'fake-model',
  );

  String? _turnId;
  String _text = '';

  Future<void> close() => _events.close();

  @override
  Stream<AgentEvent> get events => _events.stream;

  @override
  bool get isBusy => false;

  @override
  bool get isInitialized => true;

  @override
  String? get lastInitializeError => null;

  @override
  String? get sessionId => 'session-1';

  @override
  AgentModel? get model => _model;

  @override
  List<AgentMessage> get messages => [
    AgentMessage(isUser: false, text: _text, turnId: _turnId),
  ];

  @override
  List<AgentToolSpec> get tools => const <AgentToolSpec>[];

  @override
  Future<List<AgentModel>> listModels() async => [_model];

  @override
  Future<bool> ensureInitialized() async => true;

  @override
  Future<void> chat(
    String text, {
    required String turnId,
    Set<String>? toolAllowlist,
    AgentConfirmationHandler? onConfirmation,
  }) async {
    _turnId = turnId;
    _text = '收到：$text';
    _events.add(AgentTurnStart(turnId: turnId, sessionId: 'session-1'));
    _events.add(
      AgentMessageStart(turnId: turnId, messageId: 'msg-1', isUser: false),
    );
    _events.add(
      AgentTextDelta(turnId: turnId, messageId: 'msg-1', delta: '收到：'),
    );
    _events.add(
      AgentTextDelta(turnId: turnId, messageId: 'msg-1', delta: text),
    );
    _events.add(AgentTurnEnd(turnId: turnId, finishReason: 'stop'));
  }

  @override
  void stop() {}

  @override
  Future<String> runTool(
    String name,
    Map<String, dynamic> params, {
    AgentConfirmationHandler? onConfirmation,
  }) async {
    return 'tool-ok:$name';
  }
}

Future<({int status, String body})> _request(
  String method,
  String url, {
  String? token,
  Object? json,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, Uri.parse(url));
    if (token != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (json != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(json));
    }
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    return (status: response.statusCode, body: body);
  } finally {
    client.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AgentBridgeServer server;
  late _FakeBackend backend;
  late String base;

  setUp(() async {
    backend = _FakeBackend();
    server = AgentBridgeServer(
      backend: backend,
      settings: const AgentBridgeSettings(port: 0),
      token: 'test-token',
    );
    await server.start();
    base = server.status.value.address!;
  });

  tearDown(() async {
    await server.stop();
    await backend.close();
  });

  test('health 不鉴权', () async {
    final response = await _request('GET', '$base/healthz');
    expect(response.status, 200);
    expect(jsonDecode(response.body)['status'], 'ok');
  });

  test('info 需要 Bearer token', () async {
    final unauthorized = await _request('GET', '$base/v1/agent/info');
    expect(unauthorized.status, 401);

    final authorized = await _request(
      'GET',
      '$base/v1/agent/info',
      token: 'test-token',
    );
    expect(authorized.status, 200);
    final body = jsonDecode(authorized.body) as Map<String, dynamic>;
    expect(body['running'], true);
    expect(body['session_id'], 'session-1');
  });

  test('chat 返回助手文本', () async {
    final response = await _request(
      'POST',
      '$base/v1/agent/chat',
      token: 'test-token',
      json: {'message': '你好'},
    );
    expect(response.status, 200);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    expect(body['text'], '收到：你好');
    expect(body['error'], null);
  });

  test('chat/stream 输出 SSE 事件', () async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(
        Uri.parse('$base/v1/agent/chat/stream'),
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer test-token');
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({'message': '流式'}));
      final response = await request.close();
      expect(response.statusCode, 200);
      final body = await utf8.decoder.bind(response).join();
      expect(body, contains('event: turn_start'));
      expect(body, contains('event: text_delta'));
      expect(body, contains('event: turn_end'));
      expect(body, contains('收到：流式'));
    } finally {
      client.close();
    }
  });

  test('OpenAI 兼容端点', () async {
    final response = await _request(
      'POST',
      '$base/v1/chat/completions',
      token: 'test-token',
      json: {
        'model': 'fake-model',
        'messages': [
          {'role': 'user', 'content': '你好'},
        ],
      },
    );
    expect(response.status, 200);
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final choices = body['choices'] as List<dynamic>;
    final message = (choices.first as Map<String, dynamic>)['message'];
    expect((message as Map<String, dynamic>)['content'], '收到：你好');
  });
}
