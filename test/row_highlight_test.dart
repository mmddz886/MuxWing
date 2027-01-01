import 'dart:io';
import 'package:muxwing/model_cache.dart';
import 'dart:ui' as ui;

import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'profile_settings.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('批量删除列表的复选框、行和全选保持同步 $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(913, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.platformBrightnessTestValue = brightness;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      final profiles = [
        for (final name in ['日常', 'Demo API', '评审'])
          Profile(
            id: uuid(),
            revision: uuid(),
            name: name,
            url: 'https://example.com',
          ).toJson(),
      ];
      await tester.pumpWidget(
        MuxWing((method, args) async {
          if (method == 'load') return {'profiles': profiles};
          if (method == 'poll') return {};
          if (method == 'delete' || method == 'previewDelete') fail('勾选不能触发删除');
          return null;
        }, fixedStage: true),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await openSettingsTool(tester, '批量删除');
      final boxes = find.byType(Checkbox);
      Iterable<bool?> values() =>
          tester.widgetList<Checkbox>(boxes).map((box) => box.value);
      expect(values(), [false, false, false]);
      await tap(boxes.first);
      expect(values(), [true, false, false]);
      await tap(find.text('Demo API').last);
      expect(values(), [true, true, false]);
      await tap(find.text('全选'));
      expect(values(), [true, true, true]);
      await tap(find.text('取消全选'));
      expect(values(), [false, false, false]);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final scale in [1.0, 1.25]) {
    testWidgets('多行说明图标对齐首行，字号缩放 $scale', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1826, 1168);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.textScaleFactorTestValue = scale;
      addTearDown(dispatcher.clearTextScaleFactorTestValue);
      final profile = Profile(
        id: uuid(),
        revision: uuid(),
        name: '测试',
        url: 'https://example.com',
      );
      await tester.pumpWidget(
        MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': [profile.toJson()],
              'warning': '第一行\n第二行',
            };
          }
          if (method == 'poll') return {};
          return null;
        }, fixedStage: true),
      );
      await tester.pumpAndSettle();
      final warning = tester.getRect(find.byType(SelectableText));
      final center = warning.top + warning.height / 4;
      expect(
        tester.getCenter(find.byIcon(Icons.warning_rounded)).dy,
        closeTo(center, 1.5),
      );
      expect(
        tester.getCenter(find.byIcon(Icons.close)).dy,
        closeTo(center, .6),
      );

      void check(IconData icon, String start) {
        final text = find.textContaining(start);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: text, matching: find.byType(RichText)),
        );
        final first = paragraph
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 1),
              boxHeightStyle: ui.BoxHeightStyle.max,
            )
            .first
            .toRect();
        final y = paragraph.localToGlobal(first.center).dy;
        expect(
          tester.getCenter(find.byIcon(icon).last).dy,
          closeTo(y, .6),
          reason: start,
        );
      }

      await openSettingsTool(tester, '批量删除');
      await tester.pumpAndSettle();
      check(Icons.delete_outline_rounded, '将删除所选 API 配置');
      check(Icons.lock_outline_rounded, '官方订阅和聚合订阅不受影响');
      expect(find.textContaining('聊天记录默认保留'), findsOneWidget);
      await returnToHome(tester);
      await tester.pumpAndSettle();
      await openSettingsTool(tester, '导入聊天');
      await tester.pumpAndSettle();
      check(Icons.copy_outlined, '只复制未归档');
      check(Icons.sync, '导入后不会双向同步');
      check(Icons.privacy_tip_outlined, '导入时不会联网');
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('删除确认框的聊天选项整行可点，悬停、按下和勾选时不高亮整行', (tester) async {
    final key = GlobalKey();
    final profile = Profile(
      id: uuid(),
      revision: uuid(),
      name: '开发',
      url: 'https://example.com',
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': [profile.toJson()],
            };
          }
          if (method == 'poll') return {};
          if (method == 'previewDelete') return {'count': 2, 'token': 'test'};
          if (method == 'delete') fail('勾选不应触发删除');
          return null;
        }),
      ),
    );
    await tester.pumpAndSettle();
    await editProfile(tester, '开发');
    await tester.tap(find.byTooltip('删除配置「开发」'));
    await tester.pumpAndSettle();
    final row = tester.getRect(
      find
          .ancestor(of: find.text('同时删除聊天记录'), matching: find.byType(InkWell))
          .first,
    );
    final point = row.centerRight - const Offset(10, 0);
    Future<void> checkBackground() async {
      await tester.pumpAndSettle();
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = (await image.toByteData())!;
        int color(Offset p) =>
            data.getUint32((p.dy.floor() * image.width + p.dx.floor()) * 4);
        expect(color(point), color(point + const Offset(16, 0)));
        image.dispose();
      });
    }

    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(point);
    await checkBackground();
    await mouse.down(point);
    await checkBackground();
    await mouse.up();
    await checkBackground();
    expect(find.text('删除配置和聊天记录'), findsOneWidget);
    await mouse.removePointer();
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.text('删除配置'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('配置行边缘可打开模型，设置切换配置保护草稿，主页运行按钮切回客户端', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final root = Directory.systemTemp.createTempSync('muxwing-row-');
    addTearDown(() => root.deleteSync(recursive: true));
    final profiles = [
      for (final name in ['工作', '个人'])
        Profile(
          id: uuid(),
          revision: uuid(),
          name: name,
          url: 'https://example.com',
          keyID: uuid(),
        ),
    ];
    for (final p in profiles) {
      ModelCache(
        root.path,
      ).save(p, 'demo-1234-abcd', ModelList(['demo'], false));
    }
    final live = profiles.last;
    final calls = <String>[];
    Future<dynamic> host(String method, Json args) async {
      calls.add(method);
      switch (method) {
        case 'load':
          return {
            'profiles': profiles.map((p) => p.toJson()).toList(),
            'compressionRoot': root.path,
          };
        case 'poll':
          return {
            live.id: {'pid': 12, 'active': live.id},
          };
        case 'resolve':
          return 'demo-1234-abcd';
        case 'launch':
          expect(args['id'], live.id);
          expect(args['pid'], 12);
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
    await tester.pumpAndSettle();
    final bounds = tester.getRect(
      find.ancestor(of: find.text('工作'), matching: find.byType(Ink)).first,
    );
    for (final edge in [
      bounds.topCenter + const Offset(0, 3),
      bounds.bottomCenter - const Offset(0, 3),
    ]) {
      await tester.tapAt(edge);
      await tester.pumpAndSettle();
      expect(find.text('选择模型'), findsOneWidget);
      expect(find.text('工作'), findsOneWidget);
      await tester.tap(find.text('返回主页'));
      await tester.pumpAndSettle();
    }
    expect(calls.where((m) => m == 'resolve'), hasLength(2));
    await editProfile(tester, '工作');
    expect(find.byTooltip('删除配置「工作」'), findsOneWidget);
    await tester.tap(find.byTooltip('返回设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑个人'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('删除配置「个人」'), findsOneWidget);
    expect(find.byTooltip('删除配置「工作」'), findsNothing);
    await tester.enterText(find.byType(TextField).first, '未保存');
    expect(find.byTooltip('切回个人'), findsNothing);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消').last);
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);
    expect(calls, isNot(contains('launch')));
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('切回个人'));
    await tester.pumpAndSettle();
    expect(calls.where((m) => m == 'launch'), hasLength(1));
    expect(calls, isNot(contains('save')));
    expect(calls, isNot(contains('catalogCli')));
    expect(find.text('官方订阅'), findsOneWidget);
    expect(find.text('编辑配置'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('添加 API 配置整行高亮，上下边缘均可点击', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    Future<dynamic> host(String method, Json args) async {
      if (method == 'load') return {'profiles': []};
      if (method == 'poll') return {};
      return null;
    }

    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(key: key, child: MuxWing(host, fixedStage: true)),
    );
    await tester.pumpAndSettle();
    final title = find.text('前往设置添加 API 配置');
    final bounds = tester.getRect(
      find.ancestor(of: title, matching: find.byType(Ink)).first,
    );
    final action = find
        .ancestor(of: title, matching: find.byType(InkWell))
        .first;
    expect(tester.getRect(action), bounds);
    expect(bounds.height, 36);
    final upper = bounds.topCenter + const Offset(0, 4);
    final lower = bounds.bottomCenter - const Offset(0, 4);
    Future<void> checkFill() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData())!;
        final x = bounds.right.toInt() - 58;
        int sample(double y) =>
            bytes.getUint32((y.toInt() * image.width + x) * 4);
        final center = sample(bounds.center.dy);
        expect(center, isNot(0xffffffff));
        expect(sample(upper.dy), center);
        expect(sample(lower.dy), center);
        image.dispose();
      });
    }

    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: upper);
    await mouse.moveTo(upper);
    await tester.pumpAndSettle();
    await checkFill();
    await mouse.removePointer();
    for (final point in [upper, lower]) {
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(find.text('新增配置'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-nav-profiles')),
        findsOneWidget,
      );
      await returnToHome(tester);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
  });
}
