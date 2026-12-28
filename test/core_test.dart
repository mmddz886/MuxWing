import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:md_codex_switcher/model.dart';
import 'package:md_codex_switcher/connection.dart';
import 'package:md_codex_switcher/bridge.dart';
import 'package:md_codex_switcher/windows.dart';
import 'package:md_codex_switcher/history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

Profile profile(String url, {bool responses = true}) => Profile(
  id: uuid(),
  revision: uuid(),
  name: '测试',
  url: url,
  model: 'test-id',
  responses: responses,
);
Future<HttpServer> serve(void Function(HttpRequest r) handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen(handler);
  return server;
}

String base(HttpServer server) => 'http://127.0.0.1:${server.port}';
Directory temp() {
  final dir = Directory.systemTemp.createTempSync().resolveSymbolicLinksSync();
  addTearDown(() => Directory(dir).deleteSync(recursive: true));
  return Directory(dir);
}

void main() {
  test('地址规范化与密钥遮盖', () {
    expect(
      endpoint(' HTTPS://A.com/tenant/v2/responses/ '),
      'https://a.com/tenant/v2',
    );
    expect(endpoint('http://[::1]:1234/models'), 'http://[::1]:1234');
    for (final url in [
      'http://a.com',
      'https://u:p@a.com',
      'https://x.com?key=y',
      'https://host:0',
      'https://x.com/%2e%2e/test',
      'https://x.com/../v1',
      'https://host/#a',
      'https://a.com/"',
    ]) {
      expect(() => endpoint(url), throwsA(isA<String>()));
    }
    expect(mask('ab'), '********');
    expect(mask('demo-1234-abcdef'), 'demo********cdef');
  });
  test('根路径 404 回退后，获取到任意模型就成功', () async {
    final paths = <String>[];
    final server = await serve((r) {
      paths.add(r.uri.path);
      expect(r.method, 'GET');
      expect(r.headers.value('authorization'), 'Bearer dummy');
      if (r.uri.path == '/models') {
        r.response.statusCode = 404;
      } else {
        r.response.write('{"data":[{"id":"other-model"}]}');
      }
      r.response.close();
    });
    expect(
      await ConnectionCheck().run(base(server), 'dummy'),
      contains('连接成功'),
    );
    expect(paths, ['/models', '/v1/models']);
  });
  test('只读查询返回的有效模型，兼容常见列表格式并去重', () async {
    final fixtures = <Object>[
      {
        'data': [
          {'id': 'a'},
          {'id': 'a'},
          {'id': '  ', 'name': 'b'},
          null,
          {},
          3,
        ],
      },
      {
        'models': [
          {'slug': 'a'},
          {'name': 'b'},
        ],
      },
      ['a', ' b ', ' ', 'b'],
    ];
    final server = await serve((r) async {
      expect(r.method, 'GET');
      expect(r.uri.path, '/tenant/v1/models');
      expect(r.headers.value('accept'), 'application/json');
      expect(await utf8.decoder.bind(r).join(), isEmpty);
      r.response.write(jsonEncode(fixtures.removeAt(0)));
      await r.response.close();
    });
    for (var i = 0; i < 3; i++) {
      expect(
        await ConnectionCheck().run('${base(server)}/tenant/v1', 'dummy'),
        '连接成功，已获取 2 个模型。',
      );
    }
    expect(fixtures, isEmpty);
  });
  test('空列表、无效内容及带错误的响应均不算连接成功', () async {
    final fixtures = [
      '{"data":[]}',
      '[{},null,"  ",{"id":" "}]',
      '{"error":"failed","data":[{"id":"a"}]}',
      '<html>Login</html>',
    ];
    final server = await serve((r) async {
      expect(r.method, 'GET');
      expect(r.uri.path, '/v1/models');
      r.response.write(fixtures.removeAt(0));
      await r.response.close();
    });
    for (var i = 0; i < 4; i++) {
      await expectLater(
        ConnectionCheck().run('${base(server)}/v1', 'dummy'),
        throwsA(contains('模型')),
      );
    }
    expect(fixtures, isEmpty);
  });
  for (final code in [302, 401, 403, 429]) {
    test('HTTP $code 不跳转或重试', () async {
      var n = 0;
      final server = await serve((r) {
        n++;
        r.response.statusCode = code;
        r.response.headers.set('location', '/secret');
        r.response.write('dummy');
        r.response.close();
      });
      await expectLater(
        ConnectionCheck().run(base(server), 'dummy'),
        throwsA(isNot(contains('dummy'))),
      );
      expect(n, 1);
    });
  }
  for (final responses in [true, false]) {
    test('固定模型转接 responses=$responses', () async {
      final server = await serve((r) async {
        expect(r.uri.path, responses ? '/responses' : '/chat/completions');
        expect(r.headers.value('authorization'), 'Bearer dummy');
        final data = jsonDecode(await utf8.decoder.bind(r).join());
        expect(data['model'], 'test-id');
        if (responses) {
          r.response.headers.contentType = ContentType('text', 'event-stream');
          r.response.write(
            'data: {"type":"response.output_text.delta","delta":"OK"}\n\ndata: {"type":"response.completed","response":{"status":"completed"}}\n\n',
          );
        } else {
          r.response.write('{"choices":[{"message":{"content":"OK"}}]}');
        }
        await r.response.close();
      });
      final p = profile(base(server), responses: responses);
      final bridge = await LocalBridge.start(p, 'dummy');
      addTearDown(bridge.stop);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final denied = await (await client.getUrl(
        Uri.parse('${bridge.url}/models'),
      )).close();
      expect(denied.statusCode, 401);
      await denied.drain<void>();
      final req = await client.postUrl(Uri.parse('${bridge.url}/responses'));
      req.headers.set('authorization', 'Bearer ${bridge.token}');
      req.write('{"model":"old","input":"test"}');
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(
        await utf8.decoder.bind(res).join(),
        contains('response.completed'),
      );
    });
  }
  test('命名空间、工具调用与自定义工具输出往返', () {
    final chat = ChatAdapter();
    final payload = chat.encode({
      'model': 'test',
      'input': [
        {'role': 'user', 'content': 'hello'},
        {
          'type': 'custom_tool_call',
          'name': 'echo',
          'namespace': 'tools',
          'call_id': '1',
          'input': 'hi',
        },
        {'type': 'custom_tool_call_output', 'call_id': '1', 'output': 'ok'},
      ],
      'tools': [
        {
          'type': 'namespace',
          'name': 'tools',
          'tools': [
            {'type': 'custom', 'name': 'echo'},
          ],
        },
      ],
    });
    expect(payload['messages'][2]['role'], 'tool');
    final events = chat.events({
      'choices': [
        {
          'message': {
            'tool_calls': [
              {
                'function': {
                  'name': 'tools__echo',
                  'arguments': '{"input":"yes"}',
                },
              },
            ],
          },
        },
      ],
    });
    expect(events, contains('"namespace":"tools"'));
    expect(events, contains('"input":"yes"'));
  });
  test('Windows 配置、端点绑定、轮换、重启加载及删除', () async {
    final dir = temp();
    Future<dynamic> fake(String m, Json a) async {
      if (m == 'inspect') return {};
      if (m == 'encrypt' || m == 'decrypt') {
        return Uint8List.fromList((a['data'] as Uint8List).reversed.toList());
      }
      throw m;
    }

    WindowsHost host() => WindowsHost([], platform: fake, directory: dir.path);
    final w = host();
    await w.call('load', {});
    final p = profile('https://api.example.com/v1');
    await w.call('save', {'profile': p.toJson(), 'key': 'fake-test'});
    expect(w.registry.readAsStringSync(), isNot(contains('fake-test')));
    final other = host();
    await other.call('load', {});
    expect(await other.resolve(p, ''), 'fake-test');
    final old = other.entries[p.id]!;
    await other.save(Profile.from({...old.toJson(), 'name': '改名'}), p.id, '');
    expect(other.entries[p.id]!.revision, old.revision);
    final next = Profile.from({
      ...old.toJson(),
      'endpoint': 'https://changed.example.com',
    });
    await expectLater(other.resolve(next, ''), throwsA(contains('端点')));
    await other.save(next, p.id, 'fake-new');
    expect((await other.readKeys()).length, 1);
    expect(await other.resolve(next, ''), 'fake-new');
    await other.call('delete', {'id': p.id});
    expect(await other.readKeys(), isEmpty);
  });
  test('只更新托管提供商，保留项目设置', () {
    final p = profile('https://test.example.com');
    final cfg = renderConfig(
      p,
      'http://127.0.0.1:1122/v1',
      'model = "old"\n[model_providers.OpenAI]\nbase_url = "old"\n[projects.local]\ntrust_level = "trusted"',
    );
    expect(cfg, contains('[projects.local]'));
    expect(cfg, contains('test-id'));
    expect(cfg, isNot(contains('old')));
    expect(
      () => renderConfig(p, 'https://untrusted.invalid', ''),
      throwsA(isA<String>()),
    );
  });
  test('只复制未归档会话，按 ID 去重，项目与原消息不变', () async {
    final dir = temp(), id = uuid();
    final src = path.join(dir.path, 'src'), dst = path.join(dir.path, 'dst');
    final rel = path.join(
      'sessions',
      '2026',
      '12',
      '28',
      'rollout-2026-12-28T11-22-33-$id.jsonl',
    );
    final f = File(path.join(src, rel))..createSync(recursive: true);
    f.writeAsStringSync(
      '{"type":"session_meta","payload":{"id":"$id","model_provider":"test"}}\n{"type":"response_item","payload":{"text":"test"}}\n',
    );
    await importSessions(src, dst, () async {});
    expect(await importSessions(src, dst, () async {}), contains('新增 0'));
    expect(f.readAsStringSync(), isNot(contains('OpenAI')));
    expect(File(path.join(dst, rel)).readAsStringSync(), contains('OpenAI'));
  });
  test('清理计划变化、失败回滚、备份及项目保留', () async {
    final dir = temp(), id = uuid();
    final f = File(
      path.join(dir.path, 'archived_sessions', 'rollout-2026-$id.jsonl.zst'),
    )..createSync(recursive: true);
    final db = sqlite3.open(path.join(dir.path, 'state_5.sqlite'));
    addTearDown(db.dispose);
    db.execute(
      "CREATE TABLE threads(id TEXT);INSERT INTO threads VALUES ('$id');CREATE TABLE projects(name TEXT);INSERT INTO projects VALUES ('keep')",
    );
    final old = HistoryPlan.preview('test', dir.path);
    expect(old.count, 1);
    f.writeAsStringSync('change');
    await expectLater(old.clear(() async {}), throwsA(changed));
    final plan = HistoryPlan.preview('test', dir.path);
    var n = 0;
    await expectLater(
      plan.clear(() async {
        if (++n == 3) throw 'busy';
      }),
      throwsA('busy'),
    );
    expect(f.existsSync(), isTrue);
    expect(db.select('SELECT * FROM threads').length, 1);
    final backup = await HistoryPlan.preview(
      'test',
      dir.path,
    ).clear(() async {});
    expect(File(path.join(backup!, '聊天索引.sqlite')).existsSync(), isTrue);
    expect(f.existsSync(), isFalse);
    expect(db.select('SELECT * FROM projects').length, 1);
    expect(db.select('SELECT * FROM threads'), isEmpty);
  });
  test('队列、异常版本和目录链接阻止清理', () {
    final dir = temp();
    final queue = sqlite3.open(path.join(dir.path, 'queue_1.sqlite'));
    queue.execute(
      'CREATE TABLE queued_items(id INTEGER);INSERT INTO queued_items VALUES (1)',
    );
    queue.dispose();
    expect(
      () => HistoryPlan.preview('test', dir.path),
      throwsA(contains('排队')),
    );
    File(path.join(dir.path, 'state_6.sqlite')).createSync();
    expect(() => HistoryPlan.preview('test', dir.path), throwsA(unsafe));
    if (!Platform.isWindows) {
      final link = Link(path.join(dir.path, 'sessions'))..createSync(dir.path);
      expect(() => checkPath(link.path), throwsA(unsafe));
    }
  });
}
