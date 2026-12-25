import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  for (final sending in [true, false]) {
    testWidgets(
      sending ? '选定豆豆和姥姥，改动 ID 后重新核对，再发出邀请' : '长辈核对目标家庭、孩子与称呼，取消不加入，主动接受后确认',
      (tester) async {
        const a = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
        const b = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
        const g = {'nickname': '云姨', 'yangyangId': 'YY0000000003'};
        String? initialRequest;
        var sent = !sending;
        var confirmed = false;
        var lookups = 0;
        Map<String, dynamic> item() => {
          'invitationId': 'elder',
          'direction': sending ? 'sent' : 'received',
          'other': sending ? g : a,
          'role': 'maternal_grandmother',
          'childName': '豆豆',
          'familyName': '我们的小家',
          'status': confirmed ? 'accepted' : 'pending',
          'expiresAt': '2030-01-01T00:00:00Z',
        };
        Response ok(Object body) =>
            Response.bytes(utf8.encode(jsonEncode(body)), 200);
        await openFamily(tester, (request) async {
          expect(request.headers['Authorization'], 'Bearer demo');
          switch (request.url.path) {
            case '/v1/me':
              return ok(sending ? a : g);
            case '/v1/elder-families':
              return ok({
                'items': [
                  if (confirmed)
                    {
                      'familyName': '我们的小家',
                      'ties': [
                        {
                          'childName': '豆豆',
                          'role': 'maternal_grandmother',
                          'invitationTail': 'ABC123',
                          'inviterNickname': '小禾',
                        },
                      ],
                    },
                ],
              });
            case '/v1/partner-invitations':
              return ok({'items': [], 'history': []});
            case '/v1/families':
              return ok({
                'items': [
                  if (sending)
                    {
                      'familyId': 'home',
                      'name': '我们的小家',
                      'rosterVersion': 2,
                      'members': [
                        {'profile': a, 'relation': 'me'},
                        {'profile': b, 'relation': 'partner'},
                      ],
                      'children': [
                        {
                          'nickname': '豆豆',
                          'childRef': 'kid',
                          'parentNickname': '小禾',
                          'parentRole': 'mother',
                          'linkedElders': [],
                          'pendingElderInvitations': [],
                          'parentContacts': [],
                          'otherParents': [],
                          'canInviteParent': true,
                          'canInviteJoint': false,
                          'canInviteElder': true,
                          'parentInvitations': [],
                        },
                      ],
                    },
                ],
              });
            case '/v1/rosters':
            case '/v1/departures':
              return Response('{"items":[]}', 200);
            case '/v1/elder-candidates':
            case '/v1/elder-invitations':
              if (request.method == 'GET') {
                return ok({
                  'items': [if (sent) item()],
                });
              }
              final data = jsonDecode(request.body);
              expect(data['familyId'], 'home');
              expect(data['childRef'], 'kid');
              expect(data['yangyangId'], g['yangyangId']);
              expect(data['role'], 'maternal_grandmother');
              if (request.url.path.endsWith('candidates')) {
                lookups++;
                return ok(g);
              }
              expect(data['requestId'], isNotEmpty);
              if (initialRequest == null) {
                initialRequest = data['requestId'] as String;
                throw ClientException('simulated lost response');
              }
              expect(data['requestId'], initialRequest);
              sent = true;
              return ok(item());
            case '/v1/elder-invitations/decisions':
              expect(jsonDecode(request.body), {
                'invitationId': 'elder',
                'decision': 'accept',
              });
              confirmed = true;
              return ok(item());
            default:
              throw StateError(request.url.path);
          }
        });
        if (sending) {
          await tapText(tester, '豆豆');
          await tapText(tester, '邀请长辈');
          expect(
            tester.widget<AppBar>(find.byType(AppBar)).systemOverlayStyle,
            SystemUiOverlayStyle.dark,
          );
          for (final role in ['姥姥', '姥爷', '爷爷', '奶奶']) {
            expect(find.text(role), findsOneWidget);
          }
          await tapText(tester, '姥姥');
          await tester.enterText(
            find.byType(TextField).hitTestable(),
            g['yangyangId']!,
          );
          await tapText(tester, '核对长辈身份');
          expect(lookups, 1);
          expect(find.textContaining('云姨'), findsWidgets);
          expect(sent, false);
          await tester.enterText(
            find.byType(TextField).hitTestable(),
            'YY0000000004',
          );
          await tester.pumpAndSettle();
          expect(find.text('发送长辈邀请'), findsNothing);
          await tester.enterText(
            find.byType(TextField).hitTestable(),
            g['yangyangId']!,
          );
          await tapText(tester, '核对长辈身份');
          await tapText(tester, '发送长辈邀请');
          expect(sent, false);
          await tapText(tester, '重试同一请求');
          expect(sent, true);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('3 位成员 · 2 个账号'), findsOneWidget);
          expect(find.text('撤回长辈邀请'), findsOneWidget);
        } else {
          expect(find.textContaining('豆豆的姥姥'), findsWidgets);
          await tapText(tester, '查看长辈邀请');
          expect(find.textContaining('账本'), findsWidgets);
          await tapText(tester, '取消');
          expect(confirmed, false);
          await tapText(tester, '查看长辈邀请');
          await tapText(tester, '确认加入');
          expect(confirmed, true);
          expect(find.text('我是豆豆的姥姥'), findsOneWidget);
          expect(find.text('邀请人 · 小禾'), findsOneWidget);
          expect(find.textContaining('来自小禾的长辈邀请'), findsNothing);
          expect(find.text('查看长辈邀请'), findsNothing);
        }
      },
    );
  }
}
