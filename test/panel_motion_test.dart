import 'dart:async';
import 'dart:io';
import 'package:flutter/rendering.dart';
import 'package:muxwing/windows.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'profile_settings.dart';

void main() {
  testWidgets('macOS 放大和还原时保留编辑草稿，收起侧栏后列表填满窗口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') return {'profiles': []};
        if (method == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    Future<void> resize(Size size, {required bool fit}) async {
      tester.view.physicalSize = size;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('fitWindow', fit)),
        null,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    final gear = find.byTooltip('设置');
    final scaffold = find.byType(Scaffold);
    expect(tester.getSize(scaffold).width, 516);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    final field = find.byType(EditableText).first;
    await tester.enterText(field, '草稿');
    await resize(const Size(1512, 982), fit: true);
    expect(tester.getSize(scaffold), const Size(1512, 982));
    expect(tester.getTopLeft(field).dx, greaterThan(990));
    expect(find.text('草稿'), findsOneWidget);
    await resize(const Size(795, 452), fit: true);
    expect(find.text('官方订阅'), findsOneWidget);
    await resize(const Size(700, 536), fit: true);
    expect(find.text('草稿'), findsOneWidget);
    expect(find.text('官方订阅'), findsNothing);
    await resize(const Size(913, 720), fit: true);
    expect(find.text('官方订阅'), findsOneWidget);
    await tester.enterText(field, '');
    await tester.tap(find.byTooltip('关闭面板'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), const Size(913, 720));
    expect(tester.getCenter(gear).dx, greaterThan(800));
    await resize(const Size(1440, 840), fit: true);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    await tester.enterText(field, '未保存');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await resize(const Size(960, 600), fit: true);
    expect(tester.getCenter(find.byType(AlertDialog)).dx, closeTo(480, 1));
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), const Size(960, 600));
    await resize(const Size(1440, 840), fit: true);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), const Size(1440, 840));
    await resize(const Size(913, 584), fit: false);
    expect(tester.getSize(scaffold).width, 516);
    await tester.pumpWidget(const SizedBox());
  });

  for (final brightness in Brightness.values) {
    testWidgets('首次展开前右侧已绘制面板底色，收起后保持底色 $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(913, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.platformBrightnessTestValue = brightness;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MuxWing((method, args) async {
            if (method == 'load') return {'profiles': []};
            if (method == 'poll') return {};
            return null;
          }, fixedStage: true),
        ),
      );
      await tester.pumpAndSettle();
      final surface = Theme.of(
        tester.element(find.byType(Scaffold)),
      ).colorScheme.surface;
      Future<void> checkPanel() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final data = (await image.toByteData())!;
            for (final x in [518, 700, 911]) {
              final pixel = data.getUint32((465 * image.width + x) * 4);
              expect(pixel, ((surface.toARGB32() & 0xffffff) << 8) | 0xff);
            }
          } finally {
            image.dispose();
          }
        });
      }

      await checkPanel();
      await pressNewProfile(tester);
      await tester.pumpAndSettle();
      await checkPanel();
      await tester.tap(find.byTooltip('关闭面板'));
      await tester.pumpAndSettle();
      await checkPanel();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('首次连点等展开结束再聚焦，收起中反向不丢失新面板', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final opening = Completer<void>();
    final closing = Completer<void>();
    final directions = <bool>[];
    Future<dynamic> host(String method, Json args) async {
      if (method == 'load') return {'profiles': []};
      if (method == 'poll') return {};
      if (method == 'panel') {
        directions.add(args['open']);
        await (args['open'] ? opening.future : closing.future);
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    final warm = tester.state<EditableTextState>(
      find.byType(EditableText, skipOffstage: false).first,
    );
    expect(warm.widget.focusNode.canRequestFocus, isFalse);
    final list = find.text('官方订阅');
    final gear = find.byTooltip('设置');
    final initial = tester.getRect(gear);
    final firstRow = tester.getRect(list);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText).first);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText).first),
      same(warm),
    );
    expect(field.focusNode.hasFocus, isFalse);
    for (var i = 0; i < 3; i++) {
      await pressNewProfile(tester);
      await tester.pump(const Duration(milliseconds: 32));
      expect(field.focusNode.hasFocus, isFalse, reason: '首展开期间重复点击不能提前激活输入法');
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(directions, [true]);
    }
    opening.complete();
    await tester.pumpAndSettle();
    expect(field.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    final opened = tester.getRect(gear);
    expect(opened, initial, reason: '侧栏展开不应改变列表宽度');
    expect(tester.getRect(list), firstRow);
    expect(find.text('API 端点'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(find.text('API 端点'), findsOneWidget, reason: '不能先清空右栏再缩窗');
    expect(tester.getRect(gear), initial);
    await tester.tap(find.text('导入聊天'));
    await tester.pumpAndSettle();
    closing.complete();
    await tester.pumpAndSettle();
    expect(find.text('开始导入'), findsOneWidget);
    expect(directions, [true, false, true]);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('开始导入'), findsNothing);
    expect(tester.getRect(gear), initial);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首次展开时按 Esc，迟到的展开回调不能抢走焦点', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final opening = Completer<void>();
    final directions = <bool>[];
    Future<dynamic> host(String method, Json args) async {
      if (method == 'load') return {'profiles': []};
      if (method == 'poll') return {};
      if (method == 'panel') {
        directions.add(args['open']);
        if (args['open']) await opening.future;
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
    await tester.pumpAndSettle();
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    opening.complete();
    await tester.pumpAndSettle();
    expect(directions, [true, false]);
    expect(find.byType(EditableText, skipOffstage: false), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows 125% 缩放时左栏保持原位，隔离预览显示原生动画测量值', (tester) async {
    tester.view.devicePixelRatio = 1.25;
    tester.view.physicalSize = const Size(1141, 730);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final temp = Directory.systemTemp
        .createTempSync()
        .resolveSymbolicLinksSync();
    addTearDown(() => Directory(temp).deleteSync(recursive: true));
    final directions = <bool>[];
    final backend = WindowsHost(
      ['--preview', '--trace-motion'],
      directory: temp,
      platform: (method, args) async {
        expect(method, 'panel');
        expect(args['trace'], isTrue);
        directions.add(args['open']);
        return {
          'motionMs': args['open'] ? 255.1 : 205.2,
          'maxGapMs': 8.3,
          'ticks': 31,
        };
      },
    );
    await tester.pumpWidget(MuxWing(backend.call, fixedStage: true));
    await tester.pumpAndSettle();
    final gear = find.byTooltip('设置');
    final initial = tester.getRect(gear);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    expect(tester.getRect(gear), initial);
    expect(find.textContaining('展开 255ms · 最长间隔 8.3ms'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.getRect(gear), initial);
    expect(find.textContaining('收起 205ms'), findsOneWidget);
    expect(directions, [true, false]);
    await tester.pumpWidget(const SizedBox());
  });
}
