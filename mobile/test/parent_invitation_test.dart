import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  for (final sending in [true, false]) {
    testWidgets(sending ? '主要代管人预览家长账号，取消不发送，发送后可撤回' : '受邀人单独确认称呼，共同代管仍需另行同意', (
      tester,
    ) async {
      const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
      const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
      var pending = !sending;
      var confirmed = false;
      var calls = 0;
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      await openFamily(tester, (request) async {
        expect(request.headers['Authorization'], 'Bearer demo');
        switch (request.url.path) {
          case '/v1/me':
            return ok(sending ? a : b);
          case '/v1/rosters':
          case '/v1/departures':
            return Response('{"items":[]}', 200);
          case '/v1/elder-invitations':
            return Response('{"items":[]}', 200);
          case '/v1/elder-families':
            return Response('{"items":[]}', 200);
          case '/v1/partner-invitations':
            return ok({'items': [], 'history': []});
          case '/v1/families':
            return ok({
              'items': [
                {
                  'familyId': 'family',
                  'name': '我们的小家',
                  'members': [
                    {'profile': sending ? a : b, 'relation': 'me'},
                    {'profile': sending ? b : a, 'relation': 'partner'},
                  ],
                  'rosterVersion': 2,
                  'children': [
                    {
                      'childRef': 'kid',
                      'nickname': '豆豆',
                      'parentNickname': '小禾',
                      'parentRole': 'mother',
                      'linkedElders': [],
                      'pendingElderInvitations': [],
                      'parentContacts': [],
                      'otherParents': [
                        if (confirmed) {'nickname': '阿远', 'role': 'father'},
                      ],
                      'canInviteParent': sending && !pending,
                      'canInviteJoint': false,
                      'canInviteElder': true,
                      'parentInvitations': [
                        if (pending)
                          {
                            'invitationId': 'invite',
                            'kind': 'parent',
                            'direction': sending ? 'sent' : 'received',
                            'expiresAt': '2030-02-01T00:00:00Z',
                            'recipientAgreed': false,
                            'canReview': false,
                          },
                      ],
                    },
                  ],
                },
              ],
            });
          case '/v1/parent-invitations':
            final data = jsonDecode(request.body);
            expect(data['recipientId'], b['yangyangId']);
            expect(data['childRef'], 'kid');
            expect(data['kind'], 'parent');
            expect(data['familyId'], 'family');
            expect(data['requestId'], isNotEmpty);
            pending = true;
            calls++;
            return ok({'invitationId': 'invite', 'status': 'pending'});
          case '/v1/parent-invitations/decisions':
            expect(jsonDecode(request.body), {
              'invitationId': 'invite',
              'decision': sending ? 'withdraw' : 'father',
            });
            calls++;
            pending = false;
            confirmed = !sending;
            return ok({
              'invitationId': 'invite',
              'status': sending ? 'withdrawn' : 'accepted',
            });
          default:
            throw StateError('unexpected');
        }
      });
      if (sending) {
        await tapText(tester, '豆豆');
        await tapText(tester, '邀请另一位家长');
        expect(find.textContaining('YY0000000002'), findsWidgets);
        await tapText(tester, '取消');
        expect(calls, 0);
        await tapText(tester, '邀请另一位家长');
        await tapText(tester, '发送亲子邀请');
        expect(calls, 1);
        await tapText(tester, '撤回亲子邀请');
        await tapText(tester, '确认撤回');
        expect(calls, 2);
      } else {
        await tapText(tester, '豆豆有邀请待确认');
        await tapText(tester, '确认亲子关系');
        expect(find.textContaining('代管'), findsWidgets);
        await tapText(tester, '爸爸');
        expect(calls, 0);
        await tapText(tester, '仅确认亲子关系');
        expect(calls, 1);
        expect(find.textContaining('阿远是爸爸'), findsOneWidget);
        expect(find.text('亲子关系已确认'), findsOneWidget);
        expect(find.text('邀请共同代管'), findsNothing);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
    });
  }
  for (final changed in [false, true]) {
    testWidgets(changed ? '资格变更使旧的代管确认失效，亲子关系仍保留' : '同一个人必须分别接受邀请和确认监护意见', (
      tester,
    ) async {
      const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
      const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
      final decisions = <String>[];
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      await openFamily(tester, (request) async {
        switch (request.url.path) {
          case '/v1/me':
            return ok(b);
          case '/v1/rosters':
          case '/v1/departures':
            return Response('{"items":[]}', 200);
          case '/v1/elder-invitations':
            return Response('{"items":[]}', 200);
          case '/v1/elder-families':
            return Response('{"items":[]}', 200);
          case '/v1/partner-invitations':
            return ok({'items': [], 'history': []});
          case '/v1/families':
            return ok({
              'items': [
                {
                  'familyId': 'family',
                  'name': '我们的小家',
                  'members': [
                    {'profile': b, 'relation': 'me'},
                    {'profile': a, 'relation': 'partner'},
                  ],
                  'rosterVersion': 3,
                  'children': [
                    {
                      'childRef': 'kid',
                      'nickname': '豆豆',
                      'parentNickname': '小禾',
                      'parentRole': 'mother',
                      'linkedElders': [],
                      'pendingElderInvitations': [],
                      'parentContacts': [],
                      'otherParents': [
                        {'nickname': '阿远', 'role': 'father'},
                      ],
                      'canInviteParent': false,
                      'canInviteJoint': false,
                      'canInviteElder': true,
                      'parentInvitations': [
                        if (decisions.length < 2)
                          {
                            'invitationId': 'joint',
                            'kind': 'joint_basic',
                            'direction': 'received',
                            'expiresAt': '2030-02-01T00:00:00Z',
                            'recipientAgreed': decisions.isNotEmpty,
                            'canReview': true,
                          },
                      ],
                    },
                  ],
                },
              ],
            });
          case '/v1/parent-invitations/decisions':
            final data = jsonDecode(request.body);
            expect(data['invitationId'], 'joint');
            decisions.add(data['decision'] as String);
            if (decisions.length == 2 && changed) {
              return Response('{"code":"guardians_changed"}', 409);
            }
            return ok({
              'invitationId': 'joint',
              'status': decisions.length == 2 ? 'accepted' : 'pending',
            });
          default:
            throw StateError('unexpected');
        }
      });
      await tapText(tester, '家庭管理');
      await tapText(tester, '接受代管邀请');
      await tapText(tester, '同意参与代管');
      expect(decisions, ['accept_joint']);
      expect(find.text('接受代管邀请'), findsNothing);
      await tapText(tester, '同意代管');
      await tapText(tester, '取消');
      expect(decisions, ['accept_joint']);
      await tapText(tester, '同意代管');
      await tapText(tester, '确认同意');
      expect(decisions, ['accept_joint', 'approve']);
      expect(find.text('同意代管'), findsNothing);
      expect(find.text('阿远是爸爸'), findsOneWidget);
      expect(
        find.textContaining('本次申请已停止'),
        changed ? findsOneWidget : findsNothing,
      );
    });
  }
}
