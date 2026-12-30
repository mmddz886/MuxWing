import 'dart:convert';
import 'windows_path.dart';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'model.dart';

const unsafe = '发现链接、异常文件或未知数据库结构，已停止操作。';
const changed = '聊天记录发生变化，请重新检查后再删除。';
const tables = {
  'state_5': [
    'thread_dynamic_tools',
    'thread_attachments',
    'guardian_review_feedback',
    'thread_spawn_edges',
    'thread_read_receipts',
    'session_model_ids',
    'rollout_migration_skipped_rollouts',
    'threads',
  ],
  'thread_history_1': [
    'thread_realtime_items',
    'thread_items',
    'thread_turns',
    'thread_history_projection_state',
  ],
  'turn_metadata_1': ['facts', 'turns'],
  'goals_1': ['thread_goal_continuation_deferrals', 'thread_goals'],
  'queue_1': ['queued_thread_revisions'],
};
void checkPath(String file) {
  var current = path.normalize(path.absolute(file));
  if (Platform.isWindows) {
    if (!safeWindowsPath(current)) throw unsafe;
  } else {
    while (path.dirname(current) != current) {
      if (FileSystemEntity.isLinkSync(current)) throw unsafe;
      current = path.dirname(current);
    }
  }
}

Map<String, String> rollouts(String home, {bool archived = false}) {
  final result = <String, String>{};
  void scan(String dir, int depth) {
    checkPath(dir);
    if (!Directory(dir).existsSync()) return;
    for (final item in Directory(dir).listSync(followLinks: false)) {
      final name = path.basename(item.path);
      if (depth < 3 &&
          RegExp(depth == 0 ? r'^\d{4}$' : r'^\d{2}$').hasMatch(name)) {
        scan(item.path, depth + 1);
      } else if (name.startsWith('rollout-') &&
          (name.endsWith('.jsonl') || name.endsWith('.jsonl.zst'))) {
        checkPath(item.path);
        final id = RegExp(
          r'-([a-fA-F0-9-]{36})\.jsonl(?:\.zst)?$',
        ).firstMatch(name)?[1];
        if (item is! File || id == null || !uuidPattern.hasMatch(id)) {
          throw unsafe;
        }
        result[item.path] = id.toLowerCase();
      }
    }
  }

  scan(path.join(home, 'sessions'), 0);
  if (archived) scan(path.join(home, 'archived_sessions'), 0);
  return result;
}

String stamp(String file) {
  checkPath(file);
  final stat = FileStat.statSync(file);
  if (stat.type != FileSystemEntityType.file) throw unsafe;
  return '${stat.size}/${stat.modified.microsecondsSinceEpoch}/${stat.changed.microsecondsSinceEpoch}';
}

List<String> stores(String home) {
  checkPath(home);
  if (!Directory(home).existsSync()) return [];
  for (final file in Directory(home).listSync(followLinks: false)) {
    final match = RegExp(
      r'^((?:state|thread_history|turn_metadata|goals|queue)_\d+)\.sqlite$',
    ).firstMatch(path.basename(file.path));
    if (match != null && !tables.containsKey(match[1])) throw unsafe;
  }
  final found = <String>[];
  for (final name in tables.keys) {
    final db = path.join(home, '$name.sqlite');
    checkPath(db);
    final exists = File(db).existsSync();
    for (final ext in ['-wal', '-shm', '-journal']) {
      checkPath(db + ext);
      if (!exists && File(db + ext).existsSync()) throw unsafe;
    }
    if (exists) found.add(name);
  }
  return found;
}

Database connect(
  String home,
  List<String> names, {
  String? backup,
  bool write = false,
}) {
  final db = sqlite3.openInMemory();
  try {
    db.execute('PRAGMA trusted_schema=OFF');
    // Do not allow cascading writes into project/account tables.
    db.execute('PRAGMA foreign_keys=OFF');
    for (final name in names) {
      if (!tables.containsKey(name)) throw unsafe;
      final file = path.join(home, '$name.sqlite');
      checkPath(file);
      db.execute('ATTACH DATABASE ? AS $name', [file]);
    }
    if (backup != null) db.execute('ATTACH DATABASE ? AS recovery', [backup]);
    if (!write) db.execute('PRAGMA query_only=ON');
    db.execute(write ? 'BEGIN IMMEDIATE' : 'BEGIN');
    for (final name in names) {
      if (db
          .select(
            "SELECT 1 FROM $name.sqlite_master WHERE type='trigger' OR upper(sql) LIKE 'CREATE VIRTUAL TABLE%' AND name IN ('threads','backfill_state') LIMIT 1",
          )
          .isNotEmpty) {
        throw unsafe;
      }
    }
    return db;
  } catch (_) {
    db.dispose();
    rethrow;
  }
}

class HistoryPlan {
  final String id, home;
  final files = <String, String>{};
  final ids = <String>{};
  final rows = <String, int>{};
  final List<String> databases;
  int get count => ids.length;
  HistoryPlan._(this.id, this.home) : databases = stores(home) {
    final sessions = rollouts(home, archived: true);
    ids.addAll(sessions.values);
    for (final file in sessions.keys) {
      files[file] = stamp(file);
    }
    for (final name in ['history.jsonl', 'session_index.jsonl']) {
      final file = path.join(home, name);
      checkPath(file);
      if (File(file).existsSync() && File(file).lengthSync() > 0) {
        files[file] = stamp(file);
      }
    }
  }
  void inspect(Database db) {
    for (final name in databases) {
      final present = db
          .select(
            "SELECT name FROM $name.sqlite_master WHERE type='table' AND upper(sql) NOT LIKE 'CREATE VIRTUAL TABLE%'",
          )
          .map((r) => r['name'])
          .toSet();
      if (name == 'state_5') {
        if (!present.contains('threads')) throw unsafe;
        ids.addAll(
          db
              .select('SELECT lower(id) AS id FROM state_5.threads')
              .map((r) => r['id'] as String),
        );
      }
      if (name == 'queue_1' &&
          present.contains('queued_items') &&
          db.select('SELECT 1 FROM queue_1.queued_items LIMIT 1').isNotEmpty) {
        throw '仍有排队中的消息，请先发送或移除。';
      }
      for (final t in tables[name]!.where(present.contains)) {
        rows['$name.$t'] = db
            .select('SELECT count(*) AS n FROM $name.$t')
            .first['n'];
      }
    }
  }

  factory HistoryPlan.preview(String id, String home) {
    final plan = HistoryPlan._(id, home);
    final db = connect(home, plan.databases);
    try {
      plan.inspect(db);
      return plan;
    } finally {
      db.dispose();
    }
  }
  bool same(HistoryPlan other) =>
      databases.join() == other.databases.join() &&
      ids.length == other.ids.length &&
      ids.containsAll(other.ids) &&
      files.length == other.files.length &&
      files.keys.every((k) => files[k] == other.files[k]) &&
      rows.length == other.rows.length &&
      rows.keys.every((k) => rows[k] == other.rows[k]);
  Future<String?> clear(Future<void> Function() idle) async {
    await idle();
    if (files.isEmpty && rows.values.every((v) => v == 0)) {
      if (!same(HistoryPlan.preview(id, home))) throw changed;
      return null;
    }
    final locks = <RandomAccessFile>[];
    final moved = <String, String>{};
    Database? db;
    final folder = path.join(home, 'MuxWing 聊天记录-${uuid()}');
    try {
      final dir = Directory(path.join(home, 'thread-writer-locks'));
      checkPath(dir.path);
      if (dir.existsSync()) {
        for (final lock
            in dir
                .listSync(followLinks: false)
                .where((e) => e.path.endsWith('.lock'))) {
          checkPath(lock.path);
          final handle = File(lock.path).openSync(mode: FileMode.append);
          locks.add(handle);
          handle.lockSync(FileLock.exclusive);
        }
      }
      final fresh = HistoryPlan._(id, home);
      Directory(folder).createSync();
      db = connect(
        home,
        fresh.databases,
        backup: path.join(folder, '聊天索引.sqlite'),
        write: true,
      );
      fresh.inspect(db);
      if (!same(fresh)) throw changed;
      final selected = rows.keys.where((t) => rows[t]! > 0);
      for (final t in selected) {
        db.execute(
          'CREATE TABLE recovery.${t.replaceAll(".", "_")} AS SELECT * FROM $t',
        );
      }
      for (final t in selected) {
        db.execute('DELETE FROM $t');
        if (db.select('SELECT 1 FROM $t LIMIT 1').isNotEmpty) throw unsafe;
      }
      await idle();
      for (final file in files.keys) {
        if (stamp(file) != files[file]) throw changed;
        final dest = path.join(folder, path.relative(file, from: home));
        checkPath(dest);
        File(dest).parent.createSync(recursive: true);
        File(file).renameSync(dest);
        moved[file] = dest;
      }
      if (HistoryPlan._(id, home).files.isNotEmpty) throw changed;
      await idle();
      db.execute('COMMIT');
      return folder;
    } catch (_) {
      var failed = false;
      for (final entry in moved.entries.toList().reversed) {
        try {
          if (File(entry.key).existsSync()) throw changed;
          File(entry.value).renameSync(entry.key);
        } catch (_) {
          failed = true;
        }
      }
      if (failed) throw '未能恢复所有文件，请保留恢复目录 $folder';
      rethrow;
    } finally {
      db?.dispose();
      for (final lock in locks) {
        lock.closeSync();
      }
    }
  }
}

Future<void> stage(File file, String id, File target) async {
  final before = stamp(file.path);
  var meta = false, content = false;
  final out = target.openWrite();
  try {
    await for (final line
        in file
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final r = jsonDecode(line);
      if (r is! Json || r['payload'] is! Json || r['type'] is! String) {
        throw const FormatException();
      }
      final Json p = r['payload'];
      var rewrite = false;
      if (r['type'] == 'session_meta') {
        if (p['id']?.toString().toLowerCase() != id) {
          throw const FormatException();
        }
        meta = true;
        p['model_provider'] = 'OpenAI';
        rewrite = true;
      } else if (!meta) {
        throw const FormatException();
      }
      // Mark only copied usage, leaving the source and future turns untouched.
      if (r['type'] == 'token_usage_record' ||
          r['type'] == 'event_msg' && p['type'] == 'token_count') {
        r['muxwing_imported'] = true;
        rewrite = true;
      }
      if (r['type'] == 'event_msg' &&
          p['type'] == 'thread_settings_applied' &&
          p['thread_settings'] is Json) {
        final Json settings = p['thread_settings'];
        for (final k in ['model_provider', 'model_provider_id']) {
          if (settings.containsKey(k)) {
            settings[k] = 'OpenAI';
            rewrite = true;
          }
        }
      }
      if (r['type'] == 'response_item' ||
          r['type'] == 'event_msg' && p['type'] == 'user_message') {
        content = true;
      }
      out.writeln(rewrite ? jsonEncode(r) : line);
    }
    await out.flush();
  } finally {
    await out.close();
  }
  if (!content ||
      !meta ||
      stamp(file.path) != before ||
      await file.openRead(file.lengthSync() - 1).first.then((b) => b.first) !=
          10) {
    throw const FormatException();
  }
  target.setLastModifiedSync(file.lastModifiedSync());
}

Future<String> importSessions(
  String src,
  String dst,
  Future<void> Function() idle,
) async {
  if (path.equals(src, dst) ||
      path.isWithin(src, dst) ||
      path.isWithin(dst, src)) {
    throw '导入来源与目标不能重叠。';
  }
  stores(src);
  stores(dst);
  final candidates = rollouts(src).entries
      .where(
        (e) =>
            e.key.endsWith('.jsonl') &&
            path.split(path.relative(e.key, from: src)).length == 5,
      )
      .toList();
  if (candidates.isEmpty) throw '此来源没有可导入的未归档本地会话。';
  final seen = rollouts(dst, archived: true).values.toSet();
  final work = Directory(path.join(dst, '.import-${uuid()}'))
    ..createSync(recursive: true);
  final staged = <String, String>{};
  final moved = <File>[];
  Database? db;
  try {
    for (final e in candidates) {
      if (seen.contains(e.value)) continue;
      final tmp = File(path.join(work.path, e.value));
      try {
        await stage(File(e.key), e.value, tmp);
      } on FormatException {
        continue;
      }
      seen.add(e.value);
      staged[e.value] = path.join(dst, path.relative(e.key, from: src));
    }
    await idle();
    final existing = rollouts(dst, archived: true).values.toSet();
    final hasDb = stores(dst).contains('state_5');
    db = connect(dst, [if (hasDb) 'state_5'], write: true);
    if (hasDb) {
      existing.addAll(
        db
            .select('SELECT lower(id) AS id FROM state_5.threads')
            .map((r) => r['id'] as String),
      );
    }
    for (final e in staged.entries) {
      if (existing.contains(e.key)) continue;
      checkPath(e.value);
      final target = File(e.value);
      target.parent.createSync(recursive: true);
      if (target.existsSync()) throw changed;
      moved.add(File(path.join(work.path, e.key)).renameSync(e.value));
    }
    if (hasDb && moved.isNotEmpty) {
      db.execute('DELETE FROM state_5.backfill_state WHERE id=1');
    }
    await idle();
    db.execute('COMMIT');
    return '新增 ${moved.length} 条会话，跳过 ${candidates.length - moved.length} 条已有或不完整会话。下次启动时重建索引。';
  } catch (_) {
    for (final f in moved) {
      if (f.existsSync()) f.deleteSync();
    }
    rethrow;
  } finally {
    db?.dispose();
    work.deleteSync(recursive: true);
  }
}
