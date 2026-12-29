import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'catalog.dart';
import 'model.dart';

Future<String> bounded(Stream<List<int>> stream, int limit) async {
  final bytes = <int>[];
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > limit) throw '响应过大，已停止接收。';
    bytes.addAll(chunk);
  }
  return utf8.decode(bytes);
}

class ConnectionCheck {
  String? resolvedBase;
  bool accessDenied = false;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  void stop() => client.close(force: true);
  Future<String> run(String address, String key) async {
    final ids = await models(address, key);
    return '连接成功，已获取 ${ids.length} 个模型。';
  }

  Future<List<String>> models(
    String address,
    String key, {
    bool allowEmpty = false,
  }) async {
    try {
      return await _run(endpoint(address), validKey(key), allowEmpty).timeout(
        const Duration(seconds: 40),
        onTimeout: () => throw '连接超时，请检查端点和网络。',
      );
    } finally {
      stop();
    }
  }

  static String? _modelId(dynamic item) {
    if (item is String) return item.trim();
    if (item is Map) {
      for (final field in ['id', 'slug', 'name']) {
        final value = item[field];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
    }
    return null;
  }

  Future<List<String>> _run(String address, String key, bool allowEmpty) async {
    final routes = [
      '/models',
      if (Uri.parse(address).path.isEmpty) '/v1/models',
    ];
    for (final route in routes) {
      final req = await client.getUrl(Uri.parse('$address$route'));
      req.followRedirects = false;
      req.headers.set('Authorization', 'Bearer $key');
      req.headers.set('Accept', 'application/json');
      final response = await req.close();
      final code = response.statusCode;
      if ([404, 405, 501].contains(code)) {
        await response.listen(null).cancel();
        continue;
      }
      if (code >= 300 && code < 400) throw '已阻止重定向，请直接填写最终 API 地址。';
      if (code < 200 || code >= 400) {
        accessDenied = code == 401 || code == 403;
        throw switch (code) {
          401 => '密钥验证失败（HTTP 401），请核对 API Key。',
          403 => '服务拒绝读取模型列表（HTTP 403），请检查 API Key 的访问权限。',
          429 => '请求受限（HTTP 429），请检查额度或稍后重试。',
          _ => '获取模型列表失败（HTTP $code），请核对 API 端点。',
        };
      }
      dynamic obj;
      try {
        obj = jsonDecode(await bounded(response, 4 * 1024 * 1024));
      } on FormatException {
        continue;
      }
      if (obj is Map && obj['error'] != null) throw '服务拒绝请求，请检查密钥和模型列表权限。';
      final rows = obj is Map ? obj['data'] ?? obj['models'] : obj;
      if (rows is! List) {
        if (obj is Map && (obj['code'] != null || obj['message'] != null)) {
          throw '服务未返回模型列表，请检查站点权限。';
        }
        continue;
      }
      final models = rows
          .map(_modelId)
          .whereType<String>()
          .where(modelIdPattern.hasMatch)
          .toSet();
      if (models.isEmpty && !(allowEmpty && rows.isEmpty)) {
        throw '已连接，但没有获取到有效模型。请检查模型列表权限。';
      }
      resolvedBase = route == '/v1/models' ? '$address/v1' : address;
      return models.toList();
    }
    throw '未找到可用的模型列表，请核对 API 端点。';
  }
}
