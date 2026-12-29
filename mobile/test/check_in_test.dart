import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/family/presentation/check_in.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Delayed implements IdentityRepository {
  final response = Completer<CheckInBoard>();
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async => await response.future as T;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const board = CheckInBoard(
  items: [
    CheckInItem(
      ticket: 'a',
      mine: false,
      kind: 'arrival',
      sent: 1800000000,
      visible: true,
      point: '0.1234,0.5678',
      remaining: 4,
    ),
  ],
);

void main() {
  for (final mode in ['换号', '后台', '到期']) {
    testWidgets('报平安清除位置并隔离迟到回包 · $mode', (t) async {
      final repo = _Delayed();
      await t.pumpWidget(
        MaterialApp(
          home: CheckInPage(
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
      repo.response.complete(board);
      await t.pumpAndSettle();
      final point = find.textContaining('0.1234');
      if (mode == '到期') {
        expect(point, findsOneWidget);
        await t.pump(const Duration(seconds: 4));
      }
      expect(point, findsNothing);
      await t.pumpWidget(const SizedBox());
      if (mode == '后台') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
    });
  }
}
