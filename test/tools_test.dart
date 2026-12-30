import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';
import 'package:muxwing/speed_test.dart';
import 'package:muxwing/usage.dart';
import 'package:muxwing/windows.dart';
import 'package:path/path.dart' as path;

String tempRoot() {
  final root = Directory.systemTemp.createTempSync().resolveSymbolicLinksSync();
  addTearDown(() => Directory(root).deleteSync(recursive: true));
  return root;
}

Profile sample(
  String name, {
  String url = 'https://example.invalid/v1',
  bool responses = true,
}) => Profile(
  id: uuid(),
  name: name,
  revision: uuid(),
  keyID: uuid(),
  url: url,
  responses: responses,
  icon: '🌱',
);
void main() {
  const demo = 'demo-secret-for-test';
  final original = sample('开发');
  const tag = ProfileTag(
    group: '工作',
    favorite: true,
    paused: true,
    wanted: ['demo-model'],
  );
  final backup = ProfileBackup([BackupRow(original, tag, demo)]);
  test('旧版未加密备份不含密钥或其索引，恢复使用新窗口 ID', () async {
    final plain = await backup.encode();
    final text = utf8.decode(plain);
    expect(text, isNot(contains(demo)));
    expect(text, isNot(contains(original.keyID!)));
    final data = ProfileBackup.envelope(plain);
    final restored = await ProfileBackup.decode(data);
    final row = restored.rows.single;
    expect(row.profile.id, isNot(original.id));
    expect(row.profile.hasKey, isFalse);
    expect(row.profile.icon, original.icon);
    expect(row.tag.toJson(), tag.toJson());
    expect(data.containsKey('compression'), isFalse);
    data['rows'][0]['key'] = demo;
    await expectLater(ProfileBackup.decode(data), throwsA(contains('明文')));
  });
  test('旧恢复点只含压缩设置时没有可恢复项，空分组仍能独立恢复', () async {
    final legacy = <String, dynamic>{
      'format': ProfileBackup.format,
      'rows': [],
      'compression': {'enabled': true, 'threshold': 50, 'resume': true},
    };
    await expectLater(
      ProfileBackup.decode(legacy, local: true),
      throwsA(contains('没有可恢复的配置或空分组')),
    );
    legacy['emptyGroups'] = ['工作'];
    final groups = await ProfileBackup.decode(legacy, local: true);
    expect(groups.emptyGroups, ['工作']);
    final data = ProfileBackup.envelope(await groups.encode(local: true));
    expect(data.containsKey('compression'), isFalse);
  });
  test('经确认的明文备份可免密回读，不能用作自动恢复点', () async {
    final bytes = await backup.encode(includePlaintextKeys: true);
    expect(utf8.decode(bytes), isNot(contains(original.keyID!)));
    final data = ProfileBackup.envelope(bytes);
    expect(data['format'], ProfileBackup.plaintextFormat);
    final restored = await ProfileBackup.decode(data);
    expect(restored.rows.single.key, demo);
    expect(restored.rows.single.tag.toJson(), tag.toJson());
    expect(restored.rows.single.profile.id, isNot(original.id));
    expect(
      () => ProfileBackup.envelope(bytes, local: true),
      throwsA(isA<String>()),
    );
    await expectLater(
      ProfileBackup.decode(data, local: true),
      throwsA(isA<String>()),
    );
    await expectLater(
      backup.encode(local: true, includePlaintextKeys: true),
      throwsA(contains('恢复点')),
    );
    await expectLater(
      backup.encode(password: 'example-password', includePlaintextKeys: true),
      throwsArgumentError,
    );
    final local = await backup.encode(local: true);
    expect(utf8.decode(local), isNot(contains(demo)));
    data['rows'][0]['key'] = 'invalid key';
    await expectLater(ProfileBackup.decode(data), throwsA(contains('API Key')));
  });
  test('拒绝外部图标、伪造的 PNG 和重复配置', () async {
    final data = ProfileBackup.envelope(await backup.encode());
    final rows = data['rows'] as List;
    for (final icon in ['file:///external.png', 'data:image/png;base64,AAAA']) {
      rows.first['profile']['icon'] = icon;
      await expectLater(ProfileBackup.decode(data), throwsA(contains('图标')));
    }
    rows.first['profile']['icon'] = '开';
    rows.add(rows.first);
    await expectLater(ProfileBackup.decode(data), throwsA(contains('重名')));
  });
  test('密码备份可回读，密码错误时不解锁', () async {
    const password = 'local-test-password';
    final encrypted = await backup.encode(password: password);
    expect(utf8.decode(encrypted), isNot(contains(demo)));
    final data = ProfileBackup.envelope(encrypted);
    final restored = await ProfileBackup.decode(data, password: password);
    expect(restored.rows.single.key, demo);
    await expectLater(
      ProfileBackup.decode(data, password: 'wrong-password'),
      throwsA(contains('密码错误')),
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
  test('Windows 批量恢复不覆盖原配置，冲突时整批拒绝', () async {
    final root = tempRoot();
    Future<WindowsHost> open() async {
      final h = WindowsHost(
        [],
        directory: root,
        platform: (m, a) async => a['data'],
      );
      await h.call('load', {});
      return h;
    }

    final h = await open();
    await h.save(original, original.id, 'existing');
    final before = h.registry.readAsBytesSync(),
        keys = h.keys.readAsBytesSync();
    final b = BackupRow(sample('新配置'), tag, demo),
        c = BackupRow(sample('独立'), tag);
    await expectLater(
      h.call('restore', {
        'rows': [b.restore(), backup.rows.first.restore()],
      }),
      throwsA(contains('存在')),
    );
    expect(h.registry.readAsBytesSync(), before);
    expect(h.keys.readAsBytesSync(), keys);
    await h.call('restore', {
      'rows': [b.restore(), c.restore()],
    });
    final now = await open();
    expect(await now.resolve(original, ''), 'existing');
    expect(await now.resolve(b.profile, ''), demo);
    expect(now.entries[c.profile.id]!.hasKey, false);
    expect(now.registry.readAsStringSync(), isNot(contains(demo)));
  });
  test('Windows 恢复时加密失败，原密钥、登记文件和窗口目录不变', () async {
    final root = tempRoot();
    var blocked = false;
    final h = WindowsHost(
      [],
      directory: root,
      platform: (m, a) async {
        if (blocked && m == 'encrypt') throw '模拟加密失败';
        return a['data'];
      },
    );
    await h.call('load', {});
    await h.save(original, original.id, 'existing');
    final before = h.registry.readAsBytesSync(),
        keys = h.keys.readAsBytesSync();
    final chat = File(path.join(h.home(original.id), 'history.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync('local');
    blocked = true;
    await expectLater(
      h.call('restore', {
        'rows': [BackupRow(sample('新配置'), tag, demo).restore()],
      }),
      throwsA(contains('加密失败')),
    );
    expect(h.registry.readAsBytesSync(), before);
    expect(h.keys.readAsBytesSync(), keys);
    expect(h.entries.keys, [original.id]);
    expect(chat.readAsStringSync(), 'local');
  });
  test('分组保留收藏与停用，拒绝覆盖外部修改', () {
    final root = tempRoot();
    final a = Organizer()..load(root), b = Organizer()..load(root);
    a.save(root, {original.id: tag});
    expect(
      () => b.save(root, {original.id: const ProfileTag()}),
      throwsA(contains('变化')),
    );
    b.load(root);
    expect(b[original.id].toJson(), tag.toJson());
  });
  test('跨组拖动拒绝覆盖外部排序，写入分组失败时回滚本次排序', () {
    final root = tempRoot();
    final order = File(path.join(root, 'profile-order.json'));
    final org = Organizer()..load(root);
    org.save(root, {original.id: tag});
    final list = [original, sample('个人')];
    org.orderedProfiles(root, list);
    final external = jsonEncode([original.id]);
    order.writeAsStringSync(external);
    void move(String name) => org.saveOrder(
      root,
      list.reversed.toList(),
      changes: {original.id: tag.change(group: name)},
    );
    expect(() => move('个人'), throwsA(contains('变化')));
    expect(order.readAsStringSync(), external);
    org.orderedProfiles(root, list);
    expect(() => move('不可用\n名称'), throwsA(contains('无效')));
    expect(order.readAsStringSync(), external);
    org.load(root);
    expect(org[original.id].toJson(), tag.toJson());
  });

  test('恢复按拖动后的组序追加新组，跳过未选择的组', () async {
    final root = tempRoot();
    final org = Organizer()..load(root);
    org.save(root, {}, groups: ['已有']);
    final source = ProfileBackup(
      [
        BackupRow(original, tag, null),
        BackupRow(sample('写作'), const ProfileTag(group: '个人'), null),
      ],
      emptyGroups: ['空组'],
      groupOrder: ['个人', '空组', '工作'],
    );
    final restored = await ProfileBackup.decode(
      ProfileBackup.envelope(await source.encode()),
    );
    await commitRestore(
      root: root,
      organizer: org,
      rows: restored.rows,
      groupOrder: restored.groupOrder,
      backend: (m, a) async => null,
    );
    org.load(root);
    expect(org.names, ['已有', '个人', '工作']);
  });

  test('旧分组不自动改写，移动保留扩展字段和模型，空组可单独备份与恢复', () async {
    final root = tempRoot();
    final file = File(path.join(root, 'profile-groups.json'));
    final old = jsonEncode({
      original.id: {...tag.toJson(), 'extra': '旧版数据'},
    });
    file.writeAsStringSync(old);
    final org = Organizer()..load(root);
    expect(file.readAsStringSync(), old);
    expect(org[original.id].group, '工作');
    org.save(
      root,
      {original.id: org[original.id].change(group: '')},
      groups: ['工作', '空组'],
    );
    org.load(root);
    expect(org[original.id].toJson(), tag.change(group: '').toJson());
    final data = jsonDecode(file.readAsStringSync()) as Map;
    expect(data[original.id]['extra'], '旧版数据');
    // Each entry remains readable as a tag by previous releases.
    for (final value in data.values) {
      ProfileTag.from(value);
    }
    expect(org.names, ['工作', '空组']);
    final bytes = await ProfileBackup([], emptyGroups: org.names).encode();
    final restored = await ProfileBackup.decode(ProfileBackup.envelope(bytes));
    final dest = tempRoot();
    final other = Organizer()..load(dest);
    other.save(dest, {original.id: tag}, groups: ['已有', '工作']);
    await commitRestore(
      root: dest,
      organizer: other,
      rows: restored.rows,
      emptyGroups: restored.emptyGroups,
      backend: (m, a) async => fail('仅恢复分组不能写配置'),
    );
    other.load(dest);
    expect(other.names, ['已有', '工作', '空组']);
    expect(other[original.id].toJson(), tag.toJson());
    final saved = file.readAsBytesSync();
    expect(() => org.save(root, {}, groups: [' ']), throwsA(isA<String>()));
    expect(file.readAsBytesSync(), saved);
  });

  test('导入失败时原有空分组和配置原样保留', () async {
    final root = tempRoot();
    final org = Organizer()..load(root);
    org.save(root, {original.id: tag}, groups: ['空组']);
    final file = File(path.join(root, 'profile-groups.json'));
    final before = file.readAsBytesSync();
    await expectLater(
      commitRestore(
        root: root,
        organizer: org,
        rows: [BackupRow(sample('新配置'), const ProfileTag(group: '新组'))],
        emptyGroups: ['新空组'],
        backend: (m, a) async => throw '模拟写入失败',
      ),
      throwsA('模拟写入失败'),
    );
    expect(file.readAsBytesSync(), before);
    org.requireCurrent(root);
  });
  test('用量按响应去重，区分窗口、日期、缓存，忽略普通聊天和官方目录', () async {
    final root = tempRoot(), now = DateTime.now();
    final date = DateTime(now.year, now.month, now.day);
    String usage(String rid, DateTime time) => jsonEncode({
      'timestamp': time.toUtc().toIso8601String(),
      'type': 'token_usage_record',
      'payload': {
        'thread_id': 'thread',
        'response_id': rid,
        'model': 'test',
        'usage': {
          'input_tokens': 100,
          'cached_input_tokens': 60,
          'output_tokens': 20,
        },
      },
    });
    void write(String dir, List<String> lines) {
      File(path.join(root, dir, 'CodexHome', 'sessions', 'rollout-test.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync(lines.join('\n'));
    }

    write(path.join('Windows', original.id), [
      usage('a', now),
      usage('a', now),
      usage('prev', date.subtract(const Duration(hours: 1))),
      '{"type":"message"}',
    ]);
    write('MuxWingShared', [usage('b', now)]);
    write('other', [usage('ignored', now)]);
    final result = await UsageReport.scan(root, [original.id], now);
    final today = result.since(date);
    expect(today.length, 2);
    final t = today[(window: original.id, model: 'test')]!;
    expect(t.tokens, 120);
    expect(t.cached, 60);
    expect(t.requests, 1);
    expect(
      result
          .since(date.subtract(const Duration(days: 1)))
          .values
          .fold<int>(0, (n, v) => n + v.requests),
      3,
    );
    const rate = Rates(2, 1, 3);
    expect(rate.cost(t), closeTo(.0002, 1e-9));
    final prices = Pricing()..budget = 30;
    prices.rates['demo'] = rate;
    prices.save(root);
    expect(Pricing.load(root).rates['demo']!.cached, 1);
  });
  test('测速拒绝重定向，不向新地址发送请求', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final requests = <String>[];
    server.listen((req) async {
      requests.add(req.uri.path);
      await req.drain<void>();
      await req.response.redirect(Uri.parse('$base/other'), status: 307);
    });
    await expectLater(
      SpeedTest().run(sample('测试', url: base), demo, 'model-a'),
      throwsA(contains('重定向')),
    );
    expect(requests, ['/responses']);
  });
  for (final responses in [true, false]) {
    test('真实测速解析流式首字与 Token，协议 Responses=$responses', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final p = sample(
        '测试',
        url: 'http://127.0.0.1:${server.port}',
        responses: responses,
      );
      server.listen((req) async {
        expect(
          req.uri.path,
          responses ? '/v1/responses' : '/v1/chat/completions',
        );
        expect(req.headers.value('authorization'), 'Bearer $demo');
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        expect(body['model'], 'model-a');
        expect(body['stream'], true);
        final sink = req.response;
        sink.headers.contentType = ContentType('text', 'event-stream');
        if (responses) {
          sink.writeln(
            'data: {"type":"response.output_text.delta","delta":"1"}',
          );
          sink.writeln(
            'data: {"type":"response.completed","response":{"usage":{"output_tokens":2}}}',
          );
        } else {
          sink.writeln('data: {"choices":[{"delta":{"content":"1"}}]}');
          sink.writeln('data: {"choices":[],"usage":{"completion_tokens":2}}');
          sink.writeln('data: [DONE]');
        }
        await sink.close();
      });
      final r = await SpeedTest().run(p, demo, 'model-a', v1: true);
      expect(r.tokens, 2);
      expect(r.firstMs, isNotNull);
    });
  }
}
