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
import 'profile_settings.dart';

void main() {
  final sent = <Packet>[], received = <Packet>[];
  late CompactEngine e;
  int now = 0, replies = 0;
  void setup({
    int limit = 2,
    bool resume = true,
    bool? midTask,
    String mode = "count",
    String? Function(String)? provider,
  }) {
    sent.clear();
    received.clear();
    now = 0;
    replies = 0;
    e = CompactEngine(
      server: sent.add,
      client: received.add,
      command: 'own',
      threshold: limit,
      mode: mode,
      provider: provider,
      resume: resume,
      midTask: midTask,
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
  void accepted(Object id, String turn) => e.fromServer({
    'id': id,
    'result': {
      'turn': {'id': turn},
    },
  });
  void summaryStarted(String turn) => notify('item/started', {
    'turnId': turn,
    'item': {'type': 'contextCompaction'},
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
      accepted(i, 'turn$i');
      complete('r$i');
      done('turn$i');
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
  test('旧版压缩设置保持原中途压缩与续跑语义，新字段可独立暂停', () {
    for (final resume in [false, true]) {
      final legacy = CompactOptions.from({'threshold': 90, 'resume': resume});
      expect(legacy.midTaskEnabled, resume);
      expect(legacy.toJson().containsKey('midTask'), false);
    }
    final paused = CompactOptions.from({
      'threshold': 80,
      'resume': false,
      'midTask': true,
    });
    expect(paused.midTaskEnabled, true);
    expect(paused.resume, false);
    expect(CompactOptions.from(paused.toJson()).midTaskEnabled, true);
  });
  test('长任务达到阈值可中途压缩并暂停，不自动重发原任务', () {
    setup(limit: 90, resume: false, midTask: true);
    for (int i = 0; i < 89; i++) {
      complete('r$i');
    }
    event('PreModelRequest');
    expect(sent, isEmpty);
    complete('r89');
    event('PreModelRequest');
    expect(sent.single['method'], 'thread/goal/get');
    e.fromServer({
      'id': sent.single['id'],
      'result': {'goal': null},
    });
    expect(sent.last['method'], 'thread/compact/start');
    done('old', 'interrupted');
    finish('compact');
    expect(sent, hasLength(2));
    expect(e.get('t').count, 0);
    expect(e.awaitingContinuation, contains('t'));
    expect(received.last['params']['message'], contains('手动继续'));
    e.fromClient(input(7));
    expect(sent.last, input(7));
    expect(sent, hasLength(3));
    expect(e.awaitingContinuation, isEmpty);
  });
  test('中途压缩先确认暂停原生活动目标，保留目标文本和预算', () {
    setup(resume: false, midTask: true);
    fill();
    event('PreModelRequest');
    final query = sent.single;
    expect(query['method'], 'thread/goal/get');
    e.fromServer({
      'id': query['id'],
      'result': {
        'goal': {'status': 'active', 'objective': 'work', 'tokenBudget': 1000},
      },
    });
    final pause = sent.last;
    expect(pause['method'], 'thread/goal/set');
    expect(pause['params'], {
      'threadId': 't',
      'status': 'paused',
      'origin': 'automatic',
    });
    expect(sent.where((m) => m['method'] == 'thread/compact/start'), isEmpty);
    done('old', 'interrupted');
    e.fromServer({
      'id': pause['id'],
      'result': {
        'goal': {'status': 'paused', 'objective': 'work', 'tokenBudget': 1000},
      },
    });
    expect(sent.last['method'], 'thread/compact/start');
    finish('compact');
    expect(e.awaitingContinuation, contains('t'));
    expect(sent.where((m) => m['method'] == 'turn/start'), isEmpty);
    notify('thread/goal/updated', {
      'goal': {'status': 'active'},
    });
    expect(e.awaitingContinuation, isEmpty);
  });
  for (final failure in ['query', 'pause', 'unconfirmed']) {
    test('原生目标准备失败 $failure 不压缩、不虚报暂停、不启动任务', () {
      setup(resume: false, midTask: true);
      fill();
      event('PreModelRequest');
      final query = sent.single['id'];
      if (failure == 'query') {
        e.fromServer({
          'id': query,
          'error': {'code': -32601, 'message': 'unsupported'},
        });
      } else {
        e.fromServer({
          'id': query,
          'result': {
            'goal': {'status': 'active'},
          },
        });
        e.fromServer({
          'id': sent.last['id'],
          if (failure == 'pause')
            'error': {'code': -32601, 'message': 'unsupported'}
          else
            'result': {
              'goal': {'status': 'active'},
            },
        });
      }
      expect(e.plans, isEmpty);
      expect(e.awaitingContinuation, isEmpty);
      expect(e.errors, contains('t'));
      expect(replies, 3);
      expect(
        sent.where(
          (m) => const {
            'thread/compact/start',
            'turn/start',
          }.contains(m['method']),
        ),
        isEmpty,
      );
      expect(received.last['params']['message'], contains('本次未压缩'));
    });
  }
  for (final stage in ['query', 'pause']) {
    test('原生目标 $stage 阶段取消后迟到确认不再发起压缩', () {
      setup(resume: false, midTask: true);
      fill();
      event('PreModelRequest');
      if (stage == 'pause') {
        e.fromServer({
          'id': sent.last['id'],
          'result': {
            'goal': {'status': 'active'},
          },
        });
      }
      final pending = sent.last['id'];
      e.fromClient({
        'id': 'stop',
        'method': 'turn/interrupt',
        'params': {'threadId': 't', 'turnId': 'old'},
      });
      e.fromServer({
        'id': pending,
        'result': {
          'goal': {'status': stage == 'pause' ? 'paused' : 'active'},
        },
      });
      expect(e.plans, isEmpty);
      expect(e.awaitingContinuation, isEmpty);
      expect(sent.where((m) => m['method'] == 'thread/compact/start'), isEmpty);
      expect(replies, 3);
    });
  }
  test('原生或用户启动新回合后不再显示等待手动继续', () {
    e.awaitingContinuation.add('t');
    start('native');
    expect(e.awaitingContinuation, isEmpty);
    e.awaitingContinuation.add('t');
    event('PreModelRequest');
    expect(e.awaitingContinuation, isEmpty);
  });
  test('原生目标准备十秒超时保留原任务追踪，迟到确认不得启动压缩', () {
    setup(resume: false, midTask: true);
    e.fromClient(input(1));
    accepted(1, 'old');
    fill();
    event('PreModelRequest');
    final query = sent.last['id'];
    e.fromClient(input(2));
    now = 10001;
    e.tick();
    expect(e.plans, isEmpty);
    expect(e.draining['t']?.turn, 'old');
    expect(e.awaitingContinuation, isEmpty);
    expect(replies, 3);
    expect(received.where((m) => m['id'] == 2).single['error'], isNotNull);
    e.fromServer({
      'id': query,
      'result': {
        'goal': {'status': 'active'},
      },
    });
    expect(sent.where((m) => m['method'] == 'thread/compact/start'), isEmpty);
    expect(sent.where((m) => m['method'] == 'thread/goal/set'), isEmpty);
    e.fromClient(input(3));
    expect(sent.where((m) => m['method'] == 'turn/start'), hasLength(1));
    done('old');
    expect(sent.last, input(3));
  });
  test('明确关闭中途压缩时旧续跑偏好不会触发中断', () {
    setup(resume: true, midTask: false);
    fill();
    event('PreModelRequest');
    expect(sent, isEmpty);
    expect(e.resumeFor('t'), false);
    e.fromClient(input(3));
    expect(sent.single['method'], 'thread/compact/start');
  });
  test('同一任务的多个原生压缩按项目编号独立计数并拦截重复通知', () {
    void native(String item) => notify('item/completed', {
      'turnId': 'long-turn',
      'item': {'type': 'contextCompaction', 'id': item},
    });
    fill();
    native('first');
    complete('after-first');
    native('first');
    expect(e.get('t').count, 1);
    expect(e.get('t').total, 1);
    native('second');
    expect(e.get('t').count, 0);
    expect(e.get('t').total, 2);
    final restored = Counter(e.get('t').data);
    expect(restored.resetExternal('long-turn', 'second'), false);
    final old = Counter({
      'turns': ['old-turn'],
      'compactions': 1,
    });
    expect(old.resetExternal('old-turn', null), false);
    expect(old.resetExternal('new-turn', null), true);
  });
  test('仅识别结构化轮数限制错误，手动或原生压缩成功后恢复', () {
    notify('error', {
      'error': {'message': 'session_turn_limit_exceeded'},
    });
    expect(e.turnLimited, isEmpty);
    notify('error', {
      'turnId': 'old',
      'error': {
        'message': jsonEncode({
          'error': {'code': 'session_turn_limit_exceeded'},
        }),
      },
    });
    expect(e.turnLimited, contains('t'));
    expect(e.reasons['t'], contains('/compact'));
    expect(sent, isEmpty);
    installed('native-recovery');
    expect(e.turnLimited, isEmpty);
    expect(e.errors, isEmpty);
    expect(e.reasons, isEmpty);
  });
  test('压缩本身被轮数限制拒绝时不会提交尚未发送的原消息', () {
    fill();
    e.fromClient(input(8));
    summaryStarted('summary');
    start('summary');
    notify('error', {
      'turnId': 'summary',
      'error': {'code': 'session_turn_limit_exceeded'},
    });
    done('summary', 'failed');
    expect(e.turnLimited, contains('t'));
    expect(sent.where((m) => m['method'] == 'turn/start'), isEmpty);
    final error = received.where((m) => m['id'] == 8).single['error'];
    expect(error, isNotNull);
    expect(error['message'], contains('/compact'));
    expect(error['message'], isNot(contains('跳过压缩')));
  });
  test('发送请求直接返回轮数限制时记录状态且不重试', () {
    e.fromClient(input(4));
    e.fromServer({
      'id': 4,
      'error': {
        'message': jsonEncode({
          'error': {'code': 'session_turn_limit_exceeded'},
        }),
      },
    });
    expect(e.turnLimited, contains('t'));
    expect(sent, hasLength(1));
    expect(received.where((m) => m['id'] == 4), hasLength(1));
  });
  test('轮数限制立即拒绝排队消息，随后成功结束通知也不自动发送', () {
    e.fromClient(input(1));
    accepted(1, 'active');
    e.fromClient(input(2));
    notify('error', {
      'turnId': 'active',
      'error': {'code': 'session_turn_limit_exceeded'},
    });
    expect(received.where((m) => m['id'] == 2).single['error'], isNotNull);
    done('active');
    expect(sent, hasLength(1));
    expect(e.waiting, isEmpty);
  });
  test('已完成摘要的迟到错误不会把恢复成功的会话重新标成轮数上限', () {
    fill();
    e.fromClient(input(1));
    finish('summary');
    notify('error', {
      'turnId': 'summary',
      'error': {'code': 'session_turn_limit_exceeded'},
    });
    expect(e.turnLimited, isEmpty);
    expect(e.get('t').total, 1);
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
    accepted(sent.last['id'], 'auto');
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
    expect(before('auto', 'i', 'first'), isTrue);
  });
  test('重新发起的用户任务允许同一操作', () {
    resumeAfterSteps();
    done('auto');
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
  test('压缩期间连续发送仅压缩一次，等待前一条成功结束', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    expect(sent.single['method'], 'thread/compact/start');
    finish('summary');
    expect(sent.last, input(1));
    e.fromServer({
      'id': 1,
      'result': {
        'turn': {'id': 'first'},
      },
    });
    done('unrelated');
    expect(sent.last, input(1));
    done('first');
    done('first');
    expect(sent.skip(1), [input(1), input(2)]);
    expect(e.get('t').source, 'muxwing');
  });
  test('摘要后消息仍在处理中，后续提交等待对应回合完成', () {
    fill();
    e.fromClient(input(1));
    finish('summary');
    e.fromClient(input(2));
    expect(sent.skip(1), [input(1)]);
    accepted(1, 'first');
    e.fromClient(input(3));
    done('other');
    expect(sent.skip(1), [input(1)]);
    done('first');
    expect(sent.skip(1), [input(1), input(2)]);
    accepted(2, 'second');
    done('second', 'failed');
    expect(received.singleWhere((m) => m['id'] == 3)['error']['code'], -32800);
    expect(e.busy('t'), isFalse);
  });
  test('收到回合结束后才收到发送回执，仍只按已确认的回合推进队列', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    finish('summary');
    start('first');
    done('first');
    done('unrelated', 'failed');
    expect(sent.skip(1), [input(1)]);
    accepted(1, 'first');
    expect(sent.skip(1), [input(1), input(2)]);
    expect(received.indexWhere((m) => m['id'] == 1), isNonNegative);
  });
  test('过期停止请求不能撤回普通回合排队的消息', () {
    e.fromClient(input(1));
    accepted(1, 'first');
    e.fromClient(input(2));
    e.fromClient({
      'id': 3,
      'method': 'turn/interrupt',
      'params': {'threadId': 't', 'turnId': 'not-first'},
    });
    done('first');
    expect(sent.last, input(2));
    expect(received.where((m) => m['id'] == 2), isEmpty);
  });
  test('已提交停止的原回合在确认结束前继续阻止后续请求进入 CLI', () {
    e.fromClient(input(1));
    accepted(1, 'first');
    e.fromClient(input(2));
    final stop = {
      'id': 3,
      'method': 'turn/interrupt',
      'params': {'threadId': 't', 'turnId': 'first'},
    };
    e.fromClient(stop);
    expect(received.singleWhere((m) => m['id'] == 2)['error']['code'], -32800);
    e.fromClient(input(4));
    expect(sent, [input(1), stop]);
    done('first', 'interrupted');
    expect(received.singleWhere((m) => m['id'] == 4)['error']['code'], -32800);
    e.fromClient(input(5));
    expect(sent, [input(1), stop, input(5)]);
  });
  test('未确认摘要身份的失败和迟到的 PostCompact 都不放行', () {
    fill();
    e.fromClient(input(1));
    event('PostCompact', turn: 'old');
    start('other');
    done('other', 'failed');
    expect(sent, hasLength(1));
    expect(received.singleWhere((m) => m['id'] == 1)['error']['code'], -32001);
  });
  test('客户端压缩期间排队，完成后只发送一次并标记来源', () {
    fill();
    e.fromClient({
      'id': 77,
      'method': 'thread/compact/start',
      'params': {'threadId': 't'},
    });
    e.fromClient(input(1));
    e.fromServer({'id': 77, 'result': {}});
    expect(sent.single['id'], 77);
    finish('manual');
    expect(sent.last, input(1));
    expect(e.get('t').source, 'manual');
    expect(e.get('t').total, 1);
  });
  test('压缩时拒绝第二个手动请求，不取消已在等待的输入', () {
    fill();
    e.fromClient(input(1));
    e.fromClient({
      'id': 77,
      'method': 'thread/compact/start',
      'params': {'threadId': 't'},
    });
    expect(received.single['error']['code'], -32001);
    finish('auto');
    expect(sent.skip(1), [input(1)]);
  });
  test('取消后上一条摘要的迟到事件不能触发后续发送或清空计数', () {
    fill();
    e.fromClient(input(1));
    start('aborted');
    e.fromClient({
      'method': 'turn/interrupt',
      'params': {'threadId': 't'},
    });
    e.fromClient(input(2));
    start('aborted');
    installed('aborted');
    done('aborted');
    expect(e.get('t').count, 2);
    expect(sent.where((m) => m['method'] == 'turn/start'), isEmpty);
    finish('valid');
    expect(sent.where((m) => m['method'] == 'turn/start'), [input(2)]);
    notify('thread/tokenUsage/updated', {
      'turnId': 'valid',
      'tokenUsage': {
        'last': {'totalTokens': 300},
        'modelContextWindow': 500,
      },
    });
    expect(e.get('t').used, isNull);
  });
  test('停止摘要后立刻发送，等待旧摘要结束才发起下一次压缩', () {
    fill();
    e.fromClient(input(1));
    start('aborted');
    summaryStarted('aborted');
    final stop = {
      'id': 3,
      'method': 'turn/interrupt',
      'params': {'threadId': 't', 'turnId': 'aborted'},
    };
    e.fromClient(stop);
    e.fromClient(input(2));
    expect(sent.map((p) => p['method']), [
      'thread/compact/start',
      'turn/interrupt',
    ]);
    expect(received.singleWhere((m) => m['id'] == 1)['error']['code'], -32800);
    done('aborted', 'interrupted');
    expect(sent.last['method'], 'thread/compact/start');
    done('aborted', 'interrupted');
    finish('valid');
    expect(sent.where((m) => m['method'] == 'turn/start'), [input(2)]);
  });
  test('会话关闭后取消队列，迟到的恢复和完成事件不得补发', () {
    e.restoring['t'] = now;
    e.fromClient(input(2));
    notify('thread/closed');
    e.restored('t');
    done('late');
    expect(sent, isEmpty);
    expect(received.where((m) => m['id'] == 2).single['error']['code'], -32800);
    expect(e.busy('t'), isFalse);
  });
  test('长任务等待从第一条排队消息开始计算，超时拒绝后不会补发', () {
    e.fromClient(input(1));
    accepted(1, 'long');
    received.clear();
    now = 200000;
    e.fromClient(input(2));
    e.tick();
    expect(received, isEmpty);
    now += 180001;
    e.tick();
    expect(received.single['id'], 2);
    e.fromClient(input(3));
    expect(sent, hasLength(1));
    done('long');
    expect(sent, [input(1), input(3)]);
  });
  test('自动续跑也等待原生回合结束，手动引导保留重复操作保护', () {
    resumeAfterSteps();
    e.fromClient({
      'id': 8,
      'method': 'turn/steer',
      'params': {'threadId': 't'},
    });
    expect(before('auto', 'repeat', 'first'), isTrue);
    e.fromClient(input(9));
    expect(sent.last['id'], 8);
    done('auto');
    expect(sent.last, input(9));
  });
  test('取消清空所有排队请求且迟到成功不重放', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    e.fromClient({
      'method': 'turn/interrupt',
      'params': {'threadId': 't'},
    });
    finish('late');
    expect(sent.where((p) => p['method'] == 'turn/start'), isEmpty);
    expect(received.where((p) => p['error']?['code'] == -32800), hasLength(2));
  });
  test('确认摘要失败只直接发送一次原消息，不重复触发摘要', () {
    fill();
    e.fromClient(input(1));
    start('summary');
    summaryStarted('summary');
    done('summary', 'failed');
    done('summary', 'failed');
    e.fromClient(input(2));
    expect(sent.skip(1), [input(1)]);
    accepted(1, 'first');
    done('first');
    expect(sent.skip(1), [input(1), input(2)]);
    expect(e.errors, contains('t'));
    expect(e.get('t').count, 2);
  });
  test('摘要重试后成功，继续按顺序发送原消息', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    start('summary');
    summaryStarted('summary');
    notify('error', {'turnId': 'summary', 'willRetry': true});
    installed('summary');
    done('summary');
    expect(e.get('t').count, 0);
    expect(e.get('t').total, 1);
    expect(e.errors, isEmpty);
    expect(sent.skip(1), [input(1)]);
    accepted(1, 'first');
    done('first');
    expect(sent.skip(1), [input(1), input(2)]);
  });
  test('失败摘要的迟到用量、计数和安装事件不能撤销暂停', () {
    fill();
    e.fromClient(input(1));
    start('summary');
    summaryStarted('summary');
    done('summary', 'failed');
    notify('thread/tokenUsage/updated', {
      'turnId': 'summary',
      'tokenUsage': {
        'last': {'totalTokens': 900},
        'modelContextWindow': 1000,
      },
    });
    event('PostModelRequest', turn: 'summary', id: 'late');
    installed('summary');
    done('summary');
    expect(e.errors, contains('t'));
    expect(e.get('t').used, isNull);
    expect(e.get('t').total, 0);
    expect(e.get('t').count, 2);
    accepted(1, 'first');
    done('first');
    e.fromClient(input(2));
    expect(sent.skip(1), [input(1), input(2)]);
  });
  test('压缩期间的引导请求不取消原来排队的用户消息', () {
    fill();
    e.fromClient(input(1));
    e.fromClient(input(2));
    final steer = {
      'id': 3,
      'method': 'turn/steer',
      'params': {'threadId': 't', 'expectedTurnId': 'previous'},
    };
    e.fromClient(steer);
    expect(sent.single['method'], 'thread/compact/start');
    expect(received.single['id'], 3);
    expect(received.single['error'], isNotNull);
    finish('summary');
    accepted(1, 'first');
    done('first');
    expect(sent.skip(1), [input(1), input(2)]);
  });
  test('过期的停止请求不会撤回当前压缩和队列', () {
    fill();
    e.fromClient(input(1));
    start('summary');
    e.fromClient({
      'id': 3,
      'method': 'turn/interrupt',
      'params': {'threadId': 't', 'turnId': 'previous'},
    });
    finish('summary');
    expect(received.where((m) => m['id'] == 1), isEmpty);
    expect(sent.last, input(1));
  });
  test('失败后新消息跳过压缩，手动压缩后恢复', () {
    fill();
    e.fromClient(input(1));
    e.fromServer({
      'id': sent.first['id'],
      'error': {'code': -1},
    });
    e.fromClient(input(2));
    expect(sent.last, input(2));
    event('PreModelRequest');
    expect(sent, hasLength(2));
    expect(e.errors, contains('t'));
    accepted(2, 'bypass');
    done('bypass');
    finish('manual');
    expect(e.errors, isEmpty);
    expect(e.get('t').source, 'external');
    fill();
    e.fromClient(input(3));
    expect(sent.last['method'], 'thread/compact/start');
  });
  test('恢复期间只等待当前会话，完成后重新检查阈值', () {
    e.restoring['t'] = now;
    e.fromClient(input(1));
    expect(sent, isEmpty);
    e.fromClient(input(2)..['params']['threadId'] = 'other');
    expect(sent.single['id'], 2);
    fill();
    e.restored('t');
    expect(sent.last['method'], 'thread/compact/start');
    finish('summary');
    expect(sent.last, input(1));
  });
  test('历史恢复与手动压缩不会并行修改计数', () {
    e.restoring['t'] = now;
    e.fromClient({
      'id': 77,
      'method': 'thread/compact/start',
      'params': {'threadId': 't'},
    });
    expect(sent, isEmpty);
    expect(received.single['id'], 77);
    expect(received.single['error'], isNotNull);
    e.restored('t');
    expect(e.busy('t'), isFalse);
  });
  test('慢扫描有界降级，迟到恢复不再触发', () {
    e.restoring['t'] = now;
    e.fromClient(input(1));
    now = 5001;
    e.tick();
    e.restored('t');
    expect(sent.single, input(1));
    expect(received.single['method'], 'warning');
  });
  test('不对聚合窗口官方会话读取历史、计数或压缩', () {
    e = CompactEngine(
      server: sent.add,
      client: received.add,
      command: 'own',
      threshold: 2,
      resume: true,
      policy: (_) => null,
      load: (_) => fail('读取了官方计数'),
      save: (_, c) => fail('写入了官方计数'),
      restore: (_, path) => fail('读取了官方历史'),
      changed: () {},
      clock: () => now,
    )..ready = true;
    e.fromClient({
      'id': 91,
      'method': 'thread/resume',
      'params': {'threadId': 't'},
    });
    e.fromServer({
      'id': 91,
      'result': {
        'thread': {'id': 't', 'path': 'file'},
      },
    });
    complete('id');
    installed('native');
    e.fromClient(input(92));
    expect(sent.map((r) => r['id']), [91, 92]);
    expect(e.counters, isEmpty);
  });
  test('聚合路由独立控制中途压缩和续跑，旧设置兼容且官方会话排除', () {
    final routes = <String, Packet>{
      'pause': {'threshold': 2, 'midTask': true, 'resume': false},
      'disabled': {'threshold': 2, 'midTask': false, 'resume': true},
      'legacy': {'threshold': 2, 'resume': true},
    };
    final saved = <String>{};
    e = CompactEngine(
      server: sent.add,
      client: received.add,
      command: 'own',
      threshold: 2,
      resume: true,
      midTask: true,
      policy: (t) => routes[t],
      load: (t) {
        expect(t, isNot('official'));
        return Counter({});
      },
      save: (t, c) => saved.add(t),
      changed: () {},
      clock: () => now,
    )..ready = true;
    for (final t in [...routes.keys, 'official']) {
      complete('first', t: t);
      complete('second', t: t);
    }
    expect(saved, routes.keys.toSet());
    expect(e.counters.containsKey('official'), false);
    expect(e.midTaskFor('pause'), true);
    expect(e.resumeFor('pause'), false);
    expect(e.midTaskFor('disabled'), false);
    expect(e.resumeFor('disabled'), false);
    expect(e.midTaskFor('legacy'), true);
    expect(e.resumeFor('legacy'), true);
    expect(e.midTaskFor('official'), false);
    expect(e.resumeFor('official'), false);
    event('PreModelRequest', t: 'disabled');
    event('PreModelRequest', t: 'official');
    expect(sent, isEmpty);
    event('PreModelRequest', t: 'legacy', turn: 'legacy-old');
    expect(sent.single['method'], 'thread/compact/start');
    expect(sent.single['params']['threadId'], 'legacy');
    event('PreModelRequest', t: 'pause', turn: 'pause-old');
    expect(sent.last['method'], 'thread/goal/get');
    expect(sent.last['params']['threadId'], 'pause');
    e.fromServer({
      'id': sent.last['id'],
      'result': {'goal': null},
    });
    expect(sent.last['method'], 'thread/compact/start');
    expect(sent.last['params']['threadId'], 'pause');
    expect(e.plans.keys.toSet(), {'legacy', 'pause'});
    for (final t in ['legacy', 'pause']) {
      void server(String method, Packet params) => e.fromServer({
        'method': method,
        'params': {'threadId': t, ...params},
      });
      server('turn/completed', {
        'turn': {'id': '$t-old', 'status': 'interrupted'},
      });
      server('turn/started', {
        'turn': {'id': '$t-summary'},
      });
      server('item/completed', {
        'turnId': '$t-summary',
        'item': {'type': 'contextCompaction', 'id': '$t-item'},
      });
      server('turn/completed', {
        'turn': {'id': '$t-summary', 'status': 'completed'},
      });
    }
    final continuations = sent.where((m) => m['method'] == 'turn/start');
    expect(continuations.single['params']['threadId'], 'legacy');
    expect(e.awaitingContinuation, {'pause'});
    expect(e.get('pause').count, 0);
    expect(e.get('legacy').count, 0);
    expect(e.get('disabled').count, 2);
    expect(e.counters.containsKey('official'), false);
  });
  test('切换模型丢弃旧窗口用量，重复设置同一模型则保留', () {
    setup(mode: 'context');
    void select(String model) => notify('thread/settings/updated', {
      'threadSettings': {'model': model},
    });
    select('first');
    notify('thread/tokenUsage/updated', {
      'tokenUsage': {
        'last': {'totalTokens': 80},
        'modelContextWindow': 100,
      },
    });
    select('first');
    expect(e.due('t'), isTrue);
    select('other');
    expect(e.due('t'), isFalse);
  });
  test('新建策略优先上下文，旧配置缺少模式仍按次数', () {
    const defaults = CompactOptions();
    expect(defaults.mode, CompactMode.adaptive);
    expect(defaults.midTaskEnabled, false);
    expect(defaults.resume, false);
    expect(CompactOptions.from(defaults.toJson()).mode, CompactMode.adaptive);
    final legacy = CompactOptions.from({'threshold': 90, 'resume': false});
    expect(legacy.mode, CompactMode.count);
    expect(CompactOptions.from(legacy.toJson()).mode, CompactMode.count);
  });
  test('上下文优先仅在缺失用量时按次数保底，有效零用量不回退', () {
    setup(mode: 'adaptive');
    fill();
    expect(e.triggerFor('t'), 'count');
    void usage(Object? last, Object? window) =>
        notify('thread/tokenUsage/updated', {
          'tokenUsage': {
            'last': {'totalTokens': last},
            'modelContextWindow': window,
          },
        });
    usage(79, 100);
    expect(e.due('t'), false, reason: '有效上下文未达标时忽略次数阈值');
    usage(0, 100);
    expect(e.triggerFor('t'), null);
    usage(80, 100);
    expect(e.triggerFor('t'), 'context');
    usage(80, null);
    expect(e.triggerFor('t'), 'count');
    usage(-1, 100);
    expect(e.triggerFor('t'), 'count');
    usage('80', 100);
    expect(e.triggerFor('t'), 'count');
    usage(80, 0);
    expect(e.triggerFor('t'), 'count');
    usage(0, 100);
    notify('thread/settings/updated', {
      'threadSettings': {'model': 'first'},
    });
    notify('thread/settings/updated', {
      'threadSettings': {'model': 'second'},
    });
    expect(e.triggerFor('t'), 'count', reason: '切换模型后旧用量不得阻止次数保底');
  });
  test('上下文优先切换服务商后丢弃旧用量并启用次数保底', () {
    var provider = 'first';
    setup(mode: 'adaptive', provider: (_) => provider);
    fill();
    notify('thread/tokenUsage/updated', {
      'tokenUsage': {
        'last': {'totalTokens': 10},
        'modelContextWindow': 100,
      },
    });
    expect(e.triggerFor('t'), null);
    provider = 'second';
    expect(e.triggerFor('t'), 'count');
    expect(e.get('t').window, null);
    notify('thread/tokenUsage/updated', {
      'tokenUsage': {
        'last': {'totalTokens': 80},
        'modelContextWindow': 100,
      },
    });
    expect(e.triggerFor('t'), 'context');
  });
  test('压缩依据仅在成功安装并结束后保存，手动或原生压缩清除依据', () {
    setup(mode: 'adaptive');
    fill();
    final c = e.get('t');
    c.source = 'muxwing';
    c.trigger = 'context';
    e.fromClient(input(1));
    expect(e.plans['t']!.trigger, 'count');
    expect(c.trigger, 'context');
    start('summary');
    installed('summary');
    expect(c.trigger, 'context', reason: '安装事件后仍需确认摘要回合成功');
    done('summary');
    expect(c.source, 'muxwing');
    expect(c.trigger, 'count');
    expect(Counter(c.data).trigger, 'count');
    expect(c.reset('manual', origin: 'manual', cause: 'context'), true);
    expect(c.trigger, null);
    expect(c.data.containsKey('trigger'), false);
    c.reset('auto', origin: 'muxwing', cause: 'context');
    c.resetExternal('native', 'native-item');
    expect(c.source, 'external');
    expect(c.trigger, null);
  });
  test('压缩失败保留上一次成功原因，不记录本次触发', () {
    setup(mode: 'adaptive');
    fill();
    final c = e.get('t')..trigger = 'context';
    e.fromClient(input(1));
    start('failed-summary');
    done('failed-summary', 'failed');
    expect(c.trigger, 'context');
    expect(c.count, 2);
    expect(e.errors, contains('t'));
  });
  test('用量策略仅使用 last，缺少有效窗口时不触发，压缩清除旧值', () {
    setup(mode: 'context');
    fill();
    void usage(int last, int? window) => notify('thread/tokenUsage/updated', {
      'tokenUsage': {
        'last': {'totalTokens': last},
        'total': {'totalTokens': 100000},
        'modelContextWindow': window,
      },
    });
    usage(90, null);
    expect(e.due('t'), isFalse);
    usage(79, 100);
    expect(e.due('t'), isFalse);
    usage(80, 100);
    e.fromClient(input(1));
    expect(sent.single['method'], 'thread/compact/start');
    finish('summary');
    expect(e.due('t'), isFalse);
    setup(mode: 'hybrid');
    usage(80, 100);
    expect(e.due('t'), isTrue);
    usage(0, 0);
    fill();
    expect(e.due('t'), isTrue);
  });
  test('多实例合并，压缩归零优先于旧会话心跳，独立过滤无效文件', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final root = compactDirectory(dir.path)..createSync();
    final folder = statusDirectory(root, 'run', create: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    void write(String name, Map threads, {bool ready = true, int age = 0}) =>
        File(path.join(folder.path, '$name.json')).writeAsStringSync(
          jsonEncode({
            'run': 'run',
            'updated': stamp - age,
            'ready': ready,
            'threshold': 90,
            'threads': threads,
          }),
        );
    Map row(int count, int updated, {int? countUpdated}) => {
      'count': count,
      'compactions': 1,
      'updated': updated,
      'countUpdated': ?countUpdated,
    };
    write('a', {'x': row(90, 1), 'y': row(4, 2)});
    write('b', {'x': row(0, 3)}, age: 200);
    write('old-counter', {'x': row(90, 4, countUpdated: 1)});
    write('empty', {});
    write('stopped', {'z': row(1, 4)}, ready: false);
    write('stale', {'w': row(3, 5)}, age: 9000);
    File(path.join(folder.path, 'bad.json')).writeAsStringSync('{');
    final rows = await compressionProgress({
      'api': {'pid': 1, 'home': dir.path, 'compactRun': 'run'},
    }, {});
    expect(rows.map((r) => r.id), ['api/x', 'api/y']);
    expect(rows.map((r) => r.count), [0, 4]);
    expect(() => statusDirectory(root, '../escape'), throwsFormatException);
  });
  test('新版进程目录存在时也读取仍在运行的旧版进度', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final root = compactDirectory(dir.path)..createSync();
    final folder = statusDirectory(root, 'run', create: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    void write(File file, String id) => file.writeAsStringSync(
      jsonEncode({
        'run': 'run',
        'updated': stamp,
        'ready': true,
        'threshold': 90,
        'threads': {
          id: {'count': 1, 'compactions': 0, 'updated': stamp},
        },
      }),
    );
    write(File(path.join(root.path, 'status.json')), 'legacy');
    write(File(path.join(folder.path, 'instance.json')), 'new');
    final rows = await compressionProgress({
      'api': {'pid': 1, 'home': dir.path, 'compactRun': 'run'},
    }, {});
    expect(rows.map((r) => r.id), unorderedEquals(['api/legacy', 'api/new']));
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

  test('旧全局中途压缩策略读取时启用自动续跑，不改写原文件', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = CompressionPolicy.file(dir.path);
    const raw =
        '{"enabled":false,"threshold":37,"mode":"hybrid",'
        '"percent":73,"midTask":true,"resume":false,"overlay":true}';
    file.writeAsStringSync(raw);
    final loaded = CompressionPolicy.load(dir.path)!;
    expect(loaded.enabled, isFalse);
    expect(loaded.options.midTaskEnabled, isTrue);
    expect(loaded.options.resume, isTrue);
    expect(loaded.options.threshold, 37);
    expect(loaded.options.percent, 73);
    expect(loaded.options.mode, CompactMode.hybrid);
    expect(loaded.options.overlay, isTrue);
    expect(file.readAsStringSync(), raw, reason: '读取不能写回旧配置');
    expect(
      CompactOptions.from({
        'threshold': 37,
        'midTask': true,
        'resume': false,
      }).resume,
      isFalse,
      reason: '单个旧 API 配置解析仍保持兼容语义',
    );
  });

  test('压缩策略持久化，停用后保留阈值与续跑偏好', () {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(CompressionPolicy.load(dir.path), isNull);
    const options = CompactOptions(
      threshold: 33,
      resume: true,
      mode: CompactMode.hybrid,
      percent: 75,
    );
    const CompressionPolicy(true, options).save(dir.path);
    expect(CompressionPolicy.load(dir.path)!.effective!.threshold, 33);
    const CompressionPolicy(false, options).save(dir.path);
    final off = CompressionPolicy.load(dir.path)!;
    expect(off.effective, isNull);
    expect(off.options.resume, isTrue);
    expect(off.options.threshold, 33);
    expect(off.options.mode, CompactMode.hybrid);
    expect(off.options.percent, 75);
  });

  testWidgets('设置内统一开关和阈值，不写入单个配置，不自动开启续跑', (tester) async {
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
    await openSettings(tester, page: 'compression');
    expect(find.text('各 API 沿用原有压缩规则'), findsOneWidget);
    await tester.tap(find.byType(CupertinoSwitch).first);
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.effective!.resume, false);
    final waiting = find.text('等待 API 会话 · 请打开 API 窗口');
    await revealSettings(tester, waiting);
    expect(waiting, findsOneWidget);
    await openCompressionDetails(tester);
    final threshold = find.byKey(const ValueKey('compression-threshold'));
    await revealSettings(tester, threshold);
    await tester.enterText(threshold, '25');
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.effective!.threshold, 25);
    final mode = find.byKey(const ValueKey('compression-mode'));
    await revealSettings(tester, mode);
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('混合 · 任一阈值达到即触发').last);
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsOneWidget);
    expect(
      CompressionPolicy.load(dir.path)!.effective!.mode,
      CompactMode.hybrid,
    );
    final policy = find.text('混合 25 次 / 80%');
    await revealSettings(tester, policy);
    expect(policy, findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('启用自动压缩'),
      -160,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey(Panel.settings)),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CupertinoSwitch).first);
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.enabled, false);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
