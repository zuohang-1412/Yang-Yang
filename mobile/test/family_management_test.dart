import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
  const peer = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
  const id = 'family-1';
  Response ok(Object body) =>
      Response.bytes(utf8.encode(jsonEncode(body)), 200);
  for (final solo in [true, false]) {
    testWidgets(solo ? '单人旧家可取消解散，只有确认后才会从家庭记录中消失' : '解除保留双方，只有另行确认退家才离开', (
      t,
    ) async {
      var version = 1;
      var ended = false;
      var left = false;
      await openFamily(t, (req) async {
        final people = [
          for (final who in [me, if (!solo) peer])
            {
              'ref': who['yangyangId'],
              'name': who['nickname'],
              'child': false,
              'candidate': false,
              'mine': false,
              'removable': false,
            },
        ];
        final base = {'familyId': id, 'name': '旧家', 'rosterVersion': version};
        switch (req.url.path) {
          case '/v1/me':
            return ok(me);
          case '/v1/families':
            return ok({
              'items': [
                if (!left)
                  {
                    ...base,
                    'children': [],
                    'members': [
                      {'relation': 'me', 'profile': me},
                      if (!solo)
                        {
                          'relation': ended ? 'member' : 'partner',
                          'profile': peer,
                        },
                    ],
                  },
              ],
            });
          case '/v1/rosters':
            if (req.method == 'POST') {
              if (!solo) expect(ended, true);
              expect(jsonDecode(req.body), {
                'familyId': id,
                'target': me['yangyangId'],
                'rosterVersion': version,
                'action': solo ? 'dissolve' : 'leave',
                'proof': greaterThan(0),
              });
              left = true;
            }
            return ok({
              'items': [
                if (!left)
                  {
                    ...base,
                    'people': people,
                    'founder': true,
                    'canRename': true,
                    'grantsName': false,
                  },
              ],
            });
          case '/v1/departures/preview':
            expect(jsonDecode(req.body)['action'], solo ? 'dissolve' : 'leave');
            return ok({
              'owner': me['yangyangId'],
              'files': [],
              'used': 0,
              'before': 5000,
              'after': 5000,
              'stamp': 'fixture',
              'handover': false,
            });
          case '/v1/departures':
            return ok({
              'items': [
                if (!left)
                  {
                    ...base,
                    'target': me['yangyangId'],
                    'canDissolve': solo,
                    'block': solo
                        ? '本家需保留一位建家人。'
                        : ended
                        ? ''
                        : '请先解除情侣关系，再核对退家影响。',
                  },
              ],
            });
          case '/v1/partnership':
            final body = jsonDecode(req.body);
            if (body['action'] == 'end') {
              expect(body['rosterVersion'], version);
              ended = true;
              version++;
            } else {
              expect(body['action'], 'preview');
            }
            return ok({
              'outgoing': ended ? 'ended' : 'active',
              'incoming': ended ? 'ended' : 'active',
              'rosterVersion': version,
            });
          case '/v1/content':
            return ok({'items': [], 'trash': []});
          case '/v1/partner-invitations':
            return ok({'items': [], 'history': []});
          case '/v1/elder-invitations':
          case '/v1/elder-families':
            return ok({'items': []});
          default:
            throw StateError(req.url.path);
        }
      });
      if (solo) {
        expect(find.text('邀请伴侣'), findsOneWidget);
        expect(find.text('切换家庭'), findsNothing);
        expect(find.text('旧家'), findsNothing);
        await tapText(t, '家庭记录');
        await tapText(t, '旧家');
      } else {
        await tapText(t, '家庭管理');
      }
      expect(find.text('退出家庭'), findsNothing);
      if (solo) {
        expect(find.textContaining('委托'), findsNothing);
        await tapText(t, '解散家庭');
        expect(find.text('解散这个家？'), findsOneWidget);
        expect(find.text('旧家 · family'), findsWidgets);
        expect(find.textContaining('无法恢复'), findsOneWidget);
        await tapText(t, '取消');
        expect(left, false);
      } else {
        expect(find.textContaining('请先解除伴侣关系'), findsOneWidget);
        expect(find.text('解散家庭'), findsNothing);
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      if (solo) {
        expect(find.text('恢复收起的小家'), findsNothing);
        expect(find.text('收起旧家'), findsNothing);
        expect(find.text('家庭记录'), findsOneWidget);
        expect(left, false);
        await tapText(t, '旧家');
        await tapText(t, '解散家庭');
        expect(left, false);
        await tapText(t, '确认解散');
        expect(left, true);
        expect(find.text('家庭记录'), findsNothing);
      } else {
        expect(find.text('收起旧家'), findsNothing);
        await tapText(t, '家庭管理');
        expect(find.text('共同领证日'), findsOneWidget);
        await tapText(t, '伴侣关系');
        await tapText(t, '解除伴侣关系');
        expect(find.text('你们仍是家庭成员'), findsOneWidget);
        await tapText(t, '解除伴侣关系');
        expect(ended, false);
        await tapText(t, '确认解除');
        expect(ended, true);
        expect(left, false);
        expect(find.text('阿远'), findsOneWidget);
        await tapText(t, '阿远');
        expect(find.text('YY0000000002'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tapText(t, '家庭管理');
        await tapText(t, '退出家庭');
        expect(find.text('只有你离开'), findsOneWidget);
        await tapText(t, '下一步');
        expect(left, false);
        await tapText(t, '确认退出');
        expect(left, true);
        expect(find.text('旧家'), findsNothing);
      }
    });
  }
}
