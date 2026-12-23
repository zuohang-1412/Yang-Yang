import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  for (final received in [true, false]) {
    final button = received ? '拒绝邀请' : '撤回邀请';
    final confirm = received ? '确认拒绝' : '确认撤回';
    final label = received ? '已拒绝' : '已撤回';
    final operation = received ? 'decline' : 'withdraw';
    testWidgets('$button 只有对应角色可以确认，取消保留原状态，刷新仍可看结果', (tester) async {
      var calls = 0;
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
      const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
      Map<String, dynamic> entry() => {
        'partner': b,
        'invitationId': 'req',
        'direction': received ? 'received' : 'sent',
        'intent': 'new_family',
        'status': calls == 0
            ? 'pending'
            : received
            ? 'declined'
            : 'withdrawn',
        'expiresAt': '2030-01-02T04:00:00Z',
      };
      await openFamily(tester, (request) async {
        switch (request.url.path) {
          case '/v1/me':
            return ok(a);
          case '/v1/families':
            return ok({'items': []});
          case '/v1/elder-invitations':
            return Response('{"items":[]}', 200);
          case '/v1/elder-families':
            return Response('{"items":[]}', 200);
          case '/v1/partner-invitations':
            return ok({
              'items': [if (calls == 0) entry()],
              'history': [if (calls > 0) entry()],
            });
          default:
            expect(request.url.path, '/v1/partner-invitations/$operation');
            expect(jsonDecode(request.body), {'invitationId': 'req'});
            expect(request.method, 'POST');
            calls++;
            return ok(entry());
        }
      });
      await tapText(tester, '查看邀请');
      expect(find.text(received ? '撤回邀请' : '拒绝邀请'), findsNothing);
      expect(find.textContaining('有效至'), findsOneWidget);
      await tapText(tester, button);
      await tapText(tester, '取消');
      expect(calls, 0);
      await tapText(tester, button);
      await tapText(tester, confirm);
      expect(calls, 1);
      expect(find.text(button), findsNothing);
      await tester.tap(find.byTooltip('邀请记录'));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('刷新邀请'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('邀请记录'));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('接受并建家'), findsNothing);
    });
  }

  testWidgets('服务端判定到期后刷新，旧确认不能继续提交', (tester) async {
    var expired = false;
    var submissions = 0;
    Response ok(Object data) =>
        Response.bytes(utf8.encode(jsonEncode(data)), 200);
    const partner = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
    await openFamily(tester, (request) async {
      switch (request.url.path) {
        case '/v1/me':
          return ok({'nickname': '小禾', 'yangyangId': 'YY0000000001'});
        case '/v1/families':
          return ok({'items': []});
        case '/v1/elder-invitations':
          return Response('{"items":[]}', 200);
        case '/v1/elder-families':
          return Response('{"items":[]}', 200);
        case '/v1/partner-invitations':
          final item = {
            'invitationId': 'stale',
            'direction': 'received',
            'intent': 'new_family',
            'partner': partner,
            'status': expired ? 'expired' : 'pending',
            'expiresAt': '2030-01-02T04:00:00Z',
          };
          return ok({
            'items': [if (!expired) item],
            'history': [if (expired) item],
          });
        case '/v1/partner-invitations/accept':
          submissions++;
          expired = true;
          return Response('{"code":"invitation_expired"}', 409);
        default:
          throw StateError('unexpected request');
      }
    });
    await tapText(tester, '查看邀请');
    await tapText(tester, '接受并建家');
    expect(submissions, 0);
    await tapText(tester, '确认接受并建家');
    expect(submissions, 1);
    expect(find.textContaining('邀请已过期'), findsOneWidget);
    await tester.tap(find.byTooltip('邀请记录'));
    await tester.pumpAndSettle();
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('查看邀请'), findsNothing);
    expect(find.text('拒绝邀请'), findsNothing);
    expect(find.text('我们的小家'), findsNothing);
  });
}
