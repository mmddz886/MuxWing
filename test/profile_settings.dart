import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('设置'));
  await tester.pumpAndSettle();
}

Future<void> addProfile(WidgetTester tester) async {
  await openSettings(tester);
  await tester.tap(find.text('新增配置'));
  await tester.pumpAndSettle();
}

Future<void> openToolsMenu(WidgetTester tester) async {
  await openSettings(tester);
  await tester.tap(find.byTooltip('配置工具'));
  await tester.pumpAndSettle();
}

Future<void> pressNewProfile(WidgetTester tester) async {
  final modifier = Platform.isMacOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
  await tester.sendKeyUpEvent(modifier);
}

Future<void> editProfile(WidgetTester tester, String name) async {
  expect(find.byTooltip('编辑$name'), findsNothing);
  await openSettings(tester);
  final action = find.byTooltip('编辑$name');
  if (action.evaluate().isEmpty) {
    await tester.tap(find.text('编辑 API 配置'));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
}
