import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'history.dart' show checkPath;

/// Read sidebar names for the requested conversations in this window only.
/// These stay in memory; they are not copied into compression snapshots.
Future<Map<String, String>> readSessionTitles(
  String home,
  Iterable<String> ids,
) {
  final requested = ids
      .where((id) => id.isNotEmpty && id.length <= 128)
      .take(2048)
      .toSet();
  if (requested.isEmpty) return Future.value(<String, String>{});
  final hasSource = ['state_5.sqlite', 'session_index.jsonl'].any(
    (name) =>
        FileSystemEntity.typeSync(path.join(home, name), followLinks: false) ==
        FileSystemEntityType.file,
  );
  if (!hasSource) return Future.value(<String, String>{});
  return Isolate.run(() => _read(home, requested));
}

String? _clean(Object? value) {
  if (value is! String) return null;
  final name = value
      .replaceAll(
        RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
        ' ',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (name.isEmpty) return null;
  final runes = name.runes.take(241).toList();
  return runes.length > 240
      ? '${String.fromCharCodes(runes.take(240))}…'
      : name;
}

bool _regular(String file) {
  checkPath(file);
  return FileSystemEntity.typeSync(file, followLinks: false) ==
      FileSystemEntityType.file;
}

Map<String, String> _read(String home, Set<String> ids) {
  final result = <String, String>{};
  try {
    checkPath(home);
  } catch (_) {
    return result;
  }
  final database = path.join(home, 'state_5.sqlite');
  Database? db;
  try {
    if (_regular(database)) {
      for (final suffix in ['-wal', '-shm', '-journal']) {
        checkPath('$database$suffix');
      }
      db = sqlite3.open(database, mode: OpenMode.readOnly);
      db.execute('PRAGMA trusted_schema=OFF');
      db.execute('PRAGMA query_only=ON');
      db.execute('PRAGMA busy_timeout=50');
      final columns = db.select('PRAGMA table_info(threads)');
      // `title` may contain the entire first message. `name` is the sidebar
      // name, including later renames, so never substitute message content.
      if (columns.any((column) => column['name'] == 'name')) {
        final requested = ids.toList();
        for (var start = 0; start < requested.length; start += 200) {
          final batch = requested.skip(start).take(200).toList();
          final placeholders = List.filled(batch.length, '?').join(',');
          final rows = db.select(
            'SELECT id, name FROM threads WHERE id IN ($placeholders)',
            batch,
          );
          for (final row in rows) {
            final id = row['id'], title = _clean(row['name']);
            if (id is String && ids.contains(id) && title != null) {
              result[id] = title;
            }
          }
        }
      }
    }
  } catch (_) {
    // Missing, busy, old or damaged databases must not hide progress.
  } finally {
    db?.dispose();
  }
  if (result.length == ids.length) return result;

  RandomAccessFile? index;
  try {
    final file = path.join(home, 'session_index.jsonl');
    if (!_regular(file)) return result;
    index = File(file).openSync();
    final length = index.lengthSync();
    const maxBytes = 512 * 1024;
    final offset = length > maxBytes ? length - maxBytes : 0;
    index.setPositionSync(offset);
    var tail = utf8.decode(
      index.readSync(length - offset),
      allowMalformed: true,
    );
    if (offset > 0) {
      final newline = tail.indexOf('\n');
      if (newline == -1) return result;
      tail = tail.substring(newline + 1);
    }
    final seen = <String>{};
    for (final line in const LineSplitter().convert(tail).reversed) {
      try {
        final row = jsonDecode(line);
        if (row is! Map) continue;
        final id = row['id'];
        if (id is! String || !ids.contains(id) || !seen.add(id)) continue;
        final title = _clean(row['thread_name']);
        if (!result.containsKey(id) && title != null) result[id] = title;
      } catch (_) {
        // An append can be incomplete while the desktop updates the index.
      }
    }
  } catch (_) {
    // Titles are optional, including on an older desktop client.
  } finally {
    index?.closeSync();
  }
  return result;
}
