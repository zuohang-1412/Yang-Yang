import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  for (final competing in [false, true]) {
    testWidgets(competing ? '名单变化后必须重新核对，不能自动重复建档' : '先填写资料，主动同意后才提交一次', (
      tester,
    ) async {
      const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
      const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};

      var submitted = 0;
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      await openFamily(tester, (request) async {
        expect(request.headers['Authorization'], 'Bearer demo');
        switch (request.url.path) {
          case '/v1/me':
            return ok(a);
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
          case '/v1/child-registrations/confirm':
            final data = jsonDecode(request.body);
            expect(data['recipientId'], competing ? b['yangyangId'] : '');
            expect(data['guardianConsent'], true);
            expect(data['birthday'], '');
            expect(data['nickname'], '豆豆');
            expect(data['parentRole'], 'mother');
            expect(data['rosterVersion'], 1);
            expect(data.containsKey('consentId'), isFalse);
            expect(data['familyId'], 'family');
            expect(data['requestId'], isNotEmpty);
            submitted++;
            if (competing) return Response('{"code":"roster_changed"}', 409);
            return ok({'nickname': '豆豆', 'requestId': data['requestId']});
          default:
            throw StateError('unexpected');
        }
      });
      await tapText(tester, '家庭管理');
      await tapText(tester, '添加孩子');
      expect(find.text('核验建档同意'), findsNothing);
      expect(find.text('出生日期（选填）'), findsOneWidget);
      await tapText(tester, '下一步');
      expect(submitted, 0);
      await tester.enterText(find.byType(TextField).hitTestable(), '豆豆');
      await tapText(tester, '妈妈');
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      if (competing) await tapText(tester, '同时邀请另一位家长');
      await tapText(tester, '下一步');
      expect(submitted, 0);
      expect(find.textContaining('主要代管'), findsWidgets);
      final confirm = competing ? '确认添加并邀请' : '确认添加';
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, confirm))
            .onPressed,
        isNull,
      );
      await tapText(tester, '我已获得监护人同意，为孩子建立档案');
      await tapText(tester, '返回修改');
      expect(submitted, 0);
      await tapText(tester, '下一步');
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, confirm))
            .onPressed,
        isNull,
      );
      await tapText(tester, '我已获得监护人同意，为孩子建立档案');
      await tapText(tester, confirm);
      expect(submitted, 1);
      if (competing) {
        expect(find.textContaining('名单已更新'), findsOneWidget);
        expect(find.text('仍要新建'), findsOneWidget);
        await tapText(tester, '已有孩子');
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
      expect(find.text('豆豆'), findsOneWidget);
      expect(submitted, 1);
    });
  }
}
