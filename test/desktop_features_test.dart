import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/desktop_features.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/windows.dart';

String tempRoot() {
  final dir = Directory.systemTemp.createTempSync();
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir.resolveSymbolicLinksSync();
}

Profile sample(String name, {String url = 'https://example.invalid/v1'}) =>
    Profile(id: uuid(), revision: uuid(), keyID: uuid(), name: name, url: url);

void main() {
  test('桌面设置独立保存，首次启动保留原文件，外部变更或损坏时不覆盖', () {
    final root = tempRoot();
    final old = File('$root/profiles.json')..writeAsStringSync('unchanged');
    final store = DesktopStore(root);
    final defaults = store.load();
    expect(defaults.background, isTrue);
    expect(defaults.autoCheck, isTrue);
    expect(defaults.monitored, isEmpty);
    expect(store.file.existsSync(), isFalse);
    final p = sample('个人');
    final id = monitorId(p);
    expect(
      monitorId(
        Profile.from({...p.toJson(), 'endpoint': 'https://other.invalid'}),
      ),
      isNot(id),
    );
    expect(
      monitorId(Profile.from({...p.toJson(), 'keyID': uuid()})),
      isNot(id),
    );
    store.save(defaults.copyWith(monitored: {id}, theme: ThemeMode.dark));
    expect(DesktopStore(root).load().monitored, {id});
    final raw = store.file.readAsStringSync();
    for (final secret in [p.id, p.url, p.keyID!, p.name]) {
      expect(raw, isNot(contains(secret)));
    }
    store.file.writeAsStringSync('{broken');
    expect(() => store.save(defaults), throwsA(anything));
    expect(DesktopStore(root).load, throwsFormatException);
    expect(store.file.readAsStringSync(), '{broken');
    expect(old.readAsStringSync(), 'unchanged');
  });

  test('旧版快捷键设置被忽略，其余桌面设置继续加载和保存', () {
    final store = DesktopStore(tempRoot());
    final id = monitorId(sample('旧配置'));
    store.file.writeAsStringSync(
      jsonEncode({
        'schema': 1,
        'theme': 'dark',
        'background': false,
        'autoCheck': false,
        'shortcut': 'K',
        'monitored': [id],
      }),
    );
    final settings = store.load();
    expect(settings.theme, ThemeMode.dark);
    expect(settings.background, isFalse);
    expect(settings.autoCheck, isFalse);
    expect(settings.monitored, {id});
    store.save(settings.copyWith(background: true));
    final saved = jsonDecode(store.file.readAsStringSync()) as Map;
    expect(saved.containsKey('shortcut'), isFalse);
    final reloaded = DesktopStore(store.file.parent.path).load();
    expect(reloaded.theme, ThemeMode.dark);
    expect(reloaded.background, isTrue);
    expect(reloaded.autoCheck, isFalse);
    expect(reloaded.monitored, {id});
  });

  test('更新仅接受数字正式版，按平台匹配安装包和压缩包，缺件时回到发布页', () {
    expect(
      File('pubspec.yaml').readAsLinesSync(),
      contains('version: $appVersion'),
    );
    ReleaseInfo release(String version, {bool prerelease = false}) =>
        ReleaseInfo.parse(
          jsonEncode({
            'tag_name': version,
            'draft': false,
            'prerelease': prerelease,
            'assets': [
              for (final name in [
                'MuxWing-Windows-x64-Setup.exe',
                'MuxWing-macOS.dmg',
                'MuxWing-macOS.zip',
              ])
                {
                  'name': name,
                  'state': 'uploaded',
                  'browser_download_url': 'https://example.invalid/other',
                },
            ],
          }),
        );
    for (final invalid in [
      'v1',
      '2.3.0-beta',
      '2.3.0/../',
      '2.3.0?x',
      '2.04.0',
    ]) {
      expect(() => release(invalid), throwsFormatException);
    }
    expect(() => release('2.3.0', prerelease: true), throwsFormatException);
    expect(release(appVersion).newerThan(appVersion), isFalse);
    expect(release('1.99.99').newerThan(appVersion), isFalse);
    final latest = release('2.10.0');
    expect(latest.newerThan('2.9.12'), isTrue);
    const root = 'https://github.com/mmddz886/MuxWing/releases';
    expect(
      latest.link(windows: true, zip: false),
      '$root/download/2.10.0/MuxWing-Windows-x64-Setup.exe',
    );
    expect(latest.link(windows: true, zip: true), '$root/tag/2.10.0');
    expect(
      latest.link(windows: false, zip: false),
      '$root/download/2.10.0/MuxWing-macOS.dmg',
    );
    expect(
      latest.link(windows: false, zip: true),
      '$root/download/2.10.0/MuxWing-macOS.zip',
    );
  });

  test('健康监测只读模型列表，失败后恢复仍显示上次异常', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    server.listen((request) async {
      requests.add(
        '${request.method} ${request.uri} ${request.headers.value('Authorization')}',
      );
      if (requests.length == 1) {
        request.response.statusCode = 429;
        request.response.write('sensitive text');
      } else {
        request.response.write('{"data":[{"id":"model"}]}');
      }
      await request.response.close();
    });
    final p = sample('本机', url: 'http://127.0.0.1:${server.port}/v1');
    final monitor = HealthMonitor();
    addTearDown(monitor.dispose);
    Future<void> probe() => monitor.run(
      [p, p],
      allowed: (_) => true,
      resolve: (_) async => 'test-only',
      changed: () {},
    );
    await probe();
    expect(monitor.results[monitorId(p)]!.lastError, '请求受限（429）');
    await probe();
    final result = monitor.results[monitorId(p)]!;
    expect(result.latency, isNotNull);
    expect(result.lastError, '请求受限（429）');
    expect(requests, List.filled(2, 'GET /v1/models Bearer test-only'));
    monitor.retain({});
    expect(monitor.results, isEmpty);
  });

  test('监测取消时清除排队任务和迟到的结果', () async {
    final monitor = HealthMonitor();
    final pending = Completer<String>();
    final p = sample('A');
    var reads = 0;
    Future<void> run() => monitor.run(
      [p, sample('B')],
      allowed: (_) => true,
      resolve: (_) {
        reads++;
        return pending.future;
      },
      changed: () {},
    );
    final running = run();
    await run();
    monitor.retain({});
    pending.completeError('sensitive text');
    await running;
    expect(reads, 1);
    expect(monitor.current, isNull);
    expect(monitor.results, isEmpty);
    expect(healthError('sensitive text'), '无法读取模型列表');
  });

  test('Windows 桌面设置调用转发给原生宿主', () async {
    final calls = <String>[];
    final host = WindowsHost(
      [],
      directory: tempRoot(),
      platform: (m, a) async {
        calls.add(m);
        return a;
      },
    );
    for (final m in ['login', 'openRelease']) {
      final args = {'enabled': true};
      expect(await host.call(m, args), args);
    }
    expect(calls, ['login', 'openRelease']);
  });
}
