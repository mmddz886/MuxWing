import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/windows.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory root;
  late WindowsHost host;
  late Profile saved;
  Future<dynamic> platform(String m, Json a) async {
    if (m == 'inspect') {
      return a['pid'] == 91
          ? {'pid': 91, 'started': 123456, 'verified': true}
          : {};
    }
    if (m == 'encrypt' || m == 'decrypt') return a['data'];
    throw m;
  }

  Future<WindowsHost> open([Backend? native]) async {
    final h = WindowsHost(
      [],
      directory: root.path,
      platform: native ?? platform,
    );
    await h.call('load', {});
    return h;
  }

  Profile draft(String name) => Profile(
    id: uuid(),
    revision: uuid(),
    name: name,
    url: 'https://example.invalid/v1',
    model: 'first',
    compact: const CompactOptions(threshold: 55, resume: true),
  );
  setUp(() async {
    root = Directory(
      Directory.systemTemp.createTempSync().resolveSymbolicLinksSync(),
    );
    addTearDown(() => root.deleteSync(recursive: true));
    host = await open();
    final p = draft('旧版');
    await host.save(p, p.id, 'synthetic');
    saved = host.entries[p.id]!;
  });
  test('旧清单不能覆盖其他实例的配置和密钥，也不能删除聊天', () async {
    final chat = File(path.join(host.home(saved.id), 'history.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync('preserved');
    final plan = await host.call('previewDelete', {'id': saved.id});
    final other = await open();
    await other.save(saved, saved.id, 'rotated');
    final p = draft('新建');
    await expectLater(host.save(p, p.id, 'new'), throwsA(contains('已变化')));
    await expectLater(
      host.call('delete', {'id': saved.id, 'chatToken': plan['token']}),
      throwsA(contains('已变化')),
    );
    expect(chat.readAsStringSync(), 'preserved');
    final reopened = await open();
    expect(reopened.entries.keys, [saved.id]);
    expect(await reopened.resolve(saved, ''), 'rotated');
    expect(await reopened.readKeys(), hasLength(1));
  });
  test('清单被删除或仅密钥被改写时，保存不会重建或覆盖文件', () async {
    final original = host.registry.readAsBytesSync();
    final vault = host.keys.readAsBytesSync();
    host.registry.deleteSync();
    await expectLater(host.save(null, saved.id, ''), throwsA(contains('已变化')));
    expect(host.registry.existsSync(), isFalse);
    expect(host.keys.readAsBytesSync(), vault);
    host.registry.writeAsBytesSync(original);
    host.keys.writeAsStringSync('other');
    await expectLater(host.call('checkWrite', {}), throwsA(contains('已变化')));
    await expectLater(
      host.save(saved, saved.id, 'new'),
      throwsA(contains('已变化')),
    );
    expect(host.registry.readAsBytesSync(), original);
    expect(host.keys.readAsStringSync(), 'other');
  });

  test('加密期间其他程序修改文件时停止写入，不回滚外部数据', () async {
    for (final file in [host.registry, host.keys]) {
      final before = file.readAsBytesSync();
      final other = await open((m, a) async {
        if (m == 'encrypt') file.writeAsStringSync('external');
        return platform(m, a);
      });
      final untouched = file.path == host.keys.path ? host.registry : host.keys;
      final snapshot = untouched.readAsBytesSync();
      await expectLater(
        other.save(saved, saved.id, 'rotated'),
        throwsA(contains('已变化')),
      );
      expect(file.readAsStringSync(), 'external');
      expect(untouched.readAsBytesSync(), snapshot);
      file.writeAsBytesSync(before);
    }
  });
  test('密钥轮换第二次加密失败，配置和密钥均保持原样', () async {
    var calls = 0;
    final other = await open((m, a) async {
      if (m == 'encrypt' && ++calls == 2) throw 'encryption failed';
      return platform(m, a);
    });
    final before = host.registry.readAsBytesSync(),
        keys = host.keys.readAsBytesSync();
    await expectLater(
      other.save(saved, saved.id, 'replacement'),
      throwsA('encryption failed'),
    );
    expect(host.registry.readAsBytesSync(), before);
    expect(host.keys.readAsBytesSync(), keys);
    expect(await (await open()).resolve(saved, ''), 'synthetic');
    await other.save(saved, saved.id, 'replacement');
    expect(await other.resolve(saved, ''), 'replacement');
    expect(await other.readKeys(), hasLength(1));
  });
  test('并发写入期间拒绝第二个写入者，结束后释放锁', () async {
    final entered = Completer<void>(), resume = Completer<void>();
    final other = await open((m, a) async {
      if (m == 'encrypt' && !entered.isCompleted) {
        entered.complete();
        await resume.future;
      }
      return platform(m, a);
    });
    final pending = other.save(saved, saved.id, 'replacement');
    await entered.future;
    try {
      await expectLater(
        host.save(null, saved.id, ''),
        throwsA(contains('正在更新配置')),
      );
    } finally {
      resume.complete();
      await pending;
    }
    final after = await open();
    await after.save(saved, saved.id, 'last');
    expect(await after.resolve(saved, ''), 'last');
  });
  test('保留 1.0.0 的 overlay，新增压缩配置也能被旧版读取', () async {
    final row = saved.toJson();
    row['compact']['overlay'] = false;
    host.registry.writeAsStringSync(jsonEncode([row]));
    final h = await open();
    final p = draft('第二个');
    await h.save(p, p.id, 'another');
    await h.save(Profile.from({...saved.toJson(), 'name': '改名'}), saved.id, '');
    final rows = jsonDecode(h.registry.readAsStringSync()) as List;
    expect(rows.map((r) => r['compact']['overlay']), [false, true]);
    expect(h.entries[saved.id]!.revision, saved.revision);
    expect(await h.resolve(saved, ''), 'synthetic');
  });
  test('旧版指定模型的转接窗口标为待重启，直连窗口保持运行', () async {
    final rec = host.record(saved.id)..createSync(recursive: true);
    final record = {
      'pid': 91,
      'started': 123456,
      'active': saved.id,
      'revision': saved.revision,
      'last': saved.url,
    };
    rec.writeAsStringSync(jsonEncode(record));
    final file = File(path.join(host.home(saved.id), 'config.toml'))
      ..createSync(recursive: true);
    file.writeAsStringSync(
      '[model_providers.OpenAI]\r\nbase_url = "http://127.0.0.1:1234/v1"\r\n',
    );
    expect((await host.state(saved.id))['stale'], isTrue);
    file.writeAsStringSync(
      '[model_providers.OpenAI]\nbase_url = "${saved.url}"\n',
    );
    expect((await host.state(saved.id))['stale'], isFalse);
    rec.writeAsStringSync(jsonEncode({...record, 'bridge': false}));
    expect((await host.state(saved.id))['stale'], isFalse);
  });
}
