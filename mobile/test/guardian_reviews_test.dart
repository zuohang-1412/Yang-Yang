import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  Response ok(Object data, [int status = 200]) =>
      Response.bytes(utf8.encode(jsonEncode(data)), status);
  const reviewer = {'nickname': '小禾', 'isMe': true, 'approved': false};
  final request = {
    'invitationId': 'sample-abcdef',
    'childName': '豆豆',
    'kind': 'joint_basic',
    'senderName': '小禾',
    'recipientName': '阿远',
    'recipientAgreed': true,
    'canReview': true,
    'needsRecheck': false,
    'expiresAt': '2030-01-02T03:04:05Z',
    'reviewers': [
      reviewer,
      {'nickname': '阿远', 'isMe': false, 'approved': false},
    ],
  };
  Future<void> open(
    WidgetTester tester,
    Future<Response> Function(Request) handler,
  ) async {
    await openFamily(tester, (req) async {
      if (req.url.path == '/v1/me/records/overview' && req.method == 'POST') {
        return ok({'todayTasks': 0, 'tasks': [], 'recent': []});
      }
      if (req.url.path == '/v1/me') {
        return ok({'nickname': '小禾', 'yangyangId': 'YY0000000001'});
      }
      if (req.url.path == '/v1/child-roles') return ok({'items': []});
      return handler(req);
    }, entry: '孩子的档案');
    await tapText(tester, '重大变更');
  }

  testWidgets('受邀人接受不等于监护人同意，取消保留原申请，提交只代表本人', (tester) async {
    var sent = 0;
    await open(tester, (req) async {
      if (req.url.path == '/v1/guardian-reviews') {
        return ok({
          'items': [
            if (sent == 0)
              request
            else
              {
                ...request,
                'canReview': false,
                'reviewers': [
                  {...reviewer, 'approved': true},
                  {'nickname': '阿远', 'isMe': false, 'approved': false},
                ],
              },
          ],
        });
      }
      expect(req.url.path, '/v1/parent-invitations/decisions');
      expect(jsonDecode(req.body), {
        'invitationId': 'sample-abcdef',
        'decision': 'approve',
      });
      sent++;
      return ok({'invitationId': 'sample-abcdef', 'status': 'pending'});
    });
    expect(find.textContaining('受邀人已接受'), findsOneWidget);
    expect(find.textContaining('0 / 2'), findsOneWidget);
    await tapText(tester, '我同意');
    await tapText(tester, '取消');
    expect(sent, 0);
    await tapText(tester, '我同意');
    await tapText(tester, '确认同意');
    expect(sent, 1);
    expect(find.textContaining('1 / 2'), findsOneWidget);
    expect(find.text('我同意'), findsNothing);
    expect(find.textContaining('阿远 · 待确认'), findsOneWidget);
  });
  testWidgets('名单发生变化时隐藏提交入口，旧确认不能替代新一轮核对', (tester) async {
    var attempts = 0;
    await open(tester, (req) async {
      if (req.method == 'GET') {
        return ok({
          'items': [
            if (attempts == 0)
              request
            else
              {
                ...request,
                'canReview': false,
                'needsRecheck': true,
                'reviewers': [],
              },
          ],
        });
      }
      attempts++;
      return ok({'code': 'guardians_changed'}, 409);
    });
    await tapText(tester, '我同意');
    await tapText(tester, '确认同意');
    expect(attempts, 1);
    expect(find.textContaining('重新核对'), findsWidgets);
    expect(find.text('我同意'), findsNothing);
    expect(find.text('我不同意'), findsNothing);
  });
  testWidgets('唯一监护人明确反对时单独确认，不能默认同意', (tester) async {
    var sent = false;
    await open(tester, (req) async {
      if (req.method == 'GET') {
        return ok({
          'items': [
            if (!sent)
              {
                ...request,
                'reviewers': [reviewer],
              },
          ],
        });
      }
      expect(jsonDecode(req.body)['decision'], 'oppose');
      sent = true;
      return ok({'invitationId': 'sample-abcdef', 'status': 'declined'});
    });
    expect(find.textContaining('0 / 1'), findsOneWidget);
    await tapText(tester, '我不同意');
    expect(sent, isFalse);
    await tapText(tester, '确认不同意');
    expect(sent, isTrue);
    expect(find.textContaining('原有代管'), findsWidgets);
    expect(find.text('我同意'), findsNothing);
  });

  testWidgets('切回应用后不再有资格时，原监护确认框随名单关闭', (tester) async {
    var reads = 0;
    final methods = <String>[];
    await open(tester, (req) async {
      methods.add(req.method);
      return ok({
        'items': [if (++reads == 1) request],
      });
    });
    await tapText(tester, '我同意');
    expect(find.text('确认同意'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(methods, ['GET', 'GET']);
    expect(reads, 2);
    expect(find.textContaining('小禾邀请'), findsNothing);
    expect(find.text('确认同意'), findsNothing);
    expect(find.text('暂无待确认的重大变更。'), findsOneWidget);
  });

  testWidgets('提交断网时隐藏旧记录，刷新仅核对，不自动再提交', (tester) async {
    var attempts = 0;
    await open(tester, (req) async {
      if (req.method == 'GET') {
        return ok({
          'items': [if (attempts == 0) request],
        });
      }
      attempts++;
      throw ClientException('offline');
    });
    await tapText(tester, '我同意');
    await tapText(tester, '确认同意');
    expect(find.textContaining('联网刷新'), findsOneWidget);
    expect(find.textContaining('小禾邀请'), findsNothing);
    expect(find.text('我同意'), findsNothing);
    await tester.tap(find.byTooltip('刷新重大变更'));
    await tester.pumpAndSettle();
    expect(find.text('暂无待确认的重大变更。'), findsOneWidget);
    expect(attempts, 1);
  });
}
