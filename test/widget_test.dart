import 'package:md_codex_switcher/main.dart';
import 'package:md_codex_switcher/model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [913.0, 516.0, 795.0]) {
    testWidgets('编辑、新增及取消清理，窗口宽度 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 584);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <String>[];
      final p = Profile(
        id: uuid(),
        revision: uuid(),
        name: '开发',
        url: 'https://example.com',
        keyID: uuid(),
      );
      Future<dynamic> backend(String m, Json a) async {
        calls.add(m);
        switch (m) {
          case 'load':
            return {
              'profiles': [p.toJson()],
            };
          case 'poll':
            return {};
          case 'resolve':
            return 'demo-1234-abcd';
          case 'preview':
            return '开发 · 1 条会话';
          case 'panel':
          case 'officialIcon':
            return null;
          default:
            throw 'unexpected $m';
        }
      }

      await tester.pumpWidget(Switcher(backend));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      expect(find.text('官方订阅'), findsOneWidget);
      await tap(find.byTooltip('管理开发'));
      await tap(find.text('编辑配置'));
      expect(find.text('demo********abcd'), findsOneWidget);
      await tap(find.text('测试连接'));
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.byType(TextButton)),
        findsNWidgets(2),
      );
      expect(find.text('测试对话'), findsNothing);
      expect(find.textContaining('只读取模型列表'), findsOneWidget);
      await tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tap(find.byTooltip('显示完整密钥'));
      expect(find.text('demo-1234-abcd'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(find.text('demo-1234-abcd'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tap(find.text('取消'));
      await tap(find.text('新增配置'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(1), 'fake-key');
      await tester.enterText(fields.at(2), 'https://example.com/v1');
      await tester.enterText(fields.at(3), '未完成的模型 ID');
      await tap(find.text('测试连接'));
      expect(find.text('测试 example.com 的连接'), findsOneWidget);
      await tap(find.descendant(of: dialog, matching: find.text('取消')));
      await tester.enterText(fields.first, '新配置');
      await tap(find.text('取消'));
      await tap(find.text('放弃修改'));
      await tap(find.text('导入聊天'));
      expect(find.text('聊天来源'), findsOneWidget);
      await tap(find.text('取消'));
      await tap(find.text('删除聊天'));
      await tap(find.text('全选'));
      await tap(find.text('检查并确认…'));
      await tap(find.text('取消'));
      expect(calls, contains('preview'));
      expect(calls, isNot(contains('clear')));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
