import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  testWidgets('只按完整 ID 核对，对方信息和新建意图经确认才发送', (tester) async {
    var lookups = 0;
    var sends = 0;
    await openFamily(tester, (request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      switch (request.url.path) {
        case '/v1/me':
          return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
        case '/v1/families':
          return Response('{"items":[]}', 200);
        case '/v1/partner-candidates':
          lookups++;
          return Response('{"nickname":"B","yangyangId":"YY0000000002"}', 200);
        case '/v1/elder-invitations':
          return Response('{"items":[]}', 200);
        case '/v1/elder-families':
          return Response('{"items":[]}', 200);
        case '/v1/partner-invitations':
          if (request.method == 'GET') {
            return Response('{"items":[],"history":[]}', 200);
          }
          sends++;
          expect(request.body, contains('"intent":"new_family"'));
          expect(request.body, contains('"yangyangId":"YY0000000002"'));
          return Response(
            '{"invitationId":"abc","partner":{"nickname":"B","yangyangId":"YY0000000002"},"direction":"sent","status":"pending","expiresAt":"2030-01-02T04:00:00Z","intent":"new_family"}',
            200,
          );
        default:
          throw StateError('unexpected request');
      }
    });
    expect(find.byType(TextField), findsNothing);
    await tapText(tester, '邀请伴侣');
    await tester.enterText(find.byType(TextField), 'YY000');
    await tapText(tester, '核对身份');
    expect(lookups, 0);
    await tester.enterText(find.byType(TextField), 'YY0000000002');
    await tapText(tester, '核对身份');
    expect(lookups, 1);
    expect(sends, 0);
    expect(find.text('B'), findsOneWidget);
    expect(find.textContaining('新建'), findsWidgets);
    await tapText(tester, '取消');
    expect(sends, 0);
    await tapText(tester, '核对身份');
    await tapText(tester, '确认发送');
    expect(sends, 1);
    expect(find.text('查看邀请'), findsOneWidget);
    await tapText(tester, '查看邀请');
    expect(find.text('接受并建家'), findsNothing);
    expect(find.text('等待B确认'), findsOneWidget);
    expect(find.text('撤回邀请'), findsOneWidget);
  });
}
