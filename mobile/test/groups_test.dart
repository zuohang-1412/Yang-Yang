import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/identity/presentation/groups.dart';

class _Reader extends Fake implements IdentityRepository {
  final queue = <Future<CircleBoard>>[];
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async => (await queue.removeAt(0)) as T;
}

void main() {
  const view = CircleBoard(
    summary: '仅成员',
    options: [
      InterestOption(
        label: '屏蔽',
        request: InterestChoice(group: '阅读', action: '屏蔽'),
      ),
    ],
  );
  testWidgets('回执中断先清屏再读，不能重发旧操作', (t) async {
    final late = Completer<CircleBoard>();
    final repo = _Reader()
      ..queue.addAll([
        Future.value(view),
        late.future,
        Future.value(const CircleBoard(summary: '已隐藏', options: [])),
      ]);
    await t.pumpWidget(MaterialApp(home: GroupsPage('本人', repo)));
    await t.pumpAndSettle();
    await t.tap(find.text('屏蔽'));
    await t.pump();
    late.completeError(Exception());
    await t.pumpAndSettle();
    expect(find.text('仅成员'), findsNothing);
    await t.tap(find.text('重新核对'));
    await t.pumpAndSettle();
    expect(find.text('已隐藏'), findsOneWidget);
  });
  testWidgets('换号后不显示迟到的组内资料', (t) async {
    final late = Completer<CircleBoard>();
    final repo = _Reader()..queue.add(late.future);
    await t.pumpWidget(MaterialApp(home: GroupsPage('本人', repo)));
    IdentityRepository.sessionRevision.value++;
    late.complete(view);
    await t.pumpAndSettle();
    expect(find.text('仅成员'), findsNothing);
  });

  for (final action in ['退出小组', '删除']) {
    for (final switchAccount in [false, true]) {
      testWidgets('$action 确认期间${switchAccount ? "换号" : "失焦"}作废', (t) async {
        final page = CircleBoard(
          summary: "阅读组",
          options: [
            InterestOption(
              label: action,
              request: InterestChoice(action: action, group: '阅读组'),
            ),
          ],
        );
        final repo = _Reader()
          ..queue.addAll([
            Future.value(page),
            Future.value(page),
            Future.value(page),
          ]);
        await t.pumpWidget(MaterialApp(home: GroupsPage('本人', repo)));
        await t.pumpAndSettle();
        await t.tap(find.text(action));
        await t.pumpAndSettle();
        final stale = t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, '确认$action'),
            )
            .onPressed!;
        if (switchAccount) {
          IdentityRepository.sessionRevision.value++;
        } else {
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        await t.pumpAndSettle();
        expect(find.text('确认$action'), findsNothing);
        stale();
        await t.pumpAndSettle();
        expect(repo.queue.length, switchAccount ? 2 : 1);
      });
    }
  }
}
