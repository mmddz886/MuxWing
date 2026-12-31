import 'dart:convert';
import 'dart:io';
import 'connection.dart';
import 'model.dart';
import 'service_tier.dart';

class LocalBridge {
  final HttpServer server;
  final Profile profile;
  final String _key;
  final token = uuid() + uuid();
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  String get url => 'http://127.0.0.1:${server.port}/v1';
  final Set<String>? allowed;
  final bool _v1;
  LocalBridge._(this.server, this.profile, this._key, this.allowed, this._v1);
  static Future<LocalBridge> start(
    Profile profile,
    String key, {
    Set<String>? allowed,
    bool v1 = false,
  }) async {
    final p = profile.checked();
    final secret = validKey(key);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final bridge = LocalBridge._(server, p, secret, allowed, v1);
    server.listen(bridge.handle);
    return bridge;
  }

  void stop() {
    server.close(force: true);
    client.close(force: true);
  }

  Future<void> handle(HttpRequest request) async {
    final sink = request.response;
    void fail(int status, {bool fast = false}) {
      sink.statusCode = status;
      sink.headers.contentType = ContentType.json;
      sink.write(
        jsonEncode({
          'error': {
            'message': fast ? fastRejected : '转接失败（HTTP $status），请检查模型、协议和端点。',
          },
        }),
      );
    }

    try {
      if (request.headers.value('authorization') != 'Bearer $token') {
        fail(401);
        return;
      }
      if (request.headers.value('upgrade') != null ||
          request.headers.value('content-encoding') != null) {
        fail(400);
        return;
      }
      final route = switch ((request.method, request.uri.path)) {
        ('GET', '/v1/models') => 'models',
        ('POST', '/v1/responses') =>
          profile.responses ? 'responses' : 'chat/completions',
        ('POST', '/v1/responses/compact') when profile.responses =>
          'responses/compact',
        _ => null,
      };
      if (route == null) {
        fail(404);
        return;
      }
      if (route == 'models' && allowed != null) {
        sink.headers.contentType = ContentType.json;
        sink.write(
          jsonEncode({
            'object': 'list',
            'data': [
              for (final id in allowed!) {'id': id, 'object': 'model'},
            ],
          }),
        );
        return;
      }
      final codec = ChatAdapter();
      List<int>? content;
      var fast = false;
      if (route != 'models') {
        try {
          final Json body = jsonDecode(
            await bounded(request, 64 * 1024 * 1024),
          );
          if (allowed != null && !allowed!.contains(body['model'])) {
            fail(400);
            return;
          }
          fast = body['service_tier'] == 'priority';
          content = utf8.encode(
            jsonEncode(profile.responses ? body : codec.encode(body)),
          );
        } catch (_) {
          fail(400);
          return;
        }
      }
      final req = await client.openUrl(
        request.method,
        Uri.parse('${profile.url}${_v1 ? "/v1" : ""}/$route'),
      );
      req.followRedirects = false;
      req.headers.set('authorization', 'Bearer $_key');
      req.headers.set(
        'accept',
        route == 'responses' ? 'text/event-stream' : 'application/json',
      );
      if (content != null) {
        req.headers.contentType = ContentType.json;
        req.contentLength = content.length;
        req.add(content);
      }
      final res = await req.close().timeout(const Duration(minutes: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        var rejected = false;
        if (fast && const {400, 403, 422}.contains(res.statusCode)) {
          try {
            final error = await bounded(
              res.timeout(const Duration(seconds: 4)),
              16384,
            );
            rejected = rejectsFast(jsonDecode(error));
          } catch (_) {
            // A non-JSON error must not leak upstream content.
          }
        } else {
          await res.listen((_) {}).cancel();
        }
        fail(res.statusCode >= 400 ? res.statusCode : 502, fast: rejected);
        return;
      }
      if (profile.responses || route == 'models') {
        sink.headers.contentType = res.headers.contentType ?? ContentType.json;
        sink.bufferOutput = false;
        await sink.addStream(res);
      } else {
        final events = codec.events(
          jsonDecode(await bounded(res, 32 * 1024 * 1024)),
        );
        sink.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        sink.write(events);
      }
    } catch (_) {
      try {
        fail(502);
      } catch (_) {}
    } finally {
      try {
        await sink.close();
      } catch (_) {}
    }
  }
}

class ChatAdapter {
  String model = '';
  final tools = <String, Json>{};
  final aliases = <String, String>{};
  Iterable<Json> definitions(List list, [String? ns]) sync* {
    for (final t in list.whereType<Json>()) {
      if (t['name'] is! String) continue;
      if (t['type'] == 'namespace') {
        yield* definitions(t['tools'] ?? [], t['name']);
        continue;
      }
      if (!['function', 'custom'].contains(t['type'])) continue;
      final name = [?ns, t['name']].join('__');
      var alias = name;
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(alias) ||
          tools.containsKey(alias)) {
        var i = tools.length;
        do {
          alias = 'bridge_func_${i++}';
        } while (tools.containsKey(alias));
      }
      aliases[name] = alias;
      tools[alias] = {...t, 'namespace': ns};
      yield {
        'type': 'function',
        'function': {
          'name': alias,
          'description': t['description'] ?? '',
          'parameters': t['type'] == 'custom'
              ? {
                  'type': 'object',
                  'properties': {
                    'input': {'type': 'string'},
                  },
                  'required': ['input'],
                  'additionalProperties': false,
                }
              : t['parameters'] ?? {'type': 'object', 'properties': {}},
        },
      };
    }
  }

  dynamic text(dynamic value, {bool images = false}) {
    if (value is String) return value;
    if (value is! List) return '';
    final parts = [
      for (final item in value.whereType<Map>())
        if (item['text'] is String)
          {'type': 'text', 'text': item['text']}
        else if (item['image_url'] is String)
          if (images)
            {
              'type': 'image_url',
              'image_url': {'url': item['image_url']},
            }
          else
            {'type': 'text', 'text': '[Image omitted in tool result]'},
    ];
    if (parts.any((e) => e['type'] == 'image_url')) return parts;
    return parts.map((e) => e['text']).join('\n');
  }

  Json encode(Json r) {
    model = r['model'];
    if (model.isEmpty || r['previous_response_id'] != null) {
      throw const FormatException();
    }
    final defs = definitions(r['tools'] ?? []).toList();
    final messages = <Json>[], calls = <Json>[];
    final results = <String, String>{};
    void flush() {
      if (calls.isEmpty) return;
      messages.add({
        'role': 'assistant',
        'content': null,
        'tool_calls': [...calls],
      });
      for (final c in calls) {
        messages.add({
          'role': 'tool',
          'tool_call_id': c['id'],
          'content':
              results[c['id']] ??
              '[Missing tool result. Do not assume the operation succeeded.]',
        });
      }
      calls.clear();
      results.clear();
    }

    if (r['instructions'] is String) {
      messages.add({'role': 'system', 'content': r['instructions']});
    }
    if (r['input'] is String) {
      messages.add({'role': 'user', 'content': r['input']});
    }
    if (r['input'] is List) {
      for (final x in r['input']) {
        switch (x['type'] ?? 'message') {
          case 'message':
            flush();
            if (![
              'user',
              'assistant',
              'developer',
              'system',
            ].contains(x['role'])) {
              throw const FormatException();
            }
            messages.add({
              'role': x['role'] == 'developer' ? 'system' : x['role'],
              'content': text(x['content'], images: x['role'] == 'user'),
            });
          case 'function_call':
          case 'custom_tool_call':
            if (results.isNotEmpty) flush();
            final alias = [
              if (x['namespace'] != null) x['namespace'],
              x['name'],
            ].join('__');
            calls.add({
              'id': x['call_id'],
              'type': 'function',
              'function': {
                'name': aliases[alias] ?? alias,
                'arguments': x['type'] == 'custom_tool_call'
                    ? jsonEncode({'input': x['input']})
                    : x['arguments'] ?? '{}',
              },
            });
          case 'function_call_output':
          case 'custom_tool_call_output':
            final output = text(x['output']);
            if (calls.any((c) => c['id'] == x['call_id'])) {
              results[x['call_id']] = output;
            } else {
              messages.add({
                'role': 'assistant',
                'content': '[Earlier tool result] $output',
              });
            }
          case 'compaction':
          case 'item_reference':
            throw const FormatException();
        }
      }
    }
    flush();
    if (messages.isEmpty) throw const FormatException();
    final format = r['text']?['format'];
    return {
      'model': model,
      'stream': false,
      if (r['service_tier'] == 'priority') 'service_tier': 'priority',
      'messages': messages,
      if (defs.isNotEmpty) ...{
        'tools': defs,
        if (r['tool_choice'] is String) 'tool_choice': r['tool_choice'],
      },
      if (r['temperature'] != null) 'temperature': r['temperature'],
      if (r['max_output_tokens'] != null) 'max_tokens': r['max_output_tokens'],
      if (format is Json && format['type'] == 'json_schema')
        'response_format': {
          'type': 'json_schema',
          'json_schema': {...format}..remove('type'),
        },
    };
  }

  String events(Json r) {
    final choice = r['choices'][0];
    if (choice['finish_reason'] == 'length') throw const FormatException();
    final msg = choice['message'];
    final out = StringBuffer();
    final items = <Json>[];
    final id = uuid().replaceAll('-', '');
    final response = <String, dynamic>{
      'id': 'resp_$id',
      'object': 'response',
      'created_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'model': model,
      'status': 'in_progress',
      'output': items,
    };
    var seq = 0;
    void event(String type, Json fields) {
      out.write(
        'event: $type\ndata: ${jsonEncode({...fields, "type": type, "sequence_number": seq++})}\n\n',
      );
    }

    void item(Json entry, String value, String field) {
      final index = items.length;
      entry['status'] = 'in_progress';
      entry[field] = field == 'content' ? [] : '';
      event('response.output_item.added', {
        'output_index': index,
        'item': entry,
      });
      if (field != 'input') {
        event(
          field == 'content'
              ? 'response.output_text.delta'
              : 'response.function_call_arguments.delta',
          {
            'output_index': index,
            'item_id': entry['id'],
            if (field == 'content') 'content_index': 0,
            'delta': value,
          },
        );
      }
      entry[field] = field == 'content'
          ? [
              {'type': 'output_text', 'text': value, 'annotations': []},
            ]
          : value;
      entry['status'] = 'completed';
      event('response.output_item.done', {
        'output_index': index,
        'item': entry,
      });
      items.add(entry);
    }

    event('response.created', {'response': response});
    final reply = text(msg['content']);
    final content = reply.isEmpty ? msg['refusal'] ?? '' : reply;
    if (content.isNotEmpty) {
      item(
        {'id': 'msg_$id', 'type': 'message', 'role': 'assistant'},
        content,
        'content',
      );
    }
    for (final call in msg['tool_calls'] ?? []) {
      final f = call['function'];
      final t = tools[f['name']]!;
      final custom = t['type'] == 'custom';
      item(
        {
          'id': 'fc_${id}_${items.length}',
          'call_id': call['id'] ?? 'call_${uuid()}',
          'name': t['name'],
          if (t['namespace'] != null) 'namespace': t['namespace'],
          'type': custom ? 'custom_tool_call' : 'function_call',
        },
        custom ? jsonDecode(f['arguments'])['input'] : f['arguments'],
        custom ? 'input' : 'arguments',
      );
    }
    if (items.isEmpty) throw const FormatException();
    response['status'] = 'completed';
    final usage = r['usage'];
    if (usage != null) {
      response['usage'] = {
        'input_tokens': usage['prompt_tokens'] ?? 0,
        'output_tokens': usage['completion_tokens'] ?? 0,
        'total_tokens': usage['total_tokens'] ?? 0,
      };
    }
    event('response.completed', {'response': response});
    return out.toString();
  }
}
