import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'package:muxwing/speed_test.dart';

import 'profile_settings.dart';

void main() {
  late Directory root;
  late List<Profile> profiles;
  late List<String> calls;

  setUp(() {
    root = Directory.systemTemp.createTempSync('muxwing-speed-ui-');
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
    bool seedModels = true,
    GlobalKey? capture,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 584);
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    if (seedModels) {
      for (final p in profiles) {
        ModelCache(root.path).save(
          p,
          'unused-test-key',
          ModelList(['model-a', 'model-b'], false, {'model-a', 'model-b'}),
        );
      }
    }
    if (capture != null &&
        Platform.isMacOS &&
        Platform.environment['MUXWING_SPEED_SCREENSHOT'] == 'true') {
      await tester.runAsync(() async {
        for (final family in ['.AppleSystemUIFont']) {
          final font = FontLoader(family);
          font.addFont(
            File(
              '/System/Library/Fonts/Hiragino Sans GB.ttc',
            ).readAsBytes().then((bytes) => ByteData.view(bytes.buffer)),
          );
          await font.load();
        }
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
              fail('浏览测速或取消确认不应读取密钥或保存配置');
            }
            return null;
          },
          fixedStage: true,
          nativeDesktop: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'speed');
  }

  Finder row(Profile p) => find.byKey(ValueKey('speed-row-${p.id}'));

  for (final brightness in Brightness.values) {
    testWidgets('四站默认紧凑展示且不读取密钥 $brightness', (tester) async {
      final capture = GlobalKey();
      await launch(tester, brightness: brightness, capture: capture);
      expect(find.text('全部测速（4）'), findsOneWidget);
      for (final p in profiles) {
        expect(row(p), findsOneWidget);
        expect(tester.getSize(row(p)).height, lessThanOrEqualTo(76));
        final rect = tester.getRect(row(p));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(584));
      }
      expect(calls, isNot(contains('resolve')));
      expect(calls, isNot(contains('save')));
      expect(tester.takeException(), isNull);
      if (Platform.environment['MUXWING_SPEED_SCREENSHOT'] == 'true') {
        // flutter_tester uses Ahem for styles without an explicit font family.
        // Match the app's system font only for the optional visual capture.
        InlineSpan fontSpan(InlineSpan span) {
          if (span is! TextSpan) return span;
          return TextSpan(
            text: span.text,
            style: span.style?.fontFamily == null
                ? (span.style ?? const TextStyle()).copyWith(
                    fontFamily: '.AppleSystemUIFont',
                  )
                : span.style,
            children: span.children?.map(fontSpan).toList(),
          );
        }

        for (final element in find.byType(RichText).evaluate()) {
          final render = element.renderObject;
          if (render is RenderParagraph) render.text = fontSpan(render.text);
        }
        await tester.pump();
        await tester.runAsync(() async {
          final boundary =
              capture.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('build/speed-panel-${brightness.name}.png');
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final width in [360.0, 516.0, 700.0, 913.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('长名称大字号适配宽度 $width $brightness', (tester) async {
        final p = profiles.first;
        profiles[0] = Profile.from({
          ...p.toJson(),
          'name': '这是一个用于验证生成测速布局的非常长的站点名称 Long API Provider',
          'url': 'https://this-is-a-very-long-api-endpoint.example.invalid/v1',
        });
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

  testWidgets('无密钥和未勾选模型展示原因且禁止测速', (tester) async {
    profiles = [
      Profile.from({...profiles[0].toJson(), 'keyID': null}),
      profiles[1],
    ];
    await launch(tester, seedModels: false);
    expect(find.text('需先填写密钥'), findsOneWidget);
    expect(find.text('请先勾选模型'), findsOneWidget);
    expect(find.text('全部测速（0）'), findsOneWidget);
    for (final p in profiles) {
      final actions = find.descendant(
        of: row(p),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      );
      for (final action in actions.evaluate()) {
        expect((action.widget as ButtonStyleButton).onPressed, isNull);
      }
    }
    expect(calls, isNot(contains('resolve')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('切换模型清除旧结果且取消测速确认不读取密钥', (tester) async {
    await launch(tester);
    final p = profiles.first;
    final dynamic state = tester.state(find.byType(Home));
    state.setState(() {
      (state.speedResults as Map<String, SpeedResult>)[p.id] = SpeedResult(
        'model-a',
        123,
        600,
        20,
        true,
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('123 ms'), findsOneWidget);
    final picker = find.descendant(
      of: row(p),
      matching: find.byType(DropdownButton<String>),
    );
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('model-b').last);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<String>>(picker).value, 'model-b');
    expect(find.text('123 ms'), findsNothing);
    final measure = find.descendant(of: row(p), matching: find.text('测速'));
    await tester.tap(measure);
    await tester.pumpAndSettle();
    expect(find.text('发送 1 次测速请求？'), findsOneWidget);
    expect(find.textContaining('model-b'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('发送 1 次测速请求？'), findsNothing);
    expect(calls, isNot(contains('resolve')));
    expect(calls, isNot(contains('save')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('测速中锁定模型与操作，停止后恢复并展示错误', (tester) async {
    await launch(tester);
    final dynamic state = tester.state(find.byType(Home));
    state.setState(() {
      state.measuring = profiles.first.id;
      (state.speedErrors as Map<String, String>)[profiles[1].id] = '额度不足 · 402';
    });
    await tester.pump();
    expect(find.text('测速中…'), findsOneWidget);
    expect(find.text('额度不足 · 402'), findsOneWidget);
    expect(find.text('测速失败'), findsOneWidget);
    for (final p in profiles) {
      final picker = find.byKey(ValueKey('speed-model-${p.id}'));
      expect(tester.widget<DropdownButton<String>>(picker).onChanged, isNull);
      final measure = find.byKey(ValueKey('speed-measure-${p.id}'));
      expect(tester.widget<FilledButton>(measure).onPressed, isNull);
    }
    await tester.tap(find.text('停止测速'));
    await tester.pumpAndSettle();
    expect(find.text('全部测速（4）'), findsOneWidget);
    expect(find.text('已停止后续请求。'), findsOneWidget);
    for (final p in profiles) {
      final picker = find.byKey(ValueKey('speed-model-${p.id}'));
      expect(
        tester.widget<DropdownButton<String>>(picker).onChanged,
        isNotNull,
      );
    }
    expect(calls, isNot(contains('resolve')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空配置提供添加入口且全部测速禁用', (tester) async {
    profiles = [];
    await launch(tester);
    expect(find.text('还没有可测速的站点'), findsOneWidget);
    expect(find.text('可测速 0 / 0'), findsOneWidget);
    final all = find.widgetWithText(TextButton, '全部测速（0）');
    expect(tester.widget<TextButton>(all).onPressed, isNull);
    await tester.tap(find.text('添加 API 配置'));
    await tester.pumpAndSettle();
    expect(find.text('新增配置'), findsOneWidget);
    expect(calls, isNot(contains('resolve')));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
