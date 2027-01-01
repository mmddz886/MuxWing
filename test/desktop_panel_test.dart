import 'dart:async';
import 'dart:convert';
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
  for (final width in [516.0, 913.0]) {
    testWidgets('聊天管理与自动压缩统一放在设置，取消返回设置，宽度 $width', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width, 584);
      t.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final profile = sample('测试配置');
      await t.pumpWidget(
        MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': [profile.toJson()],
            };
          }
          if (method == 'poll') return {};
          if ([
            'copy',
            'delete',
            'previewDelete',
            'checkWrite',
          ].contains(method)) {
            fail('浏览设置和取消不能修改聊天或配置');
          }
          return null;
        }, fixedStage: true),
      );
      await t.pumpAndSettle();
      for (final entry in ['自动压缩', '导入聊天', '批量删除']) {
        expect(find.text(entry), findsNothing);
      }
      final settings = find.byKey(const PageStorageKey(Panel.settings));
      await openSettings(t, page: 'compression');
      expect(find.text('自动压缩').hitTestable(), findsNWidgets(2));
      await openCompressionDetails(t);
      final mode = find.byKey(const ValueKey('compression-mode'));
      await revealSettings(t, mode);
      expect(mode.hitTestable(), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byTooltip('压缩设置'), findsNothing);
      expect(settings, findsOneWidget);
      await openSettingsTool(t, '导入聊天');
      expect(find.text('聊天来源'), findsOneWidget);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(settings, findsOneWidget);
      await openSettingsTool(t, '批量删除');
      expect(find.byType(Checkbox), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(settings, findsOneWidget);
      await returnToHome(t);
      expect(settings, findsNothing);
      for (final entry in ['自动压缩', '导入聊天', '批量删除']) {
        expect(find.text(entry), findsNothing);
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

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
      if (find
              .byKey(const PageStorageKey(Panel.settings))
              .evaluate()
              .isNotEmpty &&
          f.hitTestable().evaluate().isEmpty) {
        await revealSettings(t, f);
      }
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextField), '站点1');
    await t.pumpAndSettle();
    expect(find.text('编辑'), findsNothing);
    expect(find.text('站点6'), findsNothing);
    await openSettings(t, page: 'profiles');
    expect(find.text('编辑'), findsNWidgets(profiles.length));
    expect(resolved, isEmpty);
    await tap(find.text('站点6'));
    expect(resolved, [profiles.last.id]);
    await t.enterText(find.byType(TextField).first, '未保存的站点');
    await tap(find.byTooltip('返回设置'));
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    expect(find.text('未保存的站点'), findsOneWidget);
    await tap(find.byTooltip('返回设置'));
    await tap(find.text('放弃修改'));
    expect(find.byTooltip('编辑站点6'), findsOneWidget);
    expect(find.text('未保存的站点'), findsNothing);
    expect(find.byTooltip('打开站点6'), findsNothing);
    expect(find.byTooltip('打开站点1'), findsNothing);
    await tap(find.text('返回主页'));
    expect(find.byTooltip('打开站点1'), findsOneWidget);
    expect(find.byTooltip('打开站点6'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('配置编辑的返回、取消和 Esc 都返回设置，返回主页才收起侧栏', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final profiles = [for (var i = 1; i <= 6; i++) sample('站点$i')];
    final moves = <bool>[];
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
            return 'demo-only';
          case 'panel':
            moves.add(args['open'] as bool);
          case 'save':
            fail('取消编辑不应保存草稿');
        }
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      if (find
              .byKey(const PageStorageKey(Panel.settings))
              .evaluate()
              .isNotEmpty &&
          finder.hitTestable().evaluate().isEmpty) {
        await revealSettings(t, finder);
      }
      await t.tap(finder.hitTestable());
      await t.pumpAndSettle();
    }

    final back = find.byTooltip('返回设置');
    final name = find.byType(TextField).first;
    final settings = find.byKey(const PageStorageKey(Panel.settings));
    final last = find.byTooltip('编辑站点6');
    await editProfile(t, '站点6');
    expect(find.text('编辑配置'), findsOneWidget);
    await tap(back);
    expect(settings, findsOneWidget);
    expect(last.hitTestable(), findsOneWidget);
    await tap(last);
    await t.enterText(name, '未保存的修改');
    await tap(find.text('取消'));
    expect(find.text('放弃还没保存的修改？'), findsOneWidget);
    final dialog = find.byType(AlertDialog);
    await tap(find.descendant(of: dialog, matching: find.text('取消')));
    expect(find.text('未保存的修改'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await tap(find.text('放弃修改'));
    expect(settings, findsOneWidget);
    expect(last.hitTestable(), findsOneWidget);
    expect(find.text('未保存的修改'), findsNothing);
    expect(moves, isNot(contains(false)));
    await returnToHome(t);
    expect(settings, findsNothing);
    expect(moves.last, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('移除快捷切换入口和窗口内快捷键', (t) async {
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
    final modifier = Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await t.sendKeyDownEvent(modifier);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(modifier);
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(launched, isEmpty);
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    final dropdown = t.widget<DropdownButton<String>>(
      find.byKey(const ValueKey('settings-location')),
    );
    expect(
      dropdown.items!.map((item) => item.value),
      isNot(contains('shortcuts')),
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('旧快捷键不再注册，设置中心保留主题并可修改登录项', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(913, 584);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final root = tempRoot();
    File('$root/desktop-settings.json').writeAsStringSync(
      jsonEncode({
        ...const DesktopSettings(autoCheck: false).toJson(),
        'shortcut': 'K',
      }),
    );
    final calls = <String>[];
    bool login = false;
    await t.pumpWidget(
      MuxWing((m, a) async {
        calls.add(m);
        if (m == 'load') return {'profiles': [], 'compressionRoot': root};
        if (m == 'poll') return {};
        if (m == 'login') {
          login = a['enabled'] ?? login;
          return login ? 'on' : 'off';
        }
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('设置'));
    await t.pumpAndSettle();
    await revealSettings(t, find.text('深色'));
    await t.tap(find.text('深色'));
    await t.pumpAndSettle();
    expect(DesktopStore(root).load().theme, ThemeMode.dark);
    expect(Theme.of(t.element(find.text('深色'))).brightness, Brightness.dark);
    await t.ensureVisible(find.text('登录时启动'));
    await t.pumpAndSettle();
    final loginRow = find
        .ancestor(of: find.text('登录时启动'), matching: find.byType(Row))
        .first;
    await t.tap(
      find.descendant(of: loginRow, matching: find.byType(CupertinoSwitch)),
    );
    await t.pumpAndSettle();
    expect(login, isTrue);
    expect(calls, isNot(contains('hotkey')));
    expect(find.byKey(const ValueKey('settings-nav-shortcuts')), findsNothing);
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
    await openSettings(t, page: 'update');
    final download = find.text(Platform.isWindows ? '下载 EXE' : '下载 DMG');
    await t.scrollUntilVisible(
      download,
      160,
      scrollable: find.descendant(
        of: find.byKey(const PageStorageKey(Panel.settings)),
        matching: find.byType(Scrollable),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(download);
    await t.pumpAndSettle();
    expect(links, [
      'https://github.com/mmddz886/MuxWing/releases/download/99.1.1/$file',
    ]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('窄窗大字体下，官方入口独立于更新状态，浏览器失败给出提示', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(516, 584);
    t.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final root = tempRoot();
    DesktopStore(root).save(const DesktopSettings(autoCheck: false));
    final previous = HttpOverrides.current;
    final server = FakeHttpServer();
    HttpOverrides.global = server;
    addTearDown(() => HttpOverrides.global = previous);
    final links = <String>[];
    var browserFails = false;
    await t.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {'profiles': [], 'compressionRoot': root};
        }
        if (method == 'poll') return {};
        if (method == 'openRelease') {
          if (browserFails) throw StateError('no browser');
          links.add(args['url']);
        }
        return null;
      }, nativeDesktop: true),
    );
    await t.pumpAndSettle();
    await openSettings(t, page: 'update');
    expect(server.requests, isEmpty);
    expect(links, isEmpty);

    Future<void> visitProject() async {
      for (final text in ['访问 GitHub', '发布记录']) {
        final action = find.text(text);
        await revealSettings(t, action);
        await t.tap(action);
        await t.pumpAndSettle();
      }
      expect(links.sublist(links.length - 2), [
        'https://github.com/mmddz886/MuxWing',
        'https://github.com/mmddz886/MuxWing/releases',
      ]);
      expect(t.takeException(), isNull);
    }

    // 关闭自动检查，尚未获取版本时即可主动访问项目。
    await visitProject();
    expect(find.text('官方仓库'), findsOneWidget);
    expect(find.text('github.com/mmddz886/MuxWing'), findsOneWidget);
    expect(server.requests, isEmpty);

    await revealSettings(t, find.text('检查更新'));
    await t.tap(find.text('检查更新'));
    await t.pumpAndSettle();
    expect(server.requests, hasLength(1));
    await visitProject();
    server.response.complete(FakeHttpResponse(503));
    await t.pumpAndSettle();
    await revealSettings(t, find.text('检查失败，请稍后重试'));
    await visitProject();

    server.response = Completer<HttpClientResponse>();
    await revealSettings(t, find.text('检查更新'));
    await t.tap(find.text('检查更新'));
    await t.pumpAndSettle();
    server.response.complete(
      FakeHttpResponse(
        200,
        jsonEncode({
          'tag_name': appVersion,
          'draft': false,
          'prerelease': false,
          'assets': [],
        }),
      ),
    );
    await t.pumpAndSettle();
    await revealSettings(t, find.text('已是最新版本'));
    await visitProject();
    expect(server.requests, hasLength(2));

    browserFails = true;
    await revealSettings(t, find.text('访问 GitHub'));
    await t.tap(find.text('访问 GitHub'));
    await t.pumpAndSettle();
    expect(find.text('无法打开浏览器，请检查默认浏览器设置。'), findsOneWidget);
    expect(t.takeException(), isNull);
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
    await openSettingsTool(t, '连接检测');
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
    DesktopStore(root).save(DesktopSettings(monitored: {monitorId(p)}));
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
    await openSettings(t, page: 'update');
    for (final text in ['访问 GitHub', '发布记录']) {
      final action = find.text(text);
      await revealSettings(t, action);
      final button = t.widget<TextButton>(
        find.ancestor(of: action, matching: find.byType(TextButton)),
      );
      expect(button.onPressed, isNull);
      await t.tap(action);
      await t.pumpAndSettle();
    }
    await t.pump(const Duration(minutes: 6));
    await t.pumpAndSettle();
    expect(server.requests, isEmpty);
    expect(
      calls.toSet().intersection({
        'resolve',
        'hotkey',
        'login',
        'appearance',
        'openRelease',
      }),
      isEmpty,
    );
    await t.pumpWidget(const SizedBox());
  });
}
