/// App 内 Agent Bridge：把 AI 助手以本机 HTTP 端口暴露给外部调用。
///
/// 设计约束：
/// - 默认只绑回环、默认关闭、默认只读工具集；
/// - 所有对话串行执行（`AgentService.chat` 本身单飞）；
/// - 鉴权走 Bearer token，token 落在应用私有目录。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:gstore/core/agent/agent_event.dart';
import 'package:gstore/core/agent/agent_profile.dart'
    show AgentConfirmationHandler, AgentProfiles;
import 'package:gstore/core/agent/agent_tool_spec.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_backend.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_settings.dart';
import 'package:gstore/core/logger/LogManager.dart';

/// 端口服务运行状态（UI 监听）。
class AgentBridgeStatus {
  const AgentBridgeStatus({
    this.running = false,
    this.address,
    this.port,
    this.error,
  });

  final bool running;

  /// 形如 `http://127.0.0.1:18322`（绑定 0.0.0.0 时为 `http://0.0.0.0:端口`）。
  final String? address;

  final int? port;

  /// 最近一次启动失败原因。
  final String? error;
}

/// 端口服务。
class AgentBridgeServer {
  AgentBridgeServer({
    required this.backend,
    required AgentBridgeSettings settings,
    required String token,
  }) : _settings = settings,
       _token = token;

  /// 从磁盘读取设置与 token 后创建。
  static Future<AgentBridgeServer> create(AgentBridgeBackend backend) async {
    final settings = await AgentBridgeSettings.load();
    final token = await AgentBridgeSettings.loadOrCreateToken();
    return AgentBridgeServer(
      backend: backend,
      settings: settings,
      token: token,
    );
  }

  final AgentBridgeBackend backend;

  AgentBridgeSettings _settings;
  String _token;

  AgentBridgeSettings get settings => _settings;
  String get token => _token;

  final ValueNotifier<AgentBridgeStatus> status = ValueNotifier(
    const AgentBridgeStatus(),
  );

  HttpServer? _server;
  final Random _random = Random.secure();

  /// 串行队列：AgentService 单飞，HTTP 层保证一次只跑一轮。
  Future<void> _tail = Future.value();

  static const int _maxBodyBytes = 1 << 20;
  static const Duration _busyTimeout = Duration(minutes: 5);

  Future<T> _enqueue<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> applySettings(AgentBridgeSettings next) async {
    final wasRunning = _server != null;
    final needsRestart =
        wasRunning &&
        (next.port != _settings.port || next.bindAny != _settings.bindAny);
    _settings = next;
    await next.save();
    if (!next.enabled) {
      await stop();
      return;
    }
    if (!wasRunning) {
      await start();
    } else if (needsRestart) {
      await stop();
      await start();
    } else {
      _notifyStatus();
    }
  }

  Future<void> setEnabled(bool enabled) =>
      applySettings(_settings.copyWith(enabled: enabled));

  Future<void> rotateToken() async {
    _token = await AgentBridgeSettings.rotateToken();
  }

  /// 启动监听；固定端口被占用时回退随机端口并记录在 [status]。
  Future<void> start() async {
    if (_server != null) return;
    final bindAny = _settings.bindAny;
    final address = bindAny
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4;
    HttpServer server;
    try {
      try {
        server = await HttpServer.bind(address, _settings.port, shared: false);
      } on SocketException catch (error) {
        appLog.warning('AgentBridge: 端口 ${_settings.port} 不可用，回退随机端口 - $error');
        server = await HttpServer.bind(address, 0, shared: false);
      }
    } catch (error) {
      status.value = AgentBridgeStatus(error: '$error');
      rethrow;
    }
    server.autoCompress = false;
    // 助手长思考时 SSE 可能长时间无数据，避免连接被当作空闲回收。
    server.idleTimeout = const Duration(minutes: 10);
    _server = server;
    final port = server.port;
    final displayHost = bindAny ? '0.0.0.0' : '127.0.0.1';
    status.value = AgentBridgeStatus(
      running: true,
      address: 'http://$displayHost:$port',
      port: port,
    );
    appLog.info('AgentBridge: 已启动 ${status.value.address}');
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) {
        appLog.error('AgentBridge: 监听异常 - $error');
        status.value = AgentBridgeStatus(
          running: _server != null,
          address: status.value.address,
          port: status.value.port,
          error: '$error',
        );
      },
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
      appLog.info('AgentBridge: 已停止');
    }
    status.value = const AgentBridgeStatus();
  }

  void _notifyStatus() {
    status.value = AgentBridgeStatus(
      running: _server != null,
      address: status.value.address,
      port: status.value.port,
      error: status.value.error,
    );
  }

  // ------------------------------------------------------------------ 路由

  Future<void> _handle(HttpRequest request) async {
    final stopwatch = Stopwatch()..start();
    try {
      final path = request.uri.path;

      // 健康检查不鉴权，仅返回存活状态。
      if (request.method == 'GET' && path == '/healthz') {
        await _json(request, HttpStatus.ok, {'status': 'ok'});
        return;
      }

      if (!_authorized(request)) {
        await _json(request, HttpStatus.unauthorized, {
          'error': 'unauthorized',
          'message': 'missing or invalid bearer token',
        });
        return;
      }
      if (!_hostAllowed(request)) {
        await _json(request, HttpStatus.forbidden, {
          'error': 'forbidden_host',
          'message': 'host header is not allowed',
        });
        return;
      }
      // 默认拒绝浏览器跨源请求，避免任意网页 drive-by 调本机端口。
      if (request.headers.value('origin') != null) {
        await _json(request, HttpStatus.forbidden, {
          'error': 'forbidden_origin',
          'message': 'browser origin is not allowed',
        });
        return;
      }

      if (request.method == 'GET' && path == '/v1/agent/info') {
        await _handleInfo(request);
        return;
      }
      if (request.method == 'GET' &&
          (path == '/v1/agent/models' || path == '/v1/models')) {
        await _handleModels(request);
        return;
      }
      if (request.method == 'GET' && path == '/v1/agent/tools') {
        await _handleTools(request);
        return;
      }
      if (request.method == 'POST' && path == '/v1/agent/chat') {
        await _handleChat(request, stream: false);
        return;
      }
      if (request.method == 'POST' && path == '/v1/agent/chat/stream') {
        await _handleChat(request, stream: true);
        return;
      }
      if (request.method == 'POST' && path == '/v1/agent/cancel') {
        backend.stop();
        await _json(request, HttpStatus.ok, {'ok': true});
        return;
      }
      if (request.method == 'POST' && path == '/v1/chat/completions') {
        await _handleOpenAiChat(request);
        return;
      }
      if (request.method == 'POST' && path.startsWith('/v1/agent/tools/')) {
        await _handleToolCall(request, path);
        return;
      }

      await _json(request, HttpStatus.notFound, {
        'error': 'not_found',
        'message': 'unknown route',
      });
    } on _HttpError catch (error) {
      await _json(request, error.status, {
        'error': 'bad_request',
        'message': error.message,
      });
    } catch (error) {
      appLog.error('AgentBridge: 处理请求失败 - $error');
      try {
        await _json(request, HttpStatus.internalServerError, {
          'error': 'internal_error',
          'message': '$error',
        });
      } catch (_) {
        // 响应可能已经开始（SSE），忽略。
      }
    } finally {
      appLog.info(
        'AgentBridge: ${request.method} ${request.uri.path} '
        '${request.response.statusCode} ${stopwatch.elapsedMilliseconds}ms',
      );
    }
  }

  Future<void> _handleInfo(HttpRequest request) async {
    final model = backend.model;
    await _json(request, HttpStatus.ok, {
      'running': _server != null,
      'address': status.value.address,
      'session_id': backend.sessionId,
      'busy': backend.isBusy,
      'initialized': backend.isInitialized,
      'allow_mutations': _settings.allowMutations,
      'tools': backend.tools.length,
      'model': model == null
          ? null
          : {
              'id': model.id,
              'name': model.displayName,
              'provider': model.provider.name,
              'model': model.effectiveModel,
            },
    });
  }

  Future<void> _handleModels(HttpRequest request) async {
    final models = await backend.listModels();
    final data = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final model in models) {
      final id = model.effectiveModel;
      if (id.isEmpty || !seen.add(id)) continue;
      data.add({
        'id': id,
        'object': 'model',
        'owned_by': 'gstore',
        'name': model.displayName,
        'provider': model.provider.name,
      });
    }
    final current = backend.model;
    if (current != null && seen.add(current.effectiveModel)) {
      data.add({
        'id': current.effectiveModel,
        'object': 'model',
        'owned_by': 'gstore',
        'name': current.displayName,
        'provider': current.provider.name,
      });
    }
    await _json(request, HttpStatus.ok, {'object': 'list', 'data': data});
  }

  Future<void> _handleTools(HttpRequest request) async {
    final tools = [
      for (final spec in backend.tools)
        {
          'name': spec.name,
          'group': spec.group,
          'label': spec.label,
          'brief': spec.brief,
          'readOnly': spec.readOnly,
          'alwaysSensitive': spec.alwaysSensitive,
          'inputSchema': spec.inputJsonSchema,
        },
    ];
    await _json(request, HttpStatus.ok, {
      'object': 'list',
      'allow_mutations': _settings.allowMutations,
      'data': tools,
    });
  }

  Future<void> _handleChat(HttpRequest request, {required bool stream}) async {
    final body = await _readJson(request);
    final message = (body['message'] ?? body['input'] ?? body['text'] ?? '')
        .toString()
        .trim();
    if (message.isEmpty) {
      throw const _HttpError(HttpStatus.badRequest, 'message is required');
    }
    final allowMutations =
        _settings.allowMutations && body['allow_mutations'] != false;
    final turnId = _newTurnId('api');

    if (!stream) {
      final result = await _enqueue(
        () => _runTurn(
          message: message,
          turnId: turnId,
          allowMutations: allowMutations,
        ),
      );
      final statusCode = result.error == null
          ? HttpStatus.ok
          : (result.busy ? HttpStatus.conflict : HttpStatus.badGateway);
      await _json(request, statusCode, result.toJson());
      return;
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    request.response.headers.set('X-Accel-Buffering', 'no');
    request.response.bufferOutput = false;
    final sink = _SseSink(request.response);

    // 先告知排队，避免客户端误以为服务没响应。
    sink.send('queued', {'turn_id': turnId});
    unawaited(
      _enqueue(
        () => _streamTurn(
          sink,
          message: message,
          turnId: turnId,
          allowMutations: allowMutations,
        ),
      ),
    );
  }

  Future<void> _handleOpenAiChat(HttpRequest request) async {
    final body = await _readJson(request);
    final message = _lastUserMessage(body['messages']);
    if (message.isEmpty) {
      throw const _HttpError(
        HttpStatus.badRequest,
        'messages must contain a user message',
      );
    }
    final stream = body['stream'] == true;
    final requestedModel = body['model']?.toString().trim() ?? '';
    final modelName = requestedModel.isNotEmpty
        ? requestedModel
        : (backend.model?.effectiveModel ?? 'gstore-agent');
    final allowMutations =
        _settings.allowMutations && body['allow_mutations'] != false;
    final turnId = _newTurnId('oai');
    final created = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    if (!stream) {
      final result = await _enqueue(
        () => _runTurn(
          message: message,
          turnId: turnId,
          allowMutations: allowMutations,
        ),
      );
      if (result.error != null) {
        await _json(
          request,
          result.busy ? HttpStatus.conflict : HttpStatus.badGateway,
          {
            'error': {
              'message': result.error,
              'type': result.busy ? 'busy' : 'upstream_error',
            },
          },
        );
        return;
      }
      await _json(request, HttpStatus.ok, {
        'id': turnId,
        'object': 'chat.completion',
        'created': created,
        'model': modelName,
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': result.text},
            'finish_reason': 'stop',
          },
        ],
        'usage': {
          'prompt_tokens': 0,
          'completion_tokens': 0,
          'total_tokens': 0,
        },
      });
      return;
    }

    request.response.statusCode = HttpStatus.ok;
    request.response.headers.contentType = ContentType(
      'text',
      'event-stream',
      charset: 'utf-8',
    );
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    request.response.headers.set('X-Accel-Buffering', 'no');
    request.response.bufferOutput = false;
    final sink = _SseSink(request.response);
    unawaited(
      _enqueue(
        () => _streamOpenAiTurn(
          sink,
          message: message,
          turnId: turnId,
          modelName: modelName,
          created: created,
          allowMutations: allowMutations,
        ),
      ),
    );
  }

  Future<void> _handleToolCall(HttpRequest request, String path) async {
    final name = Uri.decodeComponent(path.substring('/v1/agent/tools/'.length));
    if (name.isEmpty) {
      throw const _HttpError(HttpStatus.badRequest, 'tool name is required');
    }
    final spec = _findTool(name);
    if (spec == null) {
      throw _HttpError(HttpStatus.notFound, 'unknown tool: $name');
    }
    final body = await _readJson(request);
    final params = body['params'] is Map
        ? Map<String, dynamic>.from(body['params'] as Map)
        : <String, dynamic>{};
    final allowed =
        _settings.allowMutations ||
        spec.readOnly ||
        spec.isReadOnlyCall(params);
    if (!allowed) {
      await _json(request, HttpStatus.forbidden, {
        'error': 'tool_requires_mutations',
        'message': '在设置页开启「允许写操作」后才能调用 $name',
      });
      return;
    }
    try {
      final output = await _enqueue(
        () => backend.runTool(
          name,
          params,
          onConfirmation: _confirmationHandler(_settings.allowMutations),
        ),
      );
      await _json(request, HttpStatus.ok, {
        'ok': true,
        'tool': name,
        'result': _cap(output),
      });
    } catch (error) {
      await _json(request, HttpStatus.internalServerError, {
        'ok': false,
        'tool': name,
        'error': '$error',
      });
    }
  }

  // -------------------------------------------------------------- 回合执行

  Future<_TurnResult> _runTurn({
    required String message,
    required String turnId,
    required bool allowMutations,
  }) async {
    if (!await _waitUntilIdle()) {
      return _TurnResult(turnId: turnId, busy: true, error: '助手正忙，请稍后重试');
    }
    if (!await backend.ensureInitialized()) {
      return _TurnResult(
        turnId: turnId,
        error: backend.lastInitializeError ?? 'AI 助手尚未配置模型',
      );
    }

    final toolCalls = <Map<String, dynamic>>[];
    AgentTurnEnd? endEvent;
    var started = false;
    final subscription = backend.events
        .where((event) => event.turnId == turnId)
        .listen((event) {
          if (event is AgentTurnStart) {
            started = true;
          } else if (event is AgentToolEnd) {
            toolCalls.add({
              'name': event.name,
              'ok': event.ok,
              'duration_ms': event.durationMs,
              'result': _cap(event.output),
            });
          } else if (event is AgentTurnEnd) {
            endEvent = event;
          }
        });

    try {
      await backend.chat(
        message,
        turnId: turnId,
        toolAllowlist: allowMutations
            ? null
            : AgentProfiles.externalApi.toolNames,
        onConfirmation: _confirmationHandler(allowMutations),
      );
    } catch (error) {
      endEvent = AgentTurnEnd(turnId: turnId, error: '$error');
    } finally {
      await subscription.cancel();
    }

    if (!started) {
      return _TurnResult(turnId: turnId, busy: true, error: '助手正忙，请稍后重试');
    }

    final snapshot = _turnSnapshot(turnId);
    return _TurnResult(
      turnId: turnId,
      text: snapshot.text,
      reasoning: snapshot.reasoning,
      toolCalls: toolCalls,
      error: endEvent?.error,
      cancelled: endEvent?.cancelled ?? false,
      paused: endEvent?.paused ?? false,
      finishReason: endEvent?.finishReason,
    );
  }

  Future<void> _streamTurn(
    _SseSink sink, {
    required String message,
    required String turnId,
    required bool allowMutations,
  }) async {
    if (!await _waitUntilIdle()) {
      sink.send('error', {'turn_id': turnId, 'message': '助手正忙，请稍后重试'});
      await sink.close();
      return;
    }
    bool ready;
    try {
      ready = await backend.ensureInitialized();
    } catch (error) {
      sink.send('error', {'turn_id': turnId, 'message': '$error'});
      await sink.close();
      return;
    }
    if (!ready) {
      sink.send('error', {
        'turn_id': turnId,
        'message': backend.lastInitializeError ?? 'AI 助手尚未配置模型',
      });
      await sink.close();
      return;
    }

    AgentTurnEnd? endEvent;
    var started = false;
    final subscription = backend.events
        .where((event) => event.turnId == turnId)
        .listen(
          (event) {
            if (event is AgentTurnEnd) {
              endEvent = event;
              return;
            }
            if (event is AgentTurnStart) started = true;
            _forwardEvent(sink, event);
          },
          onError: (Object error) {
            sink.send('error', {'turn_id': turnId, 'message': '$error'});
          },
        );

    try {
      await backend.chat(
        message,
        turnId: turnId,
        toolAllowlist: allowMutations
            ? null
            : AgentProfiles.externalApi.toolNames,
        onConfirmation: _confirmationHandler(allowMutations, sink: sink),
      );
    } catch (error) {
      sink.send('error', {'turn_id': turnId, 'message': '$error'});
    } finally {
      await subscription.cancel();
    }

    if (!started) {
      sink.send('error', {'turn_id': turnId, 'message': '助手正忙，请稍后重试'});
      await sink.close();
      return;
    }

    final snapshot = _turnSnapshot(turnId);
    sink.send('turn_end', {
      'turn_id': turnId,
      'session_id': backend.sessionId,
      'text': snapshot.text,
      'reasoning': snapshot.reasoning,
      'error': endEvent?.error,
      'cancelled': endEvent?.cancelled ?? false,
      'paused': endEvent?.paused ?? false,
      'finish_reason': endEvent?.finishReason,
    });
    await sink.close();
  }

  Future<void> _streamOpenAiTurn(
    _SseSink sink, {
    required String message,
    required String turnId,
    required String modelName,
    required int created,
    required bool allowMutations,
  }) async {
    if (!await _waitUntilIdle()) {
      sink.sendData(
        jsonEncode({
          'error': {'message': '助手正忙，请稍后重试', 'type': 'busy'},
        }),
      );
      sink.sendRaw('[DONE]');
      await sink.close();
      return;
    }
    bool ready;
    try {
      ready = await backend.ensureInitialized();
    } catch (error) {
      sink.sendData(
        jsonEncode({
          'error': {'message': '$error', 'type': 'not_configured'},
        }),
      );
      sink.sendRaw('[DONE]');
      await sink.close();
      return;
    }
    if (!ready) {
      sink.sendData(
        jsonEncode({
          'error': {
            'message': backend.lastInitializeError ?? 'AI 助手尚未配置模型',
            'type': 'not_configured',
          },
        }),
      );
      sink.sendRaw('[DONE]');
      await sink.close();
      return;
    }

    String? error;
    var started = false;
    final subscription = backend.events
        .where((event) => event.turnId == turnId)
        .listen((event) {
          if (event is AgentTurnStart) {
            started = true;
          } else if (event is AgentTextDelta) {
            if (event.replace) return;
            sink.sendData(
              jsonEncode({
                'id': turnId,
                'object': 'chat.completion.chunk',
                'created': created,
                'model': modelName,
                'choices': [
                  {
                    'index': 0,
                    'delta': {'content': event.delta},
                    'finish_reason': null,
                  },
                ],
              }),
            );
          } else if (event is AgentTurnEnd) {
            error = event.error;
          }
        });

    try {
      await backend.chat(
        message,
        turnId: turnId,
        toolAllowlist: allowMutations
            ? null
            : AgentProfiles.externalApi.toolNames,
        onConfirmation: _confirmationHandler(allowMutations),
      );
    } catch (e) {
      error = '$e';
    } finally {
      await subscription.cancel();
    }

    if (!started) {
      sink.sendData(
        jsonEncode({
          'error': {'message': '助手正忙，请稍后重试', 'type': 'busy'},
        }),
      );
      sink.sendRaw('[DONE]');
      await sink.close();
      return;
    }

    if (error != null) {
      sink.sendData(
        jsonEncode({
          'error': {'message': error, 'type': 'upstream_error'},
        }),
      );
    } else {
      sink.sendData(
        jsonEncode({
          'id': turnId,
          'object': 'chat.completion.chunk',
          'created': created,
          'model': modelName,
          'choices': [
            {
              'index': 0,
              'delta': const <String, dynamic>{},
              'finish_reason': 'stop',
            },
          ],
        }),
      );
    }
    sink.sendRaw('[DONE]');
    await sink.close();
  }

  void _forwardEvent(_SseSink sink, AgentEvent event) {
    switch (event) {
      case AgentTurnStart():
        sink.send('turn_start', {
          'turn_id': event.turnId,
          'session_id': event.sessionId,
        });
      case AgentMessageStart():
        sink.send('message_start', {
          'turn_id': event.turnId,
          'message_id': event.messageId,
          'is_user': event.isUser,
        });
      case AgentTextDelta():
        sink.send('text_delta', {
          'turn_id': event.turnId,
          'message_id': event.messageId,
          'delta': event.delta,
          'replace': event.replace,
        });
      case AgentReasoningDelta():
        sink.send('reasoning_delta', {
          'turn_id': event.turnId,
          'message_id': event.messageId,
          'delta': event.delta,
          'replace': event.replace,
        });
      case AgentToolStart():
        sink.send('tool_call', {
          'turn_id': event.turnId,
          'name': event.name,
          'args': event.args,
        });
      case AgentToolEnd():
        sink.send('tool_result', {
          'turn_id': event.turnId,
          'name': event.name,
          'ok': event.ok,
          'duration_ms': event.durationMs,
          'result': _cap(event.output),
        });
      case AgentConfirmationRequested():
        sink.send('confirmation_required', {
          'turn_id': event.turnId,
          'question': event.question,
          'options': event.options,
          'multi_select': event.multiSelect,
        });
      case AgentTurnEnd():
        // 由 _streamTurn 在收尾时统一发送（附带最终快照）。
        break;
    }
  }

  AgentConfirmationHandler _confirmationHandler(bool allow, {_SseSink? sink}) {
    return (question, {options, multiSelect = false}) async {
      final choice = allow
          ? (multiSelect && options != null && options.isNotEmpty
                ? options.join('、')
                : (options != null && options.isNotEmpty
                      ? options.first
                      : '允许'))
          : '拒绝';
      sink?.send('confirmation_decision', {
        'question': question,
        'decision': choice,
      });
      return choice;
    };
  }

  Future<bool> _waitUntilIdle() async {
    final deadline = DateTime.now().add(_busyTimeout);
    while (backend.isBusy) {
      if (DateTime.now().isAfter(deadline)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return true;
  }

  ({String text, String reasoning}) _turnSnapshot(String turnId) {
    final texts = <String>[];
    final reasoning = <String>[];
    for (final message in backend.messages) {
      if (message.turnId != turnId || message.isUser || message.isToolResult) {
        continue;
      }
      if (message.text.trim().isNotEmpty) texts.add(message.text.trim());
      if (message.reasoning.trim().isNotEmpty) {
        reasoning.add(message.reasoning.trim());
      }
    }
    return (text: texts.join('\n\n'), reasoning: reasoning.join('\n\n'));
  }

  // ---------------------------------------------------------------- 工具方法

  bool _authorized(HttpRequest request) {
    final auth = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final direct = request.headers.value('x-gstore-token') ?? '';
    return _secureEquals(auth, 'Bearer $_token') ||
        _secureEquals(direct, _token);
  }

  bool _hostAllowed(HttpRequest request) {
    if (_settings.bindAny) return true;
    final host = request.headers.value(HttpHeaders.hostHeader) ?? '';
    if (host.isEmpty) return false;
    final end = host.indexOf(']');
    final name = host.startsWith('[') && end > 0
        ? host.substring(1, end)
        : host.split(':').first;
    final lower = name.toLowerCase();
    return lower == '127.0.0.1' || lower == 'localhost' || lower == '::1';
  }

  bool _secureEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final length = request.contentLength;
    if (length > _maxBodyBytes) {
      throw const _HttpError(
        HttpStatus.requestEntityTooLarge,
        'request body too large',
      );
    }
    final raw = await utf8.decoder.bind(request).join();
    if (raw.length > _maxBodyBytes) {
      throw const _HttpError(
        HttpStatus.requestEntityTooLarge,
        'request body too large',
      );
    }
    if (raw.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry(key.toString(), value));
    }
    throw const _HttpError(HttpStatus.badRequest, 'body must be a JSON object');
  }

  String _lastUserMessage(Object? raw) {
    if (raw is! List) return '';
    for (final item in raw.reversed) {
      if (item is! Map) continue;
      if (item['role']?.toString() != 'user') continue;
      final content = item['content'];
      if (content is String) return content.trim();
      if (content is List) {
        final buffer = StringBuffer();
        for (final part in content) {
          if (part is Map && part['type']?.toString() == 'text') {
            buffer.write(part['text']?.toString() ?? '');
          } else if (part is String) {
            buffer.write(part);
          }
        }
        return buffer.toString().trim();
      }
    }
    return '';
  }

  String _newTurnId(String prefix) {
    final random = _random.nextInt(1 << 32).toRadixString(16);
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$random';
  }

  AgentToolSpec? _findTool(String name) {
    for (final tool in backend.tools) {
      if (tool.name == name) return tool;
    }
    return null;
  }

  String _cap(String text, {int max = 4000}) {
    if (text.length <= max) return text;
    return '${text.substring(0, max)}…（已截断）';
  }

  Future<void> _json(
    HttpRequest request,
    int status,
    Map<String, dynamic> body,
  ) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }
}

/// 一轮非流式执行结果。
class _TurnResult {
  const _TurnResult({
    required this.turnId,
    this.text = '',
    this.reasoning = '',
    this.toolCalls = const <Map<String, dynamic>>[],
    this.error,
    this.cancelled = false,
    this.paused = false,
    this.finishReason,
    this.busy = false,
  });

  final String turnId;
  final String text;
  final String reasoning;
  final List<Map<String, dynamic>> toolCalls;
  final String? error;
  final bool cancelled;
  final bool paused;
  final String? finishReason;
  final bool busy;

  Map<String, dynamic> toJson() => {
    'id': turnId,
    'object': 'agent.response',
    'text': text,
    'reasoning': reasoning,
    'tool_calls': toolCalls,
    'error': error,
    'cancelled': cancelled,
    'paused': paused,
    'finish_reason': finishReason ?? (error == null ? 'stop' : 'error'),
  };
}

/// SSE 写入器：串行化写入，避免并发事件交错。
class _SseSink {
  _SseSink(this._response);

  final HttpResponse _response;
  Future<void> _tail = Future.value();
  bool _accepting = true;
  bool _closed = false;

  void send(String event, Map<String, dynamic> data) {
    if (!_accepting) return;
    final payload = jsonEncode(data);
    _tail = _tail
        .then((_) async {
          _response.write('event: $event\n');
          _response.write('data: $payload\n\n');
          await _response.flush();
        })
        .catchError((Object _) {
          _accepting = false;
        });
  }

  void sendData(String data) {
    if (!_accepting) return;
    _tail = _tail
        .then((_) async {
          _response.write('data: $data\n\n');
          await _response.flush();
        })
        .catchError((Object _) {
          _accepting = false;
        });
  }

  void sendRaw(String data) {
    if (!_accepting) return;
    _tail = _tail
        .then((_) async {
          _response.write('data: $data\n\n');
          await _response.flush();
        })
        .catchError((Object _) {
          _accepting = false;
        });
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _accepting = false;
    await _tail;
    try {
      await _response.close();
    } catch (_) {
      // 客户端可能已断开。
    }
  }
}

class _HttpError implements Exception {
  const _HttpError(this.status, this.message);

  final int status;
  final String message;
}
