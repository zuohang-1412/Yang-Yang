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
}
