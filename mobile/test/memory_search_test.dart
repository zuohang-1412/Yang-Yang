import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/chat_service.dart';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/memory_search.dart';

class _Scope extends Fake implements IdentityRepository {
  bool revoked = false;
  Completer<TimelineBoard>? delay;
  static const board = TimelineBoard(
    owner: 'owner',
    items: [
      TimelineItem(
        family: '12345678',
        member: 'kid',
        label: '甲',
        kind: '成长',
        title: '换牙原文',
        date: '2026-12-20',
        download: false,
      ),
      TimelineItem(
        family: '87654321',
        member: 'kid',
        label: '乙',
        kind: '成长',
        title: '换牙私密',
        date: '2026-12-20',
        download: false,
      ),
    ],
  );
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    if (T == DeviceBoard) {
      return const DeviceBoard(
        here: DeviceInfo(
          sessionId: 's',
          device: 'ios',
          code: '',
          trusted: true,
        ),
        others: [],
        pending: [],
        canRecover: false,
      ) as T;
    }
    if (T == LocalFamilies) {
      return LocalFamilies(
        items: revoked
            ? []
            : const [
                LocalFamily(
                  familyId: '12345678',
                  member: 'm',
                  name: '同名',
                  names: '',
                ),
                LocalFamily(
                  familyId: '87654321',
                  member: 'n',
                  name: '同名',
                  names: '',
                ),
              ],
      ) as T;
    }
    if (T == ChatEligibility) {
      return ChatEligibility(owner: owner, eligible: false) as T;
    }
    if (T == TimelineBoard) {
      return (await (delay?.future ?? Future.value(board))) as T;
    }
    throw StateError('unexpected source');
  }
}

void main() {
  for (final late in [false, true]) {
    testWidgets(late ? '切换空间后丢弃晚到的成长结果' : '同名家庭先筛选，打开原文前撤权清空', (t) async {
      final repo = _Scope();
      await t.pumpWidget(
        MaterialApp(
          home: MemorySearch(
            repo,
            'owner',
            () => throw StateError('no external'),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('同名 · 12345678'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '换牙');
      if (late) repo.delay = Completer<TimelineBoard>();
      await t.tap(find.text('本机查找'));
      await t.pumpAndSettle();
      if (late) {
        IdentityRepository.receiptScope.value++;
        repo.delay!.complete(_Scope.board);
      } else {
        expect(find.textContaining('换牙原文'), findsOneWidget);
        expect(find.textContaining('换牙私密'), findsNothing);
        repo.revoked = true;
        await t.tap(find.byType(ListTile));
      }
      await t.pumpAndSettle();
      expect(find.textContaining('换牙原文'), findsNothing);
      expect(find.textContaining('换牙私密'), findsNothing);
      expect(find.textContaining(late ? '重新打开' : '无法核对'), findsOneWidget);
    });
  }

  test('只能选用本次活动对应的检索词', () {
    expect(MemoryActivity.run.suggestions('慢跑、晨跑'), ['慢跑', '晨跑']);
    for (final value in ['运动 3 条', '慢跑\n原文', '读书', '慢跑、孩子', '慢跑、慢跑', '']) {
      expect(MemoryActivity.run.suggestions(value), isEmpty);
    }
  });
  test('每种活动都有可选的近义词，提示仅来自固定枚举', () {
    for (final a in MemoryActivity.values) {
      expect(a.words.length, greaterThan(2));
      for (final w in a.words) {
        expect(a.suggestions(w), [w]);
        expect(a.prompt, contains(w));
      }
    }
  });
}
