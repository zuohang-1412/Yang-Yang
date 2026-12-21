import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/todo.dart';

class OfflineRepo extends Fake implements IdentityRepository {}

void main() {
  testWidgets('完成只在已完成区出现一次，保留实际时间', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final repo = OfflineRepo();
    final row = (await todoRows(
      '禾',
      append: '取件',
      verify: () async => true,
    )).single;
    await todoRows('禾', append: '买水', verify: () async => true);
    final now = DateTime.utc(2027, 1, 2, 0, 5, 13);
    await todoDue(
      '禾',
      row.id,
      DateTime(2027, 1, 2, 0, 1).millisecondsSinceEpoch,
      () async => true,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Todos(
              clock: () => now,
              owner: '禾',
              repo: repo,
              verify: () async => true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();

    final day = DateTime(2027, 1, 2);
    expect((await homeSummary('禾', day)).todos.single.title, '取件');
    await t.ensureVisible(find.byTooltip('完成 · 取件'));
    await t.tap(find.byTooltip('完成 · 取件'));
    await t.pumpAndSettle();
    expect(find.byTooltip('完成 · 取件'), findsNothing);
    expect(find.textContaining('取件 · '), findsOneWidget);
    final divider = t.getTopLeft(find.text('已完成')).dy;
    expect(t.getTopLeft(find.byTooltip('完成 · 买水')).dy, lessThan(divider));
    expect(t.getTopLeft(find.textContaining('取件 · ')).dy, greaterThan(divider));
    final stored = (await todoRows('禾')).singleWhere((r) => r.id == row.id);
    expect(stored.mine, now.millisecondsSinceEpoch);
    expect((await homeSummary('禾', day)).todos, isEmpty);
    await reopenLocal('禾', stored, stored.mine + 1, () async => true);
    expect((await homeSummary('禾', day)).todos.single.title, '取件');
    final active = (await todoRows('禾')).singleWhere((r) => r.id == row.id);
    await trashRow('禾', active, () async => true);
    expect((await homeSummary('禾', day)).todos, isEmpty);
    final local = now.toLocal().toString().split('.').first;
    expect(find.text('完成人 · 我 · $local（本地时间）'), findsOneWidget);
    expect(find.textContaining('逾期'), findsNothing);
  });
}
