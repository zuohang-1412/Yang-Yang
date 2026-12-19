import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  for (final competing in [false, true]) {
    testWidgets(competing ? '名单变化后必须重新核对，不能自动重复建档' : '先核验同意，再预览称呼并确认建档', (
      tester,
    ) async {
      const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
      const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
      var checked = 0;
      var submitted = 0;
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      await openFamily(tester, (request) async {
        expect(request.headers['Authorization'], 'Bearer demo');
        switch (request.url.path) {
          case '/v1/me':
            return ok(a);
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
                    {'profile': a, 'relation': 'me'},
                    {'profile': b, 'relation': 'partner'},
                  ],
                  'children': [
                    if (submitted > 0)
                      {
                        'childRef': 'kid',
                        'linkedElders': [],
                        'pendingElderInvitations': [],
                        'parentContacts': [],
                        'otherParents': [],
                        'canInviteParent': !competing,
                        'canInviteJoint': false,
                        'canInviteElder': true,
                        'parentInvitations': [],
                        'nickname': '豆豆',
                        'parentNickname': competing ? '阿远' : '小禾',
                        'parentRole': competing ? 'father' : 'mother',
                      },
                  ],
                  'rosterVersion': submitted > 0 ? 2 : 1,
                },
              ],
            });
          case '/v1/child-registration-checks':
            expect(jsonDecode(request.body), {
              'familyId': 'family',
              'rosterVersion': 1,
            });
            checked++;
            return ok({
              'consentId': 'consent',
              'expiresAt': '2030-01-02T04:00:00Z',
            });
          case '/v1/child-registrations/with-parent':
          case '/v1/child-registrations':
            final data = jsonDecode(request.body);
            expect(request.url.path.endsWith('/with-parent'), competing);
            expect(data['recipientId'], competing ? b['yangyangId'] : null);
            expect(data['nickname'], '豆豆');
            expect(data['parentRole'], 'mother');
            expect(data['rosterVersion'], 1);
            expect(data['consentId'], 'consent');
            expect(data['familyId'], 'family');
            expect(data['requestId'], isNotEmpty);
            submitted++;
            if (competing) return Response('{"code":"roster_changed"}', 409);
            return ok({'nickname': '豆豆', 'requestId': data['requestId']});
          default:
            throw StateError('unexpected');
        }
      });
      await tapText(tester, '添加孩子');
      expect(find.text('核验建档同意'), findsOneWidget);
      expect(checked, 0);
      expect(find.byType(TextField).hitTestable(), findsNothing);
      await tapText(tester, '核验建档同意');
      expect(checked, 1);
      await tester.enterText(find.byType(TextField).hitTestable(), '豆豆');
      await tapText(tester, '妈妈');
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      if (competing) await tapText(tester, '同时邀请另一位家长');
      await tapText(tester, '预览档案');
      expect(submitted, 0);
      expect(find.textContaining('主要代管'), findsWidgets);
      await tapText(tester, competing ? '建档并发送邀请' : '确认建档');
      expect(submitted, 1);
      if (competing) {
        expect(find.textContaining('名单已更新'), findsOneWidget);
        expect(find.text('仍要新建'), findsOneWidget);
        await tapText(tester, '已有孩子');
      }
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      expect(find.text('豆豆'), findsOneWidget);
      expect(submitted, 1);
    });
  }
}
