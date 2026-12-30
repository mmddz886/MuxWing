import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'catalog.dart';
import 'model.dart';

class SpeedResult {
  final String model;
  final int? firstMs;
  final int totalMs;
  final int? tokens;
  final bool streamed;
  final DateTime time;
  SpeedResult(
    this.model,
    this.firstMs,
    this.totalMs,
    this.tokens,
    this.streamed,
  ) : time = DateTime.now();
  double? get perSecond =>
      tokens == null || totalMs <= 0 ? null : tokens! * 1000 / totalMs;
}

class SpeedTest {
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  void stop() => _client.close(force: true);
  Future<SpeedResult> run(
    Profile p,
    String key,
    String model, {
    bool v1 = false,
  }) async {
    try {
      return await _run(
        p.checked(),
        validKey(key),
        model,
        v1,
      ).timeout(const Duration(seconds: 35), onTimeout: () => throw '生成超时');
    } finally {
      stop();
    }
  }

  Future<SpeedResult> _run(Profile p, String key, String model, bool v1) async {
    if (!modelIdPattern.hasMatch(model)) throw '模型名称无效';
    final base = v1 && Uri.parse(p.url).path.isEmpty ? '${p.url}/v1' : p.url;
    const prompt = 'Count from 1 to 10. Numbers only.';
    final watch = Stopwatch()..start();
    final request = await _client.postUrl(
      Uri.parse('$base/${p.responses ? "responses" : "chat/completions"}'),
    );
    request.followRedirects = false;
    request.headers.set('authorization', 'Bearer $key');
    request.headers.contentType = ContentType.json;
    request.headers.set('accept', 'text/event-stream');
    request.add(
      utf8.encode(
        jsonEncode({
          'model': model,
          'stream': true,
          if (p.responses) ...{
            'input': prompt,
            'max_output_tokens': 64,
          } else ...{
            'messages': [
              {'role': 'user', 'content': prompt},
            ],
            'max_tokens': 64,
            'stream_options': {'include_usage': true},
          },
        }),
      ),
    );
    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw switch (response.statusCode) {
        401 => '密钥无效 · 401',
        403 => '权限不足 · 403',
        402 => '额度不足 · 402',
        429 => '限流或额度不足 · 429',
        404 => '接口或模型不存在 · 404',
        >= 300 && < 400 => '已阻止重定向',
        _ => '生成失败 · HTTP ${response.statusCode}',
      };
    }
    int? first, tokens;
    var size = 0, finished = false;
    final streamed =
        response.headers.contentType?.mimeType == 'text/event-stream';
    void parse(String raw) {
      if (raw == '[DONE]') {
        // The SSE terminator alone does not establish Responses completion.
        if (!p.responses) finished = true;
        return;
      }
      final obj = jsonDecode(raw);
      if (obj is! Map ||
          obj['error'] != null ||
          ['error', 'response.failed'].contains(obj['type'])) {
        throw '服务拒绝生成';
      }
      final data = obj['response'] ?? obj;
      final status = data['status'];
      if (data['error'] != null ||
          data['incomplete_details'] != null ||
          [
            'response.incomplete',
            'response.cancelled',
            'response.canceled',
          ].contains(obj['type']) ||
          ['incomplete', 'failed', 'cancelled', 'canceled'].contains(status) ||
          ((!streamed || obj['type'] == 'response.completed') &&
              status != null &&
              status != 'completed')) {
        throw '生成未完成或被中断';
      }
      final usage = data['usage'];
      final n = usage?['output_tokens'] ?? usage?['completion_tokens'];
      if (n is int && n > 0) tokens = n;
      void text(dynamic s) {
        if (s is String && s.isNotEmpty) first ??= watch.elapsedMilliseconds;
      }

      if (obj['type'] == 'response.output_text.delta') text(obj['delta']);
      if (obj['type'] == 'response.completed') finished = true;
      if (obj['choices'] is List) {
        for (final choice in obj['choices']) {
          text(choice['delta']?['content'] ?? choice['message']?['content']);
          final reason = choice['finish_reason'];
          if (reason != null && reason != 'stop') throw '生成未完成或被截断';
          if (reason == 'stop') finished = true;
        }
      }
      if (data['output'] is List) {
        for (final row in data['output']) {
          if (['incomplete', 'failed', 'cancelled'].contains(row['status'])) {
            throw '生成未完成或被中断';
          }
          for (final part in row['content'] ?? []) {
            text(part['text']);
          }
        }
      }
    }

    final body = response
        .map((chunk) {
          size += chunk.length;
          if (size > 1024 * 1024) throw '返回内容过大';
          return chunk;
        })
        .transform(utf8.decoder);
    if (streamed) {
      await for (final line in body.transform(const LineSplitter())) {
        if (line.startsWith('data:')) parse(line.substring(5).trim());
      }
    } else {
      parse(await body.join());
      if (p.responses) finished = true;
    }
    if (first == null || !finished) throw '未收到完整的文本回复';
    return SpeedResult(
      model,
      streamed ? first : null,
      watch.elapsedMilliseconds,
      tokens,
      streamed,
    );
  }
}
