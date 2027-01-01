import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';

import 'profile_settings.dart';

void main() {
  late Directory root;
  late List<Profile> profiles;
  late List<String> calls;

  setUp(() {
    root = Directory.systemTemp.createTempSync('muxwing-health-ui-');
    DesktopStore(root.path).save(const DesktopSettings(autoCheck: false));
    profiles = [
      for (final name in ['星驰', 'KEY RUO', '熙数', '12ZX'])
        Profile(
          id: uuid(),
          revision: uuid(),
          keyID: uuid(),
          name: name,
          url: 'https://api.example.invalid/v1',
        ),
    ];
    calls = [];
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<void> launch(
    WidgetTester tester, {
    double width = 913,
    Brightness brightness = Brightness.light,
    double scale = 1,
    GlobalKey? capture,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 584);
    final dispatcher = tester.platformDispatcher;
    dispatcher.platformBrightnessTestValue = brightness;
    dispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    if (capture != null &&
        Platform.isMacOS &&
        Platform.environment['MUXWING_HEALTH_SCREENSHOT'] == 'true') {
      await tester.runAsync(() async {
        final font = FontLoader('.AppleSystemUIFont');
        font.addFont(
          File(
            '/System/Library/Fonts/Hiragino Sans GB.ttc',
          ).readAsBytes().then((bytes) => ByteData.view(bytes.buffer)),
        );
        await font.load();
        final fallback = FontLoader('Ahem');
        fallback.addFont(
          File(
            '/System/Library/Fonts/Hiragino Sans GB.ttc',
          ).readAsBytes().then((bytes) => ByteData.view(bytes.buffer)),
        );
        await fallback.load();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MuxWing(
          (method, args) async {
            calls.add(method);
            if (method == 'load') {
              return {
                'profiles': [for (final p in profiles) p.toJson()],
                'compressionRoot': root.path,
              };
            }
            if (method == 'poll') return {};
            if (method == 'resolve' || method == 'save') {
              fail('浏览连接检测不应读取密钥或保存配置');
            }
            return null;
          },
          fixedStage: true,
          nativeDesktop: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'health');
  }

  Finder row(Profile p) => find.byKey(ValueKey('health-row-${p.id}'));

  for (final brightness in Brightness.values) {
    testWidgets('四个未开启站点紧凑展示且立即检查禁用 $brightness', (tester) async {
      final capture = GlobalKey();
      await launch(tester, brightness: brightness, capture: capture);
      expect(find.text('已开启 0 / 4'), findsOneWidget);
      expect(find.text('未开启'), findsNWidgets(4));
      expect(find.byType(CupertinoSwitch), findsNWidgets(4));
      final check = find.widgetWithText(FilledButton, '立即检查');
      expect(tester.widget<FilledButton>(check).onPressed, isNull);
      expect(find.byTooltip('请先开启至少一个站点的自动检测'), findsOneWidget);
      for (final p in profiles) {
        expect(tester.getSize(row(p)).height, lessThanOrEqualTo(56));
        final rect = tester.getRect(row(p));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(584));
      }
      expect(calls, isNot(contains('resolve')));
      expect(calls, isNot(contains('save')));
      expect(tester.takeException(), isNull);

      if (Platform.environment['MUXWING_HEALTH_SCREENSHOT'] == 'true') {
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('build/health-panel-${brightness.name}.png');
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('连接检测沿用配置中的图片、内置图标、表情和默认首字', (tester) async {
    final png = File('assets/muxwing.png').readAsBytesSync();
    final icons = [pngPrefix + base64Encode(png), 'bolt.fill', '🦋', null];
    profiles = [
      for (var i = 0; i < profiles.length; i++)
        Profile.from({...profiles[i].toJson(), 'icon': icons[i]}),
    ];
    await launch(tester);

    final imageFinder = find.descendant(
      of: row(profiles[0]),
      matching: find.byWidgetPredicate(
        (widget) => widget is Image && widget.image is MemoryImage,
      ),
    );
    expect(imageFinder, findsOneWidget);
    final image = tester.widget<Image>(imageFinder);
    expect((image.image as MemoryImage).bytes, orderedEquals(png));
    await tester.runAsync(() async {
      await precacheImage(image.image, tester.element(imageFinder));
    });
    await tester.pump();
    final pixels = tester.widget<RawImage>(
      find.descendant(of: imageFinder, matching: find.byType(RawImage)),
    );
    expect(pixels.image, isNotNull);
    expect(
      find.descendant(of: row(profiles[1]), matching: find.byIcon(Icons.bolt)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row(profiles[2]), matching: find.text('🦋')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: row(profiles[3]), matching: find.text('1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [360.0, 516.0, 700.0, 913.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('长站点名称与大字号适配宽度 $width $brightness', (tester) async {
        final first = profiles.first;
        profiles = [
          Profile(
            id: first.id,
            revision: first.revision,
            keyID: first.keyID,
            name: '这是一个用于验证连接检测布局的非常长的站点名称 Long API Provider',
            url: 'https://this-is-a-very-long-api-endpoint.example.invalid/v1',
          ),
          ...profiles.skip(1),
        ];
        await launch(tester, width: width, brightness: brightness, scale: 1.5);
        for (final p in profiles) {
          await tester.ensureVisible(row(p));
          await tester.pumpAndSettle();
          final rect = tester.getRect(row(p));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(width));
          expect(rect.top, greaterThanOrEqualTo(0));
          expect(rect.bottom, lessThanOrEqualTo(584));
          expect(tester.takeException(), isNull);
        }
        expect(calls, isNot(contains('resolve')));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('连接状态展示结果、历史异常并优先显示检查中和暂停', (tester) async {
    await launch(tester);
    // Inject completed monitor data without sending requests or starting timers.
    final dynamic state = tester.state(find.byType(Home));
    final ids = profiles.map(monitorId).toList();
    final failure = HealthResult.failure('无访问权限（403）');
    state.setState(() {
      state.prefs = (state.prefs as DesktopSettings).copyWith(
        monitored: ids.toSet(),
      );
      final monitor = state.health as HealthMonitor;
      monitor.results[ids[0]] = HealthResult.success(128, null);
      monitor.results[ids[1]] = failure;
      monitor.results[ids[2]] = HealthResult.success(256, failure);
    });
    await tester.pumpAndSettle();
    expect(find.text('已开启 4 / 4'), findsOneWidget);
    expect(find.text('可用 · 128 ms'), findsOneWidget);
    expect(find.text('可用 · 256 ms'), findsOneWidget);
    expect(find.text('无访问权限（403）'), findsOneWidget);
    expect(find.textContaining('上次异常 ·'), findsOneWidget);
    expect(find.textContaining('最近检查'), findsNWidgets(3));
    expect(find.text('等待检查'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '立即检查'))
          .onPressed,
      isNotNull,
    );

    state.setState(() {
      (state.health as HealthMonitor).current = ids[2];
    });
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: row(profiles[2]), matching: find.text('检查中…')),
      findsOneWidget,
    );
    expect(find.textContaining('上次异常 ·'), findsNothing);
    expect(find.text('可用 · 256 ms'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '检查中…'))
          .onPressed,
      isNull,
    );

    state.setState(() {
      (state.organizer as Organizer).tags[profiles[2].id] = const ProfileTag(
        paused: true,
      );
    });
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: row(profiles[2]), matching: find.text('已暂停')),
      findsOneWidget,
    );
    expect(find.text('已开启 3 / 4'), findsOneWidget);

    state.setState(() {
      (state.health as HealthMonitor).current = null;
      state.settingsError = '测试设置不可用';
    });
    await tester.pumpAndSettle();
    expect(find.text('监测已暂停'), findsNWidgets(3));
    expect(find.text('可用 · 128 ms'), findsNothing);
    expect(find.textContaining('上次异常 ·'), findsNothing);
    expect(find.text('已开启 0 / 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(calls, isNot(contains('resolve')));
    await tester.pumpWidget(const SizedBox());
  });
}
