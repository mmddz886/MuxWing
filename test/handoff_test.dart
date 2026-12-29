import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/shared.dart';
import '../tool/handoff.dart';
import '../tool/mux.dart';

class _CancelPicker extends MuxChannel {
  _CancelPicker() : super(0, '');

  @override
  Future<Json> request(String path, [Json? body]) async {
    expect(path, 'confirm');
    return {'ok': false};
  }
}

void main() {
  test('跨官方取消时刷新输出不会立即覆盖选择，也不回放已过期的设置', () async {
    const api = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
    for (final newer in [false, true]) {
      final sent = <Json>[], received = <Json>[];
      final flushed = Completer<void>();
      final router = MuxRouter(
        {
          api: {
            'ids': [standardModel],
          },
        },
        true,
        _CancelPicker(),
        sent.add,
        received.add,
        flushClient: () => flushed.future,
        summarize: (_, _, _) async => fail('取消时不应生成摘要'),
      )..ready = true;
      router.origins['chat'] = router.bindings['chat'] = api;
      void snapshot(String effort) => router.fromServer({
        'method': 'thread/settings/updated',
        'params': {
          'threadId': 'chat',
          'threadSettings': {
            'modelProvider': api,
            'model': standardModel,
            'effort': effort,
            'collaborationMode': {
              'settings': {'model': standardModel, 'reasoning_effort': effort},
            },
          },
        },
      });
      snapshot('low');
      received.clear();
      router.fromClient({
        'id': 1,
        'method': 'thread/settings/update',
        'params': {
          'threadId': 'chat',
          'model': standardModel,
          'effort': 'medium',
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(received.single, {'id': 1, 'result': <String, dynamic>{}});
      expect(router.busy, contains('chat'));
      flushed.complete();
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(1));
      if (newer) snapshot('high');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(received, hasLength(2));
      expect(received.last['method'], 'thread/settings/updated');
      final settings = received.last['params']['threadSettings'];
      expect(settings['collaborationMode']['settings'], {
        'model': '$api/$standardModel',
        'reasoning_effort': newer ? 'high' : 'low',
      });
      expect(settings['effort'], newer ? 'high' : 'low');
      expect(router.busy, isEmpty);
      expect(router.bindings['chat'], api);
      expect(sent, isEmpty);
    }
  });

  test('只整理已完成对话，排除附件、工具、思考、密钥和未完成输入', () {
    final text = historyForSummary([
      {
        'status': 'completed',
        'items': [
          {
            'type': 'userMessage',
            'content': [
              {
                'type': 'text',
                'text': '目标：测试\nAPI_KEY=private-value\nBearer hidden',
              },
              {'type': 'image', 'url': 'private.png'},
            ],
          },
          {'type': 'agentMessage', 'text': '进展：完成\nsk-test12345678'},
          {'type': 'agentMessage', 'phase': 'commentary', 'text': 'internal'},
          {'type': 'reasoning', 'text': 'reasoning'},
          {'type': 'functionCallOutput', 'text': 'tool'},
        ],
      },
      {
        'status': 'inProgress',
        'items': [
          {'type': 'agentMessage', 'text': 'pending'},
        ],
      },
    ]);
    expect(text, contains('目标：测试'));
    expect(text, contains('进展：完成'));
    for (final secret in [
      'private',
      'hidden',
      'tool',
      'test123',
      'internal',
      'reasoning',
      'pending',
    ]) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('短对话只在本地整理，历史和待发文字分节', () async {
    var calls = 0;
    final draft = await prepareDraft('用户：你好\n助手：你好！', '继续\n第二行', () async {
      calls++;
      return '不应调用';
    });
    expect(calls, 0);
    expect(draft.document, {
      'section': '上次对话',
      'body': '用户：你好\n助手：你好！',
      'pending': '继续\n第二行',
    });
    expect(draft.copyText, endsWith('## 本次需求\n\n继续\n第二行'));
  });

  test('表情按码点计数，换行较多的本地文档保留末尾', () async {
    final history = '用户：${'😀\n' * 550}末尾';
    var calls = 0;
    final draft = await prepareDraft(history, '', () async {
      calls++;
      return '';
    });
    expect(calls, 0);
    expect(draft.body, endsWith('末尾'));
  });

  test('长对话使用原模型，失败时回退到标明省略的本地节选', () async {
    final history = '用户：起始目标\n${'任务' * 900}\n助手：近期进度';
    final summary = await prepareDraft(
      history,
      '',
      () async => '### 当前进展\n- 完成\n密码：sensitive',
    );
    expect(summary.copyText, contains('## 对话摘要\n\n### 当前进展\n- 完成'));
    expect(summary.body, isNot(contains('起始目标')));
    expect(summary.body, isNot(contains('sensitive')));
    final fallback = await prepareDraft(
      history,
      '待发',
      () async => throw const FormatException(),
    );
    expect(fallback.section, contains('对话节选（未生成摘要）'));
    expect(fallback.body, contains('起始目标'));
    expect(fallback.body, contains('近期进度'));
    expect(fallback.copyText, endsWith('## 本次需求\n\n待发'));
  });

  test('长聊天保留开头目标和最近进展，限制摘要长度', () {
    final text = historyForSummary([
      {
        'status': 'completed',
        'items': [
          for (int i = 0; i < 70; i++)
            {'type': 'agentMessage', 'text': '第$i段：${'中' * 1300}'},
        ],
      },
    ]);
    expect(text.length, lessThan(24000));
    expect(text, contains('第0段'));
    expect(text, contains('第69段'));
    expect(text, contains('中间部分省略'));
  });

  test('续聊必须明确同意并匹配一次性凭证，不授权原聊天切换或发送', () async {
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
    final p = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '测试站',
      url: 'http://127.0.0.1:${server.port}',
    );
    final prompts = <SwitchPrompt>[], deliveries = <Json>[];
    bool accept = false;
    final hub = await SharedHub.start(
      [p],
      true,
      (_, _) async => 'secret',
      (prompt) async {
        prompts.add(prompt);
        return accept;
      },
      selection: (_, _) => (ids: [standardModel], v1: false),
      deliver: (args) async {
        deliveries.add(args);
      },
    );
    addTearDown(hub.stop);
    final channel = MuxChannel(hub.server.port, hub.token);
    await channel.request('ready');
    final request = <String, dynamic>{
      'thread': uuid(),
      'from': providerId(p),
      'to': 'openai',
      'model': standardModel,
      'ticket': 'a' * 32,
    };
    final delivery = <String, dynamic>{
      'thread': uuid(),
      'ticket': request['ticket'],
      'draft': '手动发送',
      'document': {
        'section': '上次对话',
        'body': '历史',
        'pending': '手动发送',
        'from': '测试站',
        'to': '官方订阅',
      },
    };
    expect(await channel.request('confirm', request), {'ok': false});
    expect(prompts.single.action, '带摘要续聊');
    expect(prompts.single.title, '从测试站切换到官方订阅？');
    final toApi = SwitchPrompt(
      run: hub.run,
      source: null,
      target: p,
      model: standardModel,
      thread: uuid(),
      fork: false,
      sending: false,
      offerDraft: true,
    );
    expect(toApi.title, '从官方订阅切换到测试站？');
    expect(toApi.detail, contains('需要新建聊天'));
    expect(prompts.single.detail, contains('不会自动发送'));
    await expectLater(
      channel.request('draft', delivery),
      throwsFormatException,
    );
    accept = true;
    expect(await channel.request('confirm', {...request, 'fork': true}), {
      'ok': false,
    });
    expect(prompts.last.action, '知道了');
    expect(await channel.request('confirm', request), {
      'ok': false,
      'handoff': request['ticket'],
    });
    await expectLater(
      channel.request('draft', {...delivery, 'ticket': 'wrong'}),
      throwsFormatException,
    );
    await expectLater(
      channel.request('draft', {...delivery, 'thread': '../'}),
      throwsFormatException,
    );
    expect(deliveries, isEmpty);
    await channel.request('draft', delivery);
    await expectLater(
      channel.request('draft', delivery),
      throwsFormatException,
    );
    expect(deliveries.single, {
      'thread': delivery['thread'],
      'run': hub.run,
      'draft': '手动发送',
      'document': delivery['document'],
    });
    expect(hub.lastDraft, '手动发送');
    hub.stop();
    expect(hub.lastDraft, isNull);
  });
}
