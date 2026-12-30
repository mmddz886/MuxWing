import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';
import 'package:muxwing/windows.dart';
import 'package:path/path.dart' as path;

// The Flutter test runner has no native plugin registrar. On Windows, exercise
// current-user DPAPI with the same null entropy as the desktop runner.
Future<Uint8List> dpapi(String method, Json args) async {
  final operation = switch (method) {
    'encrypt' => 'Protect',
    'decrypt' => 'Unprotect',
    _ => throw StateError(method),
  };
  final process = await Process.start(
    path.join(
      Platform.environment['SystemRoot']!,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    ),
    [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'''
    $ErrorActionPreference = "Stop"
    Add-Type -AssemblyName System.Security
    $bytes = [Convert]::FromBase64String([Console]::ReadLine())
    $scope = [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    $result = [System.Security.Cryptography.ProtectedData]::OPERATION($bytes, $null, $scope)
    [Console]::WriteLine([Convert]::ToBase64String($result))
    '''
          .replaceFirst('OPERATION', operation),
    ],
    includeParentEnvironment: false,
    environment: WindowsHost.processEnvironment(Platform.environment),
  );
  final output = process.stdout.transform(utf8.decoder).join();
  final errors = process.stderr.drain<void>();
  process.stdin.writeln(base64Encode(args['data']));
  await process.stdin.close();
  final exit = await process.exitCode;
  await errors;
  if (exit != 0) throw StateError('DPAPI failed ($exit)');
  return base64Decode((await output).trim());
}

void main() {
  late String root;
  Profile profile(String name) => Profile(
    id: uuid(),
    revision: uuid(),
    name: name,
    url: 'https://example.invalid/v1',
  );
  setUp(() {
    final temp = Directory.systemTemp.createTempSync();
    root = path.join(temp.resolveSymbolicLinksSync(), '旧版 配置');
    addTearDown(() => temp.deleteSync(recursive: true));
  });
  test('Windows 加密期间分组文件被改写，回滚密钥和设置并保留外部修改', () async {
    final groups = File(path.join(root, 'profile-groups.json'));
    var race = false;
    final h = WindowsHost(
      [],
      directory: root,
      platform: (m, a) async {
        if (m == 'encrypt' && race) {
          groups.writeAsStringSync('{"other":{"paused":true}}');
        }
        return a['data'];
      },
    );
    await h.call('load', {});
    final old = profile('原配置');
    await h.save(old, old.id, 'test-original');
    final registry = h.registry.readAsBytesSync(),
        vault = h.keys.readAsBytesSync();
    const prior = CompressionPolicy(false, CompactOptions(threshold: 45));
    prior.save(root);
    final bytes = CompressionPolicy.file(root).readAsBytesSync();
    final org = Organizer()..load(root);
    race = true;
    await expectLater(
      commitRestore(
        root: root,
        organizer: org,
        rows: [
          BackupRow(profile('新配置'), const ProfileTag(paused: true), 'test-key'),
        ],
        backend: h.call,
      ),
      throwsA(contains('中止')),
    );
    expect(h.registry.readAsBytesSync(), registry);
    expect(h.keys.readAsBytesSync(), vault);
    expect(CompressionPolicy.file(root).readAsBytesSync(), bytes);
    expect(groups.readAsStringSync(), '{"other":{"paused":true}}');
    expect(org.available, isFalse);
    expect(await h.resolve(old, ''), 'test-original');
  });
  test('Windows DPAPI 原密钥和恢复的密钥重启后均可用，聊天保持原样', () async {
    Future<WindowsHost> open() async {
      final h = WindowsHost([], directory: root, platform: dpapi);
      await h.call('load', {});
      return h;
    }

    final h = await open();
    final old = profile('日常'), incoming = profile('恢复');
    await h.save(old, old.id, 'synthetic-old');
    final chat = File(path.join(h.home(old.id), 'history.jsonl'))
      ..createSync(recursive: true)
      ..writeAsStringSync('untouched');
    await commitRestore(
      root: root,
      organizer: Organizer()..load(root),
      rows: [
        BackupRow(
          incoming,
          const ProfileTag(paused: true, wanted: ['model']),
          'synthetic-new',
        ),
      ],
      backend: h.call,
    );
    final after = await open();
    expect(await after.resolve(old, ''), 'synthetic-old');
    expect(await after.resolve(incoming, ''), 'synthetic-new');
    expect(after.registry.readAsStringSync(), isNot(contains('synthetic')));
    expect((Organizer()..load(root))[incoming.id].paused, true);
    expect(chat.readAsStringSync(), 'untouched');
  }, skip: !Platform.isWindows);
}
