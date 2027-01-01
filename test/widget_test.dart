import 'dart:io';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';

import 'profile_settings.dart';

void main() {
  testWidgets('快速模式编辑保存和复制保留选择，新增配置默认关闭', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    var profile = Profile(
      id: uuid(),
      revision: uuid(),
      name: '开发',
      url: 'https://example.com',
      keyID: uuid(),
    );
    final saves = <Json>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [profile.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return {};
        if (method == 'resolve') return 'demo-key';
        if (method == 'save') {
          saves.add(args);
          profile = Profile.from(args['profile']);
        }
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    final fastSwitch = find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '快速模式',
      ),
      matching: find.byType(CupertinoSwitch),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await editProfile(tester, '开发');
    expect(tester.widget<CupertinoSwitch>(fastSwitch).value, isFalse);
    await tap(fastSwitch);
    await tap(find.byTooltip('返回设置'));
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    await tap(find.text('保存'));
    expect(saves, hasLength(1));
    expect(saves.single['profile']['fastMode'], isTrue);
    expect(saves.single['key'], isEmpty);

    await editProfile(tester, '开发');
    expect(tester.widget<CupertinoSwitch>(fastSwitch).value, isTrue);
    await tap(find.byTooltip('返回设置'));
    expect(find.byType(AlertDialog), findsNothing);
    await openSettingsTool(tester, '配置分组');
    await tester.tap(
      find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.text('开发'),
      ),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tap(find.text('复制配置（不含密钥）'));
    expect(find.text('开发 副本'), findsOneWidget);
    expect(tester.widget<CupertinoSwitch>(fastSwitch).value, isTrue);
    final copiedKey = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '请输入 API Key',
    );
    expect(tester.widget<TextField>(copiedKey).controller!.text, isEmpty);
    await tap(find.byTooltip('返回设置'));
    await tap(find.text('放弃修改'));
    await addProfile(tester);
    expect(tester.widget<CupertinoSwitch>(fastSwitch).value, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('已开启快速模式时客户端接口不兼容会阻止启动并给出修复方法', (tester) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final profile = Profile(
      id: uuid(),
      revision: uuid(),
      name: '快速 API',
      url: 'https://example.com',
      keyID: uuid(),
      fastMode: true,
    );
    ModelCache(
      dir.path,
    ).save(profile, 'demo-key', ModelList(['demo'], false, {'demo'}));
    final calls = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        calls.add(method);
        if (method == 'load') {
          return {
            'profiles': [profile.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') {
          return {
            profile.id: {'last': profile.url},
          };
        }
        if (method == 'resolve') return 'demo-key';
        if (method == 'catalogCli') return '${dir.path}/missing-client';
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开快速 API'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find.textContaining('快速模式接口未通过检查').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('快速模式接口未通过检查'), findsOneWidget);
    expect(find.textContaining('更新 Codex'), findsOneWidget);
    expect(calls, contains('catalogCli'));
    expect(calls, isNot(contains('launch')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('官方订阅、切回运行中的窗口无需获取模型，未选模型只显示选择面板', (tester) async {
    final live = Profile(
      id: uuid(),
      revision: uuid(),
      name: '运行中的配置',
      url: 'https://live.example.com',
      keyID: uuid(),
    );
    final idle = Profile(
      id: uuid(),
      revision: uuid(),
      name: '未启动的配置',
      url: 'https://idle.example.com',
      keyID: uuid(),
    );
    final launches = <String>[];
    var running = true;
    var hides = 0;
    var lookups = 0;
    Future<dynamic> backend(String method, Json args) async {
      switch (method) {
        case 'load':
          return {
            'profiles': [live.toJson(), idle.toJson()],
          };
        case 'poll':
          return {
            if (running)
              live.id: {'pid': 123, 'active': live.id, 'bytes': 1048576},
            idle.id: {'last': idle.url},
          };
        case 'launch':
          expect(args.containsKey('catalog'), isFalse);
          launches.add(args['id']);
          return null;
        case 'hide':
          hides++;
          return null;
        case 'catalogCli':
          lookups++;
          throw '无法获取内置模型信息';
        case 'resolve':
          fail('不应读取密钥');
        default:
          return null;
      }
    }

    await tester.pumpWidget(MuxWing(backend));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官方订阅'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开').first);
    await tester.pumpAndSettle();
    expect(find.byTooltip('打开${live.name}'), findsNothing);
    for (final action in [find.text('运行中'), find.byTooltip('打开${idle.name}')]) {
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('编辑配置'), findsNothing);
    }
    expect(launches, [official, official, live.id]);
    expect(hides, 0, reason: '打开官方订阅或切回 API 窗口时应保留 MuxWing');
    expect(lookups, 0);
    expect(find.text('选择模型'), findsOneWidget);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(find.text('1 MiB'), findsOneWidget);
    running = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byTooltip('打开${live.name}'), findsOneWidget);
    expect(find.text('运行中'), findsNothing);
    expect(find.text('1 MiB'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('未检测到 Codex 时保留订阅入口，点击重新检查，安装后继续打开', (tester) async {
    var installed = false;
    var probes = 0;
    final launches = <String>[];
    Future<dynamic> backend(String method, Json args) async {
      switch (method) {
        case 'load':
          return {'profiles': []};
        case 'poll':
          return {};
        case 'desktopAvailable':
          probes++;
          return installed;
        case 'launch':
          launches.add(args['id']);
        case 'catalogCli':
        case 'shared':
        case 'preview':
        case 'clear':
          fail('不可访问客户端或清理记录');
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(backend));
    await tester.pumpAndSettle();
    expect(find.text('未检测到 Codex'), findsNWidgets(2));
    expect(find.text('打开'), findsNothing);
    expect(probes, 1);
    for (final name in ['官方订阅', '聚合订阅']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(find.textContaining('安装'), findsOneWidget);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
    }
    expect(probes, 3);
    expect(launches, isEmpty);
    await openSettingsTool(tester, '批量删除');
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无可删除'), findsOneWidget);
    expect(find.text('全选'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    installed = true;
    await tester.tap(find.text('官方订阅'));
    await tester.pumpAndSettle();
    expect(launches, [official]);
    expect(find.text('打开'), findsNWidgets(2));
    expect(find.text('未检测到 Codex'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [913.0, 516.0, 795.0]) {
    testWidgets('编辑、新增及取消批量删除，窗口宽度 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <String>[];
      final p = Profile(
        id: uuid(),
        revision: uuid(),
        name: '开发',
        url: 'https://example.com',
        keyID: uuid(),
      );
      Future<dynamic> backend(String m, Json a) async {
        calls.add(m);
        switch (m) {
          case 'load':
            return {
              'profiles': [p.toJson()],
            };
          case 'poll':
            return {};
          case 'resolve':
            return 'demo-1234-abcd';
          case 'desktopAvailable':
            return true;
          case 'panel':
          case 'officialIcon':
            return null;
          default:
            throw 'unexpected $m';
        }
      }

      await tester.pumpWidget(MuxWing(backend));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      expect(find.text('MuxWing'), findsOneWidget);
      expect(find.text('官方订阅'), findsOneWidget);
      expect(find.byTooltip('删除配置「开发」'), findsNothing);
      await editProfile(tester, '开发');
      final back = find.byTooltip('返回设置');
      expect(back.hitTestable(), findsOneWidget);
      expect(find.byTooltip('关闭面板'), findsNothing);
      final deleteRect = tester.getRect(find.byTooltip('删除配置「开发」'));
      final backRect = tester.getRect(back);
      expect(deleteRect.size, const Size.square(30));
      expect(backRect.size, deleteRect.size);
      expect(backRect.right, lessThan(deleteRect.left));
      expect(backRect.center.dy, deleteRect.center.dy);
      expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
      expect(find.byTooltip('删除配置「开发」').hitTestable(), findsOneWidget);
      expect(find.text('编辑配置'), findsOneWidget);
      expect(find.text('模型 ID'), findsNothing);
      expect(find.textContaining('勾选后自动保存'), findsOneWidget);
      expect(find.text('demo********abcd'), findsOneWidget);
      await tap(find.text('测试连接'));
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.byType(TextButton)),
        findsNWidgets(2),
      );
      expect(find.text('测试对话'), findsNothing);
      expect(find.textContaining('只读取模型列表'), findsOneWidget);
      await tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tap(find.byTooltip('显示完整密钥'));
      expect(find.text('demo-1234-abcd'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(find.text('demo-1234-abcd'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tap(back);
      expect(find.text('编辑配置'), findsNothing);
      expect(find.text('新增配置'), findsOneWidget);
      await editProfile(tester, '开发');
      await tester.enterText(find.byType(TextField).first, '修改草稿');
      await tap(back);
      expect(find.text('放弃还没保存的修改？'), findsOneWidget);
      await tap(find.descendant(of: dialog, matching: find.text('取消')));
      expect(find.text('修改草稿'), findsOneWidget);
      await tap(back);
      await tap(find.text('放弃修改'));
      expect(find.text('编辑配置'), findsNothing);
      expect(calls, isNot(contains('quit')));
      expect(calls, isNot(contains('save')));
      await addProfile(tester);
      expect(find.byTooltip('删除配置「开发」'), findsNothing);
      expect(tester.getSize(back), deleteRect.size);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(1), 'fake-key');
      await tester.enterText(fields.at(2), 'https://example.com/v1');
      expect(find.text('模型 ID'), findsNothing);
      expect(fields, findsNWidgets(3));
      await tap(find.text('测试连接'));
      expect(find.text('测试 example.com 的连接'), findsOneWidget);
      await tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tester.enterText(fields.first, '新配置');
      await tap(find.text('取消'));
      await tap(find.text('放弃修改'));
      expect(find.text('新增配置'), findsOneWidget);
      await returnToHome(tester);
      await openSettingsTool(tester, '导入聊天');
      expect(find.text('聊天来源'), findsOneWidget);
      expect(tester.getSize(back), deleteRect.size);
      await tap(find.text('取消'));
      await openSettingsTool(tester, '批量删除');
      expect(find.byType(Checkbox), findsOneWidget);
      expect(tester.getSize(back), deleteRect.size);
      await tap(find.text('全选'));
      await tap(find.text('删除所选…'));
      expect(find.text('同时删除聊天记录'), findsOneWidget);
      await tap(find.text('取消'));
      expect(calls, isNot(contains('previewDelete')));
      expect(calls, isNot(contains('delete')));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('批量删除部分失败后保留失败项，重试必须重新确认', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final profiles = [
      for (final name in ['甲', '乙', '丙'])
        Profile(
          id: uuid(),
          revision: uuid(),
          name: name,
          url: 'https://example.com',
        ),
    ];
    final ids = profiles.map((p) => p.id).toList();
    final deletes = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        switch (method) {
          case 'load':
            return {
              'profiles': [for (final p in profiles) p.toJson()],
            };
          case 'poll':
            return {};
          case 'delete':
            final String id = args['id'];
            deletes.add(id);
            if (id == ids[1] && deletes.length == 2) throw '配置已被占用';
            profiles.removeWhere((p) => p.id == id);
        }
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await openSettingsTool(tester, '批量删除');
    await tap('全选');
    await tap('删除所选…');
    await tap('删除配置');
    expect(deletes, ids);
    expect(find.textContaining('乙 · 配置已被占用'), findsOneWidget);
    expect(find.text('已选 1 个配置'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    await tap('删除所选…');
    expect(find.text('删除「乙」配置？'), findsOneWidget);
    expect(deletes, ids);
    await tap('删除配置');
    expect(deletes, [...ids, ids[1]]);
    expect(find.byType(Checkbox), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final clear in [false, true]) {
    testWidgets('批量删除只处理所选空闲配置，取消后恢复默认，清理记录 $clear', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(913, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final profiles = [
        for (final name in ['开发', '测试', '运行站点', '被引用站点'])
          Profile(
            id: uuid(),
            revision: uuid(),
            name: name,
            url: 'https://example.com',
            keyID: uuid(),
          ),
      ];
      final ids = profiles.map((p) => p.id).toList();
      final deletes = <Json>[];
      final checks = <Json>[];
      await tester.pumpWidget(
        MuxWing((method, args) async {
          switch (method) {
            case 'load':
              return {
                'profiles': [for (final p in profiles) p.toJson()],
              };
            case 'poll':
              return {
                ids[2]: {'pid': 111, 'active': ids[3]},
                official: {'pid': 222},
                sharedWindow: {'pid': 333},
              };
            case 'previewDelete':
              checks.add(args);
              return {'token': 'batch-${checks.length}', 'count': 7};
            case 'delete':
              deletes.add(args);
              profiles.removeWhere((p) => p.id == args['id']);
            case 'clear':
            case 'preview':
              fail('不能单独清理聊天记录');
          }
          return null;
        }, fixedStage: true),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await openSettingsTool(tester, '批量删除');
      expect(find.byType(Checkbox), findsNWidgets(4));
      await tap('全选');
      final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
      expect(boxes.map((b) => b.value), [true, true, false, false]);
      expect(boxes.skip(2).every((b) => b.onChanged == null), isTrue);
      await tap('删除所选…');
      expect(find.text('删除 2 个 API 配置？'), findsOneWidget);
      expect(find.text('「开发」、「测试」'), findsOneWidget);
      expect(checks, isEmpty);
      await tap('同时删除聊天记录');
      expect(find.textContaining('7 条本地会话'), findsOneWidget);
      await tap('取消');
      expect(deletes, isEmpty);
      await tap('删除所选…');
      final box = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Checkbox),
      );
      expect(tester.widget<Checkbox>(box).value, isFalse);
      if (clear) await tap('同时删除聊天记录');
      await tap(clear ? '删除配置和聊天记录' : '删除配置');
      expect(checks, [
        for (var i = 0; i < (clear ? 2 : 1); i++) {'ids': ids.take(2).toList()},
      ]);
      expect(deletes, [
        for (final id in ids.take(2))
          {'id': id, if (clear) 'chatToken': 'batch-2'},
      ]);
      expect(find.byType(Checkbox), findsNothing);
      await tester.tap(find.text('返回主页'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('打开开发'), findsNothing);
      expect(find.byTooltip('打开测试'), findsNothing);
      expect(find.byTooltip('切回运行站点'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
  for (final clear in [false, true]) {
    testWidgets('删除配置默认保留聊天，取消后重置勾选，最终清理 $clear', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(clear ? 913 : 516, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final p = Profile(
        id: uuid(),
        revision: uuid(),
        name: '开发',
        url: 'https://example.com',
        keyID: uuid(),
      );
      final deletes = <Json>[];
      var checks = 0;
      await tester.pumpWidget(
        MuxWing((method, args) async {
          switch (method) {
            case 'load':
              return {
                'profiles': [if (deletes.isEmpty) p.toJson()],
              };
            case 'poll':
              return {};
            case 'resolve':
              return 'demo-key';
            case 'previewDelete':
              expect(args, {'id': p.id});
              if (++checks == 1) throw '请先退出客户端。';
              return {'count': 3, 'token': 'test-$checks'};
            case 'delete':
              deletes.add(args);
            case 'clear':
              fail('不能调用批量清理');
          }
          return null;
        }),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      final option = find.text('同时删除聊天记录');
      final both = find.text('删除配置和聊天记录');
      Future<void> openDialog() async {
        expect(find.text('删除配置'), findsNothing);
        await tap(find.byTooltip('删除配置「开发」'));
        expect(find.text('删除所有聊天记录…'), findsNothing);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(deletes, isEmpty);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
        expect(find.text('删除配置'), findsOneWidget);
      }

      await editProfile(tester, '开发');
      await openDialog();
      expect(checks, 0);
      await tap(option);
      expect(find.text('请先退出客户端。'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(
              find.ancestor(of: both, matching: find.byType(TextButton)),
            )
            .onPressed,
        isNull,
      );
      await tap(option);
      await tap(option);
      expect(find.textContaining('3 条本地会话'), findsOneWidget);
      await tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      expect(deletes, isEmpty);
      await openDialog();
      await tap(option);
      if (!clear) await tap(option);
      await tap(clear ? both : find.text('删除配置'));
      expect(deletes, [
        {'id': p.id, if (clear) 'chatToken': 'test-3'},
      ]);
      expect(find.text('编辑配置'), findsNothing);
      expect(find.text('新增配置'), findsOneWidget);
      await returnToHome(tester);
      expect(find.text('批量删除'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('编辑时主页启动入口隐藏，返回主页保护草稿后仍可切回运行窗口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final live = Profile(
      id: uuid(),
      revision: uuid(),
      name: '个人',
      url: 'https://example.com',
      keyID: uuid(),
    );
    final missing = Profile(
      id: uuid(),
      revision: uuid(),
      name: '未配置',
      url: 'https://example.com',
    );
    final commands = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [live.toJson(), missing.toJson()],
          };
        }
        if (method == 'poll') {
          return {
            live.id: {'pid': 123, 'active': live.id},
            sharedWindow: {'pid': 456},
          };
        }
        if (method == 'panel' && args['open'] == true) return null;
        if ([
          'save',
          'resolve',
          'panel',
          'hide',
          'shared',
          'launch',
        ].contains(method)) {
          commands.add('$method:${args['id']}');
        }
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    await addProfile(tester);
    await tester.enterText(find.byType(TextField).first, '测试草稿');
    expect(find.byTooltip('打开未配置'), findsNothing);
    expect(find.byTooltip('切回个人'), findsNothing);
    expect(find.text('官方订阅'), findsNothing);
    expect(find.text('聚合订阅'), findsNothing);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试草稿'), findsOneWidget);
    expect(commands.where((command) => command.startsWith('launch:')), isEmpty);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    for (final target in [
      find.byTooltip('切回个人'),
      find.text('官方订阅'),
      find.text('聚合订阅'),
    ]) {
      await tester.tap(target);
      await tester.pumpAndSettle();
      if (find.text('切回窗口').evaluate().isNotEmpty) {
        await tester.tap(find.text('切回窗口'));
        await tester.pumpAndSettle();
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('测试草稿'), findsNothing);
    }
    expect(commands.where((command) => !command.startsWith('panel:')), [
      'launch:${live.id}',
      'launch:$official',
      'shared:$sharedWindow',
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('聚合订阅断开时，取消退出保留聊天，切回窗口保留 MuxWing', (tester) async {
    final commands = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        commands.add(method);
        if (method == 'load') return {'profiles': []};
        if (method == 'poll') {
          return {
            sharedWindow: {'pid': 123, 'bytes': 0},
          };
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    for (final name in ['聚合订阅', '关闭聚合订阅窗口', '取消']) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    expect(commands, isNot(contains('shared')));
    await tester.tap(find.text('聚合订阅'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('关闭聚合订阅窗口'), findsOneWidget);
    expect(commands, isNot(contains('shared')));
    await tester.tap(find.text('切回窗口'));
    await tester.pumpAndSettle();
    expect(commands.where((m) => m == 'shared'), hasLength(1));
    expect(commands, isNot(contains('hide')));
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('切换到仅 API 前无模型可用时保留原聚合窗口', (tester) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final api = Profile(
      id: uuid(),
      revision: uuid(),
      name: '日常',
      url: 'https://example.org',
      keyID: uuid(),
    );
    final commands = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        commands.add(method);
        if (method == 'load') {
          return {
            'profiles': [api.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') {
          return {
            sharedWindow: {'pid': 42},
          };
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择聚合模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 API'));
    await tester.pumpAndSettle();
    expect(find.textContaining('勾选要使用的模型'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      commands.where(['shared', 'resolve', 'catalogCli'].contains),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('聚合订阅区分常规和仅 API 入口，预览不读取密钥或启动客户端', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(516, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = Profile(
      id: uuid(),
      revision: uuid(),
      name: '日常',
      url: 'https://example.org',
      keyID: uuid(),
    );
    final commands = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        commands.add(method);
        if (method == 'load') {
          return {
            'profiles': [api.toJson()],
            'preview': true,
          };
        }
        if (method == 'poll') return {};
        return null;
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('订阅入口'), findsOneWidget);
    expect(find.text('打开'), findsNWidgets(3));
    expect(find.byTooltip('打开日常'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '打开'), findsOneWidget);
    final buttons = find.text('打开');
    expect(
      tester.getCenter(buttons.first).dx,
      tester.getCenter(buttons.at(1)).dx,
    );
    for (final entry in [buttons.at(1), find.text('聚合订阅')]) {
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('官方订阅和 0 个已选 API 模型'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('选择聚合模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅 API'));
    await tester.pumpAndSettle();
    expect(find.text('仅 API'), findsOneWidget);
    expect(find.textContaining('仅 0 个已选 API 模型'), findsNothing);
    await tester.tap(buttons.at(1));
    await tester.pumpAndSettle();
    expect(find.textContaining('仅 0 个已选 API 模型'), findsOneWidget);
    expect(
      commands.where(['catalogCli', 'resolve', 'shared'].contains),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
