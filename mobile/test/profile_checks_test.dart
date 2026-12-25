import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
  Response ok(Object value) =>
      Response.bytes(utf8.encode(jsonEncode(value)), 200);
  for (final (stale, multiple) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      multiple
          ? '三个孩子只核对明确选择的两份，第三份不参与'
          : stale
          ? '核对时名单变化必须重新选择，不沿用过期结果'
          : '两份档案逐项核对后可取消，按引用沿用第二份，同名不合并',
      (tester) async {
        var reviews = 0;
        var version = 3;
        final children = [
          for (final ref in ['one', 'two', if (multiple) 'three'])
            {
              'childRef': ref,
              'nickname': '豆豆',
              'parentNickname': '小禾',
              'parentRole': 'mother',
              'linkedElders': [],
              'pendingElderInvitations': [],
              'parentContacts': [],
              'parentInvitations': [],
              'otherParents': [],
              'canInviteElder': true,
              'canInviteParent': true,
              'canInviteJoint': false,
            },
        ];
        await openFamily(tester, (req) async {
          switch (req.url.path) {
            case '/v1/me':
              return ok(me);
            case '/v1/partner-invitations':
              return ok({'items': [], 'history': []});
            case '/v1/elder-invitations':
            case '/v1/rosters':
            case '/v1/departures':
            case '/v1/elder-families':
              return ok({'items': []});
            case '/v1/families':
              return ok({
                'items': [
                  {
                    'familyId': 'home',
                    'name': '我们的小家',
                    'rosterVersion': version,
                    'members': [
                      {'profile': me, 'relation': 'me'},
                    ],
                    'children': children,
                  },
                ],
              });
            case '/v1/child-profile-checks':
              reviews++;
              final requested = reviews == 1
                  ? ['one', multiple ? 'three' : 'two']
                  : ['two'];
              expect(jsonDecode(req.body), {
                'familyId': 'home',
                'rosterVersion': version,
                'children': [
                  for (final ref in requested) {'childRef': ref},
                ],
              });
              if (stale) {
                version++;
                return Response('{"code":"roster_changed"}', 409);
              }
              return ok({
                'sameBirthday': requested.length == 2,
                'items': [
                  for (final ref in requested)
                    {
                      'nickname': '豆豆',
                      'childRef': ref,
                      'sources': [
                        {
                          'kind': 'registration',
                          'actorNickname': '小禾',
                          'recordedAt': '2026-05-03T12:10:30Z',
                        },
                        {
                          'kind': 'mother',
                          'actorNickname': '小禾',
                          'recordedAt': '2026-05-03T12:10:31Z',
                        },
                      ],
                    },
                ],
              });
            default:
              throw StateError(req.url.path);
          }
        });
        await tapText(tester, '家庭管理');
        await tapText(tester, '添加孩子');
        expect(find.text('沿用档案 1'), findsOneWidget);
        expect(find.text('沿用档案 2'), findsOneWidget);
        if (multiple) {
          final boxes = find.byType(Checkbox);
          expect(boxes, findsNWidgets(3));
          for (final index in [2, 0]) {
            await tester.ensureVisible(boxes.at(index));
            await tester.pumpAndSettle();
            await tester.tap(boxes.at(index));
            await tester.pumpAndSettle();
          }
          expect(tester.widget<Checkbox>(boxes.at(1)).onChanged, isNull);
        }
        await tapText(tester, '核对两份档案');
        if (stale) {
          expect(find.textContaining('名单已更新'), findsOneWidget);
          expect(find.text('确认沿用'), findsNothing);
          expect(reviews, 1);
          return;
        }
        expect(find.textContaining('生日相同'), findsWidgets);
        expect(find.textContaining('暂停合并'), findsOneWidget);
        expect(find.text('建档人 · 小禾'), findsNWidgets(2));
        await tapText(tester, '取消核对');
        expect(find.text('添加另一个孩子'), findsOneWidget);
        await tapText(tester, '沿用档案 2');
        await tapText(tester, '确认沿用');
        expect(reviews, 2);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('two')),
            matching: find.text('邀请长辈'),
          ),
          findsOneWidget,
        );
        expect(find.text('邀请长辈'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(
          find.text(multiple ? '4 位成员 · 1 个账号' : '3 位成员 · 1 个账号'),
          findsOneWidget,
        );
        expect(find.text('豆豆'), findsNWidgets(multiple ? 3 : 2));
      },
    );
  }
  testWidgets('名单已有孩子时另建双胞胎档案须主动确认，取消不核验也不建档', (tester) async {
    var checked = 0;
    await openFamily(tester, (req) async {
      switch (req.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/elder-invitations':
        case '/v1/rosters':
        case '/v1/departures':
        case '/v1/elder-families':
          return ok({'items': []});
        case '/v1/families':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'name': '我们的小家',
                'rosterVersion': 2,
                'members': [
                  {'profile': me, 'relation': 'me'},
                ],
                'children': [
                  {
                    'childRef': 'one',
                    'nickname': '豆豆',
                    'parentNickname': '小禾',
                    'parentRole': 'mother',
                    'linkedElders': [],
                    'pendingElderInvitations': [],
                    'parentContacts': [],
                    'parentInvitations': [],
                    'otherParents': [],
                    'canInviteElder': true,
                    'canInviteParent': true,
                    'canInviteJoint': false,
                  },
                ],
              },
            ],
          });
        case '/v1/child-registration-checks':
          checked++;
          return ok({
            'consentId': 'consent',
            'expiresAt': '2030-01-02T04:00:00Z',
          });
        default:
          throw StateError(req.url.path);
      }
    });
    await tapText(tester, '家庭管理');
    await tapText(tester, '添加孩子');
    await tapText(tester, '添加另一个孩子');
    expect(find.textContaining('双胞胎'), findsWidgets);
    await tapText(tester, '取消');
    expect(checked, 0);
    await tapText(tester, '添加另一个孩子');
    await tapText(tester, '为另一个孩子建档');
    expect(checked, 0);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
  });
}
