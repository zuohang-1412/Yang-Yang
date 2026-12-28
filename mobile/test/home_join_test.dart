import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'family_support.dart';

void main() {
  Response ok(Object data) =>
      Response.bytes(utf8.encode(jsonEncode(data)), 200);
  Future<void> open(
    WidgetTester tester,
    Future<Response> Function(Request) handler,
  ) async {
    await openFamily(tester, (req) async {
      if (req.method == 'POST' && req.url.path == '/v1/me/records/overview') {
        return ok({'todayTasks': 0, 'tasks': [], 'recent': []});
      }
      if (req.url.path == '/v1/me') {
        return ok({'nickname': '小禾', 'yangyangId': 'YY0000000001'});
      }
      if (req.url.path == '/v1/child-roles') return ok({'items': []});
      if (req.url.path == '/v1/families') {
        return ok({
          'items': [
            {
              'familyId': 'home',
              'name': '新家',
              'members': [],
              'children': [],
              'rosterVersion': 3,
            },
          ],
        });
      }
      return handler(req);
    }, entry: '孩子的档案');
    await tapText(tester, '绑定账号或沿用档案');
    await tapText(tester, '在另一个家沿用档案');
  }

  testWidgets('分别核对三项后只发送目标家、账号和邀请路径', (tester) async {
    var sent = 0;
    await open(tester, (req) async {
      if (req.method == 'GET') return ok({'items': [], 'choices': []});
      expect(jsonDecode(req.body), {
        'familyId': 'home',
        'rosterVersion': 3,
        'publicId': 'YY0000000002',
        'managed': true,
      });
      sent++;
      return ok({'status': 'invited'});
    });
    await tester.enterText(find.byType(TextField), 'YY0000000002');
    await tapText(tester, '请代管人选择原档案');
    await tapText(tester, '核对家庭和本人身份');
    await tapText(tester, '暂不建立亲属关系');
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认'))
          .onPressed,
      isNull,
    );
    expect(sent, 0);
    await tapText(tester, '不共享内容或代管权');
    await tapText(tester, '确认');
    expect(sent, 1);
  });
  testWidgets('返回前台时清除旧监护确认，不重放意见', (tester) async {
    final requests = <String>[];
    await open(tester, (req) async {
      requests.add('${req.method} ${req.url.path}');
      return ok({
        'choices': [],
        'items': [
          if (requests.length == 1)
            {
              'ref': 'ref',
              'title': '新家 · 小满',
              'role': 'guardian',
              'managed': true,
              'status': 'review',
              'canVote': true,
              'progress': '1/2',
            },
        ],
      });
    });
    await tapText(tester, '以监护人身份同意');
    expect(find.text('确认'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(requests, ['GET /v1/home-joins', 'GET /v1/home-joins']);
    expect(find.text('确认'), findsNothing);
    expect(find.textContaining('小满'), findsNothing);
  });
}
