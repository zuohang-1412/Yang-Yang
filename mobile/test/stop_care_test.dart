import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  Response ok(Object value) =>
      Response.bytes(utf8.encode(jsonEncode(value)), 200);
  final start = DateTime.now().toUtc().subtract(const Duration(minutes: 2));

  var disconnected = false;
  Future<void> open(
    WidgetTester tester, {
    bool owner = false,
    required String Function() state,
    void Function()? onRevoke,
    Response Function(Map<String, dynamic>)? submit,
  }) async {
    Map<String, dynamic> grant() => {
      'grantId': 'original',
      'direction': owner ? 'sent' : 'received',
      'familyName': '小家',
      'childName': '豆豆',
      'senderName': '小禾',
      'invitationTail': 'ABC123',
      'recipientName': '云姨',
      'role': 'maternal_grandmother',
      'category': 'sleep',
      'access': 'record',
      'startsAt': start.toIso8601String(),
      'endsAt': start.add(const Duration(hours: 2)).toIso8601String(),
      'status': state(),
      'revokedAt': state() == 'revoked'
          ? DateTime.now().toUtc().toIso8601String()
          : '',
    };
    await openFamily(tester, (request) async {
      switch (request.url.path) {
        case '/v1/me':
          return ok({
            'nickname': owner ? '小禾' : '云姨',
            'yangyangId': owner ? 'YY0000000001' : 'YY0000000003',
          });
        case '/v1/care-options':
          return ok({'items': []});
        case '/v1/care-grants':
          if (disconnected) throw ClientException('offline');
          return ok({
            'items': [grant()],
          });
        case '/v1/care-grants/revocations':
          expect(owner, isTrue);
          expect(jsonDecode(request.body), {'grantId': 'original'});
          onRevoke!();
          return ok(grant());
        case '/v1/care-views':
          expect(state(), 'accepted');
          return ok({'category': 'sleep', 'samples': []});
        case '/v1/care-samples':
          return submit!(jsonDecode(request.body));
        default:
          throw StateError(request.url.path);
      }
    }, entry: '照护权限');
  }

  testWidgets('撤销前先核对，取消不更改授权，成功后显示撤销时间', (tester) async {
    var state = 'accepted';
    await open(
      tester,
      owner: true,
      state: () => state,
      onRevoke: () => state = 'revoked',
    );
    await tapText(tester, '撤销照护');
    await tapText(tester, '取消');
    expect(state, 'accepted');
    await tapText(tester, '撤销照护');
    await tapText(tester, '确认撤销');
    expect(find.textContaining('已撤销'), findsOneWidget);
    expect(find.textContaining('撤销时间'), findsOneWidget);
    expect(find.text('查看照护示例'), findsNothing);
  });

  testWidgets('另一台设备撤销后清除已经打开的示例及代记入口', (tester) async {
    var state = 'accepted';
    await open(tester, state: () => state);
    expect(find.text('撤销照护'), findsNothing);
    await tapText(tester, '查看照护示例');
    expect(find.text('代记一次午睡'), findsOneWidget);
    state = 'revoked';
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.textContaining('已撤销'), findsOneWidget);
    expect(find.text('代记一次午睡'), findsNothing);
    expect(find.textContaining('午睡 40'), findsNothing);
  });

  testWidgets('离线重开从本机授权暂存，重开后撤权零提交', (tester) async {
    var state = 'accepted';
    var writes = 0;
    await open(
      tester,
      state: () => state,
      submit: (data) {
        writes++;
        return ok({});
      },
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    disconnected = true;
    await tapText(tester, '照护权限');
    await tapText(tester, '暂存睡眠 · 小家 · 豆豆 · ABC123');
    expect(find.textContaining('待核验草稿'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tapText(tester, '照护权限');
    expect(find.textContaining('待核验草稿'), findsOneWidget);
    disconnected = false;
    state = 'revoked';
    await tapText(tester, '核对后补交');
    expect(writes, 0);
    expect(find.textContaining('未补交'), findsOneWidget);
  });
  for (final result in ['revoked', 'expired', 'accepted']) {
    testWidgets('离线补交先核对原授权 $result ，只在仍有效时复用请求号', (tester) async {
      var state = 'accepted';
      final writes = <Map<String, dynamic>>[];
      await open(
        tester,
        state: () => state,
        submit: (body) {
          writes.add(body);
          if (writes.length == 1) throw ClientException('offline');
          return ok({
            'childName': '豆豆',
            'category': 'sleep',
            'authorName': '云姨',
            'recordedAt': start.toIso8601String(),
          });
        },
      );
      await tapText(tester, '查看照护示例');
      await tapText(tester, '代记一次午睡');
      expect(writes, hasLength(1));
      expect(find.textContaining('午睡 40'), findsNothing);
      state = result;
      await tapText(tester, '核对后补交');
      expect(find.text('核对后补交'), findsNothing);
      if (result == 'accepted') {
        expect(writes, hasLength(2));
        expect(writes.first, writes.last);
        expect(writes.first['occurredMs'], isPositive);
      } else {
        expect(writes, hasLength(1));
        expect(find.textContaining('未补交'), findsOneWidget);
      }
    });
  }
}
