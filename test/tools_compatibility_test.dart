import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/history.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';
import 'package:muxwing/speed_test.dart';
import 'package:muxwing/usage.dart';
import 'package:muxwing/windows.dart';

String tempRoot() {
  final dir = Directory.systemTemp.createTempSync().resolveSymbolicLinksSync();
  addTearDown(() => Directory(dir).deleteSync(recursive: true));
  return dir;
}

void main() {
  test('Windows 旧图标可迁移，旧版逐项压缩仅保留在原配置中', () async {
    final a = tempRoot(), b = tempRoot();
    final original = Profile(
      id: uuid(),
      revision: uuid(),
      url: 'https://example.invalid',
      name: '一号',
      compact: const CompactOptions(threshold: 33, resume: true),
    );
    final rows = [
      for (final icon in ['/', '\\'])
        {
          ...original.toJson(),
          'icon': icon,
          'name': '图标$icon',
          'id': uuid(),
          'compact': {...original.compact!.toJson(), 'overlay': false},
        },
    ];
    File('$a/profiles.json').writeAsStringSync(jsonEncode(rows));
    Future<WindowsHost> open(String root) async {
      final h = WindowsHost(
        [],
        directory: root,
        platform: (m, a) async => a['data'],
      );
      await h.call('load', {});
      return h;
    }

    final h = await open(a);
    final data = await ProfileBackup([
      for (final p in h.entries.values) BackupRow(p, const ProfileTag()),
    ]).encode();
    expect(utf8.decode(data), isNot(contains('"compact"')));
    final backup = await ProfileBackup.decode(ProfileBackup.envelope(data));
    expect(jsonDecode(h.registry.readAsStringSync()), rows);
    final n = await open(b);
    await n.call('restore', {
      'rows': backup.rows.map((r) => r.restore()).toList(),
    });
    final after = await open(b);
    expect(after.entries.values.map((p) => p.icon), ['/', '\\']);
    for (final row in jsonDecode(after.registry.readAsStringSync())) {
      expect(row.containsKey('compact'), isFalse);
    }
  });
  final now = DateTime.now(), date = DateTime(now.year, now.month, now.day);
  String line(String type, Map payload, [DateTime? at]) =>
      '${jsonEncode({'type': type, 'timestamp': (at ?? now).toUtc().toIso8601String(), 'payload': payload})}\n';
  String usage(String thread, String id) => line('token_usage_record', {
    'thread_id': thread,
    'response_id': id,
    'model': 'test',
    'usage': {'input_tokens': 1000, 'output_tokens': 50},
  });
  String count(int n, [DateTime? at]) => line('event_msg', {
    'type': 'token_count',
    'info': {
      'total_token_usage': {
        'input_tokens': n,
        'cached_input_tokens': n ~/ 2,
        'output_tokens': n ~/ 10,
      },
    },
  }, at);
  String home(String base, String id) => '$base/Windows/$id/CodexHome';
  File log(String base, String id, String thread) => File(
    '${home(base, id)}/sessions/2026/01/01/rollout-2026-01-01T01-00-00-$thread.jsonl',
  );
  test('导入聊天后源窗口计费，目标仅计新请求，与扫描顺序无关', () async {
    final base = tempRoot(),
        src = uuid(),
        dst = uuid(),
        thread = uuid().toLowerCase();
    Directory(home(base, dst)).createSync(recursive: true);
    final text =
        line('session_meta', {'id': thread}) +
        line('event_msg', {'type': 'user_message', 'message': 'demo'}) +
        usage(thread, 'r1');
    final f = log(base, src, thread)
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    expect(
      await importSessions(home(base, src), home(base, dst), () async {}),
      contains('新增 1'),
    );
    log(
      base,
      dst,
      thread,
    ).writeAsStringSync(usage(thread, 'r2'), mode: FileMode.append);
    expect(f.readAsStringSync(), text);
    for (final ids in [
      [src, dst],
      [dst, src],
    ]) {
      final rows = (await UsageReport.scan(
        base,
        ids,
        DateTime.now(),
      )).since(date);
      for (final id in ids) {
        expect(rows[(window: id, model: 'test')]?.requests, 1);
      }
    }
  });
  test('旧版重复副本无法定位来源时只汇总一次，不分给任一窗口', () async {
    final base = tempRoot(), src = uuid(), dst = uuid(), thread = uuid();
    for (final id in [src, dst]) {
      log(base, id, thread)
        ..createSync(recursive: true)
        ..writeAsStringSync(usage(thread, 'r1'));
    }
    for (final ids in [
      [src, dst],
      [dst, src],
    ]) {
      final rows = (await UsageReport.scan(
        base,
        ids,
        DateTime.now(),
      )).since(date);
      expect(rows.values.single.tokens, 1050);
      expect(ids, isNot(contains(rows.keys.single.window)));
    }
  });
  test('旧用量按增量跨天计算，跳过重复累计值与现代记录对应的事件', () async {
    final base = tempRoot(), id = uuid(), thread = uuid();
    log(base, id, thread)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        line('turn_context', {'model': 'test'}) +
            count(100, date.subtract(const Duration(minutes: 2))) +
            count(150) +
            count(150),
      );
    final before = (await UsageReport.scan(base, [
      id,
    ], DateTime.now())).since(date).values.single;
    expect(before.tokens, 55);
    expect(before.cached, 25);
    expect(before.requests, 1);
    log(base, id, thread).writeAsStringSync(
      usage(thread, 'r') + count(1150),
      mode: FileMode.append,
    );
    final result = (await UsageReport.scan(base, [
      id,
    ], DateTime.now())).since(date);
    expect(result.values.single.tokens, 1105);
  });
  for (final responses in [true, false]) {
    test('测速拒绝未完成或被截断的响应，流式和普通响应，Responses=$responses', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var stream = false;
      server.listen((req) async {
        await req.drain<void>();
        final resp = req.response;
        if (stream) {
          resp.headers.contentType = ContentType('text', 'event-stream');
          if (responses) {
            resp.writeln(
              'data: {"type":"response.output_text.delta","delta":"1"}\n',
            );
            resp.writeln(
              'data: {"type":"response.incomplete","response":{"status":"incomplete"}}\n',
            );
          } else {
            resp.writeln(
              'data: {"choices":[{"delta":{"content":"1"},"finish_reason":"length"}]}\n',
            );
          }
          resp.writeln('data: [DONE]\n');
        } else {
          resp.headers.contentType = ContentType.json;
          resp.writeln(
            responses
                ? '{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"content":[{"text":"1"}]}]}'
                : '{"choices":[{"message":{"content":"1"},"finish_reason":"content_filter"}]}',
          );
        }
        await resp.close();
      });
      for (final s in [false, true]) {
        stream = s;
        final p = Profile(
          id: uuid(),
          name: 'demo',
          revision: uuid(),
          url: 'http://127.0.0.1:${server.port}',
          responses: responses,
        );
        await expectLater(
          SpeedTest().run(p, 'synthetic', 'test'),
          throwsA(isA<String>()),
        );
      }
    });
  }
}
