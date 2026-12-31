import 'dart:convert';
import 'dart:io';
import 'package:muxwing/model.dart';
import 'package:path/path.dart' as path;
import 'package:muxwing/compression.dart';
import 'package:muxwing/compact_storage.dart';
import 'package:muxwing/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter_test/flutter_test.dart';
import '../tool/compact.dart' show wraps, toolFingerprint, cliEnvironment;
import '../tool/compact_engine.dart';

void main() {
  final sent = <Packet>[], received = <Packet>[];
  late CompactEngine e;
  int now = 0, replies = 0;
  void setup({int limit = 2, bool resume = true}) {
    sent.clear();
    received.clear();
    now = 0;
    replies = 0;
    e = CompactEngine(
      server: sent.add,
      client: received.add,
      command: 'own',
      threshold: limit,
      resume: resume,
      load: (_) => Counter({}),
      save: (_, c) {},
      changed: () {},
      clock: () => now,
    )..ready = true;
  }

  void event(
    String name, {
    String? id,
    String t = 't',
    String kind = 'sampling',
    String status = 'completed',
    String turn = 'old',
  }) => e.hook(
    {
      'hook_event_name': name,
      'thread_id': t,
      'kind': kind,
      'turn_id': turn,
      'response_id': id,
      'status': status,
    },
    () {
      replies++;
    },
  );
  void complete(String id, {String t = 't'}) =>
      event('PostModelRequest', id: id, t: t);
  void fill() {
    complete('1');
    complete('2');
  }

  void notify(String method, [Packet data = const {}]) => e.fromServer({
    'method': method,
    'params': {'threadId': 't', ...data},
  });
  void done(String id, [String status = 'completed']) =>
      notify('turn/completed', {
        'turn': {'id': id, 'status': status},
      });
  void installed(String id) => notify('item/completed', {
    'turnId': id,
    'item': {'type': 'contextCompaction'},
  });
  void start(String id) => notify('turn/started', {
    'turn': {'id': id},
  });
  void finish(String id) {
    start(id);
    installed(id);
    done(id);
  }

  Packet input(int id) => {
    'id': id,
    'method': 'turn/start',
    'params': {
      'threadId': 't',
      'model': 'another',
      'input': [
        {'type': 'text', 'text': '原文'},
      ],
      'outputSchema': {'type': 'object'},
    },
  };
  setUp(() => setup());
  test('带推理强度的续聊能同时加载压缩设置，保留已选强度', () {
    setup(limit: 90, resume: false);
    e.trust['test'] = {'enabled': true};
    final selected = {'model_reasoning_effort': 'medium'};
    e.fromClient({
      'id': 'handoff',
      'method': 'thread/start',
      'params': <String, dynamic>{'config': selected},
    });
    expect(sent.single['params']['config'], {
      'model_reasoning_effort': 'medium',
      'hooks.state': {
        'test': {'enabled': true},
      },
      'features.hooks': true,
    });
  });
  test('只包装本地标准流，不影响其他 CLI 命令', () {
    expect(wraps(['app-server', '--listen', 'stdio://']), isTrue);
    for (final args in [
      ['exec'],
      ['app-server', 'generate-ts'],
      ['app-server', '--listen=unix://'],
      ['app-server', '--print-startup-config'],
      ['app-server', 'daemon'],
    ]) {
      expect(wraps(args), isFalse);
    }
  });
  test('旧配置缺省关闭，序列化与阈值边界', () {
    final p = Profile(
      name: '日常',
      id: uuid(),
      revision: uuid(),
      url: 'https://example.invalid',
    );
    expect(Profile.from(p.toJson()).compact, isNull);
    for (final n in [1, 2, 90, 95, 96]) {
      final next = Profile.from({
        ...p.toJson(),
        'compact': CompactOptions(threshold: n).toJson(),
      });
      if (n == 1 || n == 96) {
        expect(next.checked, throwsA(isA<String>()));
      } else {
        expect(next.checked().compact!.threshold, n);
      }
    }
  });
  test('不重复计数，不计失败、空响应和压缩，线程间互不影响', () {
    complete('a');
    complete('a');
    complete('');
    event('PostModelRequest', id: 'b', status: 'failed');
    event('PostModelRequest', id: 'c', kind: 'compaction');
    complete('a', t: 'b');
    complete('d', t: 'b');
    expect(e.get('t').count, 1);
    expect(e.get('b').count, 2);
    expect(Counter(e.get('t').data).add('a'), isFalse);
  });
  test('90/90 空闲不触发，下一次提交原样且仅一次', () {
    setup(limit: 90);
    for (int i = 0; i < 90; i++) {
      complete('r$i');
    }
    now = 900000;
    e.tick();
    expect(sent, isEmpty);
    e.fromClient(input(6));
    expect(sent.single['method'], 'thread/compact/start');
    e.fromServer({'id': sent.single['id'], 'result': {}});
    start('compact');
    event('PostCompact', turn: 'compact');
    expect(sent, hasLength(1));
    done('compact');
    complete('next');
    done('compact');
    installed('compact');
    expect(sent, hasLength(2));
    expect(sent.last, input(6));
    expect(e.get('t').total, 1);
    expect(e.get('t').count, 1);
  });
  test('阈值3，7次生成压缩两次', () {
    setup(limit: 3);
    for (int i = 1; i <= 7; i++) {
      e.fromClient(input(i));
      if (e.plans.isNotEmpty) finish('c$i');
      complete('r$i');
    }
    expect(e.get('t').count, 1);
    expect(e.get('t').total, 2);
    expect(sent.where((m) => m['method'] == 'turn/start'), hasLength(7));
  });
  test('关闭中途续跑时只在用户新请求前压缩', () {
    setup(resume: false);
    fill();
    event('PreModelRequest');
    expect(sent, isEmpty);
    expect(replies, 3);
    e.fromClient(input(2));
    finish('c');
    expect(sent.last, input(2));
  });
  test('中途压缩等旧回合释放，原生成功才发唯一续跑', () {
    fill();
    event('PreModelRequest');
    expect(replies, 2);
    done('old', 'interrupted');
    expect(replies, 3);
    expect(sent, hasLength(1));
    finish('c');
    done('c');
    expect(sent, hasLength(2));
    expect(
      sent.last['params']['input'].single['text'],
      CompactEngine.continuation,
    );
    expect(sent.last['params'].containsKey('toolOutput'), isFalse);
  });
  bool before(String turn, String id, String digest, {String t = 't'}) =>
      e.isReplay({
        'session_id': t,
        'turn_id': turn,
        'tool_use_id': id,
        'fingerprint': digest,
      });
  void record(String turn, String id, String digest, {bool success = true}) {
    expect(before(turn, id, digest), isFalse);
    notify('item/completed', {
      'turnId': turn,
      'item': {
        'type': 'mcpToolCall',
        'id': id,
        'tool': 'verify',
        'status': success ? 'completed' : 'failed',
        'arguments': {'private': 'raw-args'},
        'result': {
          'content': [
            {'type': 'text', 'text': 'result-$id'},
          ],
          '_meta': 'private-data',
        },
      },
    });
  }

  void resumeAfterSteps() {
    start('old');
    record('old', 'a', 'first');
    record('old', 'b', 'second');
    record('old', 'c', 'failed', success: false);
    fill();
    event('PreModelRequest');
    done('old', 'interrupted');
    finish('summary');
    start('auto');
  }

  test('只在续跑开启时检查工具，键顺序不影响判断，目录及参数值参与区分', () {
    expect(CompactEngine.events(false), isNot(contains('PreToolUse')));
    expect(CompactEngine.events(true), contains('PreToolUse'));
    String? digest(Packet args, [String cwd = 'dir']) => toolFingerprint({
      'tool_name': 'verify',
      'cwd': cwd,
      'tool_input': args,
    });
    final original = digest({
      'a': 1,
      'b': {'y': 2, 'x': 3},
    });
    expect(original, isNotNull);
    expect(
      digest({
        'b': {'x': 3, 'y': 2},
        'a': 1,
      }),
      original,
    );
    expect(
      digest({
        'a': 1,
        'b': {'y': 2, 'x': 3},
      }, 'other'),
      isNot(original),
    );
    expect(
      digest({
        'a': '1',
        'b': {'y': 2, 'x': 3},
      }),
      isNot(original),
    );
  });
  test('HTTP 续跑只带已完成操作类型，不发送无对应调用的工具结果', () {
    resumeAfterSteps();
    final params = sent.last['params'];
    expect(params.containsKey('toolOutput'), isFalse);
    expect(params['input'].single['type'], 'text');
    final output = params['input'].single['text'] as String;
    expect(output, endsWith('in order: mcpToolCall, mcpToolCall.'));
    for (final excluded in ['raw-args', 'private-data', 'result-', 'verify']) {
      expect(output, isNot(contains(excluded)));
    }
    expect(jsonEncode(e.get('t').data), isNot(contains('result-')));
    expect(before('auto', 'd', 'first'), isTrue);
    expect(before('auto', 'e', 'second'), isTrue);
    expect(before('auto', 'f', 'failed'), isFalse);
    expect(before('auto', 'g', 'first', t: 'other'), isFalse);
    record('auto', 'h', 'new');
    expect(before('auto', 'i', 'first'), isFalse);
  });
  test('重新发起的用户任务允许同一操作', () {
    resumeAfterSteps();
    e.fromClient(input(12));
    start('manual');
    expect(before('manual', 'another', 'first'), isFalse);
  });
  test('连续重复且没有新进展时停止自动续跑', () {
    resumeAfterSteps();
    expect(before('auto', 'repeat', 'second'), isTrue);
    fill();
    event('PreModelRequest', turn: 'auto');
    done('auto', 'interrupted');
    finish('summary2');
    expect(sent.where((m) => m['method'] == 'turn/start'), hasLength(1));
    expect(received.last['method'], 'warning');
  });
  test('旧回合延迟结束，压缩先完成也不会提前续跑', () {
    fill();
    event('PreModelRequest');
    finish('c');
    expect(sent, hasLength(1));
    done('old', 'interrupted');
    expect(sent, hasLength(2));
    expect(e.get('t').total, 1);
  });
  test('旧任务已完成时只重置计数，不再启动续跑', () {
    fill();
    event('PreModelRequest');
    done('old');
    finish('summary');
    expect(sent, hasLength(1));
    expect(e.get('t').total, 1);
    expect(e.get('t').count, 0);
  });
  test('活动目标阻止续跑', () {
    fill();
    event('PreModelRequest');
    done('old', 'interrupted');
    notify('thread/goal/updated', {
      'goal': {'status': 'active'},
    });
    finish('c');
    expect(sent, hasLength(1));
  });
  test('停止与迟到响应不会重放', () {
    fill();
    event('PreModelRequest');
    e.fromClient({
      'id': 9,
      'method': 'turn/interrupt',
      'params': {'threadId': 't'},
    });
    e.fromServer({'id': sent.first['id'], 'result': {}});
    finish('c');
    expect(sent.where((m) => m['method'] == 'turn/start'), isEmpty);
  });
  test('新输入覆盖旧输入，迟到错误不影响新计划', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    e.fromServer({
      'id': sent.first['id'],
      'error': {'code': -1},
    });
    expect(received.first['error']['code'], -32800);
    finish('next');
    expect(sent.last, input(2));
  });
  for (final how in ['timeout', 'error', 'missing', 'failed', 'disabled']) {
    test('压缩异常 $how 保留计数且不重放', () {
      fill();
      e.fromClient(input(8));
      switch (how) {
        case 'timeout':
          now = 180001;
          e.tick();
        case 'error':
          e.fromServer({
            'id': sent.first['id'],
            'error': {'code': -1},
          });
        case 'missing':
          start('c');
          done('c');
        case 'failed':
          start('c');
          installed('c');
          notify('error', {'turnId': 'c'});
          done('c');
        case 'disabled':
          e.disable();
      }
      expect(sent, hasLength(1));
      expect(e.get('t').count, 2);
      expect(
        received.where((m) => m['id'] == 8).single['error']['code'],
        -32001,
      );
    });
  }
  test('发现缺失 Hook 时普通请求仍透传', () {
    e.fromClient({'id': 1, 'method': 'initialize'});
    e.fromServer({'id': 1, 'result': {}});
    e.fromServer({
      'id': sent.last['id'],
      'result': {'data': []},
    });
    expect(e.ready, isFalse);
    e.get('t').count = 90;
    e.fromClient(input(9));
    expect(sent.last, input(9));
  });
  test('压缩助手只给独立窗口传递当前密钥，隔离控制参数', () {
    final source = {
      'MUXWING_PROVIDER_API_KEY': 'demo',
      'MUXWING_TOKEN': 'internal',
      'MUXWING_COMPACT_RUN': 'run',
      'MUXWING_SPEED_PROVIDER': 'mw_aaaaaaaaaaaaaaaaaaaaaaaa',
      'MUXWING_STOCK_CLI': 'cli',
      'CODEX_HOME': 'home',
    };
    final expected = {
      'CODEX_CLI_PATH': 'cli',
      'CODEX_APP_RUNTIME_CLI_PATH': 'cli',
      'CODEX_HOME': 'home',
    };
    expect(cliEnvironment(source, 'cli'), {
      ...expected,
      'MUXWING_PROVIDER_API_KEY': 'demo',
    });
    expect(
      cliEnvironment({...source, 'MUXWING_PORT': '1234'}, 'cli'),
      expected,
    );
  });

  test('旧压缩计数和路由原地沿用，新旧数据并存时不合并', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final current = compactDirectory(dir.path);
    expect(current.path, endsWith('muxwing-compact'));
    final old =
        File(path.join(dir.path, 'switcher-compact', 'route-thread.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync('preserved');
    expect(compactDirectory(dir.path).path, old.parent.path);
    current.createSync();
    expect(compactDirectory(dir.path).path, old.parent.path);
    File('${current.path}/status.json').writeAsStringSync('{}');
    expect(compactDirectory(dir.path).path, old.parent.path);
    File('${current.path}/thread.json').writeAsStringSync('{}');
    expect(compactDirectory(dir.path).path, current.path);
    expect(old.readAsStringSync(), 'preserved');
    final counter = File('${old.parent.path}/saved.json')
      ..writeAsStringSync('{"count":17}');
    final file = compactFile(compactDirectory(dir.path), 'saved.json');
    expect(Counter(readObject(file)).count, 17);
    atomicWrite(file, {'count': 18});
    expect(readObject(counter)['count'], 18);
    expect(File('${current.path}/saved.json').existsSync(), isFalse);
  });

  test('压缩进度不读取前台窗口，过滤官方、失联和过期数据，最近生成排在前面', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/muxwing-compact/status.json')
      ..createSync(recursive: true);
    final state = {'pid': 1, 'home': dir.path, 'compactRun': 'run'};
    final data = {
      'run': 'run',
      'ready': true,
      'shared': true,
      'updated': DateTime.now().millisecondsSinceEpoch,
      'threads': {
        for (final (key, t) in [('a', 1), ('b', 2), ('openai', 3)])
          key: {
            'provider': key,
            'threshold': 90,
            'count': t,
            'compactions': 1,
            'updated': t,
          },
        'oldOfficial': {'threshold': null, 'count': 17, 'compactions': 0},
      },
    };
    file.writeAsStringSync(jsonEncode(data));
    Future<List<ProgressRow>> read() => compressionProgress(
      {official: state, sharedWindow: state},
      {'a': '甲', 'b': '乙'},
    );
    final rows = await read();
    expect(rows.map((r) => r.name), ['乙', '甲']);
    expect(rows.first.count, 2);
    expect(rows.first.total, 1);
    state['compactRun'] = 'other';
    expect(await read(), isEmpty);
    state['compactRun'] = 'run';
    data['updated'] = 0;
    file.writeAsStringSync(jsonEncode(data));
    expect(await read(), isEmpty);
    file.writeAsStringSync(
      jsonEncode({
        'run': 'run',
        'ready': true,
        'threshold': 23,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threads': {
          'first': {'count': 2, 'compactions': 3},
        },
      }),
    );
    final single = await compressionProgress(
      {official: state, 'a': state},
      {'a': '独立'},
    );
    expect(single.single.name, '独立');
    expect(single.single.threshold, 23);
  });

  test('压缩策略持久化，停用后保留阈值与续跑偏好', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(CompressionPolicy.load(dir.path), isNull);
    const options = CompactOptions(threshold: 33, resume: true);
    const CompressionPolicy(true, options).save(dir.path);
    expect(CompressionPolicy.load(dir.path)!.effective!.threshold, 33);
    const CompressionPolicy(false, options).save(dir.path);
    final off = CompressionPolicy.load(dir.path)!;
    expect(off.effective, isNull);
    expect(off.options.resume, isTrue);
    expect(off.options.threshold, 33);
  });

  testWidgets('主界面统一开关和阈值，不写入单个配置，不自动开启续跑', (tester) async {
    tester.view.physicalSize = const Size(516, 584);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final profiles = List.generate(
      3,
      (i) => Profile(
        name: '站点$i',
        id: uuid(),
        revision: uuid(),
        url: 'https://example.invalid',
        keyID: uuid(),
        compact: i == 0 ? const CompactOptions(resume: true) : null,
      ),
    );
    await tester.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': profiles.map((p) => p.toJson()).toList(),
            'compressionRoot': dir.path,
          };
        }
        if (m == 'poll') {
          return {
            official: {'pid': 1},
          };
        }
        if (m == 'save' || m == 'launch' || m == 'quit') fail('不应修改配置或客户端');
        return null;
      }),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('沿用各配置'), findsOneWidget);
    await tester.tap(find.byType(CupertinoSwitch));
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.effective!.resume, false);
    expect(find.textContaining('等待 API 会话'), findsOneWidget);
    await tester.tap(find.byTooltip('压缩设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '25');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.effective!.threshold, 25);
    await tester.tap(find.byType(CupertinoSwitch));
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.enabled, false);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
