import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'dart:ui' as ui;

import 'profile_settings.dart';

void main() {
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
    await editProfile(tester, profile.name);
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
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('搜索、六条 API 配置与压缩进度同屏，可切换会话', (tester) async {
    tester.view.physicalSize = const Size(516, 584);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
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
    var showProgress = true;
    final snapshot = File('${dir.path}/muxwing-compact/status.json')
      ..createSync(recursive: true);
    void writeProgress() => snapshot.writeAsStringSync(
      jsonEncode({
        'run': 'mock',
        'ready': true,
        'threshold': 90,
        'updated': DateTime.now().millisecondsSinceEpoch,
        'threads': {
          'chat-123456': {'count': 38, 'updated': 2, 'compactions': 1},
          'chat-652111': {'count': 11, 'updated': 1, 'compactions': 0},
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
    for (var i = 0; i < 80 && find.text('38 / 90').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.text('38 / 90'), findsOneWidget);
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
    expect(find.text('已压缩 1 次'), findsOneWidget);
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
    if (capture != null) {
      final rect = tester.getRect(
        find
            .ancestor(of: find.text('自动压缩'), matching: find.byType(Material))
            .first,
      );
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await (boundary.debugLayer! as OffsetLayer).toImage(
          listPreview == null
              ? rect.inflate(7)
              : Rect.fromLTRB(0, viewport.top, 516, rect.bottom + 8),
          pixelRatio: 2,
        );
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File(capture).writeAsBytesSync(data!.buffer.asUint8List());
        image.dispose();
      });
    }
    Rect cardRect() => tester.getRect(
      find
          .ancestor(of: find.text('自动压缩'), matching: find.byType(Material))
          .first,
    );
    final initialCard = cardRect();
    await tester.tap(find.byTooltip('选择查看的 API 会话'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('11/90'));
    await tester.pumpAndSettle();
    expect(find.text('11 / 90'), findsOneWidget);
    expect(cardRect(), initialCard);
    showProgress = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('等待 API 会话'), findsOneWidget);
    expect(cardRect(), initialCard);
    await tester.tap(find.byType(CupertinoSwitch));
    await tester.pumpAndSettle();
    expect(CompressionPolicy.load(dir.path)?.enabled, isFalse);
    expect(cardRect(), initialCard);
    expect(tester.getRect(find.byType(CustomScrollView).first), viewport);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
