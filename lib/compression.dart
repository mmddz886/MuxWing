import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'compact_storage.dart';
import 'model.dart';
import 'windows.dart' show atomic;

class CompressionPolicy {
  final bool enabled;
  final CompactOptions options;
  const CompressionPolicy(
    this.enabled, [
    this.options = const CompactOptions(),
  ]);
  CompactOptions? get effective => enabled ? options : null;

  static File file(String root) => File(path.join(root, 'compression.json'));
  static CompressionPolicy? load(String root) {
    final target = file(root);
    if (!target.existsSync()) return null;
    if (FileSystemEntity.isLinkSync(target.path)) throw '压缩设置路径异常。';
    final m = jsonDecode(target.readAsStringSync());
    final options = CompactOptions.from(m);
    if (options.threshold < 2 || options.threshold > 95) throw '压缩阈值无效。';
    return CompressionPolicy(m['enabled'], options);
  }

  Json toJson() => {'enabled': enabled, ...options.toJson()};

  void save(String root) {
    if (options.threshold < 2 || options.threshold > 95) throw '压缩阈值应为 2 到 95。';
    atomic(file(root), toJson());
  }
}

typedef ProgressRow = ({
  String id,
  String name,
  int count,
  int threshold,
  int total,
  int updated,
  String phase,
});

/// Read only MuxWing's own status files. Never inspect official chat
/// databases, window focus, sidebar geometry or message contents.
Future<List<ProgressRow>> compressionProgress(
  Map status,
  Map<String, String> names,
) async {
  final rows = <ProgressRow>[];
  for (final entry in status.entries) {
    final window = entry.key, s = entry.value;
    if (window == official ||
        s is! Map ||
        s['pid'] == null ||
        s['compactRun'] == null ||
        s['home'] is! String) {
      continue;
    }
    try {
      final file = File(
        path.join(compactDirectory(s['home']).path, 'status.json'),
      );
      if (await FileSystemEntity.isLink(file.parent.path) ||
          !await file.exists() ||
          await FileSystemEntity.isLink(file.path)) {
        continue;
      }
      final data = jsonDecode(await file.readAsString());
      if (data['run'] != s['compactRun'] ||
          data['ready'] != true ||
          (DateTime.now().millisecondsSinceEpoch - (data['updated'] as int))
                  .abs() >
              8000) {
        continue;
      }
      final shared = window == sharedWindow;
      if (shared != (data['shared'] == true)) continue;
      final threads = data['threads'] as Map;
      for (final e in threads.entries) {
        final t = e.value;
        if (t is! Map || t['provider'] == 'openai') continue;
        final limit = shared ? t['threshold'] : data['threshold'];
        if (limit is! int ||
            limit < 2 ||
            limit > 95 ||
            t['count'] is! int ||
            t['compactions'] is! int) {
          continue;
        }
        final name = shared
            ? names[t['provider']] ?? '聚合订阅 API'
            : names[s['active'] ?? window] ?? '独立 API';
        rows.add((
          id: '$window/${e.key}',
          name: name,
          count: t['count'] as int,
          threshold: limit,
          total: t['compactions'] as int,
          updated: (t['updated'] ?? 0) as int,
          phase: (t['phase'] ?? 'idle') as String,
        ));
      }
    } catch (_) {
      // A closing client must not hide other clients' progress.
    }
  }
  rows.sort((a, b) => b.updated.compareTo(a.updated));
  return rows;
}
