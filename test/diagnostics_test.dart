import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart' hide DiagnosticLevel;
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:muxwing/main.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:muxwing/diagnostics.dart';
import 'package:path/path.dart' as path;

import 'profile_settings.dart';

class DiagnosticPicker extends FileSelectorPlatform {
  String? target;
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => target == null ? null : FileSaveLocation(target!);
}

Directory temp() {
  final dir = Directory.systemTemp.createTempSync('muxwing-diagnostics-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

List<Map<String, dynamic>> readEvents(Directory root) =>
    Directory(path.join(root.path, 'diagnostics'))
        .listSync()
        .whereType<File>()
        .expand((file) => file.readAsLinesSync())
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();

class BrokenError {
  @override
  String toString() => throw StateError('toString failed');
}

void main() {
  testWidgets('诊断导出可取消、拒绝覆盖数据目录，并保存脱敏的 JSON', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(913, 584);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = temp();
    final outside = temp();
    final target = File(path.join(outside.path, 'diagnostics.json'));
    final sentinel = File(path.join(root.path, 'profiles.json'))
      ..writeAsStringSync('original configuration');
    final old = FileSelectorPlatform.instance;
    final picker = DiagnosticPicker();
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = old);
    await tester.runAsync(() async {
      final logs = DiagnosticsLog.shared;
      await logs.initialize(root.path, version: '2.2.0');
      logs.registerSecrets(['diagnostic-ui-secret']);
      logs.record('example.failure', error: 'diagnostic-ui-secret');
      await logs.flush();
    });
    await tester.pumpWidget(
      MuxWing((method, args) async {
        if (method == 'load') {
          return {'profiles': [], 'compressionRoot': root.path};
        }
        if (method == 'poll') return {};
        if (method == 'resolve' || method == 'save') {
          fail('诊断导出不应读取密钥或保存配置');
        }
        return null;
      }, fixedStage: true),
    );
    await tester.pumpAndSettle();
    await openSettings(tester, page: 'diagnostics');
    final export = find.widgetWithText(TextButton, '导出诊断信息');
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(export).onPressed, isNotNull);
    expect(target.existsSync(), isFalse);

    picker.target = sentinel.path;
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(find.text('请将诊断信息保存到应用数据目录之外。'), findsOneWidget);
    expect(sentinel.readAsStringSync(), 'original configuration');

    picker.target = target.path;
    await tester.runAsync(() async {
      await tester.tap(export);
      final wait = Stopwatch()..start();
      while (!target.existsSync() &&
          wait.elapsed < const Duration(seconds: 5)) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('已导出诊断信息，可随问题反馈一起发送。'), findsOneWidget);
    final text = target.readAsStringSync();
    final data = jsonDecode(text);
    expect(data['format'], 'muxwing-diagnostics');
    expect(data['privacy']['automaticUpload'], isFalse);
    expect(text, isNot(contains('diagnostic-ui-secret')));
    expect(text, isNot(contains('original configuration')));
    if (Platform.isMacOS) expect(target.statSync().mode & 0x3f, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(DiagnosticsLog.shared.flush);
  });

  test(
    'startup version is retained when platform storage is unavailable',
    () async {
      final log = DiagnosticsLog();
      log.setVersion('2.2.0');
      log.record('app.initializeDiagnostics', error: StateError('unavailable'));
      final bundle = jsonDecode(utf8.decode(await log.exportBundle()));
      expect(bundle['appVersion'], '2.2.0');
      expect(bundle['events'].single['appVersion'], '2.2.0');
      expect(bundle['storage']['persistent'], isFalse);
    },
  );

  test('credentials, URLs, payloads and local paths are redacted', () {
    final redact = DiagnosticRedactor(homeDirectory: '/private/custom-home');
    redact.registerSecrets(['actual-key-1234', 'key with spaces', 'a"b\\c']);
    final source = <String>[
      'Authorization: Bearer auth-value-123',
      'proxy-authorization=Basic dXNlcjpwYXNz',
      'Bearer standalone-token',
      'api_key=plain-key',
      'apiKey: camel-key',
      'x-api-key: header-key',
      'OPENAI_API_KEY=env-secret',
      'password="two words"',
      '{"access_token":"access-value", "refreshToken":"refresh-value"}',
      'Cookie: session=cookie-value; other=value',
      'Set-Cookie: session=another-cookie; HttpOnly',
      'https://username:passphrase@example.com/v1/models?api_key=query-secret&other=also-secret#private-fragment',
      'sk-proj-secret-key-1234',
      'eyJheader.eyJpayload.signature',
      '/Users/alice/Development/private project/failure.dart:13',
      '/home/bob/private-folder/failure.dart:14',
      r'C:\Users\carol\Private Project\failure.dart:15',
      '/private/custom-home/Private Project/failure.dart:16',
      'actual-key-1234 key%20with%20spaces a"b\\c',
    ];
    final result = source.map(redact.redact).join('\n');
    for (final sensitive in [
      'auth-value-123',
      'dXNlcjpwYXNz',
      'standalone-token',
      'plain-key',
      'camel-key',
      'header-key',
      'env-secret',
      'two words',
      'access-value',
      'refresh-value',
      'cookie-value',
      'another-cookie',
      'username',
      'passphrase',
      'query-secret',
      'also-secret',
      'private-fragment',
      'sk-proj-secret-key-1234',
      'eyJheader',
      'alice',
      'bob',
      'carol',
      'Private Project',
      'actual-key-1234',
      'key%20with%20spaces',
      'a"b\\c',
    ]) {
      expect(result, isNot(contains(sensitive)), reason: sensitive);
    }
    expect(result, contains('https://example.com/v1/models?redacted#redacted'));
    expect(
      redact.redact('failed: body={"messages":["private chat"]}'),
      isNot(contains('private chat')),
    );
    expect(
      redact.redact('FormatException\n{"something":"private chat"}'),
      isNot(contains('private chat')),
    );
    expect(redact.redact('regular error'), 'regular error');
  });

  test(
    'pre-init records are bounded and sanitized again before persistence',
    () async {
      final root = temp();
      final log = DiagnosticsLog(
        now: () => DateTime.parse('2027-01-01T12:34:56+08:00'),
        maxPendingEntries: 2,
      );
      log.record('discarded', error: 'first');
      log.record('startup.load', error: 'custom actual secret');
      log.record('startup.done', level: DiagnosticLevel.info);
      log.registerSecrets(['custom actual secret']);
      await log.initialize(root.path, version: '2.2.0');
      await log.flush();
      expect(log.available, isTrue);
      expect(log.droppedEntries, 1);
      final events = readEvents(root);
      expect(events, hasLength(2));
      expect(events.first['timestamp'], '2027-01-01T04:34:56.000Z');
      expect(events.first['appVersion'], '2.2.0');
      expect(events.first['operation'], 'startup.load');
      expect(events.first['error'], '[REDACTED]');
      expect(events.last['level'], 'info');
    },
  );

  test('context admits only small operational metadata', () async {
    final root = temp();
    final log = DiagnosticsLog();
    await log.initialize(root.path, version: '2.2.0');
    log.record(
      'backend.resolve',
      error: StateError('load failed'),
      context: {
        'method': 'resolve',
        'stage': 'startup',
        'statusCode': 503,
        'durationMs': 125,
        'profileCount': 4,
        'runningCount': 1,
        'compressionEnabled': true,
        'apiKey': 'do-not-include',
        'body': 'chat-content',
        'headers': {'Authorization': 'Bearer hidden'},
        'profileName': 'private-name',
        'methodBad': 'other',
        'panel': '/Users/alice/private-folder',
        'source': ['arbitrary', 'object'],
        'count': double.nan,
      },
    );
    await log.flush();
    final event = readEvents(root).single;
    expect(event['errorType'], 'StateError');
    expect(event['context'], {
      'method': 'resolve',
      'stage': 'startup',
      'statusCode': 503,
      'durationMs': 125,
      'profileCount': 4,
      'runningCount': 1,
      'compressionEnabled': true,
    });
    expect(jsonEncode(event), isNot(contains('private-name')));
    expect(jsonEncode(event), isNot(contains('chat-content')));
  });

  test(
    'rotation and UTF-8 truncation bound each line and total disk use',
    () async {
      final root = temp();
      final log = DiagnosticsLog(
        maxFiles: 2,
        maxFileBytes: 1024,
        maxEntryBytes: 512,
      );
      await log.initialize(root.path, version: '2.2.0');
      for (var i = 0; i < 16; i++) {
        log.record(
          'rotation.error',
          error: '错误$i ${'界' * 1000}',
          stackTrace: StackTrace.fromString('stack ${'多字节' * 500}'),
          context: {'method': 'resolve', 'count': i},
        );
        await log.flush();
      }
      final files = Directory(
        log.directoryPath!,
      ).listSync().whereType<File>().toList();
      expect(files, hasLength(2));
      var total = 0;
      for (final file in files) {
        expect(file.lengthSync(), lessThanOrEqualTo(1024));
        total += file.lengthSync();
        for (final line in file.readAsLinesSync()) {
          expect(utf8.encode('$line\n').length, lessThanOrEqualTo(512));
          expect(jsonDecode(line), isA<Map>());
        }
      }
      expect(total, lessThanOrEqualTo(2048));
      final events = readEvents(root);
      expect(events.length, lessThan(16));
      expect(events.any((event) => event['truncated'] == true), isTrue);
      expect(
        events.any((event) => event['error'].toString().contains('15')),
        isTrue,
      );
    },
  );

  test(
    'failed storage never throws and recent errors remain exportable',
    () async {
      final root = temp();
      File(path.join(root.path, 'diagnostics')).writeAsStringSync('occupied');
      final log = DiagnosticsLog();
      await expectLater(log.initialize(root.path, version: '2.2.0'), completes);
      expect(log.available, isFalse);
      expect(log.writeFailures, 1);
      expect(
        () => log.record('read.failed', error: StateError('failure')),
        returnsNormally,
      );
      expect(
        () => log.record('toString.failed', error: BrokenError()),
        returnsNormally,
      );
      await expectLater(log.flush(), completes);
      final bundle = jsonDecode(utf8.decode(await log.exportBundle()));
      expect(bundle['events'], hasLength(1));
      expect(bundle['storage']['persistent'], isFalse);
      expect(bundle['storage']['droppedEntries'], 1);
      expect(bundle['storage']['writeFailures'], 1);
    },
  );

  test(
    'a replaced log file disables writes without a recursive error loop',
    () async {
      final root = temp();
      final log = DiagnosticsLog();
      await log.initialize(root.path, version: '2.2.0');
      Directory(path.join(log.directoryPath!, 'events-0.jsonl')).createSync();
      log.record('file.replaced', error: StateError('test'));
      log.record('later.error', error: StateError('still available in memory'));
      await log.flush();
      expect(log.available, isFalse);
      expect(log.writeFailures, 1);
      final bundle = jsonDecode(utf8.decode(await log.exportBundle()));
      expect(bundle['events'], hasLength(2));
      expect(bundle['storage']['skippedLogLines'], 1);
    },
  );

  test('diagnostic storage never follows symlink directories', () async {
    if (Platform.isWindows) return;
    final root = temp();
    final outside = temp();
    File(path.join(outside.path, 'events-0.jsonl')).writeAsStringSync(
      jsonEncode({'eventId': 'outside', 'error': 'outside sentinel'}),
    );
    Link(path.join(root.path, 'diagnostics')).createSync(outside.path);
    final log = DiagnosticsLog();
    await log.initialize(root.path, version: '2.2.0');
    log.record('blocked.symlink', error: StateError('failure'));
    await log.flush();
    expect(log.available, isFalse);
    expect(outside.listSync(), hasLength(1));
    expect(
      utf8.decode(await log.exportBundle()),
      isNot(contains('outside sentinel')),
    );
  });

  test(
    'export preserves old errors but never reads configs or chats',
    () async {
      final root = temp();
      File(
        path.join(root.path, 'api-keys.json'),
      ).writeAsStringSync('config-sentinel');
      Directory(path.join(root.path, 'conversations')).createSync();
      File(
        path.join(root.path, 'conversations', 'chat.json'),
      ).writeAsStringSync('chat-sentinel');
      final first = DiagnosticsLog();
      first.registerSecrets(['private-credential']);
      await first.initialize(root.path, version: '2.1.0');
      first.record('previous.error', error: 'private-credential');
      await first.flush();
      File(
        path.join(first.directoryPath!, 'events-0.jsonl'),
      ).writeAsStringSync('not json\n', mode: FileMode.append);
      final log = DiagnosticsLog();
      await log.initialize(root.path, version: '2.2.0');
      log.record('current.error', error: 'new problem');
      final bytes = await log.exportBundle(
        context: {
          'profileCount': 4,
          'runningCount': 1,
          'apiKey': 'never-export',
        },
      );
      final text = utf8.decode(bytes);
      final bundle = jsonDecode(text);
      expect(bundle['format'], 'muxwing-diagnostics');
      expect(bundle['privacy']['automaticUpload'], isFalse);
      expect(bundle['environment']['platform'], Platform.operatingSystem);
      expect(bundle['environment']['dartVersion'], isNotEmpty);
      expect(bundle['environment']['osVersion'], isNotEmpty);
      expect(bundle['context'], {'profileCount': 4, 'runningCount': 1});
      expect(bundle['events'], hasLength(2));
      expect(bundle['events'][0]['appVersion'], '2.1.0');
      expect(bundle['events'][1]['appVersion'], '2.2.0');
      expect(bundle['storage']['skippedLogLines'], 1);
      for (final secret in [
        'private-credential',
        'config-sentinel',
        'chat-sentinel',
        'never-export',
      ]) {
        expect(text, isNot(contains(secret)));
      }
    },
  );

  test('one-file rotation and queue overflow remain bounded', () async {
    final root = temp();
    final log = DiagnosticsLog(
      maxFiles: 1,
      maxFileBytes: 1024,
      maxEntryBytes: 512,
      maxPendingEntries: 2,
    );
    await log.initialize(root.path, version: '2.2.0');
    for (var i = 0; i < 20; i++) {
      log.record('burst.failure', error: 'error $i');
    }
    await log.flush();
    expect(log.droppedEntries, 18);
    expect(readEvents(root), hasLength(2));
    final bundle = jsonDecode(utf8.decode(await log.exportBundle()));
    expect(bundle['events'], hasLength(4));
    for (var i = 0; i < 8; i++) {
      log.record('rotate.failure', error: 'next $i');
      await log.flush();
    }
    final files = Directory(
      log.directoryPath!,
    ).listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    expect(files.single.lengthSync(), lessThanOrEqualTo(1024));
  });

  test(
    'format sources and native exception details are never captured',
    () async {
      final root = temp();
      final log = DiagnosticsLog();
      await log.initialize(root.path, version: '2.2.0');
      log.record(
        'format.failed',
        error: const FormatException(
          'Invalid configuration',
          'private source not recognizable as a credential',
          5,
        ),
      );
      log.record(
        'native.failed',
        error: PlatformException(
          code: 'storage',
          message: 'Unable to write',
          details: {'unlabeled': 'private native payload'},
        ),
      );
      await log.flush();
      final text = utf8.decode(await log.exportBundle());
      expect(text, contains('Invalid configuration'));
      expect(text, contains('offset 5'));
      expect(text, contains('Unable to write'));
      expect(text, isNot(contains('private source')));
      expect(text, isNot(contains('private native payload')));
    },
  );

  test(
    'repeated polling errors are suppressed for a bounded interval',
    () async {
      final root = temp();
      var now = DateTime.utc(2027);
      final log = DiagnosticsLog(now: () => now);
      await log.initialize(root.path, version: '2.2.0');
      for (var i = 0; i < 7; i++) {
        log.record('poll.failed', error: StateError('cannot read'));
        now = now.add(const Duration(seconds: 4));
      }
      expect(log.suppressedEntries, 6);
      now = now.add(const Duration(seconds: 4));
      log.record('poll.failed', error: StateError('cannot read'));
      await log.flush();
      expect(readEvents(root), hasLength(2));
      final bundle = jsonDecode(utf8.decode(await log.exportBundle()));
      expect(bundle['storage']['suppressedEntries'], 6);
    },
  );

  test(
    'oversized files from an interrupted run do not exceed retention',
    () async {
      final root = temp();
      final directory = Directory(path.join(root.path, 'diagnostics'))
        ..createSync();
      for (var index = 0; index < 2; index++) {
        File(
          path.join(directory.path, 'events-$index.jsonl'),
        ).writeAsStringSync('x' * 4096);
      }
      final log = DiagnosticsLog(
        maxFiles: 2,
        maxFileBytes: 1024,
        maxEntryBytes: 512,
      );
      await log.initialize(root.path, version: '2.2.0');
      log.record('after.cleanup', error: 'retry');
      await log.flush();
      expect(log.available, isTrue);
      expect(
        directory.listSync().whereType<File>().fold<int>(
          0,
          (sum, file) => sum + file.lengthSync(),
        ),
        lessThanOrEqualTo(2048),
      );
      expect(readEvents(root), hasLength(1));
    },
  );
}
