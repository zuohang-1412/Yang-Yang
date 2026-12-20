import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  testWidgets('回到前台后核对最新资格，移除不能再查的档案', (tester) async {
    var reads = 0;
    await openFamily(tester, (req) async {
      if (req.url.path == '/v1/me') {
        return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
      }
      if (req.url.path != '/v1/child-roles') throw StateError(req.url.path);
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              if (++reads == 1)
                {
                  'childName': '小满',
                  'canConfirmAsGuardian': true,
                  'guardians': [
                    {'nickname': '知夏', 'isMe': true},
                  ],
                  'managers': [],
                },
            ],
          }),
        ),
        200,
      );
    }, entry: '孩子的档案');
    expect(find.text('小满'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('小满'), findsNothing);
    expect(reads, 2);
  });

  testWidgets('按孩子显示资格，刷新后移除不再可见的档案', (tester) async {
    var calls = 0;
    await openFamily(tester, (request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      if (request.url.path == '/v1/me') {
        return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
      }
      expect(request.url.path, '/v1/child-roles');
      expect(request.method, 'GET');
      calls++;
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'items': [
              if (calls == 1) ...[
                {
                  'childName': '豆豆',
                  'canConfirmAsGuardian': false,
                  'guardians': [
                    {'nickname': '阿远', 'isMe': false},
                  ],
                  'managers': [
                    {'nickname': '小禾', 'isMe': true, 'role': 'primary'},
                  ],
                },
                {
                  'childName': '暖暖',
                  'canConfirmAsGuardian': true,
                  'guardians': [
                    {'nickname': '小禾', 'isMe': true},
                  ],
                  'managers': [
                    {'nickname': '阿远', 'isMe': false, 'role': 'joint'},
                  ],
                },
              ],
            ],
          }),
        ),
        200,
      );
    }, entry: '孩子的档案');
    expect(find.text('豆豆'), findsOneWidget);
    expect(find.text('暖暖'), findsOneWidget);
    expect(find.text('有效监护人'), findsNWidgets(2));
    expect(find.text('日常代管人'), findsNWidgets(2));
    expect(find.textContaining('主要代管'), findsOneWidget);
    expect(find.textContaining('共同代管'), findsOneWidget);
    expect(find.text('你可以参与重大变更的确认'), findsOneWidget);
    expect(find.text('你没有这份档案的监护确认资格'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新孩子档案'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('豆豆'), findsNothing);
    expect(find.text('暖暖'), findsNothing);
    expect(find.text('暂无可查看的孩子档案'), findsOneWidget);
  });
}
