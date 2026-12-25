import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  Response ok(Object data, [int status = 200]) =>
      Response.bytes(utf8.encode(jsonEncode(data)), status);
  const when = '2030-01-02T03:04:05Z';
  const names = {'childName': '小满', 'managerName': '阿江'};
  const pending = {
    ...names,
    'invitationId': 'old-123abc',
    'status': 'pending',
    'createdAt': when,
  };
  Map<String, dynamic> progress(List<String> stages) => {
    ...names,
    'sourceTail': '123ABC',
    'caseId': 'case-456def',
    'reason': 'unreachable',
    'version': stages.length,
    'status': stages.last,
    'history': [
      for (final status in stages) {'status': status, 'recordedAt': when},
    ],
  };
  Future<void> open(
    WidgetTester tester,
    Future<Response> Function(Request) handler, {
    bool granted = false,
    bool Function()? suspended,
  }) async {
    await openFamily(tester, (req) async {
      if (req.url.path == '/v1/me/records/overview') {
        return ok({'todayTasks': 0, 'tasks': [], 'recent': []});
      }
      if (req.url.path == '/v1/me') {
        return ok({'nickname': '知夏', 'yangyangId': 'YY0000000001'});
      }
      if (req.url.path == '/v1/child-roles') return ok({'items': []});
      if (req.url.path == '/v1/child-authorizations') {
        return ok({
          'suspended': [
            if (suspended?.call() ?? false)
              {
                ...names,
                'scope': 'joint_basic',
                'authorizationRef': 'sample-f1a2b3',
                'startsAt': when,
              },
          ],
          'items': [
            if (granted && !(suspended?.call() ?? false))
              {
                ...names,
                'childName': suspended == null ? '小苗' : '小满',
                'scope': 'joint_basic',
                'authorizationRef': 'sample-f1a2b3',
                'startsAt': when,
              },
          ],
        });
      }
      return handler(req);
    }, entry: '孩子的档案');
    await tapText(tester, '授权与复核');
  }

  testWidgets('撤回仅提交选中授权，受理后显示暂停且不能重复提交', (tester) async {
    var sent = 0;
    final result = {
      ...progress(['submitted']),
      'reason': 'withdrawal',
      'sourceTail': 'F1A2B3',
    };
    await open(
      tester,
      (req) async {
        if (req.method == 'GET') {
          return ok({
            'proposals': [],
            'cases': [if (sent > 0) result],
          });
        }
        expect(req.url.path, '/v1/child-reviews/withdrawals');
        final body = jsonDecode(req.body) as Map;
        expect(body['authorizationRef'], 'sample-f1a2b3');
        expect(body['requestId'], isNotEmpty);
        expect(body.length, 2);
        sent++;
        return ok(result);
      },
      granted: true,
      suspended: () => sent > 0,
    );
    await tapText(tester, '申请撤回');
    expect(find.textContaining('立即暂停'), findsOneWidget);
    await tapText(tester, '取消');
    expect(sent, 0);
    await tapText(tester, '申请撤回');
    await tapText(tester, '确认申请撤回');
    expect(sent, 1);
    expect(find.text('申请撤回'), findsNothing);
    expect(find.text('复核中暂停的共同代管'), findsOneWidget);
    expect(find.text('原授权尾号 F1A2B3'), findsOneWidget);
  });

  testWidgets('资格变化后只能申请资格复核，取消后不提交', (tester) async {
    await open(tester, (req) async {
      expect(req.method, 'GET');
      return ok({
        'proposals': [
          {...pending, 'status': 'stale'},
        ],
        'cases': [],
      });
    });
    expect(find.textContaining('需重新核验'), findsOneWidget);
    expect(find.text('联系不上必要参与人'), findsNothing);
    expect(find.text('复核拒绝结果'), findsNothing);
    await tapText(tester, '监护资格存疑');
    expect(find.textContaining('123ABC'), findsWidgets);
    await tapText(tester, '取消');
  });

  testWidgets('核对已生效范围，复核只针对本次申请，取消不提交', (tester) async {
    var sent = 0;
    await open(tester, (req) async {
      expect(req.url.path, '/v1/child-reviews');
      if (req.method == 'GET') {
        return ok({
          'proposals': [if (sent == 0) pending],
          'cases': [
            if (sent > 0) progress(['submitted']),
          ],
        });
      }
      final body = jsonDecode(req.body) as Map;
      expect(body['reason'], 'unreachable');
      expect(body['invitationId'], 'old-123abc');
      expect(body['requestId'], isNotEmpty);
      expect(body.length, 3);
      sent++;
      return ok(progress(['submitted']));
    }, granted: true);
    expect(find.text('小苗 · 阿江'), findsOneWidget);
    expect(find.textContaining('维护基础资料'), findsWidgets);
    expect(find.textContaining('授权尾号 F1A2B3'), findsOneWidget);
    await tapText(tester, '联系不上必要参与人');
    expect(find.textContaining('123ABC'), findsWidgets);
    await tapText(tester, '取消');
    expect(sent, 0);
    await tapText(tester, '联系不上必要参与人');
    await tapText(tester, '确认申请复核');
    expect(sent, 1);
    expect(find.textContaining('等待人工复核'), findsWidgets);
    expect(find.text('小苗 · 阿江'), findsOneWidget);
    expect(find.text('联系不上必要参与人'), findsNothing);
  });

  testWidgets('按当前步骤补正、申诉，显示进度和结案记录', (tester) async {
    final stages = ['submitted', 'needs_info'];
    await open(tester, (req) async {
      if (req.method == 'GET') {
        return ok({
          'proposals': [],
          'cases': [progress(stages)],
        });
      }
      expect(req.url.path, '/v1/child-reviews/actions');
      final body = jsonDecode(req.body) as Map;
      expect(body['action'], stages.length == 2 ? 'supplement' : 'appeal');
      expect(body['version'], stages.length);
      expect(body['caseId'], 'case-456def');
      expect(body.length, 4);
      stages.add(stages.length == 2 ? 'supplemented' : 'appealed');
      return ok(progress(stages));
    });
    expect(find.text('发起申诉'), findsNothing);
    await tapText(tester, '补正资料');
    await tapText(tester, '确认模拟补正');
    expect(find.textContaining('已补正'), findsWidgets);
    stages.add('returned');
    await tester.tap(find.byTooltip('刷新授权与复核'));
    await tester.pumpAndSettle();
    await tapText(tester, '发起申诉');
    await tapText(tester, '确认申诉');
    expect(find.textContaining('已申诉'), findsWidgets);
    stages.add('closed');
    await tester.tap(find.byTooltip('刷新授权与复核'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已结案'), findsWidgets);
    expect(find.text('发起申诉'), findsNothing);
    await tapText(tester, '查看处理记录');
    expect(find.textContaining('已补正'), findsOneWidget);
  });

  testWidgets('其他人只能看到争议已暂停，资格变化后移除旧内容', (tester) async {
    var revoked = false;
    await open(tester, (req) async {
      expect(req.method, 'GET');
      return ok({
        'proposals': [
          if (!revoked) {...pending, 'status': 'paused'},
        ],
        'cases': [],
      });
    });
    expect(find.textContaining('变更已暂停'), findsOneWidget);
    expect(find.text('查看处理记录'), findsNothing);
    expect(find.text('联系不上必要参与人'), findsNothing);
    revoked = true;
    await tester.tap(find.byTooltip('刷新授权与复核'));
    await tester.pumpAndSettle();
    expect(find.textContaining('阿江'), findsNothing);
  });

  testWidgets('切回应用后资格失效，旧复核确认框和资料都消失', (tester) async {
    var reads = 0;
    final methods = <String>[];
    await open(tester, (req) async {
      methods.add(req.method);
      return ok({
        'proposals': [if (++reads == 1) pending],
        'cases': [],
      });
    });
    await tapText(tester, '监护资格存疑');
    expect(find.text('确认申请复核'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(methods, ['GET', 'GET']);
    expect(reads, 2);
    expect(find.text('确认申请复核'), findsNothing);
    expect(find.textContaining('小满'), findsNothing);
    expect(find.text('授权与复核'), findsOneWidget);
  });

  testWidgets('恢复前台时已有查询未返回，丢弃旧结果后只读重查', (tester) async {
    var reads = 0;
    final methods = <String>[];
    final delayed = Completer<Response>();
    await open(tester, (req) async {
      methods.add(req.method);
      if (++reads == 2) return delayed.future;
      return ok({'proposals': [], 'cases': []});
    });
    await tester.tap(find.byTooltip('刷新授权与复核'));
    await tester.pump();
    expect(reads, 2);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    delayed.complete(
      ok({
        'proposals': [pending],
        'cases': [],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('小满'), findsNothing);
    expect(methods, ['GET', 'GET', 'GET']);
    expect(reads, 3);
  });

  testWidgets('申请已发出时离开应用，返回只查询结果，不重复申请', (tester) async {
    final methods = <String>[];
    final response = Completer<Response>();
    await open(tester, (req) async {
      methods.add(req.method);
      if (req.method == 'POST') return response.future;
      return ok({
        'proposals': [if (!response.isCompleted) pending],
        'cases': [
          if (response.isCompleted) progress(['submitted']),
        ],
      });
    });
    await tapText(tester, '联系不上必要参与人');
    await tester.tap(find.text('确认申请复核'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(methods, ['GET', 'POST']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(methods, ['GET', 'POST']);
    response.complete(ok(progress(['submitted'])));
    await tester.pumpAndSettle();
    expect(methods, ['GET', 'POST', 'GET']);
    expect(find.textContaining('等待人工复核'), findsOneWidget);
    expect(find.text('确认申请复核'), findsNothing);
  });

  testWidgets('提交未返回时不重发，刷新后只展示服务端新状态', (tester) async {
    var attempts = 0;
    await open(tester, (req) async {
      if (req.method == 'GET') {
        return ok({
          'proposals': [
            if (attempts == 0) {...pending, 'status': 'declined'},
          ],
          'cases': [
            if (attempts > 0) progress(['submitted']),
          ],
        });
      }
      expect(jsonDecode(req.body)['reason'], 'declined');
      attempts++;
      throw ClientException('offline');
    });
    await tapText(tester, '复核拒绝结果');
    await tapText(tester, '确认申请复核');
    expect(find.textContaining('请刷新核对'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新授权与复核'));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.textContaining('等待人工复核'), findsWidgets);
  });
}
