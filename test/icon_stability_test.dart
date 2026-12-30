import 'dart:convert';
import 'dart:io';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('三张自定义图标在连续点击、输入、轮询和收起时复用图片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String data(String file) =>
        pngPrefix + base64Encode(File(file).readAsBytesSync());
    final a = data('assets/switcher.png');
    final b = data(
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_32.png',
    );
    final profiles = [
      for (var i = 0; i < 3; i++)
        Profile(
          id: uuid(),
          revision: uuid(),
          name: '测试 $i',
          url: 'https://example.com',
          icon: i == 2 ? b : a,
        ).toJson(),
    ];
    int polls = 0;
    Future<dynamic> host(String method, Json args) async {
      if (method == 'load') return {'profiles': profiles};
      if (method == 'poll') {
        polls++;
        return {};
      }
      return null;
    }

    await tester.pumpWidget(Switcher(host, fixedStage: true));
    await tester.pumpAndSettle();
    List<ImageProvider> icons() => [
      for (final img in tester.widgetList<Image>(find.byType(Image)))
        if (img.image is MemoryImage) img.image,
    ];
    final initial = icons();
    expect(initial, hasLength(3));
    final context = tester.element(find.byType(Scaffold));
    await tester.runAsync(() async {
      for (final provider in initial.toSet()) {
        await precacheImage(
          provider,
          context,
        ).timeout(const Duration(seconds: 5));
      }
    });
    await tester.pump();
    final rendered = find.descendant(
      of: find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage),
      matching: find.byType(RawImage),
    );
    Future<void> frame([
      Duration elapsed = const Duration(milliseconds: 9),
    ]) async {
      await tester.pump(elapsed);
      final visible = tester
          .widgetList<RawImage>(rendered)
          .where((img) => img.image != null);
      expect(visible.length, 3, reason: '每一帧三个图标都有已解码的像素');
      expect(icons(), initial, reason: '每一帧必须沿用同一张图片，不能先清空再异步解码');
    }

    final add = find.text('新增配置').first;
    for (var i = 0; i < 4; i++) {
      await tester.tap(add);
      await frame();
      await frame();
    }
    await tester.enterText(find.byType(TextField).first, '临时');
    await frame();
    await tester.enterText(find.byType(TextField).first, '');
    await frame(const Duration(seconds: 4));
    expect(polls, greaterThan(1));
    await tester.tap(find.text('取消'));
    await frame();
    await frame();
    expect(find.text('API 端点'), findsNothing);
    expect(initial[0], initial[1]);
    expect(initial[0], isNot(initial[2]));
    await tester.pumpWidget(const SizedBox());
  });
}
