import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:muxwing/model.dart';
import 'package:muxwing/connection.dart';
import 'package:muxwing/catalog.dart';
import 'package:muxwing/bridge.dart';
import 'package:muxwing/service_tier.dart';
import 'package:muxwing/windows.dart';
import 'package:muxwing/history.dart';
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
  test('旧配置默认关闭快速模式，启用后校验和 JSON 往返保留设置', () {
    final old = profile('https://example.com').toJson()..remove('fastMode');
    expect(Profile.blank().fastMode, isFalse);
    expect(Profile.from(old).fastMode, isFalse);
    for (final enabled in [false, true]) {
      final saved = Profile.from({...old, 'fastMode': enabled}).checked();
      expect(saved.fastMode, enabled);
      final encoded = jsonDecode(jsonEncode(saved));
      expect(encoded['fastMode'], enabled);
      expect(Profile.from(encoded).fastMode, enabled);
    }
  });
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
  test('仅展示服务商返回的型号，原生选项来自本机，忽略服务端额外字段', () async {
    final server = await serve((r) async {
      r.response.write(
        '{"data":[{"id":"native","base_instructions":"unsafe"},"native","bad id"]}',
      );
      await r.response.close();
    });
    final ids = await ConnectionCheck().models(base(server), 'dummy');
    expect(ids, ['native']);
    final bundled = jsonEncode({
      'models': [
        {
          'slug': 'native',
          'visibility': 'list',
          'supported_reasoning_levels': ['low', 'high'],
          'upgrade': 'missing',
          'base_instructions': 'trusted',
        },
        {'slug': 'missing', 'visibility': 'list'},
      ],
    });
    final single = ModelCatalog.build(ids, 'missing', bundled);
    expect(single.selected, 'native');
    final row = (jsonDecode(single.json)['models'] as List).single;
    expect(row['supported_reasoning_levels'], ['low', 'high']);
    expect(row['base_instructions'], 'trusted');
    expect(row.containsKey('upgrade'), isFalse);
    final multi = ModelCatalog.build(
      ['custom/v1', 'native', 'custom/v1'],
      'native',
      bundled,
    );
    expect(multi.selected, 'native');
    final rows = jsonDecode(multi.json)['models'] as List;
    expect(rows.map((r) => r['slug']), ['custom/v1', 'native']);
    expect(rows.first['supported_reasoning_levels'], isEmpty);
    expect(rows.first['base_instructions'], isEmpty);
    expect(
      () => ModelCatalog.build(['invalid id'], 'native', bundled),
      throwsA(contains('没有可用模型')),
    );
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
    test('快速档透传，明确拒绝才提示，不自动降档或回显服务商错误 responses=$responses', () async {
      final tiers = <String?>[];
      final server = await serve((r) async {
        expect(r.uri.path, responses ? '/responses' : '/chat/completions');
        final data = jsonDecode(await utf8.decoder.bind(r).join());
        expect(data['model'], 'selected');
        tiers.add(data['service_tier']);
        r.response.statusCode = 400;
        r.response.write(
          jsonEncode({
            'error': {
              'param': tiers.length == 2 ? 'model' : 'service_tier',
              'code': 'unsupported_parameter',
              'message': 'upstream-private-detail',
            },
          }),
        );
        await r.response.close();
      });
      final bridge = await LocalBridge.start(
        profile(base(server), responses: responses),
        'dummy',
        allowed: {'selected'},
      );
      addTearDown(bridge.stop);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      for (final priority in [true, true, false]) {
        final req = await client.postUrl(Uri.parse('${bridge.url}/responses'));
        req.headers.set('authorization', 'Bearer ${bridge.token}');
        req.write(
          jsonEncode({
            'model': 'selected',
            'input': 'test',
            if (priority) 'service_tier': 'priority',
          }),
        );
        final res = await req.close();
        expect(res.statusCode, 400);
        final body = await utf8.decoder.bind(res).join();
        expect(body, isNot(contains('upstream-private-detail')));
        expect(body.contains(fastRejected), tiers.length == 1);
      }
      expect(tiers, ['priority', 'priority', null]);
    });
    test('转接保留客户端选择的模型 responses=$responses', () async {
      final server = await serve((r) async {
        expect(r.uri.path, responses ? '/responses' : '/chat/completions');
        expect(r.headers.value('authorization'), 'Bearer dummy');
        final data = jsonDecode(await utf8.decoder.bind(r).join());
        expect(data['model'], 'selected');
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
      req.write('{"model":"selected","input":"test"}');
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
  test('Windows 检测与启动仅保留允许的环境变量，忽略名称大小写', () {
    const parent = {
      'SystemRoot': r'C:\Windows',
      'pAtH': r'C:\tools',
      'ProgramFiles(x86)': r'C:\Program Files (x86)',
      'LocalAppData': r'C:\Users\test\AppData\Local',
      'USERPROFILE': r'C:\Users\test',
      'Temp': r'C:\Temp',
      'https_proxy': 'http://127.0.0.1:8080',
      'SSL_CERT_FILE': r'C:\certs\ca.pem',
      'Legacy_Api_Key': 'old-key',
      'OPENAI_API_KEY': 'old-key',
      'OpenAI_Base_Url': 'https://old.invalid',
      'codex_api_key': 'old-key',
      'CoDeX_Home': 'old-home',
      'CODEX_CLI_PATH': 'old-helper',
      'MUXWING_PROVIDER_API_KEY': 'old-key',
      'MUXWING_COMPACT_RUN': 'old-run',
      'MuxWing_Token': 'old-token',
      'MUXWING_PORT': '9999',
      'NODE_OPTIONS': 'old-options',
      'UNRELATED_SECRET': 'private',
    };
    final system = WindowsHost.processEnvironment(parent);
    expect(system, {
      'SYSTEMROOT': parent['SystemRoot'],
      'PATH': parent['pAtH'],
      'PROGRAMFILES(X86)': parent['ProgramFiles(x86)'],
      'LOCALAPPDATA': parent['LocalAppData'],
      'USERPROFILE': parent['USERPROFILE'],
      'TEMP': parent['Temp'],
    });
    final client = WindowsHost.processEnvironment(parent, forClient: true);
    expect(client, {
      ...system,
      'HTTPS_PROXY': parent['https_proxy'],
      'SSL_CERT_FILE': parent['SSL_CERT_FILE'],
    });
  });
  test('Windows 全新安装用新目录，升级沿用旧数据，双目录不合并', () async {
    final base = temp().path;
    final current = path.join(base, 'MuxWing');
    final legacy = path.join(base, 'ChatGPT Switcher');
    String root() => WindowsHost.dataRoot(base);
    expect(root(), current);
    Directory(current).createSync();
    for (final name in ['Windows', 'model-cache', 'MuxWingShared']) {
      Directory(path.join(current, name)).createSync();
    }
    Directory(path.join(current, 'MuxWingShared', 'CodexHome')).createSync();
    Directory(
      path.join(current, 'Windows', uuid(), 'DesktopData'),
    ).createSync(recursive: true);
    File(path.join(current, 'compression.json')).writeAsStringSync('{}');
    final chat =
        File(path.join(legacy, 'MuxWingShared', 'CodexHome', 'history.jsonl'))
          ..createSync(recursive: true)
          ..writeAsStringSync('preserved');
    expect(root(), legacy);
    final p = profile('https://example.org/v1');
    final saved = Profile.from({...p.toJson(), 'keyID': uuid()});
    final old = WindowsHost([], directory: legacy);
    old.registry.writeAsStringSync(jsonEncode([saved]));
    old.keys.writeAsBytesSync([1, 2, 3]);
    File(path.join(current, 'Windows', 'partial')).writeAsStringSync('x');
    expect(root(), legacy);
    final host = WindowsHost(
      [],
      directory: root(),
      platform: (method, args) async {
        expect(method, 'decrypt');
        expect(args['data'], [1, 2, 3]);
        return Uint8List.fromList(
          utf8.encode(jsonEncode({old.reference(saved): 'demo-key'})),
        );
      },
    );
    final loaded = await host.call('load', {});
    expect(loaded['compressionRoot'], legacy);
    expect(await host.resolve(saved, ''), 'demo-key');
    expect(host.home(sharedWindow), chat.parent.path);
    File(path.join(current, 'profiles.json')).writeAsStringSync('[]');
    expect(root(), current);
    expect(old.keys.readAsBytesSync(), [1, 2, 3]);
    expect(chat.readAsStringSync(), 'preserved');
    expect(File(path.join(current, 'keys.dat')).existsSync(), isFalse);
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
    final p = Profile.from({
      ...profile('https://api.example.com/v1').toJson(),
      'fastMode': true,
    });
    await w.call('save', {'profile': p.toJson(), 'key': 'fake-test'});
    expect(w.registry.readAsStringSync(), isNot(contains('fake-test')));
    final other = host();
    await other.call('load', {});
    expect(other.entries[p.id]!.fastMode, isTrue);
    expect(await other.resolve(p, ''), 'fake-test');
    final old = other.entries[p.id]!;
    await other.save(Profile.from({...old.toJson(), 'name': '改名'}), p.id, '');
    expect(other.entries[p.id]!.revision, old.revision);
    expect(other.entries[p.id]!.fastMode, isTrue);
    final next = Profile.from({
      ...old.toJson(),
      'endpoint': 'https://changed.example.com',
    });
    await expectLater(other.resolve(next, ''), throwsA(contains('端点')));
    await other.save(next, p.id, 'fake-new');
    expect((await other.readKeys()).length, 1);
    expect(await other.resolve(next, ''), 'fake-new');
    final history = File(path.join(other.home(p.id), 'history.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync('preserved');
    await other.call('delete', {'id': p.id});
    expect(history.readAsStringSync(), 'preserved');
    expect(await other.readKeys(), isEmpty);
  });
  test('批量清理仅限 API 窗口，拒绝订阅和混合请求，不保留上次计划', () async {
    final host = WindowsHost(
      [],
      directory: temp().path,
      platform: (m, a) async {
        if (m == 'inspect') return {'occupied': false};
        throw m;
      },
    );
    await host.call('load', {});
    final p = profile('https://example.com');
    host.entries[p.id] = p;
    final chat = File(path.join(host.home(p.id), 'history.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync('keep');
    Future<dynamic> preview(List<String> ids) =>
        host.call('preview', {'ids': ids});
    for (final id in [official, sharedWindow, uuid()]) {
      expect(await preview([p.id]), contains(p.name));
      await expectLater(preview([id]), throwsA(contains('API 配置')));
      expect(await host.call('clear', {}), isEmpty);
      await expectLater(preview([p.id, id]), throwsA(contains('API 配置')));
      expect(await host.call('clear', {}), isEmpty);
      for (final method in ['previewDelete', 'delete']) {
        await expectLater(
          host.call(method, {'id': id}),
          throwsA(contains('配置已变化')),
        );
      }
    }
    await preview([p.id]);
    host.entries.clear();
    await expectLater(host.call('clear', {}), throwsA(contains('API 配置')));
    expect(chat.readAsStringSync(), 'keep');
  });

  test('批量核对聊天后每个配置独立校验，订阅和未确认的窗口不可删除', () async {
    final host = WindowsHost(
      [],
      directory: temp().path,
      platform: (m, a) async {
        if (m == 'inspect') return {'occupied': false};
        if (m == 'encrypt' || m == 'decrypt') return a['data'];
        throw m;
      },
    );
    await host.call('load', {});
    final ids = <String>[];
    final chats = <File>[];
    for (final name in ['甲', '乙', '丙', '保留']) {
      final p = Profile.from({
        ...profile('https://example.com').toJson(),
        'name': name,
      });
      await host.save(p, p.id, 'demo-key');
      ids.add(p.id);
      chats.add(
        File(
            path.join(
              host.home(p.id),
              'sessions',
              'rollout-2026-${uuid()}.jsonl',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync(name),
      );
    }
    Future<dynamic> check(List<String> batch) =>
        host.call('previewDelete', {'ids': batch});
    for (final bad in [official, sharedWindow, ids.first, uuid()]) {
      await expectLater(check([ids.first, bad]), throwsA(contains('配置已变化')));
    }
    final batch = ids.take(3).toList();
    final denied = await check(batch);
    await expectLater(
      host.call('delete', {'id': ids.last, 'chatToken': denied['token']}),
      throwsA(contains('重新核对')),
    );
    final plan = await check(batch);
    expect(plan['count'], 3);
    Future<dynamic> remove(int i) =>
        host.call('delete', {'id': ids[i], 'chatToken': plan['token']});
    chats[1].writeAsStringSync('已变化的记录');
    await remove(0);
    await expectLater(remove(1), throwsA(changed));
    await remove(2);
    await expectLater(remove(1), throwsA(contains('重新核对')));
    expect(chats.map((f) => f.existsSync()), [false, true, false, true]);
    expect(host.entries.keys, [ids[1], ids.last]);
    expect(await host.readKeys(), hasLength(2));
  });
  test('删除配置时只清理已核对的窗口，拒绝错配、占用、记录变化及重复请求', () async {
    var occupied = false;
    final host = WindowsHost(
      [],
      directory: temp().path,
      platform: (m, a) async {
        if (m == 'inspect') return {'occupied': occupied};
        if (m == 'encrypt' || m == 'decrypt') return a['data'];
        throw m;
      },
    );
    await host.call('load', {});
    final p = profile('https://example.com');
    final other = Profile.from({...p.toJson(), 'id': uuid(), 'name': '保留'});
    for (final item in [p, other]) {
      await host.save(item, item.id, 'demo-key');
    }
    File record(String id) =>
        File(
            path.join(
              host.home(id),
              'archived_sessions',
              'rollout-2026-${uuid()}.jsonl',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('sample');
    final kept = record(other.id), shared = record(sharedWindow);
    Future<Json> preview(int count) async {
      final plan = await host.call('previewDelete', {'id': p.id});
      expect(plan['count'], count);
      return {'id': p.id, 'chatToken': plan['token']};
    }

    final empty = await preview(0);
    final chat = record(p.id);
    await expectLater(host.call('delete', empty), throwsA(changed));
    final mismatch = await preview(1);
    await expectLater(
      host.call('delete', {...mismatch, 'id': other.id}),
      throwsA(contains('重新核对')),
    );
    await expectLater(host.call('delete', mismatch), throwsA(contains('重新核对')));
    final busy = await preview(1);
    occupied = true;
    await expectLater(host.call('delete', busy), throwsA(contains('退出')));
    occupied = false;
    final changedPlan = await preview(1);
    chat.writeAsStringSync('modified chat');
    await expectLater(host.call('delete', changedPlan), throwsA(changed));
    expect(host.entries, hasLength(2));
    expect(await host.readKeys(), hasLength(2));
    expect(chat.existsSync(), isTrue);
    final project = File(path.join(host.home(p.id), 'config.toml'))
      ..writeAsStringSync('keep');
    final String folder = await host.call('delete', await preview(1));
    expect(path.basename(folder), startsWith('MuxWing 聊天记录-'));
    expect(chat.existsSync(), isFalse);
    expect(
      File(
        path.join(folder, 'archived_sessions', path.basename(chat.path)),
      ).readAsStringSync(),
      'modified chat',
    );
    expect(host.entries.keys, [other.id]);
    expect(await host.readKeys(), hasLength(1));
    expect(project.readAsStringSync(), 'keep');
    expect(kept.existsSync(), isTrue);
    expect(shared.existsSync(), isTrue);
  });
  test('只更新托管提供商，保留项目设置', () {
    final p = profile('https://test.example.com');
    final cfg = renderConfig(
      p,
      p.url,
      '# ChatGPT Switcher\nmodel_catalog_json = "old.json"\nmodel = "old"\n[model_providers.OpenAI]\nbase_url = "old"\n[projects.local]\ntrust_level = "trusted"',
      model: 'new-id',
      catalogPath: r'C:\user data\muxwing-models.json',
    );
    expect(cfg, startsWith('# MuxWing\n'));
    expect(cfg, isNot(contains('ChatGPT Switcher')));
    expect(
      renderConfig(
        p,
        p.url,
        cfg,
        model: 'new-id',
        catalogPath: r'C:\user data\muxwing-models.json',
      ),
      cfg,
    );
    expect(cfg, contains('[projects.local]'));
    expect(p.bridge, isFalse);
    expect(cfg, contains('model = "new-id"'));
    expect(
      cfg,
      contains(r'model_catalog_json = "C:\\user data\\muxwing-models.json"'),
    );
    expect(cfg, isNot(contains('test-id')));
    expect(cfg, isNot(contains('old')));
    expect(
      () => renderConfig(
        p,
        'https://untrusted.invalid',
        '',
        model: 'new-id',
        catalogPath: 'demo.json',
      ),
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
