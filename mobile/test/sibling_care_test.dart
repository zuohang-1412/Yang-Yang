import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/care/presentation/sibling_care.dart';

void main() {
  test('同名同尾号只按完整关系核权，旧授权草稿不可改投', () {
    final now = DateTime.utc(2026);
    ElderTie tie(String id) => ElderTie(
      childName: '豆豆',
      role: 'maternal_grandmother',
      inviterNickname: '爸爸',
      invitationTail: 'ABCDEF',
      relationId: id,
    );
    CareInvitation grant(String id, String relation) => CareInvitation(
      grantId: id,
      relationId: relation,
      direction: 'received',
      familyName: '小家',
      childName: '豆豆',
      senderName: '爸爸',
      recipientName: '姥姥',
      invitationTail: 'ABCDEF',
      role: 'maternal_grandmother',
      category: 'sleep',
      access: 'record',
      startsAt: '2025-12-31T00:00:00Z',
      endsAt: '2026-01-02T00:00:00Z',
      status: 'accepted',
      revokedAt: '',
    );
    final a = grant('old', 'a'),
        b = grant('other', 'b'),
        renew = grant('new', 'a');
    expect(sleepAccess(tie('a'), [a, b], now), [a]);
    expect(sleepAccess(tie('b'), [a], now), isEmpty);
    expect(sleepAccess(tie('a'), [renew, b], now).single.grantId, 'new');
    expect(sleepAccess(tie(''), [grant('x', '')], now), isEmpty);
    expect(sleepAccess(tie('a'), [a], DateTime.utc(2026, 1, 2)), isEmpty);
  });
}
