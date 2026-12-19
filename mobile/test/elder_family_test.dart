import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  testWidgets('长辈登录后只展示获确认的称呼与邀请人，不提供家庭管理入口', (tester) async {
    const me = {'nickname': '云姨', 'yangyangId': 'YY0000000003'};
    const sender = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
    Response ok(Object obj) =>
        Response.bytes(utf8.encode(jsonEncode(obj)), 200);
    await openFamily(tester, (request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      switch (request.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/partner-invitations':
          return ok({'items': [], 'history': []});
        case '/v1/families':
          return ok({'items': []});
        case '/v1/elder-invitations':
          return ok({
            'items': [
              {
                'invitationId': 'elder',
                'direction': 'received',
                'other': sender,
                'role': 'maternal_grandmother',
                'childName': '豆豆',
                'familyName': '我们的小家',
                'status': 'accepted',
                'expiresAt': '2030-01-01T00:00:00Z',
              },
            ],
          });
        case '/v1/elder-families':
          return ok({
            'items': [
              {
                'familyName': '我们的小家',
                'ties': [
                  {
                    'childName': '豆豆',
                    'role': 'maternal_grandmother',
                    'invitationTail': 'ABC123',
                    'inviterNickname': '小禾',
                  },
                  {
                    'childName': '暖暖',
                    'role': 'maternal_grandmother',
                    'invitationTail': 'ABC123',
                    'inviterNickname': '阿远',
                  },
                ],
              },
            ],
          });
        default:
          throw StateError(request.url.path);
      }
    });
    expect(find.text('我们的小家'), findsOneWidget);
    expect(find.text('我是豆豆的姥姥'), findsOneWidget);
    expect(find.text('我是暖暖的姥姥'), findsOneWidget);
    expect(find.text('邀请人 · 小禾'), findsOneWidget);
    expect(find.text('邀请人 · 阿远'), findsOneWidget);
    expect(find.textContaining('另行授权'), findsOneWidget);
    expect(find.textContaining('位成员'), findsNothing);
    expect(find.textContaining('YY0000000001'), findsNothing);
    for (final label in ['添加孩子', '邀请长辈', '确认亲子关系', '查看长辈邀请', '共同代管']) {
      expect(find.text(label), findsNothing);
    }
  });
}
