import 'dart:ui' as ui;

import 'package:md_codex_switcher/main.dart';
import 'package:md_codex_switcher/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
      RepaintBoundary(key: key, child: Switcher(host, fixedStage: true)),
    );
    await tester.pumpAndSettle();
    final title = find.text('添加 API 配置');
    final bounds = tester.getRect(
      find.ancestor(of: title, matching: find.byType(Ink)).first,
    );
    final action = find
        .ancestor(of: title, matching: find.byType(InkWell))
        .first;
    expect(tester.getRect(action), bounds);
    expect(bounds.height, 70);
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
      expect(find.text('API 端点'), findsOneWidget);
      await checkFill();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox());
  });
}
