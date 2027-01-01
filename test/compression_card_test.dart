import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:muxwing/main.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'dart:ui' as ui;

import 'profile_settings.dart';

Future<void> showCompressionDetails(WidgetTester tester) async {
  if (find.byKey(const ValueKey('compression-mode')).evaluate().isNotEmpty) {
    return;
  }
  final details = find.byKey(const ValueKey('compression-details-toggle'));
  await revealSettings(tester, details);
  await tester.tap(details);
  await tester.pumpAndSettle();
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('窄窗口开启中途压缩会自动续跑且不提供单独开关 $brightness', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.textScaleFactorTestValue = 1.25;
      dispatcher.platformBrightnessTestValue = brightness;
      addTearDown(dispatcher.clearTextScaleFactorTestValue);
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      final dir = Directory.systemTemp.createTempSync('muxwing-settings-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      const CompressionPolicy(
        false,
        CompactOptions(overlay: true),
      ).save(dir.path);
      await tester.pumpWidget(
        MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': <Map<String, dynamic>>[],
              'compressionRoot': dir.path,
            };
          }
          if (method == 'poll') return <String, dynamic>{};
          return null;
        }),
      );
      await tester.pumpAndSettle();
      await openSettings(tester, page: 'compression');
      expect(find.textContaining('Codex 仍可能自行压缩'), findsOneWidget);
      expect(find.byTooltip('压缩设置'), findsNothing);
      expect(find.text('调整规则'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await showCompressionDetails(tester);
      Finder toggle(String title) => find.descendant(
        of: find
            .ancestor(of: find.text(title), matching: find.byType(Row))
            .first,
        matching: find.byType(CupertinoSwitch),
      );
      expect(find.text('压缩成功后自动续跑'), findsNothing);
      await revealSettings(tester, find.text('允许任务中途压缩'));
      expect(tester.widget<CupertinoSwitch>(toggle('允许任务中途压缩')).value, isFalse);
      await tester.tap(toggle('允许任务中途压缩'));
      await tester.pumpAndSettle();
      final saved = CompressionPolicy.load(dir.path)!;
      expect(saved.enabled, isFalse, reason: '调整子选项不能开启全局压缩');
      expect(saved.options.midTaskEnabled, isTrue);
      expect(saved.options.resume, isTrue, reason: '中途压缩成功后应自动继续，不等待用户手动继续');
      expect(
        jsonDecode(
          CompressionPolicy.file(dir.path).readAsStringSync(),
        )['resume'],
        isTrue,
        reason: '保存给运行组件的续跑参数必须开启',
      );
      expect(saved.options.overlay, isTrue);
      expect(find.text('压缩成功后自动续跑'), findsNothing);
      await revealSettings(tester, find.text('允许任务中途压缩'));
      await tester.tap(toggle('允许任务中途压缩'));
      await tester.pumpAndSettle();
      final disabled = CompressionPolicy.load(dir.path)!;
      expect(disabled.enabled, isFalse);
      expect(disabled.options.midTaskEnabled, isFalse);
      expect(disabled.options.resume, isFalse);
      expect(disabled.options.overlay, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('压缩规则在页面内保存模式和阈值，无效次数保留已保存设置', (tester) async {
    tester.view.physicalSize = const Size(913, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('muxwing-rules-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const CompressionPolicy(
      false,
      CompactOptions(threshold: 90, percent: 80, overlay: false),
    ).save(dir.path);
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': <Map<String, dynamic>>[],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return <String, dynamic>{};
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    await showCompressionDetails(tester);
    final mode = find.byKey(const ValueKey('compression-mode'));
    final threshold = find.byKey(const ValueKey('compression-threshold'));
    final percent = find.byKey(const ValueKey('compression-percent'));
    Future<void> selectMode(String title) async {
      await revealSettings(tester, mode);
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text(title).last);
      await tester.pumpAndSettle();
    }

    await selectMode('按成功生成次数');
    expect(CompressionPolicy.load(dir.path)!.options.mode, CompactMode.count);
    await revealSettings(tester, threshold);
    await tester.enterText(threshold, '1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.options.threshold, 90);
    expect(find.text('2–95 次'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: threshold, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      '1',
      reason: '状态轮询不能重置正在输入的次数',
    );
    await tester.enterText(threshold, '42');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)!.options.threshold, 42);

    await selectMode('按上下文占用');
    expect(CompressionPolicy.load(dir.path)!.options.mode, CompactMode.context);
    expect(threshold, findsNothing);
    await revealSettings(tester, percent);
    final slider = find.descendant(of: percent, matching: find.byType(Slider));
    await tester.drag(slider, const Offset(-100, 0));
    await tester.pumpAndSettle();
    final saved = CompressionPolicy.load(dir.path)!;
    expect(saved.enabled, isFalse);
    expect(saved.options.threshold, 42);
    expect(saved.options.percent, lessThan(80));
    expect(saved.options.overlay, isFalse);
    await selectMode('混合 · 任一阈值达到即触发');
    final hybrid = CompressionPolicy.load(dir.path)!;
    expect(hybrid.options.mode, CompactMode.hybrid);
    expect(hybrid.options.threshold, 42);
    expect(hybrid.options.percent, saved.options.percent);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('前一次压缩设置写入未完成时，后续修改保留最新的次数和模式', (tester) async {
    tester.view.physicalSize = const Size(913, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('muxwing-save-queue-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const CompressionPolicy(false).save(dir.path);
    final firstWrite = Completer<void>();
    var checks = 0;
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': <Map<String, dynamic>>[],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return <String, dynamic>{};
        if (method == 'checkWrite' && ++checks == 1) {
          await firstWrite.future;
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    await showCompressionDetails(tester);
    final threshold = find.byKey(const ValueKey('compression-threshold'));
    await revealSettings(tester, threshold);
    await tester.enterText(threshold, '42');
    await tester.pump();
    expect(checks, 1);
    expect(CompressionPolicy.load(dir.path)!.options.threshold, 90);

    final mode = find.byKey(const ValueKey('compression-mode'));
    await revealSettings(tester, mode);
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('按成功生成次数').last);
    await tester.pumpAndSettle();
    expect(checks, 1, reason: '后一项修改应等待前一次写入完成');
    firstWrite.complete();
    await tester.pumpAndSettle();
    final saved = CompressionPolicy.load(dir.path)!;
    expect(checks, 2);
    expect(saved.enabled, isFalse);
    expect(saved.options.threshold, 42);
    expect(saved.options.mode, CompactMode.count);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('预设写入等待期间编辑次数，完成后文件和输入框保留新值', (tester) async {
    tester.view.physicalSize = const Size(913, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync(
      'muxwing-preset-edit-race-',
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    const CompressionPolicy(
      false,
      CompactOptions(threshold: 42),
    ).save(dir.path);
    final firstWrite = Completer<void>();
    var checks = 0;
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': <Map<String, dynamic>>[],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return <String, dynamic>{};
        if (method == 'checkWrite' && ++checks == 1) {
          await firstWrite.future;
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    await showCompressionDetails(tester);
    final daily = find.byKey(const ValueKey('compression-preset-daily'));
    await revealSettings(tester, daily);
    await tester.tap(daily);
    await tester.pumpAndSettle();
    expect(checks, 1);
    final threshold = find.byKey(const ValueKey('compression-threshold'));
    await revealSettings(tester, threshold);
    await tester.enterText(threshold, '55');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(checks, 1, reason: '编辑须排在预设写入之后保存');
    firstWrite.complete();
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(CompressionPolicy.load(dir.path)!.options.threshold, 55);
    final input = tester.widget<EditableText>(
      find.descendant(of: threshold, matching: find.byType(EditableText)),
    );
    expect(input.controller.text, '55', reason: '较早的预设完成不能回滚后输入的次数');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('预设写入等待期间选择自定义，完成后保持自定义选中和详情展开', (tester) async {
    tester.view.physicalSize = const Size(913, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync(
      'muxwing-preset-custom-race-',
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    const CompressionPolicy(false).save(dir.path);
    final firstWrite = Completer<void>();
    var checks = 0;
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': <Map<String, dynamic>>[],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return <String, dynamic>{};
        if (method == 'checkWrite' && ++checks == 1) {
          await firstWrite.future;
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    final long = find.byKey(const ValueKey('compression-preset-long'));
    await revealSettings(tester, long);
    await tester.tap(long);
    await tester.pumpAndSettle();
    expect(checks, 1);
    final custom = find.byKey(const ValueKey('compression-preset-custom'));
    await revealSettings(tester, custom);
    await tester.tap(custom);
    await tester.pumpAndSettle();
    firstWrite.complete();
    await tester.pumpAndSettle();
    expect(checks, 1, reason: '自定义只展开规则，不排入新的写入');
    expect(CompressionPolicy.load(dir.path)!.options.midTaskEnabled, isTrue);
    expect(find.byKey(const ValueKey('compression-mode')), findsOneWidget);
    final selected = tester.widget<Semantics>(
      find.ancestor(of: custom, matching: find.byType(Semantics)).first,
    );
    expect(
      selected.properties.selected,
      isTrue,
      reason: '较早的预设完成不能覆盖用户之后选择的自定义',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final enabled in [false, true]) {
    testWidgets('场景预设保留启用状态和显示偏好，并同步已编辑的阈值 $enabled', (tester) async {
      tester.view.physicalSize = const Size(913, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('muxwing-presets-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      CompressionPolicy(
        enabled,
        CompactOptions(
          mode: CompactMode.hybrid,
          threshold: 42,
          percent: 65,
          midTask: true,
          resume: true,
          overlay: enabled,
        ),
      ).save(dir.path);
      await tester.pumpWidget(
        MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': <Map<String, dynamic>>[],
              'compressionRoot': dir.path,
            };
          }
          if (method == 'poll') return <String, dynamic>{};
          return null;
        }),
      );
      await tester.pumpAndSettle();
      await openSettings(tester, page: 'compression');
      await showCompressionDetails(tester);
      final threshold = find.byKey(const ValueKey('compression-threshold'));
      String displayedThreshold() => tester
          .widget<EditableText>(
            find.descendant(of: threshold, matching: find.byType(EditableText)),
          )
          .controller
          .text;
      expect(displayedThreshold(), '42');

      Future<void> selectPreset(String name) async {
        final preset = find.byKey(ValueKey('compression-preset-$name'));
        await revealSettings(tester, preset);
        await tester.tap(preset);
        await tester.pumpAndSettle();
      }

      await selectPreset('long');
      var saved = CompressionPolicy.load(dir.path)!;
      expect(saved.enabled, enabled);
      expect(saved.options.overlay, enabled);
      expect(saved.options.mode, CompactMode.adaptive);
      expect(saved.options.percent, 80);
      expect(saved.options.threshold, 90);
      expect(saved.options.midTaskEnabled, isTrue);
      expect(saved.options.resume, isTrue, reason: '长任务预设在压缩成功后自动继续');
      expect(
        jsonDecode(
          CompressionPolicy.file(dir.path).readAsStringSync(),
        )['resume'],
        isTrue,
        reason: '预设必须将自动续跑实际写入配置',
      );
      await showCompressionDetails(tester);
      expect(displayedThreshold(), '90', reason: '应用预设后输入框须同步新阈值');
      await revealSettings(tester, threshold);
      await tester.enterText(threshold, '55');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(CompressionPolicy.load(dir.path)!.options.threshold, 55);

      await selectPreset('daily');
      saved = CompressionPolicy.load(dir.path)!;
      expect(saved.enabled, enabled);
      expect(saved.options.overlay, enabled);
      expect(saved.options.mode, CompactMode.adaptive);
      expect(saved.options.percent, 80);
      expect(saved.options.threshold, 90);
      expect(saved.options.midTaskEnabled, isFalse);
      expect(saved.options.resume, isFalse);
      await showCompressionDetails(tester);
      expect(displayedThreshold(), '90');

      final before = CompressionPolicy.file(dir.path).readAsStringSync();
      await selectPreset('custom');
      expect(find.byKey(const ValueKey('compression-mode')), findsOneWidget);
      expect(
        CompressionPolicy.file(dir.path).readAsStringSync(),
        before,
        reason: '打开自定义只展开规则，不应修改已保存的设置',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('新设置使用日常默认且进入页面不会创建配置', (tester) async {
    tester.view.physicalSize = const Size(913, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('muxwing-defaults-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    var writes = 0;
    final capture = Platform.environment['MUXWING_COMPRESSION_PREVIEW'];
    final boundaryKey = GlobalKey();
    if (capture != null && Platform.isMacOS) {
      tester.binding.platformDispatcher.platformBrightnessTestValue =
          Brightness.light;
      addTearDown(
        tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
      );
      await tester.runAsync(() async {
        final font = FontLoader('.AppleSystemUIFont');
        font.addFont(
          File(
            '/System/Library/Fonts/Hiragino Sans GB.ttc',
          ).readAsBytes().then((bytes) => ByteData.view(bytes.buffer)),
        );
        await font.load();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': <Map<String, dynamic>>[],
              'compressionRoot': dir.path,
            };
          }
          if (method == 'poll') return <String, dynamic>{};
          if (method == 'checkWrite') writes++;
          return null;
        }),
      ),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    expect(
      find.byKey(const ValueKey('compression-preset-daily')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('compression-mode')),
      findsNothing,
      reason: '通用默认应先展示场景和摘要，详细参数按需展开',
    );
    expect(CompressionPolicy.file(dir.path).existsSync(), isFalse);
    expect(writes, 0);
    const defaults = CompactOptions();
    expect(defaults.mode, CompactMode.adaptive);
    expect(defaults.percent, 80);
    expect(defaults.threshold, 90);
    expect(defaults.midTaskEnabled, isFalse);
    expect(defaults.resume, isFalse);
    if (capture != null && Platform.isMacOS) {
      await tester.runAsync(() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = File(capture);
        output.parent.createSync(recursive: true);
        output.writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('旧配置进入预设页面或打开自定义时保持原规则', (tester) async {
    tester.view.physicalSize = const Size(913, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('muxwing-legacy-presets-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final profile = Profile(
      id: uuid(),
      revision: uuid(),
      name: '旧配置',
      url: 'https://example.com',
      compact: const CompactOptions(
        mode: CompactMode.hybrid,
        threshold: 37,
        percent: 70,
        resume: true,
      ),
    );
    var writes = 0;
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [profile.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return <String, dynamic>{};
        if (method == 'checkWrite') writes++;
        return null;
      }),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'compression');
    expect(
      find.text('上下文 80% · 缺少用量时 90 次保底'),
      findsNothing,
      reason: '沿用旧配置时不能将新默认显示为实际生效规则',
    );
    final custom = find.byKey(const ValueKey('compression-preset-custom'));
    await revealSettings(tester, custom);
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(writes, 0);
    expect(
      CompressionPolicy.file(dir.path).existsSync(),
      isFalse,
      reason: '查看旧配置不能隐式迁移为全局默认',
    );
    expect(profile.compact!.mode, CompactMode.hybrid);
    expect(profile.compact!.threshold, 37);
    expect(profile.compact!.percent, 70);
    expect(profile.compact!.resume, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('窄双栏放大字体时保留名称和运行状态，编辑入口在设置中', (tester) async {
    tester.view.physicalSize = const Size(795, 584);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(dispatcher.clearTextScaleFactorTestValue);
    final profile = Profile(
      name: '开发环境的长配置名称用于验证窄窗口布局',
      id: uuid(),
      revision: uuid(),
      url: 'https://example.com',
      keyID: uuid(),
    );
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [profile.toJson()],
          };
        }
        if (method == 'poll') {
          return {
            profile.id: {'pid': 100, 'bytes': 1073741824},
          };
        }
        return null;
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('1.00 GiB').hitTestable(), findsOneWidget);
    expect(find.text('运行中').hitTestable(), findsOneWidget);
    final name = find.text(profile.name).first;
    expect(name.hitTestable(), findsOneWidget);
    final count = tester.getRect(find.text('未读取'));
    expect(count.left, closeTo(tester.getTopRight(name).dx + 8, .5));
    expect(count.right, lessThan(tester.getTopLeft(find.text('运行中')).dx));
    expect(find.byTooltip('打开${profile.name}'), findsNothing);
    expect(find.byTooltip('切回${profile.name}').hitTestable(), findsOneWidget);
    expect(find.byTooltip('编辑${profile.name}'), findsNothing);
    await editProfile(tester, profile.name);
    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.text('1.00 GiB'), findsNothing);
    expect(
      find.byKey(const ValueKey('settings-navigation-pane')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首页保留六条 API 配置，压缩进度在设置中可切换会话', (tester) async {
    tester.view.physicalSize = const Size(516, 584);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory(
      Directory.systemTemp.createTempSync().resolveSymbolicLinksSync(),
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    const CompressionPolicy(true).save(dir.path);
    final profiles = [
      for (final name in ['日常', 'Demo API', '开发环境', '测试环境', '个人项目', '评审'])
        Profile(
          name: name,
          id: uuid(),
          revision: uuid(),
          url: 'https://example.com',
          keyID: uuid(),
        ),
    ];
    final cache = ModelCache(dir.path);
    const counts = [(1, 1), (2, 2), (2, 15), (0, 24), (12, 128)];
    for (final (index, (selected, total)) in counts.indexed) {
      final ids = List.generate(total, (i) => 'model-$i');
      cache.save(
        profiles[index],
        'demo-key',
        ModelList(ids, false, ids.take(selected).toSet()),
      );
    }
    final titleDatabase = sqlite3.open('${dir.path}/state_5.sqlite');
    titleDatabase.execute(
      'CREATE TABLE threads (id TEXT PRIMARY KEY, name TEXT)',
    );
    titleDatabase.execute('INSERT INTO threads VALUES (?, ?)', [
      'chat-123456',
      '优化页面 UI',
    ]);
    titleDatabase.execute('INSERT INTO threads VALUES (?, ?)', [
      'chat-652111',
      '评估默认配置的合理性',
    ]);
    titleDatabase.dispose();
    var showProgress = true;
    var phase = 'idle';
    final snapshot = File('${dir.path}/muxwing-compact/status.json')
      ..createSync(recursive: true);
    void writeProgress() => snapshot.writeAsStringSync(
      jsonEncode({
        'run': 'mock',
        'ready': true,
        'threshold': 90,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threads': {
          'chat-123456': {
            'count': 38,
            'updated': 2,
            'compactions': 1,
            'phase': phase,
          },
          'chat-652111': {
            'count': 11,
            'updated': 1,
            'compactions': 0,
            'phase': phase,
          },
        },
      }),
    );
    final listPreview = Platform.environment['MUXWING_LIST_PREVIEW'];
    final capture = listPreview ?? Platform.environment['MUXWING_CARD_PREVIEW'];
    if (capture != null && Platform.isMacOS) {
      await tester.runAsync(() async {
        final font = FontLoader('.AppleSystemUIFont');
        font.addFont(
          File(
            '/System/Library/Fonts/Hiragino Sans GB.ttc',
          ).readAsBytes().then((b) => ByteData.view(b.buffer)),
        );
        await font.load();
        final icons = FontLoader('MaterialIcons');
        icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
    }
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MuxWing((method, args) async {
          if (method == 'load') {
            return {
              'profiles': profiles.map((p) => p.toJson()).toList(),
              'compressionRoot': dir.path,
            };
          }
          if (method == 'resolve') fail('显示计数不应读取密钥');
          if (method == 'poll') {
            // Timestamp the mock status when polled, after fonts and startup.
            writeProgress();
            return {
              official: {'pid': 99, 'bytes': 2555505541},
              sharedWindow: {'pid': 101, 'bytes': 1610612736},
              profiles.first.id: {'pid': 102, 'bytes': 768 * 1024 * 1024},
              profiles[4].id: {'pid': 103, 'bytes': 12 * 1024 * 1024 * 1024},
              profiles.last.id: {
                'pid': 100,
                'bytes': 1342177280,
                'home': dir.path,
                'active': profiles.last.id,
                if (showProgress) 'compactRun': 'mock',
              },
            };
          }
          return null;
        }),
      ),
    );
    // Allow file I/O and the fake Flutter clock to take turns.
    for (var i = 0; i < 80 && find.text('1 / 1').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    for (final (index, (selected, total)) in counts.indexed) {
      final count = find.text('$selected / $total');
      expect(count, findsOneWidget);
      expect(
        tester.widget<Text>(count).style!.fontSize,
        lessThan(small.fontSize!),
      );
      final name = tester.getRect(find.text(profiles[index].name));
      expect(tester.getTopLeft(count).dx, closeTo(name.right + 8, .5));
      expect(tester.getCenter(count).dy, closeTo(name.center.dy, .5));
    }
    expect(find.text('未读取'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('未读取')).dx,
      closeTo(tester.getTopRight(find.text('评审')).dx + 8, .5),
    );
    // Counts with different digit lengths and missing data must not move
    // the runtime indicators or misalign the actions on a running row.
    final statuses = find.text('运行中');
    final statusLeft = tester.getTopLeft(statuses.at(2)).dx;
    final memoryRight = tester.getTopRight(find.text('768 MiB')).dx;
    for (final (index, name, usage, count) in [
      (2, '日常', '768 MiB', '1 / 1'),
      (3, '个人项目', '12.00 GiB', '12 / 128'),
      (4, '评审', '1.25 GiB', '未读取'),
    ]) {
      final y = tester.getCenter(find.text(name)).dy;
      expect(tester.getTopLeft(statuses.at(index)).dx, closeTo(statusLeft, .5));
      expect(tester.getTopRight(find.text(usage)).dx, closeTo(memoryRight, .5));
      for (final item in [
        statuses.at(index),
        find.text(usage),
        find.text(count),
        find.byTooltip('切回$name'),
      ]) {
        expect(tester.getCenter(item).dy, closeTo(y, .5));
      }
    }
    expect(find.text('搜索名称或端点'), findsOneWidget);
    expect(
      find.widgetWithText(TextButton, '打开').hitTestable(),
      findsNWidgets(3),
    );
    expect(find.text('编辑'), findsNothing);
    expect(find.text('未运行'), findsNothing);
    expect(find.text('—'), findsNothing);
    expect(find.text('订阅入口'), findsOneWidget);
    expect(find.text('1.25 GiB'), findsOneWidget);
    expect(find.text('单窗口'), findsNothing);
    final shared = find.text('聚合订阅');
    expect(shared.hitTestable(), findsOneWidget);
    final officialPosition = tester.getCenter(find.text('官方订阅'));
    expect(tester.getCenter(shared).dy - officialPosition.dy, 37);
    expect(
      tester.getCenter(find.text('1.50 GiB')).dy,
      tester.getCenter(shared).dy,
    );
    expect(find.textContaining('example.com'), findsNothing);
    final lastRow = tester.getRect(
      find.ancestor(of: find.text('评审'), matching: find.byType(Ink)).first,
    );
    final viewport = tester.getRect(find.byType(CustomScrollView).first);
    expect(lastRow.height, 36);
    expect(lastRow.bottom, lessThanOrEqualTo(viewport.bottom));
    expect(find.text('收起'), findsNothing);
    expect(find.text('展开'), findsNothing);
    expect(
      find.ancestor(of: find.text('API 配置'), matching: find.byType(TextButton)),
      findsNothing,
    );
    expect(find.text('自动压缩'), findsNothing);
    expect(find.text('导入聊天'), findsNothing);
    expect(find.text('批量删除'), findsNothing);
    await openSettings(tester, page: 'compression');
    await revealSettings(tester, find.text('会话进度'));
    for (var i = 0; i < 80 && find.text('38 / 90').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('38 / 90'), findsOneWidget);
    expect(find.text('优化页面 UI'), findsOneWidget);
    // The loaded policy wins over the newly saved adaptive default.
    expect(find.text('生成 90 次'), findsOneWidget);
    expect(find.text('已压缩 1 次'), findsOneWidget);
    final settingsViewport = tester.getRect(
      find.byKey(const PageStorageKey(Panel.settings)),
    );
    if (capture != null) {
      final rect = tester.getRect(
        find
            .ancestor(of: find.text('会话进度'), matching: find.byType(Material))
            .first,
      );
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await (boundary.debugLayer! as OffsetLayer).toImage(
          listPreview == null
              ? rect.inflate(7)
              : Rect.fromLTRB(
                  0,
                  settingsViewport.top,
                  516,
                  settingsViewport.bottom,
                ),
          pixelRatio: 2,
        );
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File(capture).writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
      });
    }
    Rect cardRect() => tester.getRect(
      find
          .ancestor(of: find.text('会话进度'), matching: find.byType(Material))
          .first,
    );
    final initialCard = cardRect();
    await tester.tap(find.byTooltip('选择查看的 API 会话'));
    await tester.pumpAndSettle();
    expect(find.text('优化页面 UI'), findsNWidgets(2));
    expect(find.text('评估默认配置的合理性'), findsOneWidget);
    expect(find.textContaining('评审'), findsWidgets);
    final menuCapture = Platform.environment['MUXWING_MENU_PREVIEW'];
    if (menuCapture != null) {
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File(menuCapture).writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.tap(find.text('评估默认配置的合理性'));
    await tester.pumpAndSettle();
    expect(find.text('11 / 90'), findsOneWidget);
    expect(find.text('评估默认配置的合理性'), findsOneWidget);
    expect(cardRect(), initialCard);
    Future<void> pollFor(String text) async {
      await tester.pump(const Duration(seconds: 4));
      for (var i = 0; i < 80 && find.text(text).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    final renamed = sqlite3.open('${dir.path}/state_5.sqlite');
    renamed.execute('UPDATE threads SET name = ? WHERE id = ?', [
      '重新评估默认配置',
      'chat-652111',
    ]);
    renamed.dispose();
    await pollFor('重新评估默认配置');
    expect(find.text('重新评估默认配置'), findsOneWidget);
    expect(find.text('评估默认配置的合理性'), findsNothing);
    expect(find.text('11 / 90'), findsOneWidget, reason: '改名只更新标题，不得切换会话或改变进度');

    phase = 'limit';
    await pollFor('轮数已达上限');
    expect(find.text('轮数已达上限'), findsOneWidget);
    expect(find.textContaining('原任务不会自动重发'), findsOneWidget);
    phase = 'paused';
    await pollFor('等待继续');
    expect(find.text('等待继续'), findsOneWidget);
    expect(find.textContaining('继续未完成任务'), findsOneWidget);
    phase = 'idle';
    showProgress = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('等待 API 会话'), findsOneWidget);
    expect(cardRect(), initialCard);
    await tester.scrollUntilVisible(
      find.text('启用自动压缩'),
      -200,
      scrollable: find
          .descendant(
            of: find.byKey(const PageStorageKey(Panel.settings)),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CupertinoSwitch).first);
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)?.enabled, isFalse);
    await revealSettings(tester, find.text('会话进度'));
    expect(cardRect().width, initialCard.width);
    expect(find.textContaining('运行中的 API 窗口重开后生效'), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const PageStorageKey(Panel.settings))),
      settingsViewport,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
