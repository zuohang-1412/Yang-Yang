import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant_controls.dart';
import 'package:yangyang/api/client.g.dart';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('中心暂停查看并拒绝失权恢复，停止记忆后保留手动偏好入口', (t) async {
    var allowed = true;
    final delayed = Completer<String>();
    await t.pumpWidget(
      MaterialApp(
        home: AssistantPanel(
          profile: const Profile(yangyangId: 'center', nickname: '禾'),
          homes: const {},
          eligibility: () async => true,
          lookup: (_) async {
            if (!allowed) throw StateError('denied');
            return delayed.future;
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('查看我的秧秧 ID');
    await t.tap(find.byTooltip('助手设置'));
    await t.pumpAndSettle();
    await tap('助手权限中心');
    await tap('查看 · 查询、摘要与邀请');
    await tap('暂停授权');
    delayed.complete('迟到内容');
    await t.pumpAndSettle();
    expect(find.textContaining('迟到内容'), findsNothing);
    allowed = false;
    await tap('重核并重新授权');
    expect(find.textContaining('恢复核对失败'), findsOneWidget);
    allowed = true;
    await tap('查看 · 查询、摘要与邀请');
    final epochs = <String, String>{};
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        final key = call.arguments['id'] as String;
        if (call.arguments['token'] != null) {
          epochs[key] = call.arguments['token'] as String;
        }
        return epochs[key];
      },
    );
    await tap('助手权限中心');
    await tap('我的偏好');
    await t.enterText(find.byType(TextField).last, '晨跑');
    await t.pumpAndSettle();
    await tap('保存 7 天');
    await tap('确认保存在本机');
    const store = FlutterSecureStorage();
    const slot = 'yangyang.development.preference.center.personal';
    final saved = await store.read(key: slot);
    expect(saved, contains('晨跑'));
    await tap('助手权限中心');
    await tap('记忆 · 保存偏好与生成建议');
    await tap('撤回授权');
    await tap('我的偏好');
    expect(await store.read(key: slot), saved);
    expect(find.text('生成新建议'), findsNothing);
    expect(find.text('更正偏好'), findsOneWidget);
    expect(find.text('仅本次使用'), findsOneWidget);
  });
  testWidgets('同名家庭往返时丢弃迟到结果和待办对象', (t) async {
    final lateResult = Completer<String>();
    var calls = 0;
    await t.pumpWidget(
      MaterialApp(
        home: AssistantPanel(
          profile: const Profile(yangyangId: 'A', nickname: '禾'),
          homes: const {'1': '家', '2': '家'},
          lookup: (id) async => ++calls == 1 ? lateResult.future : '对象$id',
        ),
      ),
    );
    Future<void> tap(String s) async {
      await t.tap(find.text(s));
      await t.pumpAndSettle();
    }

    await tap('家 · 1');
    await tap('查看小家人数');
    await tap('家 · 2');
    await tap('家 · 1');
    lateResult.complete('旧对象');
    await t.pumpAndSettle();
    expect(find.textContaining('旧对象'), findsNothing);
    await tap('查看小家人数');
    await tap('选为待办对象');
    expect(find.text('待办对象：对象1'), findsOneWidget);
    await tap('家 · 2');
    await tap('家 · 1');
    expect(find.textContaining('对象1'), findsNothing);
  });

  testWidgets('仅查看每次重验，失权及换账号清除历史与草稿', (t) async {
    var allowed = true;
    final calls = <String?>[];
    Future<void> show(String owner) async {
      await t.pumpWidget(
        MaterialApp(
          home: AssistantPanel(
            profile: Profile(yangyangId: owner, nickname: '禾'),
            homes: const {'f': '家'},
            lookup: (id) async {
              calls.add(id);
              if (!allowed) throw StateError('revoked');
              return '两位成员';
            },
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> toggle(String label) async {
      await t.tap(find.byTooltip(label));
      await t.pumpAndSettle();
    }

    await show('A');
    await tap('家 · 1');
    await tap('生成简短摘要');
    expect(find.textContaining('摘要草稿：家 · 1，两位成员'), findsOneWidget);
    await toggle('助手设置');
    await tap('助手权限中心');
    expect(find.textContaining('无记忆授权'), findsOneWidget);
    expect(find.textContaining('无执行授权'), findsOneWidget);
    for (final action in ['记住', '改动', '发送']) {
      expect(find.text(action), findsNothing);
    }
    await toggle('查看资料');
    allowed = false;
    await tap('生成简短摘要');
    expect(calls, ['f', 'f']);
    expect(find.textContaining('两位成员'), findsNothing);
    await toggle('助手设置');
    await tap('助手权限中心');
    expect(find.textContaining('未通过，无可用范围'), findsOneWidget);
    await toggle('查看资料');
    allowed = true;
    await tap('查看小家人数');
    await tap('个人空间');
    await toggle('助手设置');
    await tap('助手权限中心');
    expect(find.textContaining('暂无查询'), findsOneWidget);
    await toggle('查看资料');
    await tap('生成简短摘要');
    await show('B');
    expect(find.textContaining('两位成员'), findsNothing);
    await toggle('助手设置');
    await tap('助手权限中心');
    expect(find.textContaining('暂无查询'), findsOneWidget);
  });
}
