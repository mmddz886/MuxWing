import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:muxwing/compression.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';

import 'profile_settings.dart';

class _Snapshot {
  final Directory directory = Directory(
    Directory.systemTemp
        .createTempSync('muxwing-explanation-test-')
        .resolveSymbolicLinksSync(),
  );

  Map<String, dynamic> get state => {
    'pid': 123,
    'home': directory.path,
    'compactRun': 'explanation-run',
  };

  void write(Map<String, dynamic> thread) {
    final file = File('${directory.path}/muxwing-compact/status.json');
    file.createSync(recursive: true);
    file.writeAsStringSync(
      jsonEncode({
        'run': 'explanation-run',
        'ready': true,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threshold': 90,
        'threads': {
          'thread': {'count': 95, 'compactions': 1, ...thread},
        },
      }),
    );
  }

  Future<ProgressRow> read(Map<String, dynamic> thread) async {
    write(thread);
    return (await compressionProgress(
      {'api': state},
      {'api': '测试 API'},
    )).single;
  }

  void title(String value) {
    final db = sqlite3.open('${directory.path}/state_5.sqlite');
    db.execute(
      'CREATE TABLE IF NOT EXISTS threads (id TEXT PRIMARY KEY, name TEXT)',
    );
    db.execute('INSERT OR REPLACE INTO threads VALUES (?, ?)', [
      'thread',
      value,
    ]);
    db.dispose();
  }

  void dispose() => directory.deleteSync(recursive: true);
}

void main() {
  late _Snapshot snapshot;
  setUp(() => snapshot = _Snapshot());
  tearDown(() => snapshot.dispose());

  test('进度按会话编号读取标题，改名后刷新且不改变统计', () async {
    snapshot.title('评估默认配置的合理性');
    final first = await snapshot.read({'count': 56});
    expect(first.title, '评估默认配置的合理性');
    expect(first.name, '测试 API');
    snapshot.title('优化页面 UI');
    final renamed = await snapshot.read({'count': 56});
    expect(renamed.title, '优化页面 UI');
    expect(renamed.id, first.id);
    expect(renamed.count, first.count);
    expect(renamed.total, first.total);
  });

  test('上下文优先模式的说明随有效用量变化，零用量仍采用上下文', () async {
    for (final used in [42, 0]) {
      final row = await snapshot.read({
        'mode': 'adaptive',
        'used': used,
        'window': 100,
      });
      expect(row.used, used);
      expect(row.window, 100);
      expect(row.basisText, contains('上下文占用（次数不触发）'));
    }
    for (final usage in [
      <String, dynamic>{},
      {'used': 42, 'window': 0},
      {'used': -1, 'window': 100},
      {'used': 42},
    ]) {
      final row = await snapshot.read({'mode': 'adaptive', ...usage});
      expect(row.window, isNull);
      expect(row.basisText, contains('次数保底'));
      expect(row.basisText, contains('暂无有效上下文用量'));
    }
  });

  test('显式上下文模式缺少用量时说明不触发，混合模式仍说明次数判断', () async {
    final context = await snapshot.read({'mode': 'context'});
    expect(context.basisText, contains('暂不触发'));
    expect(context.basisText, isNot(contains('次数保底')));
    final hybridWithoutUsage = await snapshot.read({'mode': 'hybrid'});
    expect(hybridWithoutUsage.basisText, contains('判断依据：次数'));
    final hybrid = await snapshot.read({
      'mode': 'hybrid',
      'used': 50,
      'window': 100,
    });
    expect(hybrid.basisText, contains('任一达标'));
  });

  test('显示成功压缩与进行中压缩各自的来源和依据', () async {
    final completed = await snapshot.read({
      'source': 'muxwing',
      'trigger': 'context',
    });
    expect(completed.trigger, 'context');
    expect(completed.compactionText, '最近压缩：MuxWing · 上下文占用达标');
    final compacting = await snapshot.read({
      'phase': 'compacting',
      'source': 'muxwing',
      'trigger': 'context',
      'pendingTrigger': 'count',
    });
    expect(compacting.pendingTrigger, 'count');
    expect(compacting.compactionText, '本次压缩：MuxWing · 生成次数达标');
    final manual = await snapshot.read({'source': 'manual', 'trigger': null});
    expect(manual.compactionText, '最近压缩：客户端手动请求');
    final external = await snapshot.read({'source': 'external'});
    expect(external.compactionText, '最近压缩：原生或手动操作');
    final pendingUnknown = await snapshot.read({'phase': 'compacting'});
    expect(pendingUnknown.compactionText, '本次压缩：客户端或原生请求');
  });

  test('旧快照仍可读取，不猜测未记录的压缩来源和触发原因', () async {
    final legacy = await snapshot.read({'resume': true});
    expect(legacy.mode, 'count');
    expect(legacy.trigger, isNull);
    expect(legacy.pendingTrigger, isNull);
    expect(legacy.compactionText, '最近压缩：来源未记录');
    expect(legacy.executionText, contains('成功后自动续跑'));
    final oldMuxWing = await snapshot.read({'source': 'muxwing'});
    expect(oldMuxWing.compactionText, '最近压缩：MuxWing');
    final first = await snapshot.read({'compactions': 0});
    expect(first.compactionText, '最近压缩：暂无记录');
  });

  test('中途压缩与续跑说明遵循独立开关', () async {
    final beforeNextSend = await snapshot.read({
      'midTask': false,
      'resume': true,
    });
    expect(beforeNextSend.executionText, contains('下次发送前'));
    final pause = await snapshot.read({'midTask': true, 'resume': false});
    expect(pause.executionText, contains('等待手动继续'));
    final resume = await snapshot.read({'midTask': true, 'resume': true});
    expect(resume.executionText, contains('成功后自动续跑'));
  });

  testWidgets('窄窗口直接显示依据、压缩时机和来源，无需悬停', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    final profile = Profile(
      name: '测试 API',
      id: uuid(),
      revision: uuid(),
      url: 'https://example.com',
      keyID: uuid(),
    );
    snapshot.title('很长的聊天标题用于验证窄窗口仍可辨认会话并查看完整标题');
    const CompressionPolicy(true).save(snapshot.directory.path);
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [profile.toJson()],
            'compressionRoot': snapshot.directory.path,
          };
        }
        if (method == 'poll') {
          snapshot.write({
            'mode': 'adaptive',
            'used': 50,
            'window': 100,
            'source': 'muxwing',
            'trigger': 'context',
            'midTask': false,
          });
          return {profile.id: snapshot.state};
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    await revealSettings(tester, find.text('会话进度'));
    final source = find.text('最近压缩：MuxWing · 上下文占用达标');
    for (var i = 0; i < 80 && source.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('很长的聊天标题用于验证窄窗口仍可辨认会话并查看完整标题'), findsOneWidget);
    expect(
      find.byTooltip('选择查看的 API 会话'),
      findsNothing,
      reason: '单会话直接显示标题，无需切换菜单',
    );
    expect(find.text('判断依据：上下文占用（次数不触发）'), findsOneWidget);
    expect(find.text('压缩时机：下次发送前，任务中途不主动打断'), findsOneWidget);
    expect(source, findsOneWidget);
    await tester.ensureVisible(source);
    await tester.pumpAndSettle();
    expect(source.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
