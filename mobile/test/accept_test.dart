import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  testWidgets('收到邀请后需主动确认，取消不建家，接受后保留两位成员', (tester) async {
    const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
    const partner = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
    const home = {
      'familyId': 'home',
      'rosterVersion': 1,
      'children': <Object>[],
      'name': '我们的小家',
      'members': [
        {'profile': me, 'relation': 'me'},
        {'profile': partner, 'relation': 'partner'},
      ],
    };
    var accepts = 0;
    Response ok(Object data) =>
        Response.bytes(utf8.encode(jsonEncode(data)), 200);
    await openFamily(tester, (request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      switch (request.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/families':
          return ok({
            'items': [if (accepts > 0) home],
          });
        case '/v1/elder-invitations':
          return Response('{"items":[]}', 200);
        case '/v1/elder-families':
          return Response('{"items":[]}', 200);
        case '/v1/partner-invitations':
          return ok({
            'history': [],
            'items': [
              if (accepts == 0)
                {
                  'invitationId': 'abc',
                  'partner': partner,
                  'direction': 'received',
                  'status': 'pending',
                  'expiresAt': '2030-01-02T04:00:00Z',
                  'intent': 'new_family',
                },
            ],
          });
        case '/v1/partner-invitations/accept':
          expect(request.method, 'POST');
          expect(jsonDecode(request.body), {'invitationId': 'abc'});
          accepts++;
          return ok(home);
        default:
          throw StateError('unexpected request');
      }
    });
    expect(find.textContaining('收到伴侣邀请'), findsOneWidget);
    expect(find.text('我们的小家'), findsNothing);
    await tapText(tester, '查看邀请');
    expect(find.textContaining('私人记录'), findsOneWidget);
    await tapText(tester, '暂不处理');
    expect(accepts, 0);
    await tapText(tester, '查看邀请');
    await tapText(tester, '接受并建家');
    expect(accepts, 0);
    await tapText(tester, '取消');
    expect(accepts, 0);
    await tapText(tester, '接受并建家');
    await tapText(tester, '确认接受并建家');
    expect(accepts, 1);
    expect(find.textContaining('收到伴侣邀请'), findsNothing);
    expect(find.text('我们的小家'), findsOneWidget);
    expect(find.text('小禾'), findsOneWidget);
    expect(find.text('阿远'), findsOneWidget);
    expect(find.text('我'), findsOneWidget);
    expect(find.text('伴侣'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新邀请'));
    await tester.pumpAndSettle();
    expect(find.text('我们的小家'), findsOneWidget);
    expect(accepts, 1);
  });
}
