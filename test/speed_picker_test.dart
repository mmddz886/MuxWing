import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/catalog.dart';
import 'package:muxwing/service_tier.dart';

import '../tool/compact_engine.dart';
import '../tool/speed_picker.dart';

const site = 'mw_aaaaaaaaaaaaaaaaaaaaaaaa';
const other = 'mw_bbbbbbbbbbbbbbbbbbbbbbbb';
const model = 'model-a';
const a = '$site/$model';
const b = '$other/$model';
const legacy = 'mw_fast/$a';

Packet row(String name, {bool primary = false}) => {
  'id': name,
  'model': name,
  'displayName': name,
  'isDefault': primary,
  'defaultServiceTier': 'priority',
  'serviceTiers': [
    {'id': 'priority', 'name': 'Fast'},
    {'id': 'ultra', 'name': 'Ultrafast'},
  ],
  'additionalSpeedTiers': ['fast', 'ultra'],
  'supportedReasoningEfforts': ['medium', 'high'],
};
Packet mode(String name) => {
  'mode': 'default',
  'settings': {'model': name, 'reasoning_effort': 'high'},
};

// JSON round trips match mutable app-server packets without sharing fixtures.
class PickerTest {
  final requests = <Packet>[], output = <Packet>[];
  late final SpeedPicker picker;
  int id = 0;
  PickerTest({
    Set<String> enabled = const {a},
    String? standalone,
    String? Function(String)? bound,
  }) {
    picker = SpeedPicker(
      output.add,
      standalone: standalone,
      enabled: enabled.contains,
      hasFast: enabled.isNotEmpty,
      boundProvider: bound,
    );
  }
  void send(String method, [Packet? params]) => picker.fromClient({
    'id': ++id,
    'method': method,
    'params': jsonDecode(jsonEncode(params ?? {})),
  }, requests.add);
  void reply(Packet result) =>
      picker.fromServer({'id': id, 'result': jsonDecode(jsonEncode(result))});
  Packet get params => requests.last['params'];
  Packet get result => output.last['result'];
  List menu(List<Packet> rows) {
    send('model/list');
    reply({'data': rows});
    return result['data'];
  }

  void open(String name, {String? actual, String tid = 't'}) {
    send('thread/start', {'model': name});
    final base = actual ?? name;
    reply({
      'thread': {'id': tid, 'model': base},
      'model': base,
      'collaborationMode': mode(base),
      'serviceTier': params['serviceTier'],
    });
  }
}

void main() {
  late PickerTest h;
  setUp(() => h = PickerTest());

  test('快速能力来自本机目录，默认档位和未知模型不构成开通依据', () {
    final bundled = jsonEncode({
      'models': [
        {
          'slug': model,
          'visibility': 'list',
          'default_service_tier': 'priority',
          'service_tiers': [
            {'id': 'priority'},
          ],
        },
      ],
    });
    final catalog = ModelCatalog.build([model, 'custom'], model, bundled);
    final rows = jsonDecode(catalog.json)['models'];
    expect(catalog.hasFast, isTrue);
    expect(rows.first.containsKey('default_service_tier'), isFalse);
    expect(offersFast(rows.last), isFalse);
    expect(ModelCatalog.build(['custom'], '', bundled).hasFast, isFalse);
    expect(
      offersFast({
        'additional_speed_tiers': ['fast'],
      }),
      isTrue,
    );
    expect(
      offersFast({
        'serviceTiers': [],
        'additionalSpeedTiers': ['fast'],
      }),
      isTrue,
    );
    expect(
      offersFast({
        'serviceTiers': [
          {'id': 'ultra'},
        ],
        'additionalSpeedTiers': ['fast'],
      }),
      isFalse,
    );
  });

  test('模型列表每模型一行，保留推理能力与官方模型和账号', () {
    final items = h.menu([
      row(model),
      row(a, primary: true),
      row(b),
      {'model': '$site/custom', 'isDefault': false},
    ]);
    expect(items.map((r) => r['model']), [model, a, b, '$site/custom']);
    expect(items.first, row(model));
    expect(items[1]['isDefault'], isTrue);
    expect(items[1]['supportedReasoningEfforts'], ['medium', 'high']);
    for (final item in items.skip(1)) {
      expect(item['serviceTiers'], isEmpty);
      expect(item['additionalSpeedTiers'], isEmpty);
      expect(item['defaultServiceTier'], isNull);
    }
    final account = {
      'account': {'type': 'chatgpt'},
      'requiresOpenaiAuth': true,
    };
    h.send('account/read');
    h.reply(account);
    expect(h.result, account);
    h.open(a);
    expect(h.params, {'model': a, 'serviceTier': 'priority'});
    expect(h.result['model'], a);
    expect(h.result['thread']['model'], a);
    expect(h.result['collaborationMode'], mode(a));
    expect(h.result['serviceTier'], isNull);
  });

  test('站点开关隔离同名模型，桌面档位与单次覆盖不能改变配置', () {
    h.menu([row(a), row(b), row(model)]);
    h.open(a);
    for (final key in [a, b, a]) {
      h.send('thread/settings/update', {
        'threadId': 't',
        'model': key,
        'serviceTier': key == a ? 'default' : 'priority',
      });
      expect(h.params['serviceTier'], key == a ? 'priority' : 'default');
      h.reply({});
      h.send('turn/start', {'threadId': 't', 'serviceTierForTurn': 'ultra'});
      expect(h.params['serviceTier'], key == a ? 'priority' : 'default');
      expect(h.params.containsKey('serviceTierForTurn'), isFalse);
      h.reply({
        'turn': {'id': key},
      });
    }
    h.send('turn/settings/update', {'threadId': 't', 'serviceTier': 'default'});
    expect(h.params['serviceTier'], 'priority');
    h.send('turn/start', {
      'threadId': 'official',
      'model': model,
      'serviceTier': 'ultra',
      'serviceTierForTurn': 'priority',
    });
    expect(h.params['serviceTier'], 'ultra');
    expect(h.params['serviceTierForTurn'], 'priority');
  });

  test('关闭开关覆盖旧快速别名和全局档位，用户文本不变', () {
    h = PickerTest(enabled: {});
    h.menu([row(a)]);
    h.open(legacy, actual: a);
    expect(h.params, {'model': a, 'serviceTier': 'default'});
    h.send('turn/start', {
      'threadId': 't',
      'model': legacy,
      'collaborationMode': mode(legacy),
      'serviceTier': 'priority',
      'config': {'model': legacy, 'service_tier': 'priority'},
      'input': [
        {'type': 'text', 'text': legacy},
      ],
    });
    expect(h.params['model'], a);
    expect(h.params['collaborationMode'], mode(a));
    expect(h.params['config'], {'model': a});
    expect(h.params['input'][0]['text'], legacy);
    expect(h.params['serviceTier'], 'default');
    h.send('thread/start', {'model': 'mw_fast/$model'});
    expect(h.output.last['error']['message'], contains('已失效'));
  });

  test('独立窗口支持真实 ID 以 mw_ 开头的模型', () {
    const custom = 'mw_custom';
    for (final fast in [false, true]) {
      h = PickerTest(standalone: site, enabled: fast ? {custom} : {});
      final items = h.menu([row(custom)]);
      expect(items.single['model'], custom);
      expect(items.single['serviceTiers'], isEmpty);
      h.open(custom);
      expect(h.params['serviceTier'], fast ? 'priority' : 'default');
    }
  });

  test('未恢复的聊天先核实模型，无模型回合仍按目标配置发送', () {
    h.menu([row(a), row(b)]);
    for (final key in [a, b]) {
      h.send('turn/start', {
        'threadId': key,
        'serviceTier': 'ultra',
        'serviceTierForTurn': 'priority',
      });
      final read = h.requests.last;
      expect(read['method'], 'thread/read');
      h.picker.fromServer({
        'id': read['id'],
        'result': {
          'thread': {'id': key, 'model': key},
        },
      });
      expect(h.requests.last['method'], 'turn/start');
      expect(h.params['serviceTier'], key == a ? 'priority' : 'default');
      expect(h.params.containsKey('serviceTierForTurn'), isFalse);
      h.reply({
        'turn': {'id': key},
      });
    }
    h.send('turn/start', {'threadId': 'missing'});
    final read = h.requests.last;
    final count = h.requests.length;
    h.picker.fromServer({
      'id': read['id'],
      'error': {'message': 'not found'},
    });
    expect(h.requests, hasLength(count));
    expect(h.output.last['error']['message'], contains('重新打开此聊天'));
  });

  test('内部创建或只读加载的聊天直接沿用已核实模型', () {
    h.menu([row(a)]);
    for (final started in [true, false]) {
      if (started) {
        h.picker.fromServer({
          'method': 'thread/started',
          'params': {
            'thread': {'id': 'internal', 'model': a},
          },
        });
      } else {
        h.send('thread/read', {'threadId': 'read'});
        h.reply({
          'thread': {'id': 'read', 'model': a},
        });
      }
      h.send('turn/start', {'threadId': started ? 'internal' : 'read'});
      expect(h.requests.last['method'], 'turn/start');
      expect(h.params['serviceTier'], 'priority');
    }
  });

  test('配置写入真实模型且不保存 API 档位，官方设置保持可写', () {
    h.menu([row(a), row(model)]);
    final edits = [
      {
        'keyPath': 'profiles.work.model',
        'value': legacy,
        'mergeStrategy': 'replace',
      },
      {
        'keyPath': 'profiles.work.service_tier',
        'value': 'priority',
        'mergeStrategy': 'replace',
      },
      {
        'keyPath': 'profiles.work.model_reasoning_effort',
        'value': 'high',
        'mergeStrategy': 'replace',
      },
    ];
    h.send('config/batchWrite', {'edits': edits});
    expect(h.params['edits'], [
      {...edits.first, 'value': a},
      edits.last,
    ]);
    h.reply({'status': 'ok'});
    h.send('config/value/write', {
      'keyPath': 'profiles.work.service_tier',
      'value': 'priority',
      'filePath': 'config.toml',
      'expectedVersion': 'v1',
      'reloadUserConfig': true,
    });
    expect(h.requests.last['method'], 'config/batchWrite');
    expect(h.params, {
      'edits': [],
      'filePath': 'config.toml',
      'expectedVersion': 'v1',
      'reloadUserConfig': true,
    });
    h.send('config/read');
    h.reply({
      'config': {
        'model': model,
        'profile': 'work',
        'service_tier': 'priority',
        'profiles': {
          'work': {'model': legacy, 'service_tier': 'priority'},
        },
      },
    });
    expect(h.result['config']['profiles']['work'], {
      'model': a,
      'service_tier': 'default',
    });
    expect(h.result['config']['model'], model);
    expect(h.result['config']['service_tier'], 'default');
    h.send('config/value/write', {'keyPath': 'model', 'value': model});
    h.reply({'status': 'ok'});
    h.send('config/value/write', {
      'keyPath': 'service_tier',
      'value': 'priority',
    });
    expect(h.requests.last['method'], 'config/value/write');
    expect(h.params['value'], 'priority');
  });

  test('启动先查能力，失败或能力撤销时普通档，关闭开关无需查询', () {
    for (final supported in [true, false, null]) {
      h = PickerTest();
      h.send('config/read');
      final probe = h.requests.single;
      expect(probe['method'], 'model/list');
      h.picker.fromServer({
        'id': probe['id'],
        if (supported == null)
          'error': {'code': -32601}
        else
          'result': {
            'data': [if (supported) row(a) else row(b)],
          },
      });
      expect(h.output, isEmpty);
      expect(h.requests.last['method'], 'config/read');
      h.reply({
        'config': {'model': a, 'service_tier': 'priority'},
      });
      expect(h.result['config']['model'], a);
      expect(
        h.picker.preferredTier(a),
        supported == true ? 'priority' : 'default',
      );
    }
    h = PickerTest(enabled: {});
    h.send('config/read');
    expect(h.requests.single['method'], 'config/read');
  });

  test('官方切换取消后不污染聊天模型和后续请求', () {
    h = PickerTest(bound: (_) => 'openai');
    h.menu([row(a), row(model)]);
    h.open(model);
    h.send('thread/settings/update', {'threadId': 't', 'model': a});
    h.reply({});
    h.send('turn/start', {'threadId': 't'});
    expect(h.params, {'threadId': 't'});
  });

  test('API 切回官方后清除缓存的 API 速度，取消切换则保持原配置', () {
    var bound = site;
    h = PickerTest(bound: (_) => bound);
    h.menu([row(a), row(model)]);
    h.open(a);
    h.send('thread/settings/update', {'threadId': 't', 'model': model});
    h.reply({}); // The router kept the API binding after cancellation.
    h.send('turn/start', {'threadId': 't'});
    expect(h.params['serviceTier'], 'priority');
    h.reply({
      'turn': {'id': 'api'},
    });
    h.send('thread/settings/update', {'threadId': 't', 'model': model});
    bound = 'openai';
    h.reply({});
    h.send('turn/start', {'threadId': 't', 'serviceTier': 'ultra'});
    expect(h.params, {'threadId': 't', 'serviceTier': 'ultra'});
  });

  test('恢复采用实际模型和新配置，不继承其他模型或旧档位', () {
    h = PickerTest(standalone: site, enabled: {model});
    h.menu([
      row(model),
      {'model': 'another'},
    ]);
    h.open(model);
    for (final actual in ['another', model]) {
      h.send('thread/resume', {
        'threadId': actual,
        'model': 'mw_fast/$model',
        'serviceTier': 'priority',
        'config': {'service_tier': 'priority'},
      });
      expect(h.params['model'], model);
      expect(h.params['serviceTier'], 'default');
      expect(h.params['config'], isEmpty);
      h.reply({
        'model': actual,
        'thread': {'id': actual, 'model': actual},
      });
      h.send('turn/start', {'threadId': actual, 'serviceTier': null});
      expect(h.params['serviceTier'], actual == model ? 'priority' : 'default');
    }
  });

  test('独立 API 自动标题普通档，正常聊天继续遵守配置', () {
    h = PickerTest(standalone: site, enabled: {model});
    h.menu([row(model)]);
    h.open(model);
    h.send('thread/start', {
      'model': model,
      'threadSource': 'thread_title',
      'ephemeral': true,
    });
    expect(h.params['serviceTier'], 'default');
    h.reply({
      'model': model,
      'thread': {'id': 'title', 'model': model},
    });
    h.send('turn/start', {
      'threadId': 'title',
      'serviceTierForTurn': 'priority',
    });
    expect(h.params['serviceTier'], 'default');
    expect(h.params.containsKey('serviceTierForTurn'), isFalse);
    h.send('turn/start', {'threadId': 't'});
    expect(h.params['serviceTier'], 'priority');
  });

  test('快速拒绝提示匹配准确回合且指向配置编辑，不把普通错误当速度问题', () {
    expect(
      rejectsFast({
        'error': {'param': 'service_tier', 'code': 'unsupported_value'},
      }),
      isTrue,
    );
    expect(rejectsFast('不支持 service tier'), isTrue);
    expect(rejectsFast('Unsupported model'), isFalse);
    expect(rejectsFast('service_tier insufficient credits'), isFalse);
    h.menu([row(a)]);
    h.open(a);
    h.send('turn/start', {'threadId': 't'});
    h.reply({
      'turn': {'id': 'active'},
    });
    void finish(String id) => h.picker.fromServer({
      'method': 'turn/completed',
      'params': {
        'threadId': 't',
        'turn': {
          'id': id,
          'error': {'message': 'unsupported service_tier upstream details'},
        },
      },
    });
    h.output.clear();
    finish('other');
    expect(h.output, hasLength(1));
    finish('active');
    finish('active');
    expect(h.output.where((p) => p['method'] == 'warning').single['params'], {
      'message': fastRejected,
      'threadId': 't',
    });
    expect(fastRejected, contains('编辑此 API 配置'));
    expect(fastRejected, contains('手动重试'));
  });
}
