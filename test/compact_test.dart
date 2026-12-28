import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:md_codex_switcher/model.dart';
import 'package:md_codex_switcher/compact_strip.dart';
import 'package:md_codex_switcher/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import '../tool/compact.dart' show wraps, toolFingerprint;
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
      name: '星驰',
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
  test('只显示已选本地会话，多账号歧义与过窄时隐藏', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);
    db.execute('create table settings(scope text,key text,value text)');
    void row(String s, String k, Object v) =>
        db.execute('insert into settings values(?,?,?)', [s, k, jsonEncode(v)]);
    row('a', 'desktop-last-route-v1', {'route': '/local/current'});
    expect(selectedConversation(db), (thread: 'current', width: 232));
    row('a', 'sidebar-width', 95);
    expect(selectedConversation(db), isNull);
    row('a', 'sidebar-width', 290);
    expect(selectedConversation(db)?.width, 262);
    row('b', 'desktop-last-route-v1', {'route': '/local/other'});
    expect(selectedConversation(db), isNull);
  });
  test('新聊天、纯字符串路由与后台会话分别计数，失联时不显示过期数字', () async {
    final home = Directory.systemTemp.createTempSync('strip-test-');
    addTearDown(() => home.deleteSync(recursive: true));
    final db = sqlite3.open('${home.path}/.codex-global-state.sqlite');
    addTearDown(db.dispose);
    db.execute('create table settings(scope text,key text,value text)');
    void route(Object value) {
      db.execute('delete from settings');
      db.execute('insert into settings values(?,?,?)', [
        'electron-owner-atoms:signed-out',
        'desktop-last-route-v1',
        jsonEncode(value),
      ]);
    }

    final status = File('${home.path}/switcher-compact/status.json')
      ..createSync(recursive: true);
    void publish(Map threads) => status.writeAsStringSync(
      jsonEncode({
        'run': 'active',
        'ready': true,
        'threshold': 90,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threads': threads,
      }),
    );
    Future<StripData?> read() => readStrip(home.path, 'active', 2);
    publish({});
    expect(await read(), (
      width: 232,
      count: 0,
      limit: 90,
      total: 0,
      phase: 'new',
    ));
    route('/local/current');
    expect(await read(), (
      width: 232,
      count: 0,
      limit: 90,
      total: 0,
      phase: 'waiting',
    ));
    publish({
      'current': {'count': 7, 'compactions': 1, 'phase': 'idle'},
      'background': {'count': 33, 'compactions': 4, 'phase': 'idle'},
    });
    route('/local/current?view=chat');
    expect(await read(), (
      width: 232,
      count: 7,
      limit: 90,
      total: 1,
      phase: 'idle',
    ));
    expect((await readStrip(home.path, 'other', 90))?.phase, 'offline');
    route('/local/missing');
    expect((await read())?.count, isNull);
    route('/');
    expect(await read(), (
      width: 232,
      count: 0,
      limit: 90,
      total: 0,
      phase: 'new',
    ));
    route({'route': '/new'});
    expect((await read())?.count, 0);
    for (final other in [
      '/settings',
      '/plugins',
      '/remote/id',
      {'other': '/'},
    ]) {
      route(other);
      expect(await read(), isNull);
    }
  });
  testWidgets('设置可独立开启保存，默认不在任务中自动续跑', (tester) async {
    tester.view.physicalSize = const Size(913, 584);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var p = Profile(
      name: '星驰',
      id: uuid(),
      revision: uuid(),
      url: 'https://example.invalid',
      keyID: uuid(),
    );
    await tester.pumpWidget(
      Switcher((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [p.toJson()],
          };
        }
        if (m == 'save') p = Profile.from(a['profile']);
        if (m == 'poll') return {};
        if (m == 'resolve') return 'test-key';
        return null;
      }),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder find) async {
      await tester.ensureVisible(find);
      await tester.pumpAndSettle();
      await tester.tap(find);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('管理星驰'));
    await tap(find.text('编辑配置'));
    expect(find.text('压缩阈值'), findsNothing);
    await tap(find.byType(CupertinoSwitch).at(1));
    expect(find.text('压缩阈值'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '25');
    await tap(find.text('保存'));
    expect(p.compact?.threshold, 25);
    expect(p.compact?.overlay, true);
    expect(p.compact?.resume, false);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('深色悬浮窗在窄栏和正常栏均可绘制', (tester) async {
    await tester.runAsync(() async {
      if (Platform.isMacOS && Platform.environment['STRIP_PREVIEW'] != null) {
        final font = FontLoader('.AppleSystemUIFont');
        font.addFont(
          File(
            '/System/Library/Fonts/Hiragino Sans GB.ttc',
          ).readAsBytes().then((b) => ByteData.view(b.buffer)),
        );
        await font.load();
      }
      for (final width in [100, 232, 262]) {
        final blank = width == 232;
        final pixels = await drawStrip((
          width: width,
          count: blank ? 0 : 37,
          limit: 90,
          total: blank ? 0 : 2,
          phase: blank ? 'new' : 'idle',
        ));
        expect(pixels.length, width * 88 * 16);
        if (Platform.environment['STRIP_PREVIEW'] != null && width >= 232) {
          Directory('build/ac-check').createSync(recursive: true);
          File(
            'build/ac-check/${blank ? "new" : "panel"}.rgba',
          ).writeAsBytesSync(pixels);
        }
      }
    });
  });
}
