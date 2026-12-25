import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
  const gran = {'nickname': '云姨', 'yangyangId': 'YY0000000003'};
  Response ok(Object data) =>
      Response.bytes(utf8.encode(jsonEncode(data)), 200);
  testWidgets('沿用家中已加入的长辈，仅邀请确认另一位同名孩子，不能带入授权', (tester) async {
    var lookups = 0, sent = 0;
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/elder-families':
          return ok({'items': []});
        case '/v1/families':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'rosterVersion': 4,
                'name': '我们的小家',
                'members': [
                  {'relation': 'me', 'profile': me},
                  {'relation': 'elder', 'profile': gran},
                ],
                'children': [
                  for (final key in ['one', 'two'])
                    {
                      'childRef': key,
                      'nickname': '豆豆',
                      'parentRole': 'mother',
                      'parentNickname': '小禾',
                      'parentInvitations': [],
                      'parentContacts': [],
                      'otherParents': [],
                      'canInviteElder': true,
                      'canInviteParent': true,
                      'canInviteJoint': false,
                      'pendingElderInvitations': [
                        if (key == 'two' && sent == 1)
                          {'invitationId': '1234-abcd45'},
                      ],
                      'linkedElders': [
                        if (key == 'one')
                          {
                            'profile': gran,
                            'role': 'maternal_grandmother',
                            'invitationTail': 'A12345',
                          },
                      ],
                    },
                ],
              },
            ],
          });
        case '/v1/rosters':
        case '/v1/departures':
          return Response('{"items":[]}', 200);
        case '/v1/elder-invitations':
        case '/v1/elder-candidates':
          final item = {
            'invitationId': '1234-abcd45',
            'direction': 'sent',
            'other': gran,
            'familyName': '我们的小家',
            'childName': '豆豆',
            'status': 'pending',
            'role': 'maternal_grandmother',
            'expiresAt': '2030-01-02T04:00:00Z',
          };
          if (req.method == 'GET') {
            return ok({
              'items': [if (sent == 1) item],
            });
          }
          final body = jsonDecode(req.body) as Map;
          if (req.url.path.endsWith('candidates')) {
            lookups++;
          } else {
            sent++;
            expect(body.remove('requestId'), isNotEmpty);
          }
          expect(body, {
            'familyId': 'home',
            'rosterVersion': 4,
            'childRef': 'two',
            'role': 'maternal_grandmother',
            'yangyangId': gran['yangyangId'],
          });
          return ok(sent > 0 ? item : gran);
        default:
          throw StateError(req.url.path);
      }
    });
    await tapText(tester, '家庭管理');
    Future<void> invite(int index) async {
      final child = find.text('豆豆').at(index);
      await tester.ensureVisible(child);
      await tester.tap(child);
      await tester.pumpAndSettle();
      final target = find.text('邀请长辈').at(index);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await invite(0);
    expect(find.text('选择云姨'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await invite(1);
    expect(find.textContaining('档案 2'), findsWidgets);
    await tapText(tester, '选择云姨');
    expect(find.text('发送长辈邀请'), findsNothing);
    await tapText(tester, '姥姥');
    await tapText(tester, '核对长辈身份');
    expect(lookups, 1);
    expect(sent, 0);
    expect(find.textContaining('不增加成员'), findsWidgets);
    await tapText(tester, '发送长辈邀请');
    expect(sent, 1);
    expect(find.textContaining('A12345'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('4 位成员 · 2 个账号'), findsOneWidget);
    expect(find.text('档案 2 · 邀请尾号 ABCD45'), findsOneWidget);
  });
  testWidgets('长辈通过两份原邀请尾号区分同名孩子，不能查看其余家人', (tester) async {
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(gran);
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/rosters':
        case '/v1/departures':
          return Response('{"items":[]}', 200);
        case '/v1/elder-invitations':
        case '/v1/families':
          return ok({'items': []});
        case '/v1/elder-families':
          return ok({
            'items': [
              {
                'familyName': '我们的小家',
                'ties': [
                  for (final tail in ['A12345', 'BC2345'])
                    {
                      'role': 'maternal_grandmother',
                      'childName': '豆豆',
                      'inviterNickname': '小禾',
                      'invitationTail': tail,
                    },
                ],
              },
            ],
          });
        default:
          throw StateError(req.url.path);
      }
    });
    expect(find.text('我是豆豆的姥姥'), findsNWidgets(2));
    expect(find.textContaining('A12345'), findsOneWidget);
    expect(find.textContaining('BC2345'), findsOneWidget);
    expect(find.text('家庭关系'), findsNothing);
  });
  testWidgets('同名孩子按档案号选择照护，预览明确第二份邀请，服务端只收到所选引用', (tester) async {
    var sent = false;
    final begin = DateTime.now().toUtc();
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/care-options':
          return ok({
            'items': [
              for (final index in [2, 1])
                {
                  'childName': '豆豆',
                  'childNumber': index,
                  'childRef': 'child-$index',
                  'familyId': 'home',
                  'familyName': '我们的小家',
                  'rosterVersion': 8,
                  'recipients': [
                    {
                      'memberRef': 'grandma',
                      'nickname': '云姨',
                      'role': 'maternal_grandmother',
                      'yangyangId': gran['yangyangId'],
                      'invitationTail': index == 1 ? 'A12345' : 'B12345',
                    },
                  ],
                },
            ],
          });
        case '/v1/care-grants':
          final item = {
            'grantId': 'grant',
            'direction': 'sent',
            'familyName': '我们的小家',
            'childName': '豆豆',
            'senderName': '小禾',
            'recipientName': '云姨',
            'role': 'maternal_grandmother',
            'invitationTail': 'B12345',
            'category': 'sleep',
            'access': 'view',
            'startsAt': begin.toIso8601String(),
            'endsAt': begin.add(const Duration(hours: 2)).toIso8601String(),
            'revokedAt': '',
            'status': 'pending',
          };
          if (req.method == 'GET') {
            return ok({
              'items': [if (sent) item],
            });
          }
          final body = jsonDecode(req.body);
          expect(body['childRef'], 'child-2');
          expect(body['recipientRef'], 'grandma');
          expect(body.containsKey('invitationTail'), isFalse);
          sent = true;
          return ok(item);
        default:
          throw StateError(req.url.path);
      }
    }, entry: '照护权限');
    expect(find.text('我们的小家 · 档案 1'), findsOneWidget);
    expect(find.text('我们的小家 · 档案 2'), findsOneWidget);
    await tester.tap(find.text('为豆豆安排照护').first);
    await tester.pumpAndSettle();
    await tapText(tester, '云姨 · 姥姥');
    await tapText(tester, '预览照护范围');
    expect(find.textContaining('B12345'), findsWidgets);
    expect(find.textContaining('A12345'), findsNothing);
    await tapText(tester, '发送照护邀请');
    expect(sent, isTrue);
    expect(find.textContaining('B12345'), findsWidgets);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
  });
}
