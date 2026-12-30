import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muxwing/compression.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/profile_backup.dart';
import 'package:muxwing/windows.dart';
import 'package:path/path.dart' as path;

// Flutter tests have no plugin registrar. Call the same current-user DPAPI
// functions as the Windows runner without launching a shell for each operation.
final class _Blob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> data;
}

typedef _CryptNative =
    Int32 Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Uint32,
      Pointer<_Blob>,
    );
typedef _CryptDart =
    int Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Void>,
      int,
      Pointer<_Blob>,
    );

Future<Uint8List> dpapi(String method, Json args) async {
  final operation = switch (method) {
    'encrypt' => 'CryptProtectData',
    'decrypt' => 'CryptUnprotectData',
    _ => throw StateError(method),
  };
  final crypt = DynamicLibrary.open(
    'crypt32.dll',
  ).lookupFunction<_CryptNative, _CryptDart>(operation);
  final localFree = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final bytes = args['data'] as Uint8List;
  return using((arena) {
    final input = arena<_Blob>();
    input.ref.length = bytes.length;
    input.ref.data = arena<Uint8>(bytes.length);
    input.ref.data.asTypedList(bytes.length).setAll(0, bytes);
    final output = arena<_Blob>();
    final description = method == 'encrypt'
        ? 'MuxWing'.toNativeUtf16(allocator: arena).cast<Void>()
        : nullptr;
    const uiForbidden = 1;
    if (crypt(
          input,
          description,
          nullptr,
          nullptr,
          nullptr,
          uiForbidden,
          output,
        ) ==
        0) {
      throw StateError('$operation failed');
    }
    try {
      return Uint8List.fromList(output.ref.data.asTypedList(output.ref.length));
    } finally {
      localFree(output.ref.data.cast<Void>());
    }
  });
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
