import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';

import 'profile_settings.dart';

void main() {
  late Directory root;
  late Profile profile;
  late int resolved;

  setUp(() {
    root = Directory.systemTemp.createTempSync('muxwing-settings-');
    profile = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '星驰',
      url: 'https://api.example.invalid/v1',
    );
    resolved = 0;
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<dynamic> backend(String method, Json args) async {
    switch (method) {
      case 'load':
        return {
          'profiles': [profile.toJson()],
          'compressionRoot': root.path,
        };
      case 'poll':
        return {};
      case 'resolve':
        resolved++;
        return 'demo-only';
      case 'save':
        fail('浏览设置和放弃草稿不应保存配置');
      default:
        return null;
    }
  }

  Future<void> launch(WidgetTester tester, {double width = 913}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MuxWing(backend, fixedStage: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String id) async {
    final entry = find.byKey(ValueKey('settings-nav-$id'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  testWidgets('设置替换主页，左侧导航保留并切换右侧详情', (tester) async {
    await launch(tester);
    final navigation = find.byKey(const ValueKey('settings-navigation-pane'));
    expect(navigation, findsOneWidget);
    expect(tester.getSize(navigation).width, 220);
    expect(find.text('官方订阅'), findsNothing);
    expect(find.text('登录时启动'), findsOneWidget);
    expect(find.byTooltip('关闭面板'), findsNothing);

    await select(tester, 'profiles');
    expect(navigation, findsOneWidget);
    expect(find.byTooltip('编辑星驰'), findsOneWidget);
    expect(find.text('新增配置'), findsOneWidget);
    expect(resolved, 0);
    expect(find.text('登录时启动'), findsNothing);

    await select(tester, 'health');
    expect(find.byKey(const ValueKey(Panel.health)), findsOneWidget);
    expect(find.text('立即检查'), findsOneWidget);
    expect(navigation, findsOneWidget);
    expect(find.text('新增配置'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('左导航切换前保护未保存的 API 草稿', (tester) async {
    await launch(tester);
    await select(tester, 'profiles');
    await tester.tap(find.byTooltip('编辑星驰'));
    await tester.pumpAndSettle();
    expect(resolved, 1);
    final name = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '例如  写作助手',
    );
    await tester.enterText(name, '尚未保存');
    await select(tester, 'general');
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    await tester.pumpAndSettle();
    expect(find.text('尚未保存'), findsOneWidget);

    await select(tester, 'general');
    await tester.tap(find.text('放弃修改'));
    await tester.pumpAndSettle();
    expect(find.text('尚未保存'), findsNothing);
    expect(find.text('登录时启动'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('较窄窗口使用设置下拉，配置页保持可用', (tester) async {
    await launch(tester, width: 516);
    final location = find.byKey(const ValueKey('settings-location'));
    expect(location, findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-navigation-pane')),
      findsNothing,
    );
    await selectSettings(tester, 'profiles');
    expect(find.byTooltip('编辑星驰'), findsOneWidget);
    expect(find.text('新增配置'), findsOneWidget);
    expect(find.byTooltip('返回主页'), findsOneWidget);
    expect(find.byTooltip('关闭面板'), findsNothing);
    await returnToHome(tester);
    expect(location, findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('诊断与日志可从设置导航进入', (tester) async {
    await launch(tester);
    await select(tester, 'diagnostics');
    expect(find.text('导出诊断信息'), findsOneWidget);
    expect(find.text('官方订阅'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
