import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/session_titles.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory root;
  setUp(() {
    final temporary = Directory.systemTemp.createTempSync('muxwing-titles-');
    root = Directory(temporary.resolveSymbolicLinksSync());
  });
  tearDown(() => root.deleteSync(recursive: true));

  Database database(String home) {
    Directory(home).createSync(recursive: true);
    return sqlite3.open('$home/state_5.sqlite')..execute(
      'CREATE TABLE threads (id TEXT PRIMARY KEY, name TEXT, title TEXT)',
    );
  }

  test(
    'sidebar names stay scoped to their window and refresh after a rename',
    () async {
      final first = database('${root.path}/first');
      final second = database('${root.path}/second');
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      first.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'same-id',
        '评估默认配置的合理性',
        'full original message',
      ]);
      second.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'same-id',
        '另一个窗口的聊天',
        'other original message',
      ]);
      expect(await readSessionTitles('${root.path}/first', ['same-id']), {
        'same-id': '评估默认配置的合理性',
      });
      expect(await readSessionTitles('${root.path}/second', ['same-id']), {
        'same-id': '另一个窗口的聊天',
      });
      first.execute('UPDATE threads SET name=? WHERE id=?', [
        '新的聊天名称',
        'same-id',
      ]);
      expect(await readSessionTitles('${root.path}/first', ['same-id']), {
        'same-id': '新的聊天名称',
      });
    },
  );

  test(
    'only requested ids are queried and display names are normalized',
    () async {
      final db = database(root.path);
      addTearDown(db.dispose);
      db.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        "id' OR 1=1 --",
        '\n  标题\t \u202e名称\u0000  ',
        'private body',
      ]);
      db.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'other',
        'other name',
        'private body',
      ]);
      db.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'empty',
        ' \n ',
        'private body',
      ]);
      db.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'long',
        '字' * 300,
        'private body',
      ]);
      final titles = await readSessionTitles(root.path, [
        "id' OR 1=1 --",
        'empty',
        'long',
      ]);
      expect(titles["id' OR 1=1 --"], '标题 名称');
      expect(titles.containsKey('other'), isFalse);
      expect(titles.containsKey('empty'), isFalse);
      expect(titles['long']!.runes.length, 241);
      expect(titles['long'], endsWith('…'));
    },
  );

  test(
    'index fallback uses the latest sidebar name without reading message title',
    () async {
      final db = sqlite3.open('${root.path}/state_5.sqlite');
      db.execute('CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT)');
      db.execute('INSERT INTO threads VALUES (?, ?)', [
        'chat',
        'private first message',
      ]);
      db.dispose();
      File('${root.path}/session_index.jsonl').writeAsStringSync(
        [
          jsonEncode({'id': 'chat', 'thread_name': '旧名字'}),
          jsonEncode({'id': 'chat', 'thread_name': '最新名字'}),
          '{incomplete',
        ].join('\n'),
      );
      expect(await readSessionTitles(root.path, ['chat']), {'chat': '最新名字'});
      File('${root.path}/session_index.jsonl').deleteSync();
      expect(await readSessionTitles(root.path, ['chat']), isEmpty);
    },
  );

  test(
    'missing or corrupt files return no names without creating a database',
    () async {
      expect(await readSessionTitles(root.path, ['chat']), isEmpty);
      expect(File('${root.path}/state_5.sqlite').existsSync(), isFalse);
      File('${root.path}/state_5.sqlite').writeAsStringSync('not sqlite');
      expect(await readSessionTitles(root.path, ['chat']), isEmpty);
      expect(
        File('${root.path}/state_5.sqlite').readAsStringSync(),
        'not sqlite',
      );
    },
  );

  test(
    'database links and linked parent directories are not followed',
    () async {
      final real = '${root.path}/real';
      final db = database(real);
      db.execute('INSERT INTO threads VALUES (?, ?, ?)', [
        'chat',
        'private name',
        'private body',
      ]);
      db.dispose();
      final linkedHome = '${root.path}/linked-home';
      Link(linkedHome).createSync(real);
      expect(await readSessionTitles(linkedHome, ['chat']), isEmpty);
      final window = Directory('${root.path}/window')..createSync();
      Link('${window.path}/state_5.sqlite').createSync('$real/state_5.sqlite');
      expect(await readSessionTitles(window.path, ['chat']), isEmpty);
    },
    skip: Platform.isWindows,
  );
}
