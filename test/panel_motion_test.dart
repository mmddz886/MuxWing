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
  testWidgets('窗口缩放保留草稿，设置和主页始终填满当前窗口', (tester) async {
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
      expect(tester.getSize(find.byType(Scaffold)), size);
      expect(tester.takeException(), isNull);
    }

    final scaffold = find.byType(Scaffold);
    expect(tester.getSize(scaffold), const Size(913, 584));
    expect(find.byKey(const ValueKey('aggregate-models-pane')), findsOneWidget);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    final field = find.byType(EditableText).first;
    await tester.enterText(field, '草稿');
    await resize(const Size(1512, 982), fit: true);
    expect(tester.getTopLeft(field).dx, greaterThan(220));
    expect(find.text('草稿'), findsOneWidget);
    expect(find.text('官方订阅'), findsNothing);
    await resize(const Size(795, 452), fit: true);
    expect(
      find.byKey(const ValueKey('settings-navigation-pane')),
      findsOneWidget,
    );
    await resize(const Size(640, 536), fit: true);
    expect(find.text('草稿'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-location')), findsOneWidget);
    await resize(const Size(913, 720), fit: true);
    await tester.enterText(field, '');
    await tester.tap(find.byTooltip('返回设置'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), const Size(913, 720));
    expect(find.text('新增配置'), findsOneWidget);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(find.text('官方订阅'), findsOneWidget);
    expect(find.byKey(const ValueKey('aggregate-models-pane')), findsOneWidget);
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
    expect(find.text('新增配置'), findsOneWidget);
    await resize(const Size(913, 584), fit: false);
    expect(tester.getSize(scaffold), const Size(913, 584));
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), const Size(913, 584));
    await tester.pumpWidget(const SizedBox());
  });

  for (final brightness in Brightness.values) {
    testWidgets('主页与设置切换始终绘制完整窗口底色 $brightness', (tester) async {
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
      Future<void> checkPaint() async {
        expect(tester.getSize(find.byType(Scaffold)), const Size(913, 584));
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final data = (await image.toByteData())!;
            for (final x in [10, 300, 700, 911]) {
              final pixel = data.getUint32((465 * image.width + x) * 4);
              expect(pixel & 0xff, 0xff, reason: '窗口各栏都必须绘制不透明底色');
            }
          } finally {
            image.dispose();
          }
        });
      }

      await checkPaint();
      await pressNewProfile(tester);
      await tester.pumpAndSettle();
      await checkPaint();
      await tester.tap(find.byTooltip('返回设置'));
      await tester.pumpAndSettle();
      await checkPaint();
      await tester.tap(find.text('返回主页'));
      await tester.pumpAndSettle();
      await checkPaint();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('新建期间重复快捷键仅请求一次面板，完成后才聚焦', (tester) async {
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
        if (!opening.isCompleted) await opening.future;
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText, skipOffstage: false), findsNothing);
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText).first);
    for (var i = 0; i < 3; i++) {
      await pressNewProfile(tester);
      await tester.pump(const Duration(milliseconds: 32));
      expect(field.focusNode.hasFocus, isFalse);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(directions, [true]);
    }
    opening.complete();
    await tester.pumpAndSettle();
    expect(field.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(find.text('官方订阅'), findsNothing);
    expect(tester.getSize(find.byType(Scaffold)), const Size(913, 584));
    await tester.enterText(find.byType(EditableText).first, '保留草稿');
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消').last);
    await tester.pumpAndSettle();
    expect(find.text('保留草稿'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('新建时按 Esc，迟到的面板回调不能抢走焦点', (tester) async {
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
        if (directions.length == 1) await opening.future;
      }
      return null;
    }

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
    await tester.pumpAndSettle();
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('新增配置'), findsOneWidget);
    opening.complete();
    await tester.pumpAndSettle();
    expect(directions, [true, true]);
    expect(find.byType(EditableText, skipOffstage: false), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(find.text('新增配置'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Windows 125% 缩放时整页切换保留客户区尺寸和预览读数', (tester) async {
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
        return {'motionMs': 0.0, 'maxGapMs': 0.0, 'ticks': 0};
      },
    );
    await tester.pumpWidget(MuxWing(backend.call, fixedStage: true));
    await tester.pumpAndSettle();
    final scaffold = find.byType(Scaffold);
    final initial = tester.getSize(scaffold);
    final launcher = tester.getRect(
      find.byKey(const ValueKey('home-launcher-pane')),
    );
    await pressNewProfile(tester);
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), initial);
    expect(find.byTooltip('设置'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), initial);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(tester.getSize(scaffold), initial);
    expect(
      tester.getRect(find.byKey(const ValueKey('home-launcher-pane'))),
      launcher,
    );
    expect(find.textContaining('收起 0ms'), findsOneWidget);
    expect(directions, [true, true, false]);
    await tester.pumpWidget(const SizedBox());
  });
}
