import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/connection.dart';
import 'package:muxwing/catalog.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'package:muxwing/shared.dart';
import '../tool/mux.dart';

void main() {
  late Directory root;
  late ModelCache cache;
  late HttpServer site;
  const key = 'local-test-secret';
  late Profile p;

  setUp(() async {
    root = await Directory.systemTemp.createTemp();
    cache = ModelCache(root.path);
    site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    p = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '测试',
      url: 'http://127.0.0.1:${site.port}',
    );
  });
  tearDown(() async {
    await site.close(force: true);
    await root.delete(recursive: true);
  });

  Future<SharedHub> launch(List<Profile> profiles) async {
    final hub = await SharedHub.start(
      profiles,
      true,
      (_, _) async => key,
      (_) async => false,
      selection: ModelCache(root.path).selection,
    ).timeout(const Duration(seconds: 3));
    addTearDown(hub.stop);
    return hub;
  }

  test('站点或密钥更换、缓存损坏时不复用，磁盘不保存密钥和地址', () {
    final models = ModelList(['old'], true, {'old'});
    cache.save(p, key, models);
    expect(cache.read(p, key)?.ids, ['old']);
    expect(cache.countHint(p), (selected: 1, total: 1));
    expect(
      cache.countHint(Profile.from({...p.toJson(), 'revision': uuid()})),
      isNull,
    );
    final file = root.listSync(recursive: true).whereType<File>().single;
    final text = file.readAsStringSync();
    expect(text, isNot(contains(key)));
    expect(text, isNot(contains(p.url)));
    expect(cache.read(p, 'changed'), isNull);
    for (final patch in [
      {'endpoint': 'https://example.org'},
      {'revision': uuid()},
      {'keyID': uuid()},
      {'responses': false},
    ]) {
      expect(cache.read(Profile.from({...p.toJson(), ...patch}), key), isNull);
    }
    file.writeAsStringSync(text.replaceAll('old', 'new'));
    expect(cache.read(p, key), isNull);
    file.writeAsStringSync('{');
    expect(cache.read(p, key), isNull);
  });

  test('首次读取全不选，聚合只加载所选，重开不请求模型列表，刷新保留交集', () async {
    var available = ['old', 'new'];
    final paths = <String>[];
    site.listen((req) async {
      paths.add(req.uri.path);
      await req.drain<void>();
      expect(req.headers.value('authorization'), 'Bearer $key');
      if (req.uri.path == '/models') {
        req.response.statusCode = 404;
      } else if (req.uri.path == '/v1/models') {
        req.response.write(jsonEncode({'data': available}));
      }
      await req.response.close();
    });
    Future<ModelList> refresh() => cache.refresh(p, key, ConnectionCheck());
    final initial = await refresh();
    expect(initial.ids, available);
    expect(initial.selected, isEmpty);
    expect(cache.countHint(p), (selected: 0, total: 2));
    expect(cache.hasSelection(p), isFalse);
    expect((await launch([p])).routes, isEmpty);
    cache.save(p, key, ModelList(initial.ids, initial.v1, {'old'}));
    expect(cache.hasSelection(p), isTrue);
    final hub = await launch([p]);
    final id = providerId(p);
    final bridge = hub.bridges[id]!;
    final channel = MuxChannel(hub.server.port, hub.token);
    final manifest = await channel.request('routes');
    final replies = StreamController<Json>();
    addTearDown(replies.close);
    final router = MuxRouter(
      manifest['routes'],
      true,
      channel,
      (_) {},
      replies.add,
    );
    final events = StreamIterator(replies.stream);
    addTearDown(events.cancel);
    Future<void> picker(String expected) async {
      router.fromClient({
        'id': 1,
        'method': 'model/list',
        'params': <String, dynamic>{},
      });
      router.fromServer({
        'id': 1,
        'result': <String, dynamic>{'data': <Json>[]},
      });
      expect(await events.moveNext(), isTrue);
      expect(events.current['result']['data'].single['model'], '$id/$expected');
    }

    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    Future<int> send(String model) async {
      final request = await client.postUrl(
        Uri.parse('${bridge.url}/responses'),
      );
      request.headers.set('Authorization', 'Bearer ${bridge.token}');
      request.write(jsonEncode({'model': model}));
      final res = await request.close();
      await res.drain<void>();
      return res.statusCode;
    }

    await picker('old');
    expect(await send('old'), 200);
    expect(paths.last, '/v1/responses');
    expect(await send('new'), 400);
    final get = await client.getUrl(Uri.parse('${bridge.url}/models'));
    get.headers.set('Authorization', 'Bearer ${bridge.token}');
    final response = await get.close();
    final data = jsonDecode(await utf8.decoder.bind(response).join());
    expect(data['data'].single['id'], 'old');
    expect(paths, ['/models', '/v1/models', '/v1/responses']);
    available = ['old', 'added'];
    expect((await refresh()).selected, {'old'});
    available = ['added'];
    expect((await refresh()).selected, isEmpty);
    available = ['old', 'added'];
    expect((await refresh()).selected, isEmpty);
    expect((await launch([p])).routes, isEmpty);
    available = [];
    expect((await refresh()).ids, isEmpty);
    expect(cache.countHint(p), (selected: 0, total: 0));
  });

  test('不同站点同名模型的选择分别保存，旧缓存不自动全选', () async {
    final other = Profile.from({...p.toJson(), 'id': uuid()});
    cache.save(p, key, ModelList(['same', 'b'], false, {'same'}));
    cache.save(other, key, ModelList(['same', 'b'], false, {'b'}));
    final hub = await launch([p, other]);
    expect(hub.bridges[providerId(p)]!.allowed, {'same'});
    expect(hub.bridges[providerId(other)]!.allowed, {'b'});
    final f = File('${root.path}/model-cache/${p.id}.json');
    f.writeAsStringSync('{"ids":["same"],"v1":false}');
    expect(cache.selection(p, key), isNull);
    expect(cache.hasSelection(p), isFalse);
  });

  test('模型刷新时间随模型列表缓存保存，勾选变化不会改写刷新时间', () async {
    site.listen((req) async {
      await req.drain<void>();
      if (req.uri.path == '/models') {
        req.response.statusCode = 404;
      } else {
        req.response.write(
          jsonEncode({
            'data': ['one', 'two'],
          }),
        );
      }
      await req.response.close();
    });
    final refreshed = await cache.refresh(p, key, ConnectionCheck());
    final stamp = cache.refreshedAt(p);
    expect(stamp, isNotNull);
    expect(refreshed.selected, isEmpty);
    cache.save(p, key, ModelList(refreshed.ids, refreshed.v1, {'one'}));
    expect(cache.refreshedAt(p), stamp);
    expect(cache.read(p, key)?.selected, {'one'});
  });

  test('独立窗口从磁盘恢复勾选，原默认模型未选中时使用已选模型', () {
    cache.save(
      p,
      key,
      ModelList([standardModel, 'picked', 'unselected'], false, {'picked'}),
    );
    final ids = ModelCache(root.path).selection(p, key)!.ids;
    final catalog = ModelCatalog.build(
      ids,
      p.effective,
      jsonEncode({
        'models': [
          {'slug': standardModel, 'visibility': 'list'},
        ],
      }),
    );
    expect(catalog.selected, 'picked');
    expect(jsonDecode(catalog.json)['models'].single['slug'], 'picked');
    cache.save(p, key, ModelList([standardModel, 'picked'], false));
    expect(ModelCache(root.path).selection(p, key), isNull);
  });

  test('鉴权失败清除缓存，临时网络故障保留列表', () async {
    var status = 503;
    site.listen((req) async {
      await req.drain<void>();
      req.response.statusCode = status;
      await req.response.close();
    });
    cache.save(p, key, ModelList(['old'], false, {'old'}));
    await expectLater(
      cache.refresh(p, key, ConnectionCheck()),
      throwsA(contains('503')),
    );
    expect(cache.selection(p, key)?.ids, ['old']);
    status = 401;
    await expectLater(
      cache.refresh(p, key, ConnectionCheck()),
      throwsA(contains('401')),
    );
    expect(cache.read(p, key), isNull);
    expect((await launch([p])).routes, isEmpty);
  });
}
