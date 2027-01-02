import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';

import 'profile_settings.dart';

void main() {
  late Directory root;
  late List<Profile> profiles;
  late List<String> calls;

  setUp(() {
    root = Directory.systemTemp.createTempSync('muxwing-home-');
    profiles = [
      for (final name in ['服务商甲', '服务商乙'])
        Profile(
          id: uuid(),
          revision: uuid(),
          keyID: uuid(),
          name: name,
          url: 'https://example.invalid/v1',
        ),
    ];
    calls = [];
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<dynamic> backend(String method, Json args) async {
    calls.add(method);
    if (method == 'load') {
      return {
        'profiles': profiles.map((profile) => profile.toJson()).toList(),
        'compressionRoot': root.path,
      };
    }
    if (method == 'poll') return {};
    if (method == 'resolve') return 'demo-key';
    return null;
  }

  Future<void> launch(WidgetTester tester, {double width = 913}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MuxWing(backend, fixedStage: true));
    await tester.pumpAndSettle();
  }

  void cache(Profile profile, Set<String> selected) =>
      ModelCache(root.path).save(
        profile,
        'demo-key',
        ModelList(['shared-model', 'unselected'], false, selected),
      );

  testWidgets('主页并列展示启动入口和选中模型，同名模型保留各自服务商', (tester) async {
    for (final profile in profiles) {
      cache(profile, {'shared-model'});
    }
    await launch(tester);
    final launcher = find.byKey(const ValueKey('home-launcher-pane'));
    final models = find.byKey(const ValueKey('aggregate-models-pane'));
    expect(launcher, findsOneWidget);
    expect(tester.getRect(launcher).right, tester.getRect(models).left);
    expect(find.text('shared-model'), findsNWidgets(2));
    expect(find.text('unselected'), findsNothing);
    for (final profile in profiles) {
      expect(
        find.descendant(of: models, matching: find.text(profile.name)),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey((profile.id, 'shared-model'))),
        findsOneWidget,
      );
    }
    expect(calls, isNot(contains('resolve')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('配置快捷菜单提供编辑、刷新和无密钥复制操作', (tester) async {
    await launch(tester);
    final menus = find.byTooltip('配置快捷操作');
    expect(menus, findsNWidgets(profiles.length));
    await tester.tap(menus.first);
    await tester.pumpAndSettle();
    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.text('刷新模型列表'), findsOneWidget);
    expect(find.text('复制配置（不含密钥）'), findsOneWidget);
    expect(find.text('重启此配置'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('从主页模型行进入对应配置，返回 API 设置并同步取消的模型', (tester) async {
    cache(profiles.first, {'shared-model'});
    await launch(tester);
    await openSettings(tester, page: 'diagnostics');
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey((profiles.first.id, 'shared-model'))));
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.text(profiles.first.name), findsOneWidget);
    expect(calls.where((method) => method == 'resolve'), hasLength(1));
    await tester.tap(find.text('shared-model'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回设置'));
    await tester.pumpAndSettle();
    expect(find.text('新增配置'), findsOneWidget);
    expect(find.byTooltip('编辑${profiles.first.name}'), findsOneWidget);
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(find.text('shared-model'), findsNothing);
    expect(find.text('还没有聚合模型'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空配置的主页入口直接进入 API 设置', (tester) async {
    profiles = [];
    await launch(tester);
    await tester.tap(find.text('前往设置添加 API 配置'));
    await tester.pumpAndSettle();
    expect(find.text('新增配置'), findsOneWidget);
    expect(find.text('还没有 API 配置'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-launcher-pane')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空聚合列表可从选择模型入口为已有 API 配置勾选模型', (tester) async {
    cache(profiles.first, {});
    await launch(tester);
    await tester.tap(find.text('选择模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择${profiles.first.name}的模型'));
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.text(profiles.first.name), findsOneWidget);
    await tester.tap(find.text('shared-model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('返回主页'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(ValueKey((profiles.first.id, 'shared-model'))),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('窄窗口可在启动入口和聚合模型之间切换并进入设置', (tester) async {
    cache(profiles.first, {'shared-model'});
    await launch(tester, width: 516);
    expect(find.byKey(const ValueKey('home-location')), findsOneWidget);
    expect(find.text('官方订阅'), findsOneWidget);
    expect(find.text('shared-model'), findsNothing);
    await tester.tap(find.text('聚合模型'));
    await tester.pumpAndSettle();
    expect(find.text('官方订阅'), findsNothing);
    expect(find.text('shared-model'), findsOneWidget);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-location')), findsOneWidget);
    expect(find.text('登录时启动'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
