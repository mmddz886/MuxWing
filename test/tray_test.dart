import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'package:muxwing/profile_backup.dart';
import 'profile_settings.dart';

Profile sample(String name, {bool key = true, CompactOptions? compact}) =>
    Profile(
      id: uuid(),
      revision: uuid(),
      name: name,
      url: 'https://example.invalid/v1',
      keyID: key ? uuid() : null,
      compact: compact,
      responses: false,
    );

class TrayHost {
  final String root = Directory.systemTemp
      .createTempSync()
      .resolveSymbolicLinksSync();
  final List<Profile> profiles;
  final status = <String, Json>{};
  final calls = <String>[];
  final launches = <Json>[];
  List items = [];
  int updates = 0;
  TrayHost(this.profiles) {
    addTearDown(() => Directory(root).deleteSync(recursive: true));
  }
  Map item(String name) => items.firstWhere((e) => e['title'] == name);
  List get api => item('API 配置')['children'];

  Future<void> start(WidgetTester t, {bool withRoot = true}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'tray');
      items = call.arguments['items'];
      updates++;
      return null;
    });
    await t.pumpWidget(
      MuxWing((m, a) async {
        calls.add(m);
        switch (m) {
          case 'load':
            return {
              'profiles': [for (final p in profiles) p.toJson()],
              if (withRoot) 'compressionRoot': root,
            };
          case 'poll':
            return status;
          case 'desktopAvailable':
            return true;
          case 'launch':
            launches.add(a);
          case 'resolve':
            return 'demo-key';
        }
        return null;
      }),
    );
    await t.pumpAndSettle();
    expect(updates, 1);
    calls.clear();
  }

  Future<dynamic> send(
    WidgetTester t,
    String command, {
    String method = 'trayAction',
  }) async {
    final reply = await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, command)),
      null,
    );
    return channel.codec.decodeEnvelope(reply!);
  }
}

void main() {
  testWidgets('默认关闭隐藏，托盘移除快捷切换并可进入设置', (t) async {
    final h = TrayHost([]);
    await h.start(t);
    await h.send(t, '', method: 'close');
    expect(h.calls, contains('hide'));
    expect(h.items.map((item) => item['title']), isNot(contains('快捷切换')));
    await h.send(t, h.item('设置')['action']);
    await t.pumpAndSettle();
    expect(h.calls, contains('reveal'));
    await revealSettings(t, find.text('关闭窗口后继续运行'));
    expect(find.text('关闭窗口后继续运行'), findsOneWidget);
    expect(h.launches, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('关闭后台选项后按关闭按钮走系统退出流程', (t) async {
    final h = TrayHost([]);
    DesktopStore(h.root).save(const DesktopSettings(background: false));
    await h.start(t);
    await h.send(t, '', method: 'close');
    expect(h.calls, contains(Platform.isMacOS ? 'requestQuit' : 'exit'));
    expect(h.calls, isNot(contains('hide')));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('托盘使用显示顺序和分组，只传名称和操作，轮询增量更新状态', (t) async {
    final a = sample('A&B'), b = sample('乙'), c = sample('丙'), d = sample('其他');
    final h = TrayHost([a, b, c, d]);
    final org = Organizer()..load(h.root);
    org.save(
      h.root,
      {
        a.id: const ProfileTag(group: '个人'),
        b.id: const ProfileTag(group: '工作'),
        c.id: const ProfileTag(group: '个人'),
      },
      groups: ['工作', '空组', '个人'],
    );
    org.saveOrder(h.root, [c, b, a, d]);
    h.status[a.id] = {
      'pid': 42,
      'bytes': 1073741824,
      'active': a.id,
      'last': a.url,
    };
    await h.start(t);
    expect(h.items.first['title'], '1 个客户端运行中 · 约 1.00 GiB');
    expect(h.api.map((e) => e['title']), ['工作', '个人', '未分组']);
    final personal = h.api[1]['children'] as List;
    expect(personal.map((e) => e['title']), ['丙', 'A&B  ·  运行中']);
    final data = jsonEncode(h.items);
    expect(data, isNot(contains(a.keyID!)));
    expect(data, isNot(contains(a.url)));
    await h.send(t, personal.last['action']);
    await t.pumpAndSettle();
    expect(h.launches.single['id'], a.id);
    expect(h.launches.single['pid'], 42);
    expect(h.calls, isNot(contains('reveal')));
    expect(h.calls, isNot(contains('resolve')));
    expect(h.updates, 1);
    h.status.clear();
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(h.updates, 2);
    expect(h.items.first['title'], '暂无运行中的客户端');
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('无分组时直接列出配置，旧菜单命令失效，首次使用仍需确认目标地址', (t) async {
    final p = sample('开发');
    final h = TrayHost([p]);
    ModelCache(
      h.root,
    ).save(p, 'demo-key', ModelList(['demo'], false, {'demo'}));
    await h.start(t);
    expect(h.api.single['title'], '开发');
    await h.send(t, 'profile:${p.id}:${uuid()}');
    await t.pumpAndSettle();
    expect(h.calls, contains('reveal'));
    expect(h.launches, isEmpty);
    h.calls.clear();
    final pending = h.send(t, h.api.single['action']);
    await t.pumpAndSettle();
    expect(find.text('信任并打开'), findsOneWidget);
    expect(h.calls, contains('reveal'));
    expect(h.calls, isNot(contains('resolve')));
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();
    await pending;
    expect(h.launches, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('托盘切换压缩保留阈值与旧版偏好，重复命令不反转状态', (t) async {
    final h = TrayHost([]);
    const options = CompactOptions(threshold: 78, resume: true, overlay: false);
    const CompressionPolicy(true, options).save(h.root);
    await h.start(t);
    expect(h.api.single['title'], '暂无配置');
    final action = h.item('自动压缩')['action'];
    expect(h.item('自动压缩')['checked'], isTrue);
    await h.send(t, action);
    await h.send(t, action);
    await t.pumpAndSettle();
    expect(h.calls.where((m) => m == 'checkWrite'), hasLength(1));
    expect(h.item('自动压缩')['checked'], isFalse);
    expect(
      CompressionPolicy.load(h.root)!.toJson(),
      const CompressionPolicy(false, options).toJson(),
    );
    await h.send(t, h.item('自动压缩')['action']);
    expect(CompressionPolicy.load(h.root)!.enabled, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('快捷开关不覆盖外部修改的压缩设置', (t) async {
    final h = TrayHost([]);
    await h.start(t);
    const external = CompressionPolicy(false, CompactOptions(threshold: 52));
    external.save(h.root);
    await h.send(t, h.item('自动压缩')['action']);
    await t.pumpAndSettle();
    expect(h.calls, contains('reveal'));
    expect(CompressionPolicy.load(h.root)!.toJson(), external.toJson());
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('在设置内从系统快捷菜单打开用量统计后可返回设置', (t) async {
    final h = TrayHost([]);
    await h.start(t, withRoot: false);
    await openSettings(t);
    expect(find.text('配置分组'), findsOneWidget);
    await h.send(t, h.item('用量统计')['action']);
    expect(h.calls, contains('reveal'));
    await t.pumpAndSettle();
    expect(find.text('配置分组'), findsOneWidget);
    expect(find.byKey(const ValueKey(Panel.usage)), findsOneWidget);
    await t.tap(find.byTooltip('返回设置'));
    await t.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('配置分组'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('旧版按配置压缩设置切换前确认，取消不落盘', (t) async {
    final h = TrayHost([
      sample('旧设置', compact: const CompactOptions(threshold: 64)),
    ]);
    await h.start(t);
    final pending = h.send(t, h.item('自动压缩 · 沿用旧设置')['action']);
    await t.pumpAndSettle();
    expect(find.text('统一自动压缩设置？'), findsOneWidget);
    expect(h.calls, contains('reveal'));
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();
    await pending;
    expect(CompressionPolicy.file(h.root).existsSync(), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('托盘订阅启动、隐藏时补填密钥和统计面板保留草稿确认', (t) async {
    final h = TrayHost([sample('缺少密钥', key: false)]);
    await h.start(t);
    await h.send(t, h.item('官方订阅')['action']);
    expect(h.launches.single['id'], official);
    expect(h.calls, isNot(contains('reveal')));
    await h.send(t, h.item('聚合订阅')['action']);
    await t.pumpAndSettle();
    expect(h.calls, contains('reveal'));
    expect(find.text('请先添加带密钥的 API 配置。'), findsOneWidget);
    await h.send(t, h.api.single['action']);
    await t.pumpAndSettle();
    expect(find.text('设置密钥'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '未保存草稿');
    final pending = h.send(t, 'usage');
    await t.pumpAndSettle();
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();
    await pending;
    expect(find.text('未保存草稿'), findsOneWidget);
    expect(h.calls, isNot(contains('save')));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('macOS 退出检查立即返回草稿和弹窗状态，保留内容且不重复弹窗', (t) async {
    final h = TrayHost([]);
    await h.start(t);
    Future<dynamic> status() => h.send(t, '', method: 'quitStatus');
    expect(await status(), {'busy': '', 'dirty': false, 'dialog': false});
    await addProfile(t);
    await t.enterText(find.byType(TextField).first, '未保存的内容');
    expect(await status(), {'busy': '', 'dirty': true, 'dialog': false});
    expect(find.byType(AlertDialog), findsNothing);
    await returnToHome(t);
    expect(await status(), {'busy': '', 'dirty': true, 'dialog': true});
    expect(find.byType(AlertDialog), findsOneWidget);
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('未保存的内容'), findsOneWidget);
    expect(h.calls, isNot(contains('save')));
    expect(h.calls, isNot(contains('hide')));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('macOS 退出检查报告进行中的操作，完成后允许重试', (t) async {
    final launching = Completer<void>();
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') return {'profiles': <Json>[]};
        if (m == 'poll') return {};
        if (m == 'desktopAvailable') return true;
        if (m == 'launch') await launching.future;
        return null;
      }),
    );
    await t.pumpAndSettle();
    final h = TrayHost([]);
    await t.tap(find.text('官方订阅'));
    await t.pump();
    final current = await h.send(t, '', method: 'quitStatus');
    expect(current['busy'], contains('正在打开官方订阅'));
    launching.complete();
    await t.pumpAndSettle();
    final finished = await h.send(t, '', method: 'quitStatus');
    expect(finished['busy'], isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Windows 托盘退出仍需确认转接服务', (t) async {
    final p = sample('转接中');
    final h = TrayHost([p]);
    h.status[p.id] = {'pid': 22, 'active': p.id};
    await h.start(t);
    final pending = h.send(t, '', method: 'exit');
    await t.pumpAndSettle();
    expect(find.text('退出兼容服务？'), findsOneWidget);
    await t.tap(find.text('取消').hitTestable());
    await t.pumpAndSettle();
    await pending;
    expect(h.calls, isNot(contains('exit')));
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
