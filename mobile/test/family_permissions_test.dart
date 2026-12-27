import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family_permissions.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Repo extends Fake implements IdentityRepository {
  bool offline = false;
  Completer<PermissionList>? delay;
  PermissionItem row(String home, bool share) => PermissionItem(
    home: '同名家庭',
    family: home,
    name: '小禾',
    token: 'token-$home',
    revision: 0,
    adjust: false,
    mine: share,
    share: share,
    saved: false,
    kind: share ? '近况片段' : '家人照护',
    scope: share ? 'YY0001 · 去露营' : '已到期',
  );
  PermissionList get board =>
      PermissionList(items: [row('11111111', true), row('22222222', false)]);
  @override
  Future<T> authenticatedOwner<T>(
    String owner,
    Future<T> Function(ApiClient, String) operation,
  ) async {
    expect(owner, 'YY0002');
    if (offline) throw const ApiFailure('network');
    return (await (delay?.future ?? Future.value(board))) as T;
  }
}

void main() {
  testWidgets('同名家庭分别核对，离线或换号后清空分享预览', (t) async {
    final repo = _Repo();
    await t.pumpWidget(MaterialApp(home: FamilyPermissions(repo, 'YY0002')));
    await t.pumpAndSettle();
    Future<void> tap(String title) async {
      await t.ensureVisible(find.text(title));
      await t.tap(find.text(title));
      await t.pumpAndSettle();
    }

    await tap('核对 · 同名家庭 · 22222222');
    expect(find.textContaining('暂无有效协助'), findsOneWidget);
    expect(find.textContaining('去露营'), findsNothing);
    await tap('核对 · 同名家庭 · 11111111');
    expect(find.textContaining('YY0001'), findsOneWidget);
    await tap('停止分享');
    expect(find.text('确认停止分享'), findsOneWidget);
    repo.offline = true;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.textContaining('去露营'), findsNothing);
    expect(find.text('确认停止分享'), findsNothing);
    expect(find.textContaining('联网刷新'), findsOneWidget);
    repo.offline = false;
    repo.delay = Completer<PermissionList>();
    await t.tap(find.text('重新核对'));
    await t.pump();
    IdentityRepository.sessionRevision.value++;
    repo.delay!.complete(repo.board);
    await t.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
