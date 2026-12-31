import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/compatibility.dart';
import 'package:muxwing/compact_storage.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/shared.dart';
import 'package:muxwing/windows.dart';
import '../tool/mux.dart';
import '../tool/gateway.dart';

void main() {
  test('新旧压缩目录并存时，逐条恢复旧聊天的最后路由，损坏时停止', () {
    const a = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa', b = 'mw_bbbbbbbbbbbbbbbbbbbbbbbb';
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final legacy = File('${dir.path}/switcher-compact/route-saved.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'origin': a, 'provider': b}));
    final current = Directory('${dir.path}/muxwing-compact')..createSync();
    File('${current.path}/status.json').writeAsStringSync('{}');
    String? resume() {
      final out = <Json>[], replies = <Json>[];
      final router = MuxRouter(
        {
          for (final name in [a, b])
            name: {
              'ids': ['m'],
              'preferred': 'm',
            },
        },
        false,
        MuxChannel(0, ''),
        out.add,
        replies.add,
        storage: compactDirectory(dir.path),
      )..ready = true;
      router.fromClient({
        'id': 1,
        'method': 'thread/resume',
        'params': <String, dynamic>{'threadId': 'saved'},
      });
      router.fromServer({
        'id': out.single['id'],
        'result': {
          'thread': {'id': 'saved', 'modelProvider': a, 'model': 'm'},
        },
      });
      if (router.bindings['saved'] == null) {
        expect(replies.single['error'], isNotNull);
      }
      return router.bindings['saved'];
    }

    expect(resume(), b);
    File('${current.path}/another.json').writeAsStringSync('{}');
    expect(resume(), b);
    final recent = File('${current.path}/route-saved.json')
      ..writeAsStringSync('bad');
    expect(resume(), isNull);
    recent.writeAsStringSync(jsonEncode({'origin': a, 'provider': a}));
    expect(resume(), a);
    expect(jsonDecode(legacy.readAsStringSync())['provider'], b);
  });
  test('同名模型切站只在保存成功后显示目标，协作模式和外层模型一致', () async {
    const a = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
    const b = 'mw_bbbbbbbbbbbbbbbbbbbbbbbb';
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter(
      {
        for (final site in [a, b])
          site: {
            'ids': [standardModel],
          },
      },
      true,
      MuxChannel(0, ''),
      out.add,
      replies.add,
    )..ready = true;
    router.origins['chat'] = a;
    router.bindings['chat'] = a;
    Json settings(String model) => {
      'model': model,
      'collaborationMode': {
        'settings': {'model': model},
      },
    };
    void notify(String provider) => router.fromServer({
      'method': 'thread/settings/updated',
      'params': {
        'threadId': 'chat',
        'threadSettings': {
          'modelProvider': provider,
          ...settings(standardModel),
        },
      },
    });
    for (final success in [false, true]) {
      replies.clear();
      router.fromClient({
        'id': 1,
        'method': 'thread/settings/update',
        'params': {'threadId': 'chat', ...settings('$b/$standardModel')},
      });
      await Future<void>.delayed(Duration.zero);
      expect(out.last['params'], {
        'threadId': 'chat',
        ...settings(standardModel),
      });
      notify(a);
      expect(replies, isEmpty);
      router.fromServer({
        'id': out.last['id'],
        if (success) 'result': <String, dynamic>{} else 'error': {'code': -1},
      });
      if (!success) {
        expect(replies.single['error'], isNotNull);
        expect(router.bindings['chat'], a);
      } else {
        expect(router.bindings['chat'], b);
        expect(replies.first['params']['threadSettings'], {
          'modelProvider': a,
          ...settings('$b/$standardModel'),
        });
      }
    }
    router.bindings['chat'] = 'openai';
    notify('openai');
    expect(replies.last['params']['threadSettings'], {
      'modelProvider': 'openai',
      ...settings(standardModel),
    });
  });

  test('旧版把全局 API 别名写进官方聊天后，侧栏、恢复和后续通知都按官方归属纠正', () {
    const api = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
    const saved = '$api/$standardModel';
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter({}, true, MuxChannel(0, ''), out.add, replies.add)
      ..ready = true;
    Json stale() => {'id': 'chat', 'modelProvider': 'openai', 'model': saved};
    router.fromServer({
      'id': 10,
      'result': {
        'data': [stale()],
      },
    });
    expect(replies.last['result']['data'][0]['model'], standardModel);
    router.fromClient({
      'id': 11,
      'method': 'thread/resume',
      'params': <String, dynamic>{
        'threadId': 'chat',
        'model': saved,
        'config': <String, dynamic>{'model': saved},
      },
    });
    router.fromServer({
      'id': out.single['id'],
      'result': {'thread': stale()},
    });
    expect(out.last['params'], {
      'threadId': 'chat',
      'modelProvider': 'openai',
      'model': standardModel,
      'config': {},
    });
    router.fromServer({
      'id': 11,
      'result': {
        'thread': stale(),
        'modelProvider': 'openai',
        'model': standardModel,
        'collaborationMode': {
          'settings': {'model': saved},
        },
      },
    });
    expect(
      replies.last['result']['collaborationMode']['settings']['model'],
      standardModel,
    );
    router.fromServer({
      'method': 'thread/settings/updated',
      'params': {'threadId': 'chat', 'threadSettings': stale()},
    });
    expect(replies.last['params']['threadSettings']['model'], standardModel);
    expect(router.bindings['chat'], 'openai');
  });

  test('默认站点被删除时新聊天停止，指定 API 加裸模型名也不会落到官方', () {
    const api = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter(
      {
        api: {
          'ids': [standardModel],
        },
      },
      true,
      MuxChannel(0, ''),
      out.add,
      replies.add,
    )..ready = true;
    router.fromClient({'id': 20, 'method': 'thread/start'});
    expect(out.single['method'], 'config/read');
    router.fromServer({
      'id': out.single['id'],
      'result': {
        'config': {'model': 'mw_bbbbbbbbbbbbbbbbbbbbbbbb/$standardModel'},
      },
    });
    expect(replies.single['error'], isNotNull);
    expect(out, hasLength(1));
    router.fromClient({
      'id': 21,
      'method': 'thread/start',
      'params': <String, dynamic>{'modelProvider': api, 'model': standardModel},
    });
    expect(out.last['method'], 'thread/start');
    expect(out.last['params']['modelProvider'], api);
    expect(out.last['params']['model'], standardModel);
  });

  test('侧栏恢复和分支只按已核验的编号读取，不让附带路径覆盖聊天归属', () {
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter({}, true, MuxChannel(0, ''), out.add, replies.add)
      ..ready = true;
    router.fromClient({
      'id': 1,
      'method': 'thread/resume',
      'params': <String, dynamic>{
        'threadId': 'saved',
        'path': '/ignored/other.jsonl',
        'history': [],
        'model': 'picker-default',
        'modelProvider': 'picker-provider',
      },
    });
    expect(out.single['method'], 'thread/read');
    expect(out.single['params'], {'threadId': 'saved', 'includeTurns': false});
    router.fromServer({
      'id': out.single['id'],
      'result': {
        'thread': {'id': 'saved', 'modelProvider': 'openai'},
      },
    });
    expect(out.last['method'], 'thread/resume');
    expect(out.last['params'], {
      'threadId': 'saved',
      'modelProvider': 'openai',
    });
    router.fromServer({
      'id': 1,
      'result': {
        'thread': {'id': 'other', 'modelProvider': 'openai'},
        'modelProvider': 'openai',
      },
    });
    expect(replies.single['error'], isNotNull);
    expect(router.bindings.containsKey('other'), isFalse);
    router.fromClient({
      'id': 2,
      'method': 'thread/fork',
      'params': <String, dynamic>{'threadId': 'saved', 'path': '/ignored'},
    });
    expect(out.last['method'], 'thread/fork');
    expect(out.last['params'], {
      'threadId': 'saved',
      'modelProvider': 'openai',
      'deferGoalContinuation': true,
    });
  });

  test('仅有路径、非法编号或携带实际历史的请求不会转发', () {
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter({}, true, MuxChannel(0, ''), out.add, replies.add)
      ..ready = true;
    for (final method in ['thread/resume', 'thread/fork']) {
      for (final params in <Json>[
        {'path': '/other.jsonl'},
        {'threadId': '../other', 'path': ''},
        {
          'threadId': 'saved',
          'history': [
            {'type': 'message'},
          ],
        },
      ]) {
        router.fromClient({
          'id': replies.length,
          'method': method,
          'params': params,
        });
      }
    }
    expect(out, isEmpty);
    expect(replies, hasLength(6));
    expect(replies.every((r) => r['error'] != null), isTrue);
  });

  test('同源聊天可分别转发至不同 API，未知聊天、错误凭证、切换期间不转发', () async {
    const a = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa', b = 'mw_bbbbbbbbbbbbbbbbbbbbbbbb';
    final events = <String>{};
    final routes = <String, dynamic>{};
    for (final site in [a, b]) {
      final local = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => local.close(force: true));
      local.listen((request) async {
        expect(request.headers.value('authorization'), 'Bearer $site-token');
        expect(request.headers.value('thread-id'), isNull);
        expect(request.headers.value('x-codex-turn-metadata'), isNull);
        events.add('$site/${await utf8.decoder.bind(request).join()}');
        request.response.write(site);
        await request.response.close();
      });
      routes[site] = {
        'token': '$site-token',
        'port': local.port,
        'ids': ['demo'],
      };
    }
    final router = MuxRouter(routes, true, MuxChannel(0, ''), (_) {}, (_) {})
      ..origins.addAll({'first': a, 'second': a, 'official': 'openai'})
      ..bindings.addAll({'first': a, 'second': b, 'official': 'openai'});
    final gateway = await ThreadGateway.start(router);
    addTearDown(gateway.stop);
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => http.close(force: true));
    Future<String> post(String? thread, String site) async {
      final req = await http.postUrl(
        Uri.parse('http://127.0.0.1:${gateway.server.port}/v1/responses'),
      );
      req.headers.set('authorization', 'Bearer ${gateway.credentials[site]}');
      req.headers.set('x-codex-turn-metadata', 'private');
      if (thread != null) req.headers.set('thread-id', thread);
      final body = utf8.encode(thread ?? 'none');
      req.contentLength = body.length;
      req.add(body);
      final res = await req.close();
      final text = await utf8.decoder.bind(res).join();
      return res.statusCode == 200 ? text : res.statusCode.toString();
    }

    expect(await Future.wait([post('first', a), post('second', a)]), [a, b]);
    expect(await post(null, a), '403');
    expect(await post('unknown', a), '403');
    expect(await post('official', a), '403');
    expect(await post('second', b), '403');
    router.busy.add('first');
    expect(await post('first', a), '403');
    expect(events, {'$a/first', '$b/second'});
  });

  test('桌面端省略 initialized 时仍验证服务商，迟到通知不重复验证，缺少服务商不发起聊天', () {
    const route = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
    final sent = <Json>[], delivered = <Json>[];
    final router = MuxRouter(
      {
        route: {
          'name': 'A',
          'ids': ['demo'],
          'preferred': 'demo',
        },
      },
      true,
      MuxChannel(0, ''),
      sent.add,
      delivered.add,
    );
    router.fromClient({
      'id': 'init',
      'method': 'initialize',
      'params': <String, dynamic>{},
    });
    expect(sent.single['method'], 'initialize');
    router.fromServer({
      'id': 'init',
      'result': {'userAgent': 'codex'},
    });
    expect(delivered.single['id'], 'init');
    router.fromClient({
      'id': 'first',
      'method': 'thread/start',
      'params': <String, dynamic>{'model': '$route/demo'},
    });
    expect(sent.map((m) => m['method']), ['initialize', 'modelProvider/list']);
    expect(delivered, hasLength(1));
    final probe = sent.last['id'];
    router.fromClient({'method': 'initialized'});
    router.fromServer({
      'id': probe,
      'result': {
        'defaultProviderId': 'openai',
        'data': [
          {'id': 'openai'},
        ],
      },
    });
    expect(
      sent.where((m) => m['method'] == 'modelProvider/list'),
      hasLength(1),
    );
    expect(sent.where((m) => m['method'] == 'thread/start'), isEmpty);
    expect(delivered.last['id'], 'first');
    expect(delivered.last['error'], isNotNull);
  });
  test('初始化失败时保持阻断，不访问服务商', () {
    final sent = <Json>[], delivered = <Json>[];
    final router = MuxRouter(
      {},
      true,
      MuxChannel(0, ''),
      sent.add,
      delivered.add,
    );
    router.fromClient({'id': 1, 'method': 'initialize'});
    router.fromServer({
      'id': 1,
      'error': {'code': -32600, 'message': 'unsupported'},
    });
    router.fromClient({'method': 'initialized'});
    router.fromClient({'id': 2, 'method': 'thread/start'});
    expect(sent.map((m) => m['method']), ['initialize', 'initialized']);
    expect(delivered.last['id'], 2);
    expect(delivered.last['error'], isNotNull);
  });
  Profile profile(String url) => Profile(
    id: uuid(),
    revision: uuid(),
    keyID: uuid(),
    name: '日常',
    url: url,
    compact: const CompactOptions(threshold: 42, resume: true),
  );
  test('混合窗口保存 API 选择后仅对明确的官方用量限制提示一次，不代发消息', () async {
    final site = profile('https://example.org');
    final id = providerId(site);
    final offers = <ApiSelection>[];
    final offered = Completer<void>();
    final hub = await SharedHub.start(
      [site],
      true,
      (_, _) async => 'demo-key',
      (_) async => false,
      speed: true,
      usageBlocked: (selection) async {
        offers.add(selection);
        offered.complete();
      },
      selection: (_, _) => (ids: [standardModel], v1: true),
    );
    addTearDown(hub.stop);
    final channel = MuxChannel(hub.server.port, hub.token);
    final manifest = await channel.request('routes');
    expect(manifest['suggestApiOnly'], true);
    expect(manifest['speedPicker'], true);
    await channel.request('ready');
    await expectLater(
      channel.request('usage-blocked', {
        'provider': id,
        'model': 'not-selected',
      }),
      throwsFormatException,
    );
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter(
      hub.routes,
      true,
      channel,
      out.add,
      replies.add,
      suggestApiOnly: true,
    )..ready = true;
    final alias = '$id/$standardModel';
    void choose(String model, {bool saved = true}) {
      router.fromClient({
        'id': 'save',
        'method': 'config/batchWrite',
        'params': {
          'edits': [
            {'keyPath': 'model', 'value': model, 'mergeStrategy': 'upsert'},
            {
              'keyPath': 'model_reasoning_effort',
              'value': 'medium',
              'mergeStrategy': 'upsert',
            },
          ],
        },
      });
      expect(out.removeAt(0)['method'], 'config/batchWrite');
      final reply = <String, dynamic>{
        'id': 'save',
        if (saved) 'result': {'status': 'ok'} else 'error': {'code': -1},
      };
      router.fromServer(reply);
      expect(replies.removeAt(0), reply);
    }

    Future<void> finishCheck(Json response, {bool switchBack = false}) async {
      final check = out.removeAt(0);
      expect(check['method'], 'account/rateLimits/read');
      expect(check['params'], {'excludeResetCreditDetails': true});
      if (switchBack) choose(standardModel);
      router.fromServer({'id': check['id'], ...response});
      await Future<void>.delayed(Duration.zero);
      expect(out, isEmpty);
      expect(replies, isEmpty);
    }

    choose(standardModel);
    choose(alias, saved: false);
    router.active.add('active');
    choose(alias);
    router.active.clear();
    expect(out, isEmpty);
    final exhausted = <String, dynamic>{
      'result': {
        'ordinaryUsageAllowed': false,
        'rateLimits': {
          'limitId': 'codex',
          'rateLimitReachedType': 'rate_limit_reached',
        },
      },
    };
    choose(alias);
    await finishCheck(exhausted, switchBack: true);
    for (final response in <Json>[
      {
        'error': {'code': -1},
      },
      {
        'result': {'ordinaryUsageAllowed': true},
      },
      {
        'result': {
          'rateLimits': {
            'primary': {'usedPercent': 100},
          },
        },
      },
      {
        'result': {
          'ordinaryUsageAllowed': false,
          'rateLimits': {
            'rateLimitReachedType': 'rate_limit_reached',
            'credits': {'hasCredits': true},
          },
        },
      },
      {
        'result': {
          'rateLimits': {
            'limitId': 'other',
            'rateLimitReachedType': 'rate_limit_reached',
          },
        },
      },
      {
        'result': {
          'rateLimitsByLimitId': {
            'codex': {
              'credits': {'unlimited': true},
            },
          },
          'ordinaryUsageAllowed': false,
        },
      },
    ]) {
      choose(alias);
      await finishCheck(response);
    }
    expect(offers, isEmpty);
    choose(alias);
    await finishCheck(exhausted);
    await offered.future.timeout(const Duration(seconds: 3));
    expect(offers, [(run: hub.run, provider: id, model: standardModel)]);
    choose(alias);
    expect(out, isEmpty);
    // Desktop's own account request and result must pass through unchanged.
    router.fromClient({'id': 'status', 'method': 'account/rateLimits/read'});
    expect(out.single['id'], 'status');
    router.fromServer({'id': 'status', ...exhausted});
    expect(replies.single, {'id': 'status', ...exhausted});
  });

  test('仅 API 隐藏官方默认项，保留指定 API，失效别名不会落到其他站点', () {
    const a = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa', b = 'mw_bbbbbbbbbbbbbbbbbbbbbbbb';
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter(
      {
        for (final site in [a, b])
          site: {
            'name': site,
            'ids': [standardModel],
            'preferred': standardModel,
          },
      },
      false,
      MuxChannel(0, ''),
      out.add,
      replies.add,
    )..ready = true;
    final menu = router.menu([]);
    expect(menu.map((r) => r['model']), [
      '$a/$standardModel',
      '$b/$standardModel',
    ]);
    expect(
      menu.singleWhere((r) => r['isDefault'])['model'],
      '$a/$standardModel',
    );
    router.fromClient({'id': 1, 'method': 'config/read'});
    router.fromServer({
      'id': 1,
      'result': {
        'config': <String, dynamic>{
          'model': standardModel,
          'profile': 'work',
          'profiles': {
            'work': {'model': '$b/$standardModel'},
          },
        },
      },
    });
    final config = replies.single['result']['config'];
    expect(config['model'], isNull);
    expect(config['profiles']['work']['model'], '$b/$standardModel');
    out.clear();
    router.fromClient({'id': 2, 'method': 'thread/start'});
    router.fromServer({
      'id': out.single['id'],
      'result': {'config': config},
    });
    expect(out.last['params']['modelProvider'], b);
    expect(out.last['params']['model'], standardModel);
    out.clear();
    router.fromClient({'id': 3, 'method': 'thread/start'});
    router.fromServer({
      'id': out.single['id'],
      'result': {
        'config': {'model': 'mw_cccccccccccccccccccccccc/$standardModel'},
      },
    });
    expect(replies.last['error'], isNotNull);
    expect(out.single['method'], 'config/read');
  });

  test('官方互切只提示新建聊天，误回确认也不能切换，API 直接切换，分支仍需确认', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await req.drain<void>();
      req.response.write(
        jsonEncode({
          'data': [standardModel],
        }),
      );
      await req.response.close();
    });
    final first = profile('http://127.0.0.1:${server.port}');
    final second = Profile.from({
      ...first.toJson(),
      'name': '备用',
      'id': uuid(),
    });
    final prompts = <SwitchPrompt>[];
    final hub = await SharedHub.start(
      [first, second],
      true,
      (_, _) async => 'fake-key',
      (prompt) async {
        prompts.add(prompt);
        // Even an affirmative callback cannot grant permission for a blocked route.
        return prompt.blocked;
      },
      selection: (_, _) => (ids: [standardModel], v1: false),
    );
    addTearDown(hub.stop);
    final channel = MuxChannel(hub.server.port, hub.token);
    await channel.request('ready');
    final thread = uuid();
    Future<SwitchPrompt> ask(
      String from,
      String to, {
      bool sending = false,
      bool fork = false,
    }) async {
      final answer = await channel.request('confirm', {
        'thread': thread,
        'from': from,
        'to': to,
        'model': standardModel,
        'sending': sending,
        'fork': fork,
      });
      expect(answer['ok'], isFalse);
      final prompt = prompts.last;
      expect(prompt.arguments['run'], hub.run);
      if (!prompt.blocked) {
        expect(prompt.chat, thread.substring(thread.length - 8));
      }
      final text = jsonEncode(prompt.arguments);
      for (final secret in [
        thread,
        hub.token,
        'fake-key',
        first.keyID!,
        second.keyID!,
      ]) {
        expect(text, isNot(contains(secret)));
      }
      return prompt;
    }

    final a = providerId(first), b = providerId(second);
    for (final sending in [true, false]) {
      expect(
        await channel.request('confirm', {
          'thread': thread,
          'from': a,
          'to': b,
          'model': standardModel,
          'sending': sending,
        }),
        {'ok': true},
      );
    }
    expect(prompts, isEmpty);
    final api = await ask(a, b, fork: true);
    expect(api.action, '创建分支');
    expect(api.to, contains('备用'));
    expect(api.to, contains(first.url));
    for (final toOfficial in [true, false]) {
      final from = toOfficial ? a : 'openai', to = toOfficial ? 'openai' : b;
      final target = toOfficial ? '官方订阅' : 'API';
      final prompt = await ask(from, to);
      expect(prompt.blocked, isTrue);
      expect(prompt.arguments, {
        'run': hub.run,
        'notice': '切换到$target需要新建聊天。',
        'action': '知道了',
      });
      final send = await ask(from, to, sending: true);
      expect(send.title, '消息未发送，请新建聊天后使用$target。');
      expect(send.action, '知道了');
    }
    await expectLater(ask('unknown', b), throwsFormatException);
    expect(prompts, hasLength(5));
  });

  test('聚合接入官方和已选站点，单站异常不影响其他站点和同名标识', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String, String>{};
    server.listen((request) async {
      final site = request.uri.pathSegments.first;
      requests[site] = request.headers.value('authorization')!;
      await request.drain<void>();
      if (site == 'bad') {
        request.response.statusCode = 401;
      } else {
        request.response.write(
          jsonEncode({
            'data': ['model-$site'],
          }),
        );
      }
      await request.response.close();
    });
    final items = [
      for (final site in ['bad', 'a', 'b'])
        profile('http://127.0.0.1:${server.port}/$site'),
    ];
    Future<SharedHub> start(List<Profile> profiles) => SharedHub.start(
      profiles,
      true,
      (method, args) async {
        expect(method, 'resolve');
        if (args['profile']['endpoint'].endsWith('/bad')) throw 'key-bad';
        return 'key-${Uri.parse(args['profile']['endpoint']).pathSegments.first}';
      },
      (_) async => fail('启动不应询问跨站切换'),
      selection: (p, _) =>
          (ids: ['model-${Uri.parse(p.url).pathSegments.first}'], v1: false),
    );
    final hub = await start(items);
    addTearDown(hub.stop);
    final manifest = await MuxChannel(
      hub.server.port,
      hub.token,
    ).request('routes');
    expect(manifest['official'], isTrue);
    expect(manifest.containsKey('speedPicker'), isFalse);
    expect(requests, isEmpty);
    expect(hub.routes.keys, items.skip(1).map(providerId));
    expect(hub.routes.values.map((r) => r['name']), ['日常 (2)', '日常 (3)']);
    expect(hub.routes.values.map((r) => r['preferred']), [
      'model-a',
      'model-b',
    ]);
    expect(hub.warnings.single, contains('无法读取密钥'));
    expect(hub.warnings.single, isNot(contains('key-bad')));
    expect(hub.uses(items.first.id), isFalse);
    final offline = await start([items.first]);
    addTearDown(offline.stop);
    expect(offline.routes, isEmpty);
    expect(offline.official, isTrue);
    expect(offline.warnings, hasLength(1));
  });

  test('服务商身份随地址改变，改名或密钥轮换不改变聊天归属', () {
    final p = profile('https://example.org');
    expect(
      providerId(p),
      providerId(Profile.from({...p.toJson(), 'name': 'new', 'keyID': uuid()})),
    );
    expect(
      providerId(p),
      isNot(
        providerId(
          Profile.from({...p.toJson(), 'endpoint': 'https://example.org/new'}),
        ),
      ),
    );
    expect(providerId(p), isNot(providerId(profile(p.url))));
  });
  test('兼容性检查分开判断压缩和路由，缺少必要字段时停用对应能力', () {
    String schema(String name) => jsonEncode({
      'properties': {
        for (final k in [
          'data',
          'name',
          'defaultProviderId',
          'model',
          'modelProvider',
          'modelProviders',
          'threadId',
          'input',
          'includeTurns',
          'allowProviderModelFallback',
          'deferGoalContinuation',
          'serviceTier',
        ])
          k: {},
      },
      if (name == 'HooksListResponse')
        'events': [
          'sessionStart',
          'preModelRequest',
          'postModelRequest',
          'preToolUse',
          'postCompact',
        ],
    });
    expect(Compatibility.inspect('a', schema).shared, isTrue);
    expect(Compatibility.inspect('a', schema).speed, isTrue);
    final noSpeed = Compatibility.inspect(
      'older',
      (name) => name == 'ThreadResumeParams' ? schema(name).replaceFirst('serviceTier', 'other') : schema(name),
    );
    expect(noSpeed.speed, isFalse);
    expect(noSpeed.shared, isTrue);
    expect(noSpeed.compact, isTrue);
    final noFork = Compatibility.inspect(
      'b',
      (name) => name == 'ThreadForkParams' ? '{}' : schema(name),
    );
    expect(noFork.shared, isFalse);
    expect(noFork.compact, isTrue);
    final noHooks = Compatibility.inspect(
      'c',
      (name) => name == 'HooksListResponse' ? '{}' : schema(name),
    );
    expect(noHooks.shared, isTrue);
    expect(noHooks.compact, isFalse);
  });
  test('模型菜单保留官方模型，按会话隔离压缩和续跑，未知服务商一律拒绝', () {
    final p = profile('https://api.example.org');
    final id = providerId(p);
    final out = <Json>[], replies = <Json>[];
    final router = MuxRouter(
      {
        id: {
          'name': p.name,
          'ids': [standardModel],
          'preferred': standardModel,
          'compact': p.compact!.toJson(),
        },
      },
      true,
      MuxChannel(0, ''),
      out.add,
      replies.add,
    )..ready = true;
    final menu = router.menu([
      <String, dynamic>{
        'model': standardModel,
        'displayName': 'Astra',
        'isDefault': true,
      },
    ]);
    expect(menu.map((e) => e['displayName']), ['Astra · 官方', 'Astra · 日常']);
    expect(menu.where((e) => e['isDefault'] == true), hasLength(1));
    expect(router.resolve(menu.last['model'], 'openai'), (
      provider: id,
      model: standardModel,
    ));
    router.bindings.addAll({'a': id, 'b': 'openai'});
    expect(router.options('a')?['threshold'], 42);
    expect(router.options('a')?['resume'], true);
    expect(router.options('b'), isNull);
    router.fromClient({
      'method': 'turn/start',
      'id': 1,
      'params': <String, dynamic>{'threadId': 'a', 'model': 'mw_missing/test'},
    });
    router.fromClient({
      'method': 'thread/start',
      'id': 2,
      'params': <String, dynamic>{'model': 'unknown'},
    });
    expect(out, isEmpty);
    expect(replies.every((reply) => reply['error'] != null), isTrue);
    expect(replies, hasLength(2));
    router.fromClient({
      'method': 'thread/resume',
      'id': 3,
      'params': <String, dynamic>{'threadId': 'lost'},
    });
    expect(out.single['method'], 'thread/read');
    router.fromServer({
      'id': out.single['id'],
      'result': {
        'thread': {'id': 'lost', 'modelProvider': 'missing'},
      },
    });
    expect(replies.last['error'], isNotNull);
    expect(out, hasLength(1));
  });
  test('总开关覆盖新旧 API 模型和旧配置的续跑选项，官方始终不启用', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await req.drain<void>();
      req.response.write(
        jsonEncode({
          'data': ['one', 'two'],
        }),
      );
      await req.response.close();
    });
    final old = profile('http://127.0.0.1:${server.port}');
    final fresh = Profile(
      name: '新站点',
      url: old.url,
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
    );
    for (final enabled in [true, false]) {
      final hub = await SharedHub.start(
        [old, fresh],
        true,
        (_, _) async => 'test-key',
        (_) async => false,
        selection: (_, _) => (ids: ['one', 'two'], v1: false),
        compression: CompressionPolicy(enabled),
      );
      addTearDown(hub.stop);
      final router = MuxRouter(
        hub.routes,
        true,
        MuxChannel(0, ''),
        (_) {},
        (_) {},
      );
      expect(router.aliases.length, 4);
      for (final alias in router.aliases.keys) {
        router.bindings['thread'] = router.resolve(alias, 'openai').provider;
        expect(router.options('thread')?['threshold'], enabled ? 90 : null);
        expect(router.options('thread')?['resume'], enabled ? false : null);
      }
      router.bindings['thread'] = 'openai';
      expect(router.options('thread'), isNull);
    }
  });
  test('控制端与转接端互不接受彼此的凭证，模型白名单在转发前生效', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final upstream = <String>[];
    server.listen((req) async {
      upstream.add(req.uri.path);
      expect(req.headers.value('authorization'), 'Bearer fake-key');
      await req.drain<void>();
      if (req.uri.path == '/models') {
        req.response.statusCode = 404;
      } else {
        req.response.write(
          jsonEncode({
            'data': [
              {'id': standardModel},
            ],
          }),
        );
      }
      await req.response.close();
    });
    final p = profile('http://127.0.0.1:${server.port}');
    final hub = await SharedHub.start(
      [p],
      true,
      (_, args) async => 'fake-key',
      (_) async => false,
      selection: (_, _) => (ids: [standardModel], v1: true),
    );
    addTearDown(hub.stop);
    final channel = MuxChannel(hub.server.port, hub.token);
    final routes = await channel.request('routes');
    expect(jsonEncode(routes), isNot(contains('fake-key')));
    final b = hub.bridges.values.single;
    await expectLater(
      MuxChannel(hub.server.port, b.token).request('routes'),
      throwsFormatException,
    );
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => http.close(force: true));
    Future<int> post(String key, String model) async {
      final req = await http.postUrl(Uri.parse('${b.url}/responses'));
      req.headers.set('authorization', 'Bearer $key');
      req.write(jsonEncode({'model': model}));
      final res = await req.close();
      await res.drain<void>();
      return res.statusCode;
    }

    expect(await post(hub.token, standardModel), 401);
    expect(await post(b.token, 'unknown'), 400);
    expect(await post(b.token, standardModel), 200);
    expect(upstream, ['/v1/responses']);
  });
  test('Windows 单窗口目录与独立配置分离', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final p = profile('https://example.org');
    final host = WindowsHost(
      [],
      directory: root.resolveSymbolicLinksSync(),
      platform: (m, a) async => <String, dynamic>{},
    );
    host.entries[p.id] = p;
    expect(host.home(sharedWindow), isNot(host.home(p.id)));
    expect(host.data(sharedWindow), isNot(host.data(p.id)));
    expect((await host.state(sharedWindow))['occupied'], false);
  });
}
