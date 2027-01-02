import 'dart:io';
import 'dart:convert';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:muxwing/main.dart';
import 'package:muxwing/model.dart';
import 'package:muxwing/model_cache.dart';
import 'package:muxwing/profile_backup.dart';
import 'package:muxwing/windows.dart';
import 'package:muxwing/compression.dart';
import 'profile_settings.dart';

class Pick extends FileSelectorPlatform {
  final String f;
  int saves = 0;
  Pick(this.f);
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    return FileSaveLocation(f);
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(f);
}

String tempRoot() {
  final root = Directory.systemTemp.createTempSync().resolveSymbolicLinksSync();
  addTearDown(() => Directory(root).deleteSync(recursive: true));
  return root;
}

Profile sample(String name) => Profile(
  id: uuid(),
  name: name,
  revision: uuid(),
  url: 'https://example.invalid/v1',
);
void setup(WidgetTester t) {
  t.view.physicalSize = const Size(913, 612);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('关闭包含密钥后直接导出，备份不读取也不保存 API Key', (t) async {
    setup(t);
    final root = tempRoot();
    final target = File('${tempRoot()}/without-keys.muxwing');
    final picker = Pick(target.path);
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = old);
    const key = 'must-not-be-read';
    var resolves = 0;
    final profile = {...sample('安全配置').toJson(), 'keyID': uuid()};
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'compressionRoot': root,
            'profiles': [profile],
          };
        }
        if (m == 'poll') return {};
        if (m == 'desktopAvailable') return true;
        if (m == 'resolve') {
          resolves++;
          return key;
        }
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '备份与恢复');
    await t.tap(find.byType(CupertinoSwitch));
    await t.pumpAndSettle();
    expect(find.textContaining('恢复后需要重新填写'), findsOneWidget);
    await t.tap(find.text('导出所选配置'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('不加密导出'), findsOneWidget);
    await t.runAsync(() async {
      await t.tap(find.text('不加密导出'));
      final timer = Stopwatch()..start();
      while (!target.existsSync() &&
          timer.elapsed < const Duration(seconds: 30)) {
        await t.pump();
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(picker.saves, 1);
      expect(resolves, 0);
      final text = utf8.decode(target.readAsBytesSync());
      expect(text, isNot(contains(key)));
      final backup = await ProfileBackup.decode(
        ProfileBackup.envelope(utf8.encode(text)),
      );
      expect(backup.rows.single.key, isNull);
      expect(backup.rows.single.profile.name, '安全配置');
    });
    await t.pumpAndSettle();
    expect(find.textContaining('不含 API Key'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('填写密码后必须通过校验，只加密备份选中配置已有的密钥', (t) async {
    setup(t);
    final root = tempRoot();
    final target = File('${tempRoot()}/export.muxwing');
    final picker = Pick(target.path);
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = old);
    const key = 'demo-export-secret';
    const password = 'test-backup-password';
    final resolved = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'compressionRoot': root,
            'profiles': [
              {...sample('已有密钥').toJson(), 'keyID': uuid()},
              sample('没有密钥').toJson(),
              {...sample('未选配置').toJson(), 'keyID': uuid()},
            ],
          };
        }
        if (m == 'poll') return {};
        if (m == 'desktopAvailable') return true;
        if (m == 'resolve') {
          resolved.add(a['profile']['name']);
          return key;
        }
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '备份与恢复');
    expect(find.text('加密并包含 API Key'), findsNothing);
    await t.tap(find.byType(Checkbox).last);
    await t.pumpAndSettle();
    await t.tap(find.text('导出所选配置'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('设置备份密码'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(picker.saves, 0);
    expect(resolved, isEmpty);
    expect(target.existsSync(), isFalse);

    await t.tap(find.text('导出所选配置'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    final submit = find.widgetWithText(TextButton, '加密导出');
    await t.enterText(fields.last, password);
    await t.pump();
    expect(find.text('不加密导出'), findsNothing);
    expect(t.widget<TextButton>(submit).onPressed, isNull);
    for (final field in [fields.first, fields.last]) {
      await t.enterText(field, '123456789');
    }
    await t.pump();
    expect(t.widget<TextButton>(submit).onPressed, isNull);
    await t.enterText(fields.first, password);
    await t.pump();
    expect(t.widget<TextButton>(submit).onPressed, isNull);
    await t.enterText(fields.last, password);
    await t.pump();
    await t.runAsync(() async {
      await t.tap(submit);
      final timer = Stopwatch()..start();
      while (!target.existsSync() &&
          timer.elapsed < const Duration(seconds: 30)) {
        await t.pump();
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(picker.saves, 1);
      expect(resolved, ['已有密钥']);
      final bytes = target.readAsBytesSync();
      expect(utf8.decode(bytes), isNot(contains(key)));
      final data = ProfileBackup.envelope(bytes);
      expect(data['format'], '${ProfileBackup.format}.encrypted');
      final restored = await ProfileBackup.decode(data, password: password);
      expect(restored.rows.map((r) => r.profile.name), ['已有密钥', '没有密钥']);
      expect(restored.rows.map((r) => r.key), [key, null]);
    });
    await t.pumpAndSettle();
    expect(find.textContaining('包含 1 个 API Key'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('免密导出前明确确认，取消不取密钥，确认后可直接预览恢复', (t) async {
    setup(t);
    final root = tempRoot();
    final target = File('${tempRoot()}/plaintext.muxwing');
    final picker = Pick(target.path);
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = old);
    const key = 'example-export-key';
    var reads = 0;
    final profile = {...sample('测试').toJson(), 'keyID': uuid()};
    await t.pumpWidget(
      MuxWing((m, a) async {
        if (m == 'load') {
          return {
            'compressionRoot': root,
            'profiles': [profile],
          };
        }
        if (m == 'poll') return {};
        if (m == 'desktopAvailable') return true;
        if (m == 'resolve') {
          reads++;
          return key;
        }
        return null;
      }, fixedStage: true),
    );
    await t.pumpAndSettle();
    await openSettingsTool(t, '备份与恢复');
    Future<void> openWarning() async {
      for (final name in ['导出所选配置', '不加密导出']) {
        await t.tap(find.text(name));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      }
      expect(find.textContaining('1 个明文 API Key'), findsOneWidget);
      expect(picker.saves, 0);
      expect(reads, 0);
    }

    await openWarning();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(target.existsSync(), isFalse);
    await openWarning();
    await t.tap(find.text('仍然导出'));
    await t.pumpAndSettle();
    expect(reads, 1);
    expect(picker.saves, 1);
    expect(find.textContaining('包含 1 个 API Key（未加密）'), findsOneWidget);
    if (Platform.isMacOS) expect(target.statSync().mode & 0x3f, 0);
    final envelope = ProfileBackup.envelope(target.readAsBytesSync());
    final decoded = await ProfileBackup.decode(envelope);
    expect(decoded.rows.single.key, key);
    await t.runAsync(() async {
      await t.tap(find.text('选择文件'));
      for (var i = 0; i < 100 && find.text('恢复预览').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await t.pump();
      }
    });
    expect(find.text('恢复预览'), findsOneWidget);
    expect(find.text('解锁备份'), findsNothing);
    expect(find.textContaining(key), findsNothing);
    expect(find.textContaining('因重名无法勾选'), findsOneWidget);
    expect(find.textContaining('不会被覆盖'), findsOneWidget);
    expect(find.text('同名 · 已跳过'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('全选'), findsNothing);
    expect(find.text('已选 0 / 0'), findsNothing);
    expect(find.text('导入所选配置'), findsNothing);
    await t.tap(find.text('返回'));
    await t.pumpAndSettle();
    expect(find.text('已选 1 / 1'), findsOneWidget);
    expect(reads, 1);
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final scenario in [
    'failed',
    'partial',
    'policy',
    'large',
    'legacy',
    'firstImport',
  ]) {
    testWidgets(
      const {
        'failed': 'Windows 恢复失败保留旧恢复点和原始文件',
        'partial': '分组并发修改时取消导入，保留外部文件',
        'policy': '导入旧备份不修改全局压缩设置，重名时仅提供返回',
        'large': '已有 501 个配置仍能导入，恢复点保留完整清单',
        'legacy': '默认导入不启用旧配置的自动续跑',
        'firstImport': '仅有全局设置时首次导入不会生成空恢复点或覆盖旧恢复点',
      }[scenario]!,
      (t) async {
        setup(t);
        final root = tempRoot();
        final orig = Profile.from({
          ...sample('当前配置').toJson(),
          if (scenario == 'legacy') 'keyID': uuid(),
        });
        final a = File('$root/profiles.json')
          ..writeAsStringSync(
            jsonEncode([
              if (scenario != 'firstImport') orig,
              if (scenario == 'large')
                for (int i = 0; i < 500; i++) sample('原本$i'),
            ]),
          );
        final before = a.readAsStringSync();
        final h = WindowsHost(
          [],
          directory: root,
          platform: (m, a) async => m == 'inspect' ? {} : a['data'],
        );
        final point = File('$root/before-import.muxwing')
          ..writeAsBytesSync(
            await ProfileBackup([
              BackupRow(sample('先前删除'), const ProfileTag()),
            ]).encode(),
          );
        final prev = point.readAsStringSync();
        // Write the old wire format directly: current exports omit both fields.
        final source = File('${tempRoot()}/external.muxwing')
          ..writeAsStringSync(
            jsonEncode({
              'format': ProfileBackup.format,
              'compression': {'enabled': true, 'threshold': 35, 'resume': true},
              'rows': [
                {
                  'profile': {
                    ...sample('新导入').toJson(),
                    'compact': {
                      'threshold': 20,
                      'resume': true,
                      'overlay': false,
                    },
                  },
                  'tag': const ProfileTag(
                    group: '工作',
                    paused: true,
                    wanted: ['test'],
                  ).toJson(),
                },
              ],
            }),
          );
        final old = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = Pick(source.path);
        addTearDown(() => FileSelectorPlatform.instance = old);
        final localPolicy = CompressionPolicy.file(root);
        if (scenario == 'policy' || scenario == 'firstImport') {
          localPolicy.writeAsStringSync(
            '{"enabled":false,"threshold":72,"extra":"keep"}',
          );
        }
        final priorPolicy = localPolicy.existsSync()
            ? localPolicy.readAsStringSync()
            : null;
        await t.pumpWidget(
          MuxWing((m, args) async {
            if (m == 'desktopAvailable') return true;
            if (m == 'panel') return null;
            if (m == 'poll') return {};
            if (m == 'resolve') fail('创建本机恢复点时不应读取密钥');
            if (m == 'restore') {
              expect((args['settings'] as Map).keys, ['profile-groups.json']);
              expect(
                args['rows'][0]['profile'].containsKey('compact'),
                isFalse,
              );
            }
            if (m == 'restore' && scenario == 'failed') {
              throw '模拟 Windows 文件被占用';
            }
            return h.call(m, args);
          }),
        );
        await t.pumpAndSettle();
        await openSettingsTool(t, '备份与恢复');
        Future<void> select(String name) async {
          await t.runAsync(() async {
            await t.tap(find.text(name));
            for (
              int i = 0;
              i < 100 && find.text('恢复预览').evaluate().isEmpty;
              i++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              await t.pump();
            }
          });
          await t.pumpAndSettle();
          expect(find.text('恢复预览'), findsOneWidget);
        }

        await select('选择文件');
        if (scenario == 'partial') {
          File('$root/profile-groups.json').writeAsStringSync('{}');
        }
        expect(find.text('使用备份的全局压缩设置'), findsNothing);
        expect(find.text('恢复旧版逐项压缩和续跑'), findsNothing);
        await t.tap(find.text('导入所选配置'));
        await t.pump(const Duration(milliseconds: 400));
        await t.pump(const Duration(milliseconds: 400));
        await t.tap(find.text('确认导入'));
        await t.pumpAndSettle();
        expect(
          localPolicy.existsSync() ? localPolicy.readAsStringSync() : null,
          priorPolicy,
        );
        if (scenario == 'failed' || scenario == 'partial') {
          expect(a.readAsStringSync(), before);
          expect(point.readAsStringSync(), prev);
          expect(h.entries.keys, [orig.id]);
          final file = File('$root/profile-groups.json');
          if (scenario == 'partial') {
            expect(file.readAsStringSync(), '{}');
          } else {
            expect(file.existsSync(), false);
            expect(CompressionPolicy.file(root).existsSync(), false);
          }
        } else if (scenario == 'large') {
          expect(h.entries.length, 502);
          expect(
            (jsonDecode(point.readAsStringSync())['rows'] as List).length,
            501,
          );
          await select('查看上次导入前的配置');
          expect(find.textContaining('501 条配置均因重名无法勾选'), findsOneWidget);
          expect(find.byType(Checkbox), findsNothing);
        } else {
          expect(h.entries.length, scenario == 'firstImport' ? 1 : 2);
          final restored = h.entries.values.last;
          expect(restored.compact, isNull);
          final tag = (Organizer()..load(root))[restored.id];
          expect(tag.paused, true);
          expect(tag.group, '工作');
          expect(tag.wanted, ['test']);
          if (scenario == 'firstImport') {
            expect(point.readAsStringSync(), prev);
          } else {
            final snapshot = jsonDecode(point.readAsStringSync());
            expect(snapshot['format'], ProfileBackup.format);
            expect(snapshot.containsKey('compression'), isFalse);
            final row = (snapshot['rows'] as List).single as Map;
            expect(row.containsKey('key'), isFalse);
            expect(row['profile'].containsKey('keyID'), isFalse);
            expect(h.entries[orig.id]!.keyID, orig.keyID);
          }
          if (scenario == 'policy') {
            final saved = a.readAsBytesSync();
            await select('查看上次导入前的配置');
            expect(find.text('已选 0 / 0'), findsNothing);
            expect(find.text('全选'), findsNothing);
            expect(find.byType(Checkbox), findsNothing);
            expect(find.textContaining('因重名无法勾选'), findsOneWidget);
            expect(find.text('仅恢复全局压缩设置'), findsNothing);
            expect(find.text('导入所选配置'), findsNothing);
            await t.tap(find.text('返回'));
            await t.pumpAndSettle();
            expect(localPolicy.readAsStringSync(), priorPolicy);
            expect(a.readAsBytesSync(), saved);
          }
        }
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('旧标记不再阻止手动打开，聚合接入前先确认', (t) async {
    setup(t);
    final root = tempRoot();
    final p = Profile.from({...sample('旧配置').toJson(), 'keyID': uuid()});
    ModelCache(root).save(p, 'fake', ModelList(['test'], false, {'test'}));
    final file = File('$root/profile-groups.json')
      ..writeAsStringSync(
        jsonEncode({
          p.id: {'paused': true, 'favorite': true},
        }),
      );
    final before = file.readAsBytesSync();
    final methods = <String>[];
    await t.pumpWidget(
      MuxWing((m, a) async {
        methods.add(m);
        if (m == 'load') {
          return {
            'profiles': [p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'desktopAvailable') return true;
        if (m == 'poll') return {};
        return null;
      }),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('打开旧配置'));
    await t.pumpAndSettle();
    expect(find.text('信任并打开'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.tap(find.text('聚合订阅'));
    await t.pumpAndSettle();
    expect(find.text('本次跳过'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await openSettingsTool(t, '生成测速');
    expect(find.text('全部测速（1）'), findsOneWidget);
    expect(methods, isNot(contains('resolve')));
    expect(methods, isNot(contains('shared')));
    expect(file.readAsBytesSync(), before);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('分组文件格式异常时禁止对原停用配置测速', (t) async {
    setup(t);
    final root = tempRoot();
    final p = Profile.from({...sample('旧配置').toJson(), 'keyID': uuid()});
    ModelCache(root).save(p, 'fake', ModelList(['test'], false, {'test'}));
    final org = Organizer()..load(root);
    org.save(root, {p.id: const ProfileTag(paused: true)});
    File('$root/profile-groups.json').writeAsStringSync(
      jsonEncode({
        p.id: {'paused': true},
        uuid(): {'group': 123},
      }),
    );
    await t.pumpWidget(
      MuxWing((m, args) async {
        if (m == 'desktopAvailable') return true;
        if (m == 'poll') return {};
        if (m == 'load') {
          return {
            'profiles': [p.toJson()],
            'compressionRoot': root,
          };
        }
        if (m == 'resolve') fail('no network');
        return null;
      }),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('无法读取分组'), findsOneWidget);
    await openSettingsTool(t, '生成测速');
    expect(find.text('全部测速（0）'), findsOneWidget);

    await t.pumpWidget(const SizedBox());
  });
}
