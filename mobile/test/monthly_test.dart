import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/family/presentation/monthly.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Delayed implements IdentityRepository {
  final response = Completer<MonthlyBoard>();
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async => await response.future as T;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const board = MonthlyBoard(
  month: '2026-12',
  items: [
    MonthlyItem(
      source: 'q',
      revision: 1,
      label: '虚构秘密',
      mine: true,
      included: true,
    ),
  ],
);

void main() {
  for (final mode in ['换号', '后台', '超时']) {
    testWidgets('两人月报清除内容并隔离迟到回包 · $mode', (t) async {
      final repo = _Delayed();
      await t.pumpWidget(
        MaterialApp(
          home: MonthlyPage(
            'a',
            const Profile(yangyangId: 'peer', nickname: '虚构'),
            repo,
          ),
        ),
      );
      if (mode == '换号') IdentityRepository.sessionRevision.value++;
      if (mode == '后台') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      }
      if (mode == '超时') await t.pump(const Duration(seconds: 7));
      repo.response.complete(board);
      await t.pumpAndSettle();
      expect(find.textContaining('虚构秘密'), findsNothing);
      await t.pumpWidget(const SizedBox());
      if (mode == '后台') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
    });
  }
}
