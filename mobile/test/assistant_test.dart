import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/api/client.g.dart';

void main() {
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
    await tap('查询当前对象');
    await tap('家 · 2');
    await tap('家 · 1');
    lateResult.complete('旧对象');
    await t.pumpAndSettle();
    expect(find.textContaining('旧对象'), findsNothing);
    await tap('查询当前对象');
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

    await show('A');
    await tap('家 · 1');
    await tap('助手权限中心');
    await tap('起草本次摘要');
    expect(find.textContaining('摘要草稿：家 · 1，两位成员'), findsOneWidget);
    expect(find.textContaining('无记忆授权'), findsOneWidget);
    expect(find.textContaining('无执行授权'), findsOneWidget);
    for (final action in ['记住', '改动', '发送']) {
      expect(find.text(action), findsNothing);
    }
    allowed = false;
    await tap('起草本次摘要');
    expect(calls, ['f', 'f']);
    await tap('助手权限中心');
    expect(find.textContaining('未通过，无可用范围'), findsOneWidget);
    expect(find.textContaining('两位成员'), findsNothing);
    allowed = true;
    await tap('查询当前对象');
    await tap('个人空间');
    await tap('助手权限中心');
    expect(find.textContaining('暂无查询'), findsOneWidget);
    await tap('起草本次摘要');
    await show('B');
    await tap('助手权限中心');
    expect(find.textContaining('暂无查询'), findsOneWidget);
    expect(find.textContaining('两位成员'), findsNothing);
  });
}
