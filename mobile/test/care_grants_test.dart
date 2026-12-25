import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'family_support.dart';

void main() {
  Response ok(Object data) =>
      Response.bytes(utf8.encode(jsonEncode(data)), 200);
  const me = {'nickname': '小禾', 'yangyangId': 'YY0000000001'};
  final begin = DateTime.now().toUtc().subtract(const Duration(minutes: 3));
  final end = begin.add(const Duration(hours: 2));
  final grant = {
    'grantId': 'grant',
    'direction': 'received',
    'childName': '豆豆',
    'familyName': '我们的小家',
    'senderName': '小禾',
    'invitationTail': 'ABC123',
    'recipientName': '云姨',
    'role': 'maternal_grandmother',
    'category': 'sleep',
    'access': 'record',
    'startsAt': begin.toIso8601String(),
    'endsAt': end.toIso8601String(),
    'status': 'pending',
    'revokedAt': '',
  };
  testWidgets('小禾单独邀请姥姥照护，预览后才发送，默认仅查看', (tester) async {
    final sent = <Map<String, dynamic>>[];
    await openFamily(tester, (request) async {
      switch (request.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/care-options':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'familyName': '我们的小家',
                'rosterVersion': 7,
                'childRef': 'c',
                'childName': '豆豆',
                'childNumber': 1,
                'recipients': [
                  {
                    'memberRef': 'g',
                    'invitationTail': 'ABC123',
                    'yangyangId': 'YY0000000003',
                    'nickname': '云姨',
                    'role': 'maternal_grandmother',
                  },
                ],
              },
            ],
          });
        case '/v1/care-grants':
          if (request.method == 'GET') return ok({'items': sent});
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['access'], 'record');
          expect(body['category'], 'sleep');
          expect(body['childRef'], 'c');
          expect(body['recipientRef'], 'g');
          expect(body['familyId'], 'home');
          expect(body['rosterVersion'], 7);
          expect(body['requestId'], isNotEmpty);
          expect(
            DateTime.parse(body['endsAt'])
                .difference(DateTime.parse(body['startsAt'])),
            const Duration(hours: 2),
          );
          expect(body.containsKey('author'), isFalse);
          sent.add({...grant, 'direction': 'sent'});
          return ok(sent.single);
        default:
          throw StateError(request.url.path);
      }
    }, entry: '照护权限');
    await tapText(tester, '为豆豆安排照护');
    await tapText(tester, '云姨 · 姥姥');
    for (final choice in ['睡眠', '仅查看']) {
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, choice))
            .selected,
        isTrue,
      );
    }
    await tapText(tester, '查看和代记');
    await tapText(tester, '2 小时');
    await tapText(tester, '预览照护范围');
    expect(sent, isEmpty);
    expect(find.textContaining('YY0000000003'), findsOneWidget);
    expect(find.textContaining('豆豆的睡眠'), findsOneWidget);
    await tapText(tester, '发送照护邀请');
    expect(sent, hasLength(1));
    expect(find.textContaining('等待对方接受'), findsOneWidget);
  });

  for (final reason in ['到期', '撤权', '切家', '换号']) {
    final expired = reason == '到期';
    testWidgets('打开清单后$reason不留摘要与数目', (tester) async {
      var revoked = false;
      final expires = DateTime.now().toUtc().add(
        Duration(seconds: expired ? 4 : 90),
      );
      await openFamily(tester, (request) async {
        switch (request.url.path) {
          case '/v1/me':
            return ok(me);
          case '/v1/care-options':
            return ok({'items': []});
          case '/v1/care-grants':
            return ok({
              'items': [
                if (!revoked)
                  {
                    ...grant,
                    'endsAt': expires.toIso8601String(),
                    'status': 'accepted',
                  },
              ],
            });
          case '/v1/care-checklist':
            expect(jsonDecode(request.body), {'grantId': 'grant'});
            if (revoked) return Response('{"code":"care_inactive"}', 409);
            return ok({
              'sent': true,
              'version': 1,
              'items': [
                for (final todo in [false, true])
                  {
                    'key': todo ? 'wake' : 'sleep',
                    'occurred': begin.toIso8601String(),
                    'detail': todo ? '是否已醒' : '虚构记录人',
                    'todo': todo,
                    'selected': true,
                  },
              ],
            });
          default:
            throw StateError(request.url.path);
        }
      }, entry: '照护权限');
      await tapText(tester, '筛选交班清单');
      expect(find.text('实记 · 1 条'), findsOneWidget);
      expect(find.text('待办 · 1 项'), findsOneWidget);
      await tapText(tester, '回查最近原记录');
      expect(find.textContaining('原记录 · 虚构记录人'), findsOneWidget);
      revoked = reason == '撤权';
      if (reason == '切家') IdentityRepository.receiptScope.value++;
      if (reason == '换号') IdentityRepository.sessionRevision.value++;
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('请返回重新核对授权'), findsOneWidget);
      for (final label in ['本机整理', '原记录 ·', '待办 ·', '实记 ·', '虚构记录人', '是否已醒']) {
        expect(find.textContaining(label), findsNothing);
      }
    });
  }

  for (final reason in ['切家', '换号', '到期']) {
    testWidgets('临时照护打开睡眠记录后$reason隐藏实记', (t) async {
      final expires = DateTime.now().toUtc().add(
        Duration(seconds: reason == '到期' ? 4 : 90),
      );
      await openFamily(t, (r) async {
        switch (r.url.path) {
          case '/v1/me':
            return ok(me);
          case '/v1/care-options':
            return ok({'items': []});
          case '/v1/care-grants':
            return ok({
              'items': [
                {
                  ...grant,
                  'status': 'accepted',
                  'role': 'temporary',
                  'endsAt': expires.toIso8601String(),
                },
              ],
            });
          case '/v1/sleep-current':
            return ok({
              'items': [
                {
                  'sleepId': 'abc',
                  'author': '午睡署名',
                  'occurred': begin.toIso8601String(),
                },
              ],
              'history': [],
              'conflict': false,
            });
          default:
            throw StateError(r.url.path);
        }
      }, entry: '照护权限');
      expect(find.text('筛选交班清单'), findsNothing);
      await tapText(t, '睡眠记录');
      expect(find.textContaining('午睡署名'), findsOneWidget);
      if (reason == '切家') IdentityRepository.receiptScope.value++;
      if (reason == '换号') IdentityRepository.sessionRevision.value++;
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(find.textContaining('午睡署名'), findsNothing);
      expect(find.text('记录醒来'), findsNothing);
    });
  }

  testWidgets('进入后台后迟到的确认码不可重新显示', (t) async {
    final pending = Completer<Response>();
    var submitted = false;
    await openFamily(t, (r) async {
      switch (r.url.path) {
        case '/v1/me':
          return ok(me);
        case '/v1/care-options':
        case '/v1/care-grants':
          return ok({'items': []});
        case '/v1/managed-children':
          return ok({
            'items': [
              {
                'familyId': 'home',
                'familyName': '我们的小家',
                'rosterVersion': 1,
                'childRef': 'child',
                'childName': '豆豆',
                'childNumber': 1,
                'authorizationRef': 'ref',
                'storyRef': 's',
              },
            ],
          });
        case '/v1/temporary-care':
          submitted = true;
          final data = jsonDecode(r.body);
          expect(
            data['historyMs'],
            DateTime.parse(data['startsAt']).millisecondsSinceEpoch,
          );
          return pending.future;
        default:
          throw StateError(r.url.path);
      }
    }, entry: '照护权限');
    await tapText(t, '临时照护');
    await t.enterText(find.byType(TextField).last, 'YY0000000003');
    await tapText(t, '我们的小家 · 档案 1 · 豆豆');
    await tapText(t, '照护者 · 临时照护');
    expect(find.text('指定可回看日期'), findsOneWidget);
    await tapText(t, '预览照护范围');
    await tapText(t, '发送照护邀请');
    expect(submitted, isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    pending.complete(
      ok({
        'invitation': grant,
        'code': 'ABCDEF123456',
        'expiresAt': end.toIso8601String(),
      }),
    );
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('ABCDEF123456'), findsNothing);
  });

  for (final access in ['record', 'view']) {
    testWidgets('明确接受后按 $access 权限核对睡眠，客户端不指定作者', (tester) async {
      var state = 'pending';
      final samples = <Map<String, dynamic>>[];
      await openFamily(tester, (request) async {
        final invitation = {...grant, 'access': access, 'status': state};
        switch (request.url.path) {
          case '/v1/me':
            return ok({'nickname': '云姨', 'yangyangId': 'YY0000000003'});
          case '/v1/care-options':
            return ok({'items': []});
          case '/v1/care-grants':
            return ok({
              'items': [invitation],
            });
          case '/v1/care-grants/decisions':
            expect(jsonDecode(request.body), {
              'grantId': 'grant',
              'decision': 'accept',
            });
            state = 'accepted';
            return ok({...invitation, 'status': state});
          case '/v1/care-views':
            expect(state, 'accepted');
            expect(jsonDecode(request.body), {
              'grantId': 'grant',
              'category': 'sleep',
            });
            return ok({'category': 'sleep', 'samples': samples});
          case '/v1/care-samples':
            expect(access, 'record');
            expect(
              (jsonDecode(request.body) as Map).keys,
              unorderedEquals([
                'grantId',
                'category',
                'requestId',
                'occurredMs',
              ]),
            );
            samples.add({
              'childName': '豆豆',
              'category': 'sleep',
              'authorName': '云姨',
              'recordedAt': begin.toIso8601String(),
            });
            return ok(samples.single);
          default:
            throw StateError(request.url.path);
        }
      }, entry: '照护权限');
      expect(find.text('代记一次午睡'), findsNothing);
      await tapText(tester, '接受照护');
      expect(state, 'pending');
      await tapText(tester, '确认接受');
      await tapText(tester, '查看照护示例');
      if (access == 'view') {
        expect(find.text('代记一次午睡'), findsNothing);
      } else {
        await tapText(tester, '代记一次午睡');
        expect(find.textContaining('记录人 · 云姨'), findsOneWidget);
        expect(samples, hasLength(1));
      }
    });
  }
}
