import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
const sender = {'nickname': '小川', 'yangyangId': 'YY0000000002'};
Response ok(Object data) => Response.bytes(utf8.encode(jsonEncode(data)), 200);
void main() {
  testWidgets('从个人空间起步，取消后没有空家庭，确认建档不附带伴侣', (tester) async {
    var submitted = 0;
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/solo-parent-inbox':
          return ok({'hasHome': submitted > 0, 'items': []});
        case '/v1/solo-children/confirm':
          final body = jsonDecode(req.body);
          expect(
            body.keys,
            unorderedEquals([
              'nickname',
              'parentRole',
              'guardianConsent',
              'birthday',
              'requestId',
            ]),
          );
          expect(body['nickname'], '小满');
          expect(body['parentRole'], 'mother');
          expect(body['guardianConsent'], true);
          submitted++;
          return ok({'nickname': '小满', 'requestId': body['requestId']});
        default:
          throw StateError(req.url.path);
      }
    }, entry: '亲子邀请');
    await tapText(tester, '为孩子建家');
    await tapText(tester, '暂不建档');
    expect(submitted, 0);
    await tapText(tester, '为孩子建家');
    expect(find.text('核验建档同意'), findsNothing);
    await tester.enterText(find.byType(TextField), '小满');
    expect(find.text('同时邀请另一位家长'), findsNothing);
    await tapText(tester, '妈妈');
    await tapText(tester, '下一步');
    expect(submitted, 0);
    await tapText(tester, '我已获得监护人同意，为孩子建立档案');
    await tapText(tester, '确认添加');
    expect(submitted, 1);
    expect(find.text('查看我的小家'), findsOneWidget);
    expect(find.text('为孩子建家'), findsNothing);
  });
  testWidgets('另一位家长明确确认亲子关系，先取消不提交', (tester) async {
    var accepted = false;
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/solo-parent-inbox':
          return ok({
            'hasHome': false,
            'items': [
              {
                'sender': sender,
                'familyName': '我们的小家',
                'childName': '小满',
                'status': accepted ? 'accepted' : 'pending',
                'confirmedRole': accepted ? 'mother' : '',
                'notice': {
                  'invitationId': 'invite',
                  'kind': 'parent',
                  'direction': 'received',
                  'expiresAt': '2030-01-02T04:00:00Z',
                  'recipientAgreed': accepted,
                  'canReview': false,
                },
              },
            ],
          });
        case '/v1/parent-invitations/decisions':
          expect(jsonDecode(req.body), {
            'invitationId': 'invite',
            'decision': 'mother',
          });
          accepted = true;
          return ok({'invitationId': 'invite', 'status': 'accepted'});
        default:
          throw StateError(req.url.path);
      }
    }, entry: '亲子邀请');
    await tapText(tester, '我是妈妈');
    await tapText(tester, '取消');
    expect(accepted, isFalse);
    await tapText(tester, '我是妈妈');
    await tapText(tester, '确认亲子关系');
    expect(accepted, isTrue);
    expect(find.text('我是妈妈'), findsNothing);
    expect(find.textContaining('你是小满的妈妈'), findsOneWidget);
  });
  testWidgets('只核对指定孩子和家长的 ID，取消不发邀请，发送不增加人数', (tester) async {
    var sent = 0, checked = 0;
    final target = {
      'familyId': 'home',
      'childRef': 'kid',
      'recipientId': sender['yangyangId'],
      'rosterVersion': 2,
    };
    await openFamily(tester, (request) async {
      switch (request.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/rosters':
        case '/v1/departures':
          return Response('{"items":[]}', 200);
        case '/v1/elder-invitations':
        case '/v1/elder-families':
          return ok({'items': []});
        case '/v1/families':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'rosterVersion': 2,
                'name': '我们的小家',
                'members': [
                  {'profile': me, 'relation': 'me'},
                ],
                'children': [
                  {
                    'nickname': '小满',
                    'childRef': 'kid',
                    'parentNickname': '小禾',
                    'parentRole': 'mother',
                    'linkedElders': [],
                    'pendingElderInvitations': [],
                    'parentContacts': [if (sent > 0) sender],
                    'otherParents': [],
                    'canInviteParent': sent == 0,
                    'canInviteJoint': false,
                    'canInviteElder': true,
                    'parentInvitations': [
                      if (sent > 0)
                        {
                          'invitationId': 'invite',
                          'kind': 'parent',
                          'direction': 'sent',
                          'expiresAt': '2030-01-02T04:00:00Z',
                          'recipientAgreed': false,
                          'canReview': false,
                        },
                    ],
                  },
                ],
              },
            ],
          });
        case '/v1/solo-parent-candidates':
          expect(jsonDecode(request.body), target);
          checked++;
          return ok(sender);
        case '/v1/parent-invitations':
          final data = jsonDecode(request.body) as Map;
          expect(data.remove('requestId'), isNotEmpty);
          expect(data, {...target, 'kind': 'parent'});
          sent++;
          return ok({'invitationId': 'invite', 'status': 'pending'});
        default:
          throw StateError(request.url.path);
      }
    });
    await tapText(tester, '小满');
    for (final choice in ['取消', '发送亲子邀请']) {
      await tapText(tester, '邀请另一位家长');
      await tester.enterText(
        find.byType(TextField).last,
        sender['yangyangId']!.toLowerCase(),
      );
      await tapText(tester, '核对家长');
      expect(find.textContaining('小川'), findsOneWidget);
      expect(sent, 0);
      await tapText(tester, choice);
    }
    expect(checked, 2);
    expect(sent, 1);
    expect(find.text('等待小川确认亲子邀请'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('2 位成员 · 1 个账号'), findsOneWidget);
    expect(find.text('伴侣'), findsNothing);
  });
}
