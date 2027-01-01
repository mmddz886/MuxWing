import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';
import 'profile_settings.dart';

String tempRoot() {
  final root = Directory.systemTemp.createTempSync().resolveSymbolicLinksSync();
  addTearDown(() => Directory(root).deleteSync(recursive: true));
  return root;
}

Profile sample(
  String name, {
  String url = 'https://example.invalid/v1',
  bool responses = true,
}) => Profile(
  id: uuid(),
  name: name,
  revision: uuid(),
  keyID: uuid(),
  url: url,
  responses: responses,
  icon: '🌱',
);

Finder groupRow(String name) =>
    find.descendant(of: find.byType(ExpansionTile), matching: find.text(name));

Future<void> drag(
  WidgetTester t,
  Finder start,
  Finder end, {
  double dy = 0,
}) async {
  final a = t.getCenter(start);
  final b = t.getCenter(end) + Offset(0, dy);
  final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
  for (var step = 1; step <= 12; step++) {
    await g.moveTo(Offset.lerp(a, b, step / 12)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  final original = sample('开发');
  testWidgets('窄窗放大字体时，设置下拉可切换五个工具并返回设置', (t) async {
    t.view.devicePixelRatio = 1.25;
    t.view.physicalSize = const Size(645, 565);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [original.toJson()],
          };
        }
        if (m == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    const entries = ['配置分组', '连接检测', '生成测速', '用量统计', '备份与恢复'];
    for (final name in entries) {
      expect(find.text(name), findsNothing);
    }
    await openSettings(t, page: 'profiles');
    expect(find.text('新增配置').hitTestable(), findsOneWidget);
    expect(find.byTooltip('配置工具'), findsNothing);
    expect(find.byType(MenuAnchor), findsNothing);
    final location = find.byKey(const ValueKey('settings-location'));
    expect(location, findsOneWidget);
    for (final name in entries) {
      await openSettingsTool(t, name);
      expect(location, findsOneWidget);
      expect(find.text(name), findsNWidgets(2));
      expect(find.text('官方订阅'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('新增配置'), findsOneWidget);
    }
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('筛选无结果时提示居中填充列表区域，不产生多余滚动', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(1032, 1168);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    (Organizer()..load(root)).save(root, {}, groups: ['研发', '写作', '个人']);
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [original.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        return null;
      }),
    );
    await t.pumpAndSettle();
    final tabs = [
      for (final name in ['全部', '研发', '写作', '个人'])
        t.getRect(find.widgetWithText(InkWell, name).first),
    ];
    for (final tab in tabs) {
      expect(tab.size, tabs.first.size);
      expect(tab.center.dy, t.getCenter(find.text('API 配置')).dy);
    }
    await t.tap(find.text('写作'));
    await t.pumpAndSettle();
    for (final height in [1168.0, 1024.0]) {
      t.view.physicalSize = Size(1032, height);
      await t.pumpAndSettle();
      final message = find.text('没有匹配的配置');
      final center = t.getCenter(message);
      final viewport = t.getRect(find.byType(CustomScrollView).first);
      final header = t.getRect(
        find
            .ancestor(of: find.text('API 配置'), matching: find.byType(Row))
            .first,
      );
      expect(tabs.last.right, closeTo(header.right - 2, .5));
      expect(center.dx, closeTo(viewport.center.dx, .5));
      expect(center.dy, closeTo((header.bottom + viewport.bottom) / 2, .5));
      expect(Scrollable.of(t.element(message)).position.maxScrollExtent, 0);
    }
    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    expect(find.byTooltip('打开开发').hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('分组直接切换，窄窗口放大字体时保留搜索和长分组名', (t) async {
    t.view.physicalSize = const Size(645, 730);
    t.view.devicePixelRatio = 1.25;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final dispatcher = t.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 1.25;
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    final root = tempRoot();
    final list = [for (var i = 0; i < 6; i++) sample('开发$i')];
    const longName = '这是一个测试分组名称较长时显示的项目';
    (Organizer()..load(root)).save(root, {
      for (var i = 0; i < 4; i++) list[i].id: ProfileTag(group: 'G$i'),
      list[4].id: const ProfileTag(group: longName),
      list[5].id: const ProfileTag(paused: true),
    });
    final file = File('$root/profile-groups.json');
    final before = file.readAsBytesSync();
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': list.map((e) => e.toJson()).toList(),
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        return null;
      }),
    );
    await t.pumpAndSettle();
    Future<void> tap(String text) async {
      await t.tap(find.text(text).hitTestable());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    await t.enterText(find.byType(TextField), '开发4');
    await tap('另 2 组');
    await tap(longName);
    expect(find.byTooltip(longName).hitTestable(), findsOneWidget);
    expect(find.byTooltip('打开开发4'), findsOneWidget);
    await tap('G0');
    expect(find.text('没有匹配的配置'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await tap('G1');
    expect(find.byTooltip('打开开发1'), findsOneWidget);
    expect(find.byTooltip('打开开发4'), findsNothing);
    await tap('全部');
    expect(find.byTooltip('打开开发4'), findsOneWidget);
    expect(find.byTooltip('打开开发5'), findsOneWidget);
    expect(file.readAsBytesSync(), before);
    await openSettingsTool(t, '配置分组');
    expect(find.text('配置分组'), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('无分组时隐藏筛选，创建首组后显示，删除最后一组后保留全部配置', (t) async {
    t.view.physicalSize = const Size(913, 584);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final list = [original, sample('个人'), sample('写作')];
    final calls = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        calls.add(m);
        if (m == 'load') {
          return {
            'profiles': [for (final p in list) p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await t.tap(target.hitTestable());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    Future<void> save(String name) async {
      await t.enterText(find.byType(TextFormField), name);
      await t.pump();
      await tap(find.text('保存'));
    }

    for (final s in ['全部', '收藏', '已停用', '未分组']) {
      expect(find.text(s), findsNothing);
    }
    await openSettingsTool(t, '配置分组');
    await tap(find.text('新建分组'));
    final input = find.descendant(
      of: find.byType(TextFormField),
      matching: find.byType(TextField),
    );
    final decoration = t.widget<TextField>(input).decoration!;
    expect(decoration.enabledBorder, isA<OutlineInputBorder>());
    expect(decoration.focusedBorder, isA<OutlineInputBorder>());
    expect(decoration.focusedErrorBorder, isA<OutlineInputBorder>());
    expect(decoration.suffixText, '0/40');
    await t.enterText(input, '项目🌱');
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).decoration!.suffixText, '3/40');
    await save('  项目  ');
    expect((Organizer()..load(root)).names, ['项目']);
    expect(find.text('全部'), findsNothing);
    expect(find.text('拖动配置到这里'), findsOneWidget);
    await tap(find.text('返回主页'));
    expect(find.text('全部'), findsOneWidget);
    await openSettingsTool(t, '配置分组');
    await tap(find.text('新建分组'));
    await t.enterText(find.byType(TextFormField), '项目');
    await t.pumpAndSettle();
    expect(find.text('已有同名分组。'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.text('返回主页'));
    await tap(find.text('项目'));
    expect(find.text('没有匹配的配置'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('移动到分组'), findsNothing);
    await openSettingsTool(t, '配置分组');
    await drag(t, groupRow('开发'), find.text('拖动配置到这里'));
    await drag(t, groupRow('个人'), groupRow('开发'), dy: 8);
    await tap(find.text('返回主页'));
    expect(find.byTooltip('打开开发'), findsOneWidget);
    expect(find.byTooltip('打开写作'), findsNothing);
    await openSettingsTool(t, '配置分组');
    await tap(find.byTooltip('重命名分组'));
    expect(t.widget<TextField>(input).decoration!.suffixText, '2/40');
    await save('工作');
    final org = Organizer()..load(root);
    expect(org.names, ['工作']);
    expect(org[original.id].group, '工作');
    expect(org[list[1].id].group, '工作');
    expect(find.byTooltip('打开写作'), findsNothing);
    await tap(find.byTooltip('删除分组'));
    await tap(find.text('取消'));
    expect(find.text('工作  ·  2'), findsOneWidget);
    await tap(find.byTooltip('删除分组'));
    await tap(find.text('删除分组'));
    org.load(root);
    expect(org.names, isEmpty);
    expect(find.text('全部'), findsNothing);
    for (final p in list) {
      expect(org[p.id].group, isEmpty);
      expect(groupRow(p.name), findsOneWidget);
    }
    await tap(find.text('返回主页'));
    for (final p in list) {
      expect(find.byTooltip('打开${p.name}'), findsOneWidget);
    }
    expect(find.text('工作'), findsNothing);
    expect(calls, isNot(contains('delete')));
    expect(calls, isNot(contains('save')));
    expect(calls, isNot(contains('resolve')));
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('Windows 鼠标调整组序、组内顺序、跨组插入、移出和右键菜单', (t) async {
    t.view.physicalSize = const Size(913, 584);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final list = [original, sample('写作'), sample('日常')];
    (Organizer()..load(root)).save(root, {
      original.id: const ProfileTag(group: '办公', wanted: ['model']),
      list[1].id: const ProfileTag(group: '办公'),
      list[2].id: const ProfileTag(group: '个人'),
    });
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [for (final p in list) p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '配置分组');
    final restored = Organizer();
    await drag(t, find.text('办公  ·  2'), find.text('个人  ·  1'));
    restored.load(root);
    expect(restored.names, ['个人', '办公']);
    expect(
      t.getCenter(find.text('个人  ·  1')).dy,
      lessThan(t.getCenter(find.text('办公  ·  2')).dy),
    );
    await drag(t, groupRow('开发'), groupRow('写作'), dy: 8);
    expect(restored.orderedProfiles(root, list), [list[1], original, list[2]]);
    await drag(t, groupRow('日常'), groupRow('开发'), dy: -8);
    restored.load(root);
    expect(restored[list[2].id].group, '办公');
    expect(restored.orderedProfiles(root, list), [list[1], list[2], original]);
    await drag(t, groupRow('开发'), find.text('未分组  ·  0'));
    restored.load(root);
    expect(restored[original.id].group, isEmpty);
    expect(restored[original.id].wanted, ['model']);
    await t.tap(
      groupRow('开发'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pumpAndSettle();
    expect(find.text('复制配置（不含密钥）'), findsOneWidget);
    await t.tap(find.text('移到「个人」'));
    await t.pumpAndSettle();
    restored.load(root);
    expect(restored[original.id].group, '个人');
    await t.tap(find.text('个人  ·  1'));
    await t.pumpAndSettle();
    expect(groupRow('开发'), findsNothing);
    await drag(t, groupRow('日常'), find.text('个人  ·  1'));
    restored.load(root);
    expect(restored[list.last.id].group, '个人');
    expect(find.text('个人  ·  2'), findsOneWidget);
    expect(groupRow('日常'), findsNothing);
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('拖到分组面板边缘，鼠标不动时持续滚动并落在松手位置', (t) async {
    t.view.physicalSize = const Size(913, 584);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final list = [for (var i = 0; i < 22; i++) sample('配置$i')];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'compressionRoot': root,
            'profiles': [for (final p in list) p.toJson()],
          };
        }
        if (m == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '配置分组');
    final start = t.getCenter(groupRow('配置0'));
    final scroll = find
        .ancestor(of: groupRow('配置0'), matching: find.byType(CustomScrollView))
        .first;
    final end = Offset(start.dx, t.getBottomLeft(scroll).dy - 4);
    final drag = await t.startGesture(start, kind: PointerDeviceKind.mouse);
    await drag.moveTo(Offset.lerp(start, end, .5)!);
    await t.pump();
    await drag.moveTo(end);
    for (var i = 0; i < 120; i++) {
      await t.pump(const Duration(milliseconds: 40));
    }
    await drag.up();
    await t.pumpAndSettle();
    expect(groupRow('配置21').hitTestable(), findsOneWidget);
    expect(Organizer().orderedProfiles(root, list).last, list.first);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('备份列表四项同屏，长地址单行显示，整行和勾选框可独立操作', (t) async {
    t.view.devicePixelRatio = 1.25;
    t.view.physicalSize = const Size(1141, 730);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final list = [
      for (var i = 0; i < 4; i++)
        sample(
          '开发环境$i',
          url: 'https://demo$i.example.com/${'long-path/' * 8}v1',
        ),
    ];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [for (final p in list) p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        if (m == 'resolve') fail('列表展示不应读取密钥');
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '备份与恢复');
    final boxes = find.byType(Checkbox);
    expect(boxes.hitTestable(), findsNWidgets(4));
    final column = t.getCenter(boxes.first).dx;
    for (final (i, p) in list.indexed) {
      final address = find.text(p.url);
      expect(t.widget<Text>(address).maxLines, 1);
      expect(find.byTooltip(p.url), findsOneWidget);
      expect(t.getCenter(boxes.at(i)).dx, column);
      expect(t.getCenter(address).dx, lessThan(column));
    }
    expect(find.text('已选 4 / 4'), findsOneWidget);
    await t.tap(find.text(list.last.url));
    await t.pumpAndSettle();
    expect(find.text('已选 3 / 4'), findsOneWidget);
    expect(t.widget<Checkbox>(boxes.last).value, isFalse);
    await t.tap(boxes.last);
    await t.pumpAndSettle();
    expect(find.text('已选 4 / 4'), findsOneWidget);
    await t.tap(find.text('取消全选'));
    await t.pumpAndSettle();
    expect(find.text('已选 0 / 4'), findsOneWidget);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, '导出所选配置')).onPressed,
      isNull,
    );
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  testWidgets('恢复点先预览，跳过同名项，导入后不会覆盖恢复点', (t) async {
    t.view.physicalSize = const Size(913, 612);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final extra = sample('恢复测试');
    final source = ProfileBackup([
      BackupRow(original, const ProfileTag()),
      BackupRow(extra, const ProfileTag(group: '项目')),
    ]);
    final bytes = await source.encode();
    final file = File('$root/before-import.muxwing')..writeAsBytesSync(bytes);
    final list = [original];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': list.map((e) => e.toJson()).toList(),
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        if (m == 'restore') {
          final row = (a['rows'] as List).single;
          expect(row.containsKey('key'), isFalse);
          list.add(Profile.from(row['profile']));
        }
        if (m == 'resolve') fail('恢复不应读取已有密钥');
        return null;
      }),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '备份与恢复');
    await t.runAsync(() async {
      await t.tap(find.text('查看上次导入前的配置'));
      for (var i = 0; i < 100 && find.text('恢复预览').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await t.pump();
      }
    });
    await t.pumpAndSettle();
    expect(find.text('恢复预览'), findsOneWidget);
    expect(find.text('可导入 1 条，另有 1 条因重名无法勾选'), findsOneWidget);
    expect(find.text('同名 · 已跳过'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    expect(find.text('已选 1 / 1'), findsOneWidget);
    await t.tap(find.text('取消全选'));
    await t.pumpAndSettle();
    expect(find.text('已选 0 / 1'), findsOneWidget);
    await t.tap(find.text('全选'));
    await t.pumpAndSettle();
    expect(find.text('已选 1 / 1'), findsOneWidget);
    expect(list, [original]);
    await t.tap(find.text('导入所选配置'));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('确认导入'));
    await t.pumpAndSettle();
    expect(list.length, 2);
    expect(list.last.id, isNot(extra.id));
    expect(list.last.hasKey, false);
    expect((Organizer()..load(root))[list.last.id].group, '项目');
    expect(file.readAsBytesSync(), bytes);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('五个工具面板可打开，旧版组名直接筛选', (t) async {
    t.view.physicalSize = const Size(913, 612);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final root = tempRoot();
    final list = [original, for (var i = 1; i <= 5; i++) sample('测试$i')];
    File('$root/profile-groups.json').writeAsStringSync(
      '{"${original.id}":{"group":"项目","favorite":true,"paused":true}}',
    );
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': list.map((e) => e.toJson()).toList(),
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        if (m == 'desktopAvailable') return true;
        return null;
      }),
    );
    await t.pumpAndSettle();
    await openSettings(t);
    final navigation = find.byKey(const ValueKey('settings-navigation-pane'));
    for (final name in ['配置分组', '备份与恢复', '连接检测', '生成测速', '用量统计']) {
      await openSettingsTool(t, name);
      expect(find.text(name), findsNWidgets(2));
      expect(navigation, findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      if (name == '配置分组') {
        expect(find.byTooltip('取消收藏'), findsNothing);
        expect(find.byTooltip('启用开发'), findsNothing);
        expect(find.byTooltip('已停用'), findsNothing);
        expect(find.byIcon(Icons.star_rounded), findsNothing);
        expect(groupRow('开发'), findsOneWidget);
        expect(find.text('项目  ·  1'), findsOneWidget);
        expect(find.byTooltip('打开开发'), findsNothing);
      }
      expect(t.takeException(), isNull);
      await t.tap(find.byTooltip('返回设置'));
      await t.pumpAndSettle();
      expect(navigation, findsOneWidget);
      expect(find.byTooltip('返回设置'), findsNothing);
    }
    await t.tap(find.text('返回主页'));
    await t.pumpAndSettle();
    await t.tap(find.text('项目'));
    await t.pumpAndSettle();
    expect(find.byTooltip('打开开发'), findsOneWidget);
    expect(find.byTooltip('打开测试1'), findsNothing);
    expect(navigation, findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
