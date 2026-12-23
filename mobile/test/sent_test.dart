import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/assistant_controls.dart';

const id = 'YY0000000001';
PartnerInvitation invite({
  String key = '1',
  String status = 'pending',
  String direction = 'sent',
  String expires = '2099-01-01T00:00:00Z',
}) => PartnerInvitation(
  invitationId: key,
  direction: direction,
  partner: const Profile(yangyangId: id, nickname: '禾'),
  intent: 'new_family',
  status: status,
  expiresAt: expires,
);

void main() {
  testWidgets('只读本人有效发件，重查时不能替换原邀请或恢复旧输入', (t) async {
    final pending = Completer<List<PartnerInvitation>>();
    var calls = 0;
    var items = <PartnerInvitation>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SentInvitationCheck(
            (_, _) async => ++calls == 1 ? pending.future : items,
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    final field = find.byType(TextField);
    await t.enterText(field, id);
    await tap('核对邀请');
    await t.enterText(field, 'YY0000000002');
    items = [invite()];
    await tap('核对邀请');
    pending.complete(items);
    await t.pumpAndSettle();
    expect(find.textContaining('未找到'), findsOneWidget);
    await t.enterText(field, id);
    for (final list in [
      <PartnerInvitation>[],
      [invite(direction: 'received')],
      [invite(expires: '2000-01-01T00:00:00Z')],
      for (final s in ['accepted', 'declined', 'withdrawn', 'expired'])
        [invite(status: s)],
    ]) {
      items = list;
      await tap('核对邀请');
      expect(find.textContaining('未找到'), findsOneWidget);
      expect(find.text('查看待回应邀请'), findsNothing);
    }
    items = [invite()];
    await tap('核对邀请');
    items = [invite(key: '2')];
    await tap('查看待回应邀请');
    expect(find.textContaining('已失效'), findsOneWidget);
    expect(find.textContaining('禾'), findsNothing);
  });

  testWidgets('从邀请详情进入时只核对原始邀请，无需重新输入 ID', (t) async {
    final calls = <(String, String?)>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SentInvitationCheck((other, original) async {
            calls.add((other, original));
            return [invite(key: 'different')];
          }, invitation: invite(key: 'initial')),
        ),
      ),
    );
    expect(find.byType(TextField), findsNothing);
    expect(calls, isEmpty);
    await t.tap(find.text('核对邀请'));
    await t.pumpAndSettle();
    expect(calls, [(id, 'initial')]);
    expect(find.textContaining('已失效'), findsOneWidget);
    expect(find.text('查看待回应邀请'), findsNothing);
  });
}
