import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoSwitch;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';

import 'fake_http.dart';
import 'profile_settings.dart';

String tempRoot() {
  final dir = Directory.systemTemp.createTempSync();
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir.resolveSymbolicLinksSync();
}

Profile sample(String name, {String url = 'https://example.invalid/v1'}) =>
    Profile(id: uuid(), revision: uuid(), keyID: uuid(), name: name, url: url);

void main() {
  testWidgets('设置列出首页筛选外的配置，选择后才读取密钥，返回时保护草稿', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final profiles = [for (var i = 1; i <= 6; i++) sample('站点$i')];
    final resolved = <String>[];
    await t.pumpWidget(
      MuxWing((method, args) async {
        switch (method) {
          case 'load':
            return {
              'profiles': [for (final p in profiles) p.toJson()],
            };
          case 'poll':
            return {};
          case 'resolve':
            resolved.add(args['profile']['id']);
            return 'demo-only';
          case 'save':
            fail('返回设置不应写入草稿');
        }
        return null;
      }),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextField), '站点1');
    await t.pumpAndSettle();
    expect(find.text('编辑'), findsNothing);
    expect(find.text('站点6'), findsNothing);
    await tap(find.byTooltip('设置'));
    await tap(find.text('编辑 API 配置'));
    expect(find.text('编辑'), findsNWidgets(profiles.length));
    expect(resolved, isEmpty);
    await tap(find.text('站点6'));
    expect(resolved, [profiles.last.id]);
    await t.enterText(find.byType(TextField).at(1), '未保存的站点');
    await tap(find.byTooltip('返回设置'));
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    expect(find.text('未保存的站点'), findsOneWidget);
    await tap(find.byTooltip('返回设置'));
    await tap(find.text('放弃修改'));
    expect(find.text('编辑 API 配置'), findsOneWidget);
    expect(find.text('未保存的站点'), findsNothing);
    expect(find.byTooltip('打开站点6'), findsNothing);
    expect(find.byTooltip('打开站点1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('窄窗首页隐藏快捷切换按钮，快捷键仍可打开、切换和取消', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(516, 452);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final profiles = [sample('甲'), sample('乙')];
    final launched = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {'profiles': profiles.map((p) => p.toJson()).toList()};
        }
        if (m == 'poll') {
          return {
            for (final p in profiles)
              p.id: {'pid': 12, 'active': p.id, 'last': p.url},
          };
        }
        if (m == 'launch') launched.add(a['id']);
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    expect(find.byTooltip('快捷切换'), findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
    Future<void> openSwitcher() async {
      final modifier = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await t.sendKeyDownEvent(modifier);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(modifier);
      await t.pumpAndSettle();
    }

    await openSwitcher();
    final search = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    expect(search, findsOneWidget);
    await t.enterText(search, 'missing');
    await t.pumpAndSettle();
    expect(find.text('没有匹配的配置'), findsOneWidget);
    await t.enterText(search, 'EXAMPLE');
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(launched, [profiles.last.id]);
    await openSwitcher();
    expect(search, findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(search, findsNothing);
    expect(launched, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('设置中心保留主题、修改登录项，快捷键冲突不覆盖旧值', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final root = tempRoot();
    DesktopStore(
      root,
    ).save(const DesktopSettings(autoCheck: false, shortcut: 'K'));
    final keys = <String>[];
    bool login = false;
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') return {'profiles': [], 'compressionRoot': root};
        if (m == 'poll') return {};
        if (m == 'hotkey') {
          keys.add(a['key']);
          if (a['key'] == 'J') throw PlatformException(code: 'conflict');
        }
        if (m == 'login') {
          login = a['enabled'] ?? login;
          return login ? 'on' : 'off';
        }
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    expect(keys, ['K']);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    await t.tap(find.text('深色'));
    await t.pumpAndSettle();
    expect(DesktopStore(root).load().theme, ThemeMode.dark);
    expect(Theme.of(t.element(find.text('深色'))).brightness, Brightness.dark);
    await t.tap(find.text('J'));
    await t.pumpAndSettle();
    expect(DesktopStore(root).load().shortcut, 'K');
    expect(find.textContaining('已被占用'), findsOneWidget);
    await t.tap(find.text('M'));
    await t.pumpAndSettle();
    expect(keys, ['K', 'J', 'M']);
    expect(DesktopStore(root).load().shortcut, 'M');
    final loginRow = find
        .ancestor(of: find.text('登录时启动'), matching: find.byType(Row))
        .first;
    await t.tap(
      find.descendant(of: loginRow, matching: find.byType(CupertinoSwitch)),
    );
    await t.pumpAndSettle();
    expect(login, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('启动只向 GitHub 查询版本，下载需点击并使用对应平台安装包', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final root = tempRoot();
    final previous = HttpOverrides.current;
    final server = FakeHttpServer();
    HttpOverrides.global = server;
    addTearDown(() => HttpOverrides.global = previous);
    final links = <String>[];
    final p = sample('私有配置');
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        if (m == 'login') return 'off';
        if (m == 'openRelease') links.add(a['url']);
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    expect(
      server.requests.single.toString(),
      'https://api.github.com/repos/mmddz886/MuxWing/releases/latest',
    );
    final file = Platform.isWindows
        ? 'MuxWing-Windows-x64-Setup.exe'
        : 'MuxWing-macOS.dmg';
    server.response.complete(
      FakeHttpResponse(
        200,
        '{"tag_name":"99.1.1","draft":false,"prerelease":false,"assets":[{"name":"$file","state":"uploaded"}]}',
      ),
    );
    await t.pumpAndSettle();
    expect(links, isEmpty);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    final download = find.text(Platform.isWindows ? '下载 EXE' : '下载 DMG');
    await t.ensureVisible(download);
    await t.pumpAndSettle();
    await t.tap(download);
    await t.pumpAndSettle();
    expect(links, [
      'https://github.com/mmddz886/MuxWing/releases/download/99.1.1/$file',
    ]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('监测先确认地址，只请求允许的站点，每五分钟复查，关闭后停止', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final root = tempRoot();
    DesktopStore(root).save(const DesktopSettings(autoCheck: false));
    final previous = HttpOverrides.current;
    final server = FakeHttpServer();
    HttpOverrides.global = server;
    addTearDown(() => HttpOverrides.global = previous);
    final p = sample('甲');
    final other = sample('乙', url: 'https://other.invalid/v1');
    final resolved = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'profiles': [p.toJson(), other.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'poll') return {};
        if (m == 'resolve') {
          resolved.add(a['profile']['id']);
          return 'demo-only';
        }
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    await openToolsMenu(t);
    await t.tap(find.text('API 健康监测'));
    await t.pumpAndSettle();
    final panel = find.byKey(const ValueKey(Panel.health));
    final toggle = find
        .descendant(of: panel, matching: find.byType(CupertinoSwitch))
        .first;
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.textContaining(p.url), findsOneWidget);
    expect(resolved, isEmpty);
    expect(server.requests, isEmpty);
    await t.tap(find.text('开启监测'));
    await t.pumpAndSettle();
    server.response.complete(FakeHttpResponse(200));
    await t.pumpAndSettle();
    expect(find.textContaining('可用 ·'), findsOneWidget);
    expect(DesktopStore(root).load().monitored, {monitorId(p)});
    server.response = Completer<HttpClientResponse>()
      ..complete(FakeHttpResponse(403));
    await t.pump(const Duration(minutes: 5));
    await t.pumpAndSettle();
    expect(find.textContaining('无访问权限'), findsOneWidget);
    await t.tap(toggle);
    await t.pumpAndSettle();
    await t.pump(const Duration(minutes: 5));
    await t.pumpAndSettle();
    expect(resolved, [p.id, p.id]);
    expect(server.requests, List.filled(2, Uri.parse('${p.url}/models')));
    expect(DesktopStore(root).load().monitored, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('隔离预览不请求更新、不读取密钥、不修改系统设置', (t) async {
    final root = tempRoot(), p = sample('演示');
    DesktopStore(
      root,
    ).save(DesktopSettings(shortcut: 'K', monitored: {monitorId(p)}));
    final previous = HttpOverrides.current;
    final server = FakeHttpServer();
    HttpOverrides.global = server;
    addTearDown(() => HttpOverrides.global = previous);
    final calls = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        calls.add(m);
        if (m == 'load') {
          return {
            'profiles': [p.toJson()],
            'compressionRoot': root,
            'preview': true,
          };
        }
        if (m == 'poll') return {};
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    await t.pump(const Duration(minutes: 6));
    await t.pumpAndSettle();
    expect(server.requests, isEmpty);
    expect(
      calls.toSet().intersection({'resolve', 'hotkey', 'login', 'appearance'}),
      isEmpty,
    );
    await t.pumpWidget(const SizedBox());
  });
}
