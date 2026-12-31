import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'service_tier.dart';

final modelIdPattern = RegExp(r'^[a-zA-Z0-9_./:+@-]{1,191}$');

class ModelCatalog {
  final String selected;
  final String json;
  final bool hasFast;
  const ModelCatalog._(this.selected, this.json, this.hasFast);

  // Only IDs come from the provider. Capabilities and instructions must come
  // from the local client, never from an untrusted /models response.
  static ModelCatalog build(
    List<String> ids,
    String preferred,
    String bundled,
  ) {
    final available = ids.where(modelIdPattern.hasMatch).toSet();
    if (available.isEmpty) throw '没有可用模型，请检查 API 端点和密钥权限。';
    if (available.length > 4096) throw '模型列表过大，请缩小密钥的可用模型范围。';
    final rows = (jsonDecode(bundled)['models'] as List)
        .cast<Map<String, dynamic>>();
    final native = {for (final row in rows) row['slug']: row};
    final template = rows.firstWhere((r) => r['visibility'] == 'list');
    final models = <Map<String, dynamic>>[];
    for (final id in available) {
      final row =
          native[id] ??
          {
            'slug': id,
            'display_name': id,
            'description': id,
            'shell_type': template['shell_type'],
            'truncation_policy': template['truncation_policy'],
            'default_reasoning_summary': template['default_reasoning_summary'],
            'supports_reasoning_summaries': false,
            'support_verbosity': false,
            'supported_reasoning_levels': [],
            'experimental_supported_tools': [],
            'base_instructions': '',
            'input_modalities': ['text'],
          };
      models.add(
        {
            ...row,
            'visibility': 'list',
            'supported_in_api': true,
            'priority': models.length,
          }
          ..remove('upgrade')
          ..remove('default_service_tier')
          ..remove('availability_nux'),
      );
    }
    return ModelCatalog._(
      available.contains(preferred) ? preferred : available.first,
      jsonEncode({'models': models}),
      models.any(offersFast),
    );
  }

  static Future<ModelCatalog> prepare(
    String cli,
    List<String> ids,
    String preferred,
  ) => Isolate.run(() async {
    final temp = await Directory.systemTemp.createTemp('muxwing-models-');
    try {
      final process = await Process.start(
        cli,
        ['debug', 'models', '--bundled'],
        workingDirectory: temp.path,
        includeParentEnvironment: false,
        environment: {
          for (final key in ['PATH', 'SystemRoot', 'WINDIR'])
            key: ?Platform.environment[key],
          for (final key in [
            'HOME',
            'USERPROFILE',
            'CODEX_HOME',
            'TMP',
            'TEMP',
            'TMPDIR',
          ])
            key: temp.path,
        },
      );
      final timer = Timer(
        const Duration(seconds: 12),
        () => process.kill(ProcessSignal.sigkill),
      );
      try {
        final (out, _, code) = await (
          process.stdout.transform(utf8.decoder).join(),
          process.stderr.drain<void>(),
          process.exitCode,
        ).wait;
        if (code != 0) throw const FormatException();
        return build(ids, preferred, out);
      } finally {
        timer.cancel();
      }
    } on String {
      rethrow;
    } catch (_) {
      throw '无法读取内置模型信息，请更新 Codex 客户端后重试。';
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
