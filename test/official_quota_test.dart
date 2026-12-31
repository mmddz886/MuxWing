import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/official_quota.dart';

void main() {
  test('Token 简写最多两位小数，跨单位进位，不补零', () {
    for (final item in {
      0: '0',
      999: '999',
      1000: '1K',
      1005: '1.01K',
      1200: '1.2K',
      8240: '8.24K',
      128000: '128K',
      999999: '1M',
      1280000: '1.28M',
      2000000000: '2B',
    }.entries) {
      expect(shortTokens(item.key), item.value);
    }
  });

  test('官方额度优先选 codex，窗口取最少余量，忽略积分和其它模型的限额', () {
    final q = OfficialQuota.parse({
      'rateLimitsByLimitId': {
        'codex': {
          'primary': {'usedPercent': 45},
          'secondary': {'usedPercent': 93},
          'credits': {'balance': '100'},
        },
      },
      'rateLimits': {'rateLimitReachedType': 'rate_limit_reached'},
    })!;
    expect(q.percent, 7);
    expect(q.tokens, isNull);
    expect(q.low, isTrue);
    expect(q.blocked, isFalse);
    for (final limits in [
      {'limitId': 'other', 'spendControlReached': true},
      {
        'primary': {'usedPercent': -1},
      },
      {'secondary': 'invalid'},
      {
        'credits': {'balance': '42'},
      },
    ]) {
      expect(OfficialQuota.parse({'rateLimits': limits}), isNull);
    }
  });

  test('不足 10% 预警，明确耗尽才锁定，保留额外可用额度', () {
    OfficialQuota parse(Map limits, {bool? allowed}) => OfficialQuota.parse({
      'ordinaryUsageAllowed': allowed,
      'rateLimits': limits,
    })!;
    expect(parse({'remainingTokens': 10, 'totalTokens': 100}).low, isFalse);
    expect(parse({'remainingTokens': 9, 'totalTokens': 100}).low, isTrue);
    expect(parse({'remainingTokens': 0}).blocked, isTrue);
    expect(
      parse({
        'primary': {'usedPercent': 100},
      }).blocked,
      isFalse,
    );
    expect(parse({}, allowed: false).blocked, isTrue);
    expect(parse({'spendControlReached': true}).blocked, isTrue);
    expect(
      parse({'rateLimitReachedType': 'rate_limit_reached'}).blocked,
      isTrue,
    );
    expect(
      parse({'spendControlReached': true}, allowed: true).blocked,
      isFalse,
    );
    for (final key in ['hasCredits', 'unlimited']) {
      expect(
        parse({
          'credits': {key: true},
        }, allowed: false).blocked,
        isFalse,
      );
    }
  });

  test('只通过聚合目录的官方 CLI 读取额度，忽略通知和账号信息', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(
      await readSharedQuota(dir.path, () async => fail('空目录不启动 CLI')),
      isNull,
    );
    final home = '${dir.path}/MuxWingShared/CodexHome';
    File('$home/config.toml').createSync(recursive: true);
    final cli = File('${dir.path}/cli');
    cli.writeAsStringSync(r'''#!/bin/sh
set -eu
test "$CODEX_HOME" -ef "$PWD"
test "$1" = app-server
test "$3" = 'model_provider="openai"'
read -r line
case "$line" in *'"method":"initialize"'*) ;; *) exit 1;; esac
echo '{"id":1,"result":{}}'
read -r line
case "$line" in *'"method":"initialized"'*) ;; *) exit 1;; esac
read -r line
case "$line" in *'"method":"account/rateLimits/read"'*) ;; *) exit 1;; esac
echo '{"method":"configWarning","params":{}}'
echo '{"id":2,"result":{"accountId":"unused","rateLimits":{"primary":{"usedPercent":93}}}}'
''');
    await Process.run('chmod', ['+x', cli.path]);
    final quota = await readSharedQuota(dir.path, () async => cli.path);
    expect(quota?.percent, 7);
  }, skip: Platform.isWindows);

  testWidgets('刷新官方流量，耗尽只允许 API，查询失败不解锁，恢复后可选', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final api = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '日常',
      url: 'https://example.org',
    );
    OfficialQuota? quota = const OfficialQuota(tokens: 1280000, percent: 64);
    int reads = 0;
    final commands = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        commands.add(m);
        if (m == 'load') {
          return {
            'profiles': [api.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (m == 'poll') return {};
        if (m == 'sharedQuota') {
          reads++;
          return quota;
        }
        return null;
      }),
    );
    await t.pumpAndSettle();
    final flow = find.textContaining('官方流量');
    final mode = find.byTooltip('选择聚合模式');
    expect(find.text('官方流量剩余 1.28M Tokens'), findsOneWidget);
    expect(find.byTooltip('剩余 1,280,000 Tokens\n点击刷新官方流量'), findsOneWidget);
    expect(t.getTopLeft(flow).dx, t.getTopLeft(find.text('聚合订阅')).dx);
    expect(t.getCenter(flow).dy, t.getCenter(find.text('官方 + API')).dy);
    expect(reads, 1);
    Future<void> refresh(OfficialQuota? next) async {
      quota = next;
      await t.tap(flow);
      await t.pumpAndSettle();
    }

    await refresh(const OfficialQuota(tokens: 8240, percent: 4));
    expect(find.text('官方流量仅剩 8.24K Tokens'), findsOneWidget);
    expect(
      t.widget<Icon>(find.byIcon(Icons.warning_rounded)).color,
      const Color(0xffffc400),
    );
    await refresh(const OfficialQuota(blocked: true));
    final empty = find.text('官方流量已用完，仅可使用 API');
    expect(t.widget<Text>(empty).style!.color, Colors.red.shade700);
    expect(mode, findsNothing);
    expect(find.text('仅 API'), findsOneWidget);
    await t.tap(find.text('聚合订阅'));
    await t.pumpAndSettle();
    expect(find.textContaining('勾选要使用的模型'), findsOneWidget);
    expect(
      commands.where(['resolve', 'catalogCli', 'shared'].contains),
      isEmpty,
    );
    await refresh(null);
    expect(mode, findsNothing);
    await refresh(const OfficialQuota(percent: 65, available: true));
    expect(mode, findsOneWidget);
    expect(find.text('官方流量剩余 65%'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('额度查询未完成时打开聚合窗口会复用查询，不能启动已受限的混合模式', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final pending = Completer<OfficialQuota>();
    final api = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '测试',
      url: 'https://example.org',
    );
    final calls = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        calls.add(m);
        if (m == 'load') {
          return {
            'profiles': [api.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (m == 'poll') return {};
        if (m == 'sharedQuota') return pending.future;
        return null;
      }),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('聚合订阅'));
    await t.pump();
    pending.complete(const OfficialQuota(blocked: true));
    await t.pumpAndSettle();
    expect(calls.where((e) => e == 'sharedQuota'), hasLength(1));
    expect(calls.where(['catalogCli', 'shared', 'resolve'].contains), isEmpty);
    expect(find.textContaining('勾选要使用的模型'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
