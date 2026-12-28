import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  testWidgets('关系图和列表只显示登录人的称呼，刷新和备注不改变关系', (tester) async {
    const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
    const partner = {'nickname': '阿远', 'yangyangId': 'YY0000000002'};
    const granny = {'nickname': '云姨', 'yangyangId': 'YY0000000003'};
    var label = '';
    var writes = 0;
    Response ok(Object data) =>
        Response.bytes(utf8.encode(jsonEncode(data)), 200);
    await openFamily(tester, (request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      switch (request.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/elder-invitations':
        case '/v1/elder-families':
          return ok({'items': []});
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/families':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'name': '我们的小家',
                'rosterVersion': 4,
                'members': [
                  {'profile': me, 'relation': 'me'},
                  {'profile': partner, 'relation': 'partner'},
                  {'profile': granny, 'relation': 'elder'},
                ],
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
                    'parentInvitations': [],
                  },
                ],
              },
            ],
          });
        case '/v1/family-relations':
          expect(jsonDecode(request.body), {'familyId': 'home'});
          return ok({
            'familyId': 'home',
            'name': '我们的小家',
            'rosterVersion': 4,
            'members': [
              for (final person in [
                ('a', '小禾', 'adult'),
                ('b', '阿远', 'adult'),
                ('kid', '豆豆', 'child'),
                ('g', '云姨', 'elder'),
              ])
                {
                  'memberRef': person.$1,
                  'nickname': person.$2,
                  'kind': person.$3,
                  'personalLabel': person.$1 == 'g' ? label : '',
                  'isMe': person.$1 == 'a',
                },
            ],
            'links': [
              {'source': 'a', 'target': 'b', 'kind': 'partner'},
              {'source': 'kid', 'target': 'a', 'kind': 'mother'},
              {'source': 'kid', 'target': 'b', 'kind': 'father'},
              {'source': 'kid', 'target': 'g', 'kind': 'maternal_grandmother'},
            ],
          });
        case '/v1/member-labels':
          expect(jsonDecode(request.body), {
            'familyId': 'home',
            'rosterVersion': 4,
            'memberRef': 'g',
            'label': '外婆',
          });
          writes++;
          label = '外婆';
          return ok({'label': label});
        default:
          throw StateError(request.url.path);
      }
    });
    await tapText(tester, '家庭关系');
    expect(find.text('登录人 · 小禾'), findsOneWidget);
    expect(find.byKey(const ValueKey('family-graph')), findsOneWidget);
    Finder title(String ref, String text) => find.descendant(
      of: find.byKey(ValueKey('relation-$ref')),
      matching: find.text(text),
    );
    void checkViewer() {
      expect(find.textContaining('为中心'), findsNothing);
      expect(find.textContaining('切换视角'), findsNothing);
      expect(find.text('视角中心'), findsNothing);
      expect(title('a', '我'), findsOneWidget);
      expect(title('b', '伴侣'), findsOneWidget);
      expect(title('kid', '孩子'), findsOneWidget);
    }

    checkViewer();
    expect(title('g', '妈妈'), findsOneWidget);
    await tapText(tester, '成员列表');
    expect(find.byKey(const ValueKey('family-graph')), findsNothing);
    await tester.tap(find.byTooltip('刷新关系'));
    await tester.pumpAndSettle();
    checkViewer();
    expect(title('g', '妈妈'), findsOneWidget);
    await tapText(tester, '小禾');
    expect(find.byType(TextField), findsNothing);
    expect(writes, 0);
    await tapText(tester, '云姨');
    await tester.enterText(find.byType(TextField), '外婆');
    await tapText(tester, '保存备注');
    expect(writes, 1);
    expect(title('g', '外婆'), findsOneWidget);
    expect(title('g', '云姨'), findsOneWidget);
    expect(find.text('登录人 · 小禾'), findsOneWidget);

    final view = tester.view;
    addTearDown(view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    view.physicalSize = const Size(320, 568);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tapText(tester, '关系图');
    expect(title('g', '外婆'), findsOneWidget);
    checkViewer();
    expect(title('g', '称呼 · 妈妈'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
