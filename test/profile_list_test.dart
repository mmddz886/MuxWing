import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'package:muxwing/model_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';

class _CatalogServer extends HttpOverrides {
  final requests = <Uri>[];
  var response = Completer<HttpClientResponse>();

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client extends Fake implements HttpClient {
  _Client(this.server);
  final _CatalogServer server;

  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    server.requests.add(url);
    return _Request(server.response.future);
  }

  @override
  void close({bool force = false}) {}
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final Future<HttpClientResponse> response;

  @override
  set followRedirects(bool value) {}
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() => response;
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends StreamView<List<int>> implements HttpClientResponse {
  _Response(this.statusCode)
    : super(Stream.value(utf8.encode('{"data":[{"id":"demo-chat"}]}')));
  @override
  final int statusCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('拖动 API 行保存顺序，筛选时仅重排匹配项，编辑草稿保持不变', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final profiles = [
      for (final name in ['开发甲', '生产甲', '开发乙', '生产乙', '开发丙'])
        Profile(
          id: uuid(),
          revision: uuid(),
          name: name,
          keyID: uuid(),
          url: 'https://example.com',
        ),
    ];
    final calls = <String>[];
    Future<dynamic> host(String method, Json args) async {
      calls.add(method);
      if (method == 'load') {
        return {
          'profiles': [for (final p in profiles) p.toJson()],
          'compressionRoot': dir.resolveSymbolicLinksSync(),
        };
      }
      if (method == 'poll') return {};
      if (method == 'resolve') return 'demo-key';
      return null;
    }

    Future<void> start() async {
      await tester.pumpWidget(MuxWing(host, fixedStage: true));
      await tester.pumpAndSettle();
    }

    List<String> order() {
      final names = [for (final p in profiles) p.name];
      double top(String name) => tester.getCenter(find.text(name).first).dy;
      return names..sort((a, b) => top(a).compareTo(top(b)));
    }

    Future<void> move(String name, double delta) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.text(name).first),
        kind: PointerDeviceKind.mouse,
      );
      for (var step = 0; step < 10; step++) {
        await gesture.moveBy(Offset(0, delta / 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await start();
    final official = tester.getCenter(find.text('官方订阅'));
    await move('开发甲', 76);
    expect(order(), ['生产甲', '开发乙', '开发甲', '生产乙', '开发丙']);
    expect(tester.getCenter(find.text('官方订阅')), official);
    expect(find.text('选择模型'), findsNothing);
    expect(calls, isNot(contains('resolve')));
    await tester.enterText(find.byType(TextField), '开发');
    await tester.pumpAndSettle();
    await move('开发丙', -76);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(order(), ['生产甲', '开发丙', '开发乙', '生产乙', '开发甲']);
    await tester.tap(find.byTooltip('编辑开发乙'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(1), '未保存的名称');
    await move('开发乙', -76);
    expect(find.text('未保存的名称'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(calls, isNot(contains('save')));
    expect(calls, isNot(contains('launch')));
    await tester.pumpWidget(const SizedBox());
    profiles.removeAt(1);
    profiles.add(
      Profile(
        id: uuid(),
        revision: uuid(),
        name: '新配置',
        url: 'https://example.com',
      ),
    );
    await start();
    expect(order(), ['开发乙', '开发丙', '生产乙', '开发甲', '新配置']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('长列表拖至底部自动滚动，松手后仍可点击同一配置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final profiles = [
      for (var i = 0; i < 24; i++)
        Profile(
          id: uuid(),
          revision: uuid(),
          name: '站点$i',
          keyID: uuid(),
          url: 'https://example.com',
        ).toJson(),
    ];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') return {'profiles': profiles, 'preview': true};
        if (method == 'poll') return {};
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    final item = find.text('站点0');
    final start = tester.getCenter(item);
    final bottom = tester.getBottomLeft(find.byType(CustomScrollView).first).dy;
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 1; i <= 24; i++) {
      await gesture.moveTo(
        Offset(start.dx, start.dy + (bottom - 2 - start.dy) * i / 24),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('站点23').hitTestable(), findsOneWidget);
    expect(
      tester.getCenter(item).dy,
      greaterThan(tester.getCenter(find.text('站点23')).dy),
    );
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.text('站点0'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  for (final code in [200, 401]) {
    testWidgets('新增配置保存后直接读取模型，默认不选，失败保留配置 HTTP $code', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(913, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      final previous = HttpOverrides.current;
      final server = _CatalogServer();
      HttpOverrides.global = server;
      addTearDown(() => HttpOverrides.global = previous);
      Json? saved;
      final resolved = <Json>[];
      final actions = <String>[];
      await tester.pumpWidget(
        MuxWing((method, args) async {
          actions.add(method);
          switch (method) {
            case 'load':
              return {
                'profiles': [?saved],
                'compressionRoot': dir.path,
              };
            case 'poll':
              return {};
            case 'save':
              saved = {
                ...args['profile'] as Json,
                'revision': uuid(),
                'keyID': uuid(),
              };
            case 'resolve':
              resolved.add(args['profile']);
              return 'demo-key';
            case 'panel':
              if (args['open'] == false) actions.add('closed');
          }
          return null;
        }, fixedStage: true),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('新增配置').first);
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, '新站点');
      await tester.enterText(fields.at(1), 'demo-key');
      await tester.enterText(fields.at(2), 'https://example.com/v1');
      await tester.pumpAndSettle();
      expect(server.requests, isEmpty);
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.pump();
      expect(find.text('选择模型'), findsOneWidget);
      expect(find.text('读取中…'), findsOneWidget);
      expect(find.text('未读取'), findsNothing);
      expect(find.text('正在保存…'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(resolved, [saved]);
      expect(server.requests, [Uri.parse('https://example.com/v1/models')]);
      server.response.complete(_Response(code));
      await tester.pumpAndSettle();
      expect(actions, isNot(contains('closed')));
      expect(actions, isNot(contains('launch')));
      expect(find.byTooltip('编辑新站点'), findsOneWidget);
      if (code == 200) {
        expect(find.text('0 / 1'), findsOneWidget);
        expect(find.text('已选 0 / 1'), findsOneWidget);
        expect(find.text('demo-chat'), findsOneWidget);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, false);
        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();
        expect(find.text('0 / 1'), findsOneWidget);
        await tester.tap(find.byTooltip('编辑新站点'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(find.text('选择模型'), findsNothing);
        expect(find.text('编辑配置'), findsNothing);
        expect(server.requests, hasLength(1));
      } else {
        expect(find.textContaining('HTTP 401'), findsOneWidget);
        expect(find.byTooltip('刷新模型列表'), findsOneWidget);
        expect(find.text('选择模型'), findsOneWidget);
        expect(find.text('读取失败'), findsOneWidget);
        server.response = Completer<HttpClientResponse>()
          ..complete(_Response(200));
        await tester.tap(find.text('重新读取'));
        await tester.pumpAndSettle();
        expect(find.text('0 / 1'), findsOneWidget);
        expect(find.textContaining('HTTP 401'), findsNothing);
        expect(server.requests, hasLength(2));
        expect(actions.where((action) => action == 'save'), hasLength(1));
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('首次打开已选模型的 API 只用保存的配置，保留右侧未保存的编辑', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final p = Profile(
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      name: '测试',
      url: 'https://example.com',
    );
    ModelCache(
      dir.path,
    ).save(p, 'demo-key', ModelList(['demo'], false, {'demo'}));
    final cli = File('${dir.path}/catalog');
    cli.writeAsStringSync('''#!/bin/sh
echo '{"models":[{"slug":"demo","visibility":"list"}]}'
''');
    expect(Process.runSync('chmod', ['u+x', cli.path]).exitCode, 0);
    Json? launch;
    final calls = <String>[];
    await tester.pumpWidget(
      MuxWing((method, args) async {
        calls.add(method);
        switch (method) {
          case 'load':
            return {
              'profiles': [p.toJson()],
              'compressionRoot': dir.path,
            };
          case 'poll':
            return {};
          case 'resolve':
            return 'demo-key';
          case 'catalogCli':
            return cli.path;
          case 'launch':
            launch = args;
        }
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑测试'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '草稿');
    await tester.tap(find.byTooltip('打开测试'));
    await tester.pumpAndSettle();
    expect(find.text('使用「测试」打开 Codex？'), findsOneWidget);
    await tester.tap(find.text('信任并打开'));
    for (var i = 0; i < 100 && launch == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(launch?['id'], p.id);
    expect(launch?['revision'], p.revision);
    expect(launch?['selectedModel'], 'demo');
    await tester.pumpAndSettle();
    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.text('草稿'), findsOneWidget);
    expect(calls, isNot(contains('save')));
    expect(calls, isNot(contains('hide')));
    await tester.pumpWidget(const SizedBox());
  }, skip: Platform.isWindows);

  for (final scale in [1.0, 1.25]) {
    testWidgets(
      '配置搜索与模型筛选的提示、输入及清除按钮始终居中 $scale',
      (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(1826, 1168);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final dispatcher = tester.binding.platformDispatcher;
        dispatcher.textScaleFactorTestValue = scale;
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        final dir = Directory.systemTemp.createTempSync();
        addTearDown(() => dir.deleteSync(recursive: true));
        final profiles = [
          for (final name in ['日常', '开发', '测试', '个人', '评审'])
            Profile(
              id: uuid(),
              revision: uuid(),
              name: name,
              url: 'https://example.com',
              keyID: uuid(),
            ),
        ];
        final cache = ModelCache(dir.path);
        cache.save(profiles.first, 'demo-key', ModelList(['solo'], false));
        cache.save(
          profiles.last,
          'demo-key',
          ModelList(['sol', 'astra'], false),
        );
        await tester.pumpWidget(
          MuxWing((method, args) async {
            if (method == 'load') {
              return {
                'profiles': profiles.map((p) => p.toJson()).toList(),
                'compressionRoot': dir.path,
              };
            }
            if (method == 'poll') return {};
            if (method == 'resolve') return 'demo-key';
            return null;
          }, fixedStage: true),
        );
        await tester.pumpAndSettle();
        expect(find.text('全部'), findsNothing);
        await tester.tap(find.text('评审'));
        await tester.pumpAndSettle();
        for (final (index, hint, query) in [
          (0, '搜索名称或端点', '日常'),
          (1, '筛选模型', 'ASTRA'),
        ]) {
          final search = find.byIcon(Icons.search).at(index);
          final field = find.byType(TextField).at(index);
          final y = tester.getCenter(search).dy;
          void centered(Finder part) =>
              expect(tester.getCenter(part).dy, closeTo(y, .5), reason: hint);
          centered(find.text(hint));
          await tester.tap(field);
          await tester.pumpAndSettle();
          centered(find.text(hint));
          await tester.enterText(field, query);
          await tester.pumpAndSettle();
          centered(
            find.descendant(of: field, matching: find.byType(EditableText)),
          );
          centered(find.byIcon(Icons.cancel));
          if (index == 1) {
            expect(find.text('astra'), findsOneWidget);
            expect(find.text('sol'), findsNothing);
          }
          await tester.tap(find.byIcon(Icons.cancel));
          await tester.pumpAndSettle();
          centered(find.text(hint));
          expect(find.byIcon(Icons.cancel), findsNothing);
        }
        expect(find.text('sol'), findsOneWidget);
        await tester.tap(find.text('日常'));
        await tester.pumpAndSettle();
        expect(find.text('筛选模型'), findsOneWidget);
        await tester.enterText(find.byType(TextField).last, 'astra');
        await tester.pumpAndSettle();
        expect(find.text('没有匹配的模型'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.cancel));
        await tester.pumpAndSettle();
        expect(find.text('solo'), findsOneWidget);
        expect(find.text('筛选模型'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }

  testWidgets('配置行选模型并自动保存，打开和编辑独立，按站点隔离选择', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final cache = ModelCache(dir.path);
    final profiles = [
      for (final name in ['日常', '开发'])
        Profile(
          name: name,
          id: uuid(),
          revision: uuid(),
          url: 'https://example.org',
          keyID: uuid(),
        ),
    ];
    for (final p in profiles) {
      cache.save(
        p,
        'demo-key',
        ModelList([for (var i = 0; i < 15; i++) 'test-model-$i'], false),
      );
    }
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [for (final p in profiles) p.toJson()],
            'compressionRoot': dir.path,
          };
        }
        if (method == 'poll') return {};
        if (method == 'resolve') return 'demo-key';
        if (method == 'launch' || method == 'catalogCli') fail('未选模型时不允许启动');
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    expect(find.text('0 / 15'), findsNWidgets(2));
    final open = find.byTooltip('打开日常');
    final edit = find.byTooltip('编辑日常');
    expect(tester.getCenter(open).dx, lessThan(tester.getCenter(edit).dx));
    Color? actionColor(Finder action) => tester
        .widget<TextButton>(
          find.descendant(of: action, matching: find.byType(TextButton)),
        )
        .style
        ?.foregroundColor
        ?.resolve({});
    expect(
      actionColor(open),
      Theme.of(tester.element(open)).colorScheme.primary,
    );
    expect(actionColor(edit), actionColor(open));
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    await tap(find.text('0 / 15').first);
    expect(find.text('已选 0 / 15'), findsOneWidget);
    await tap(find.text('test-model-2'));
    expect(find.text('1 / 15'), findsOneWidget);
    expect(cache.selection(profiles.first, 'demo-key')?.ids, ['test-model-2']);
    await tester.enterText(find.byType(TextField), 'model-14');
    await tester.pumpAndSettle();
    await tap(find.text('全选筛选结果'));
    expect(find.text('已选 2 / 15'), findsOneWidget);
    expect(cache.selection(profiles.first, 'demo-key')?.ids, [
      'test-model-2',
      'test-model-14',
    ]);
    await tap(find.text('开发'));
    expect(find.text('已选 0 / 15'), findsOneWidget);
    await tap(find.text('完成'));
    expect(find.text('2 / 15'), findsOneWidget);
    expect(find.text('0 / 15'), findsOneWidget);
    await tap(find.text('日常'));
    expect(find.text('已选 2 / 15'), findsOneWidget);
    await tap(edit);
    expect(find.text('编辑配置'), findsOneWidget);
    await tap(find.byTooltip('打开开发'));
    expect(find.text('编辑配置'), findsOneWidget);
    expect(find.byTooltip('删除配置「日常」'), findsOneWidget);
    expect(find.textContaining('勾选模型'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.byTooltip('打开开发'));
    expect(find.text('已选 0 / 15'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('配置行无刷新按钮，模型面板右上角刷新保留勾选', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = Profile(
      name: '预览',
      id: uuid(),
      revision: uuid(),
      keyID: uuid(),
      url: 'https://example.org',
    );
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {
            'profiles': [api.toJson()],
            'preview': true,
          };
        }
        if (method == 'poll') return {};
        if (method == 'launch' || method == 'resolve') fail('刷新不能启动或读取真实密钥');
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    expect(find.text('未读取'), findsOneWidget);
    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();
    final refresh = find.byTooltip('刷新模型列表');
    expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
    expect(
      tester.getCenter(refresh).dx,
      greaterThan(tester.getCenter(find.text('选择模型')).dx),
    );
    expect(find.text('已选 0 / 3'), findsOneWidget);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 / 3'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  for (final ratio in [1.0, 1.25]) {
    testWidgets('API 配置常显，点击标题保留列表、搜索和草稿，缩放 $ratio', (tester) async {
      tester.view.devicePixelRatio = ratio;
      tester.view.physicalSize = Size(
        (913 * ratio).roundToDouble(),
        584 * ratio,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final profiles = [
        for (var i = 0; i < 6; i++)
          Profile(
            id: uuid(),
            revision: uuid(),
            name: '站点$i',
            url: 'https://example.com',
            keyID: uuid(),
          ).toJson(),
      ];
      Future<dynamic> host(String method, Json args) async {
        switch (method) {
          case 'load':
            return {'profiles': profiles};
          case 'poll':
            return {};
          case 'resolve':
            return 'demo-1234-abcd';
          case 'launch':
          case 'save':
            fail('点击标题不能启动客户端或写入配置');
        }
        return null;
      }

      await tester.pumpWidget(MuxWing(host, fixedStage: true));
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      final header = find.text('API 配置');
      final top = tester.getTopLeft(header);
      final scaffold = find.byType(Scaffold);
      final apiButtons = find.widgetWithText(TextButton, '打开').hitTestable();
      expect(apiButtons, findsNWidgets(6));
      expect(find.text('打开').hitTestable(), findsNWidgets(8));
      expect(
        find.widgetWithText(TextButton, '编辑').hitTestable(),
        findsNWidgets(6),
      );
      expect(find.text('未运行'), findsNothing);
      expect(find.text('—'), findsNothing);
      await tap('API 配置');
      expect(tester.getSize(scaffold), const Size(516, 584));
      expect(apiButtons, findsNWidgets(6));
      await tester.enterText(find.byType(TextField), '站点2');
      await tester.pumpAndSettle();
      await tap('API 配置');
      expect(tester.getSize(scaffold), const Size(516, 584));
      expect(tester.getTopLeft(header), top);
      expect(apiButtons, findsOneWidget);
      expect(find.text('6'), findsOneWidget);
      for (final item in ['官方订阅', '聚合订阅', '自动压缩', '导入聊天']) {
        expect(find.text(item).hitTestable(), findsOneWidget);
      }
      await tester.tap(find.byTooltip('压缩设置'));
      await tester.pumpAndSettle();
      expect(find.text('保存').hitTestable(), findsOneWidget);
      await tap('取消');
      expect(find.text('站点2'), findsNWidgets(2));
      expect(find.text('站点3'), findsNothing);
      await tester.tap(find.byTooltip('编辑站点2'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(1), '尚未保存');
      await tap('API 配置');
      expect(apiButtons, findsOneWidget);
      expect(find.text('尚未保存'), findsOneWidget);
      expect(find.text('保存').hitTestable(), findsOneWidget);
      await tap('取消');
      await tap('放弃修改');
      expect(tester.getSize(scaffold), const Size(516, 584));
      await tap('新增配置');
      expect(find.text('API 端点'), findsOneWidget);
      await tap('取消');

      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(apiButtons, findsNWidgets(6));
      expect(tester.getTopLeft(header), top);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
