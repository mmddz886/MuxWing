import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';

const settingsPages = {
  'profiles': 'API 配置',
  'compression': '自动压缩',
  'general': '通用与外观',
  'update': '当前版本',
  'diagnostics': '诊断与日志',
  'groups': '配置分组',
  'health': '连接检测',
  'speed': '生成测速',
  'usage': '用量统计',
  'backup': '备份与恢复',
  'copy': '导入聊天',
  'batchDelete': '批量删除',
};

Future<void> openSettings(
  WidgetTester tester, {
  String page = 'general',
}) async {
  final navigation = find.byKey(const ValueKey('settings-navigation-pane'));
  final compact = find.byKey(const ValueKey('settings-location'));
  if (navigation.evaluate().isEmpty && compact.evaluate().isEmpty) {
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
  }
  await selectSettings(tester, page);
}

Future<void> returnToHome(WidgetTester tester) async {
  final compact = find.byTooltip('返回主页');
  await tester.tap(compact.evaluate().isNotEmpty ? compact : find.text('返回主页'));
  await tester.pumpAndSettle();
}

Future<void> selectSettings(WidgetTester tester, String page) async {
  final entry = find.byKey(ValueKey('settings-nav-$page'));
  if (entry.evaluate().isNotEmpty) {
    await tester.ensureVisible(entry);
    await tester.tap(entry);
  } else {
    final dropdown = find.byKey(const ValueKey('settings-location'));
    final current = tester.widget<DropdownButton<String>>(dropdown).value;
    if (current == page) return;
    const order = [
      'profiles',
      'groups',
      'health',
      'speed',
      'usage',
      'compression',
      'copy',
      'backup',
      'batchDelete',
      'general',
      'update',
      'diagnostics',
    ];
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    final target = find.text(settingsPages[page]!);
    if (target.hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        order.indexOf(page) < order.indexOf(current!) ? -120 : 120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(target.last);
  }
  if (page == 'usage') {
    await tester.pump();
    for (
      var i = 0;
      i < 100 && find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }
  await tester.pumpAndSettle();
}

Future<void> addProfile(WidgetTester tester) async {
  await openSettings(tester, page: 'profiles');
  await tester.tap(find.text('新增配置'));
  await tester.pumpAndSettle();
}

Future<void> openSettingsTool(WidgetTester tester, String name) async {
  final page = settingsPages.entries
      .where((entry) => entry.value == name)
      .map((entry) => entry.key)
      .firstOrNull;
  if (page != null) return openSettings(tester, page: page);
  await openSettings(tester, page: 'compression');
  final entry = find.text(name);
  await revealSettings(tester, entry);
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

Future<void> openCompressionDetails(WidgetTester tester) async {
  if (find.byKey(const ValueKey('compression-mode')).evaluate().isNotEmpty) {
    return;
  }
  final toggle = find.byKey(const ValueKey('compression-details-toggle'));
  await revealSettings(tester, toggle);
  await tester.tap(toggle);
  await tester.pumpAndSettle();
}

Future<void> revealSettings(WidgetTester tester, Finder entry) async {
  final scrollable = find.descendant(
    of: find.byKey(const PageStorageKey(Panel.settings)),
    matching: find.byType(Scrollable),
  );
  if (entry.evaluate().isNotEmpty) {
    await tester.ensureVisible(entry.first);
  } else {
    await tester.scrollUntilVisible(entry, 120, scrollable: scrollable.first);
  }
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
  await openSettings(tester, page: 'profiles');
  final action = find.byTooltip('编辑$name');
  await revealSettings(tester, action);
  await tester.tap(action);
  await tester.pumpAndSettle();
}
