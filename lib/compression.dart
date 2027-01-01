import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'compact_storage.dart';
import 'model.dart';
import 'session_titles.dart';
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
    final saved = CompactOptions.from(m);
    // Global mid-task compaction always continues after a successful summary.
    // Keep the old fields readable for per-profile backups and runtime status.
    final options = CompactOptions(
      threshold: saved.threshold,
      mode: saved.mode,
      percent: saved.percent,
      midTask: saved.midTask,
      resume: saved.midTaskEnabled,
      overlay: saved.overlay,
    );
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
  String? title,
  int count,
  int threshold,
  int total,
  int updated,
  String phase,
  String mode,
  int percent,
  int? used,
  int? window,
  String? source,
  String? trigger,
  String? pendingTrigger,
  String? reason,
  bool resume,
  bool midTask,
});

extension CompressionExplanation on ProgressRow {
  String get basisText => switch (mode) {
    'adaptive' when window != null => '判断依据：上下文占用（次数不触发）',
    'adaptive' => '判断依据：次数保底（暂无有效上下文用量）',
    'context' when window == null => '判断依据：上下文占用（暂无有效用量，暂不触发）',
    'context' => '判断依据：上下文占用',
    'hybrid' when window == null => '判断依据：次数（暂无有效上下文用量）',
    'hybrid' => '判断依据：次数或上下文占用，任一达标',
    _ => '判断依据：成功生成次数',
  };

  String get executionText => !midTask
      ? '压缩时机：下次发送前，任务中途不主动打断'
      : resume
      ? '压缩时机：允许中途压缩，成功后自动续跑'
      : '压缩时机：允许中途压缩，成功后等待手动继续';

  String get compactionText {
    String cause(String? value) => switch (value) {
      'context' => ' · 上下文占用达标',
      'count' => ' · 生成次数达标',
      _ => '',
    };
    if (phase == 'compacting') {
      return pendingTrigger == null
          ? '本次压缩：客户端或原生请求'
          : '本次压缩：MuxWing${cause(pendingTrigger)}';
    }
    if (total == 0) return '最近压缩：暂无记录';
    return switch (source) {
      'muxwing' => '最近压缩：MuxWing${cause(trigger)}',
      'manual' => '最近压缩：客户端手动请求',
      'external' => '最近压缩：原生或手动操作',
      _ => '最近压缩：来源未记录',
    };
  }
}

/// A heartbeat never supersedes a newer counter event in another instance.
Future<List<ProgressRow>> compressionProgress(
  Map status,
  Map<String, String> names, {
  void Function(String)? report,
}) async {
  final rows = <String, ProgressRow>{};
  final counterStamps = <String, int>{};
  final stamps = <String, int>{};
  var running = false, launched = false, ready = false, unavailable = false;
  for (final entry in status.entries) {
    final window = entry.key, s = entry.value;
    if (window == official || s is! Map || s['pid'] == null) continue;
    running = true;
    final run = s['compactRun'];
    if (run is! String || s['home'] is! String) continue;
    launched = true;
    final files = <File>[];
    try {
      final root = compactDirectory(s['home']);
      final dir = statusDirectory(root, run);
      if (await dir.exists()) {
        await for (final f in dir.list(followLinks: false)) {
          if (f is File && f.path.endsWith('.json')) files.add(f);
        }
      }
      // A window can briefly have helpers from both versions during an update.
      files.add(File(path.join(root.path, 'status.json')));
    } on FileSystemException {
      continue;
    } on FormatException {
      continue;
    }
    final windowRows = <String>{};
    for (final file in files) {
      try {
        if (await FileSystemEntity.isLink(file.path) || !await file.exists()) {
          continue;
        }
        final data = jsonDecode(await file.readAsString());
        final stamp = data['updated'];
        final shared = window == sharedWindow;
        if (data['run'] != run ||
            shared != (data['shared'] == true) ||
            stamp is! int ||
            (DateTime.now().millisecondsSinceEpoch - stamp).abs() > 8000) {
          continue;
        }
        if (data['ready'] != true) {
          unavailable = true;
          continue;
        }
        final threads = data['threads'] as Map;
        ready = true;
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
          final id = '$window/${e.key}';
          windowRows.add(e.key.toString());
          final updated = t['updated'] is int ? t['updated'] as int : 0;
          final countUpdated = t['countUpdated'] is int
              ? t['countUpdated'] as int
              : updated;
          final old = rows[id];
          if (old != null) {
            final order = countUpdated.compareTo(counterStamps[id]!);
            if (order < 0 ||
                order == 0 &&
                    (updated < old.updated ||
                        updated == old.updated && stamp <= stamps[id]!)) {
              continue;
            }
          }
          final name = shared
              ? names[t['provider']] ?? '聚合订阅 API'
              : names[s['active'] ?? window] ?? '独立 API';
          final used = t['used'], size = t['window'];
          final valid = used is int && used >= 0 && size is int && size > 0;
          counterStamps[id] = countUpdated;
          stamps[id] = stamp;
          rows[id] = (
            id: id,
            name: name,
            title: null,
            count: t['count'] as int,
            threshold: limit,
            total: t['compactions'] as int,
            updated: updated,
            phase: (t['phase'] ?? 'idle') as String,
            mode: (t['mode'] ?? 'count') as String,
            percent: ((t['percent'] ?? 80) as int).clamp(1, 95),
            used: valid ? used : null,
            window: valid ? size : null,
            source: t['source'] as String?,
            trigger: t['trigger'] as String?,
            pendingTrigger: t['pendingTrigger'] as String?,
            reason: t['reason'] as String?,
            resume: t['resume'] == true,
            midTask: t['midTask'] is bool
                ? t['midTask'] == true
                : t['resume'] == true,
          );
        }
      } catch (_) {
        // A partial, obsolete or closing instance cannot hide its siblings.
      }
    }
    if (windowRows.isNotEmpty) {
      final titles = await readSessionTitles(s['home'] as String, windowRows);
      for (final thread in windowRows) {
        final id = '$window/$thread', row = rows[id];
        if (row == null || !titles.containsKey(thread)) continue;
        rows[id] = (
          id: row.id,
          name: row.name,
          title: titles[thread],
          count: row.count,
          threshold: row.threshold,
          total: row.total,
          updated: row.updated,
          phase: row.phase,
          mode: row.mode,
          percent: row.percent,
          used: row.used,
          window: row.window,
          source: row.source,
          trigger: row.trigger,
          pendingTrigger: row.pendingTrigger,
          reason: row.reason,
          resume: row.resume,
          midTask: row.midTask,
        );
      }
    }
  }
  report?.call(
    ready
        ? '等待 API 会话 · 组件已就绪'
        : unavailable
        ? '压缩组件未就绪'
        : launched
        ? '未收到有效心跳 · 正在启动或已失联'
        : running
        ? '等待 API 会话 · 组件未启动，请重开窗口'
        : '等待 API 会话 · 请打开 API 窗口',
  );
  return rows.values.toList()..sort((a, b) => b.updated.compareTo(a.updated));
}
