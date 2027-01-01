import 'dart:convert';
import 'dart:io';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'profile_settings.dart';

void main() {
  testWidgets('自定义图标跨主页、设置、编辑和轮询复用已解码图片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String data(String file) =>
        pngPrefix + base64Encode(File(file).readAsBytesSync());
    final a = data('assets/muxwing.png');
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

    await tester.pumpWidget(MuxWing(host, fixedStage: true));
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
    Future<void> checkIcons(
      List<ImageProvider> expected, [
      Duration elapsed = const Duration(milliseconds: 9),
    ]) async {
      await tester.pump(elapsed);
      final visible = tester
          .widgetList<RawImage>(rendered)
          .where((img) => img.image != null);
      expect(visible.length, expected.length, reason: '可见图标必须保留已解码的像素');
      final current = icons();
      expect(current, expected);
      for (var i = 0; i < expected.length; i++) {
        expect(
          identical(current[i], expected[i]),
          isTrue,
          reason: '页面切换后沿用同一图片实例',
        );
      }
    }

    await openSettings(tester, page: 'profiles');
    await checkIcons(initial);
    for (var i = 0; i < 4; i++) {
      await pressNewProfile(tester);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
    }
    await tester.enterText(find.byType(TextField).first, '临时');
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump(const Duration(seconds: 4));
    expect(polls, greaterThan(1));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await checkIcons(initial);
    expect(find.text('API 端点'), findsNothing);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    await checkIcons(initial);
    await editProfile(tester, '测试 2');
    await tester.pumpAndSettle();
    await checkIcons([initial[2]]);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await checkIcons(initial);
    expect(initial[0], initial[1]);
    expect(initial[0], isNot(initial[2]));
    await tester.pumpWidget(const SizedBox());
  });
}
