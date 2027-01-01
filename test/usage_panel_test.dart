import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/usage.dart';

import 'profile_settings.dart';

void main() {
  late Directory root;
  late List<Profile> profiles;
  late List<String> calls;
  late UsageKey first, second;
  late UsageReport report;
  late Pricing pricing;
  late DateTime today;

  UsageTotal usage(int input, int cached, int output, int requests) =>
      UsageTotal()
        ..input = input
        ..cached = cached
        ..output = output
        ..requests = requests;

  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('muxwing-usage-ui-')
          .resolveSymbolicLinksSync(),
    );
    DesktopStore(root.path).save(const DesktopSettings(autoCheck: false));
    profiles = [
      for (final name in ['KEY RUO', '星驰'])
        Profile(
          id: uuid(),
          revision: uuid(),
          keyID: uuid(),
          name: name,
          url: 'https://api.example.invalid/v1',
        ),
    ];
    first = (window: profiles.first.id, model: 'gpt-6.1-sol');
    second = (window: profiles.last.id, model: 'gpt-6.1');
    final now = DateTime.now();
    today = DateTime(now.year, now.month, now.day);
    report = UsageReport();
    report.days[today] = {
      first: usage(1000000, 600000, 200000, 4),
      second: usage(500000, 250000, 50000, 2),
    };
    report.days[today.subtract(const Duration(days: 1))] = {
      first: usage(100000, 60000, 20000, 1),
    };
    pricing = Pricing()..rates[Pricing.id(first)] = const Rates(2, .2, 10);
    calls = [];
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Finder row(UsageKey key) =>
      find.byKey(ValueKey('usage-row-${Pricing.id(key)}'));

  Future<void> reveal(WidgetTester tester, Finder target) async {
    if (target.evaluate().isNotEmpty) {
      await tester.ensureVisible(target);
    } else {
      await tester.scrollUntilVisible(
        target,
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey(Panel.usage)),
          matching: find.byType(Scrollable),
        ),
      );
    }
    await tester.pumpAndSettle();
  }

  Future<void> launch(
    WidgetTester tester, {
    double width = 913,
    Brightness brightness = Brightness.light,
    double scale = 1,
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
    if (capture != null &&
        Platform.isMacOS &&
        Platform.environment['MUXWING_USAGE_SCREENSHOT'] == 'true') {
      await tester.runAsync(() async {
        for (final family in ['.AppleSystemUIFont', 'Ahem']) {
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
              fail('浏览用量不应读取密钥或保存 API 配置');
            }
            return null;
          },
          fixedStage: true,
          nativeDesktop: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openSettings(tester);
    final dynamic state = tester.state(find.byType(Home));
    // Layout fixtures supply a report directly; scanning is covered separately.
    state.setState(() {
      state.panel = Panel.usage;
      state.openedFromSettings = true;
      state.report = report;
      state.pricing = pricing;
    });
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    testWidgets('总量与费用并排，明细紧凑展示 $brightness', (tester) async {
      final capture = GlobalKey();
      await launch(tester, brightness: brightness, capture: capture);
      final total = find.byKey(const ValueKey('usage-total'));
      final cost = find.byKey(const ValueKey('usage-cost'));
      expect(find.text('总 Token'), findsOneWidget);
      expect(find.text('预估费用'), findsOneWidget);
      expect(find.text('用量明细'), findsOneWidget);
      expect(find.text('1,750,000'), findsOneWidget);
      expect(find.text('已定价 1 / 2 项'), findsOneWidget);
      expect(find.text('未设月预算'), findsOneWidget);
      expect(tester.getTopLeft(total).dy, tester.getTopLeft(cost).dy);
      expect(
        tester.getTopLeft(cost).dx,
        greaterThan(tester.getTopLeft(total).dx),
      );
      for (final key in [first, second]) {
        await reveal(tester, row(key));
        expect(row(key), findsOneWidget);
        expect(tester.getRect(row(key)).bottom, lessThanOrEqualTo(584));
      }
      expect(calls, isNot(contains('resolve')));
      expect(calls, isNot(contains('save')));
      expect(tester.takeException(), isNull);
      if (Platform.environment['MUXWING_USAGE_SCREENSHOT'] == 'true') {
        tester
            .state<ScrollableState>(
              find.descendant(
                of: find.byKey(const ValueKey(Panel.usage)),
                matching: find.byType(Scrollable),
              ),
            )
            .position
            .jumpTo(0);
        await tester.pumpAndSettle();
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
          final file = File('build/usage-panel-${brightness.name}.png');
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('切换时间范围更新总量且费用只统计已定价模型', (tester) async {
    await launch(tester);
    final cost = find.byKey(const ValueKey('usage-cost'));
    expect(
      find.descendant(of: cost, matching: find.text('¥2.92')),
      findsOneWidget,
    );
    expect(find.text('设置单价'), findsOneWidget);
    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();
    expect(find.text('1,870,000'), findsOneWidget);
    expect(
      find.descendant(of: cost, matching: find.text('¥3.21')),
      findsOneWidget,
    );
    await tester.tap(find.text('本月'));
    await tester.pumpAndSettle();
    expect(
      find.text(today.day == 1 ? '1,750,000' : '1,870,000'),
      findsOneWidget,
    );
    await tester.tap(find.text('今日'));
    await tester.pumpAndSettle();
    expect(find.text('1,750,000'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('本月达到预算给出提示且仍可设置预算', (tester) async {
    pricing.budget = 1;
    await launch(tester);
    expect(find.textContaining('已达到预算'), findsOneWidget);
    expect(find.text('设置预算'), findsOneWidget);
    await tester.tap(find.text('设置预算'));
    await tester.pumpAndSettle();
    expect(find.text('月预算提醒'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('零数据展示空状态且不产生无效占比', (tester) async {
    report = UsageReport();
    pricing = Pricing();
    await launch(tester);
    expect(find.text('0'), findsWidgets);
    expect(find.text('已定价 0 / 0 项'), findsOneWidget);
    expect(find.textContaining('没有可统计的用量'), findsOneWidget);
    expect(find.textContaining('NaN'), findsNothing);
    expect(find.textContaining('Infinity'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [360.0, 700.0, 913.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('长名称大字号适配宽度 $width $brightness', (tester) async {
        profiles[0] = Profile.from({
          ...profiles[0].toJson(),
          'name': '这是一个非常长的服务商名称 Long API Provider',
        });
        final previous = first;
        first = (
          window: previous.window,
          model: 'very-long-model-name-for-responsive-usage-panel-layout',
        );
        for (final day in report.days.values) {
          final value = day.remove(previous);
          if (value != null) day[first] = value;
        }
        pricing.rates[Pricing.id(first)] = pricing.rates.remove(
          Pricing.id(previous),
        )!;
        await launch(tester, width: width, brightness: brightness, scale: 1.5);
        final total = find.byKey(const ValueKey('usage-total'));
        final cost = find.byKey(const ValueKey('usage-cost'));
        expect(
          tester.getTopLeft(cost).dy,
          greaterThan(tester.getTopLeft(total).dy),
        );
        for (final key in [first, second]) {
          await reveal(tester, row(key));
          final rect = tester.getRect(row(key));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(width));
          expect(tester.takeException(), isNull);
        }
        expect(calls, isNot(contains('resolve')));
        expect(calls, isNot(contains('save')));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
