import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/daily_plan.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/plan.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('编辑中换号立即关闭旧表单，同账号重登也不恢复草稿', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    const owner = 'YY0000000003';
    final client = MockClient(
      (r) async =>
          http.Response(jsonEncode({'eligible': true, 'owner': owner}), 200),
    );
    addTearDown(client.close);
    final repo = IdentityRepository(
      ApiClient(Transport(client)),
      const FlutterSecureStorage(),
    );
    Future<void> login(String id, String token) async {
      await repo.saveSession(
        SignIn(
          token: token,
          profile: Profile(yangyangId: id, nickname: '虚构'),
          created: false,
        ),
      );
    }

    await login(owner, 'before');
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PlanEntry(owner, repo))),
    );
    for (final label in ['小家 · 运动', '我已成年，查看本人计划', '手动安排一天', '瑜伽']) {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }
    await t.enterText(find.byType(TextField), '35');
    await login('YY0000000004', 'different');
    await t.pumpAndSettle();
    expect(find.text('瑜伽'), findsNothing);
    expect(find.text('账号已切换，请返回。'), findsOneWidget);
    await login(owner, 'after');
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(await repo.dailyPlans(owner), isNull);
  });
  test('自然日、分钟、改期冲突与跨年', () {
    final now = DateTime(2028, 2, 28, 23, 59);
    DailyPlan day(String date) => DailyPlan(date, '散步', 1439, 1);
    for (final date in [
      '2027-02-29',
      '2028-02-30',
      '2028-2-1',
      '2028-13-01',
      '2028-02-27',
    ]) {
      expect(
        () => revisePlans(null, null, day(date), now),
        throwsFormatException,
      );
    }
    for (final pair in [(-1, 1), (1440, 1), (0, 0), (1439, 2), (0, 1441)]) {
      expect(
        () => DailyPlan('2028-02-29', '拉伸', pair.$1, pair.$2),
        throwsFormatException,
      );
    }
    expect(DailyPlan('2028-02-29', '拉伸', 0, 1440).summary, contains('24:00'));
    var raw = revisePlans(null, null, day('2028-02-29'), now);
    raw = revisePlans(raw, '2028-02-29', day('2028-03-01'), now);
    expect(decodePlans(raw).keys, ['2028-03-01']);
    raw = revisePlans(raw, null, day('2028-12-31'), now);
    expect(
      () => revisePlans(raw, '2028-12-31', day('2028-03-01'), now),
      throwsStateError,
    );
    raw = revisePlans(raw, '2028-12-31', day('2029-01-01'), now);
    expect(decodePlans(raw).keys, ['2028-03-01', '2029-01-01']);
  });
  test('两个账号独立，重登、非成人、离线、重连拒绝和旧编辑', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const a = 'YY0000000001', b = 'YY0000000002';
    var who = a, mode = 'ok';
    final client = MockClient((r) async {
      expect(r.method, 'GET');
      expect(r.body, isEmpty);
      expect(r.url.path, endsWith('chat-eligibility'));
      if (mode == 'offline') throw http.ClientException('offline');
      if (mode == 'deny') {
        return http.Response('{"code":"sign_in_required"}', 401);
      }
      return http.Response(
        jsonEncode({'eligible': mode != 'child', 'owner': who}),
        200,
      );
    });
    addTearDown(client.close);
    final repo = IdentityRepository(
      ApiClient(Transport(client)),
      const FlutterSecureStorage(),
    );
    Future<void> login(String id, String token) async {
      who = id;
      await repo.saveSession(
        SignIn(
          token: token,
          profile: Profile(yangyangId: id, nickname: '虚构'),
          created: false,
        ),
      );
    }

    final denied = throwsA(isA<ApiFailure>());
    final now = DateTime.now();
    final today = planDay(now);
    final tomorrow = planDay(DateTime(now.year, now.month, now.day + 1));
    final walk = DailyPlan(today, '散步', 480, 20);
    await login(b, 'initial');
    final other = await repo.dailyPlans(
      b,
      save: DailyPlan(today, '骑行', 540, 30),
    );
    await login(a, 'first');
    mode = 'offline';
    await expectLater(repo.dailyPlans(a), denied);
    mode = 'ok';
    final first = await repo.dailyPlans(a, save: walk);
    mode = 'offline';
    await expectLater(repo.dailyPlans(a, save: walk), throwsStateError);
    final next = await repo.dailyPlans(
      a,
      original: today,
      save: DailyPlan(tomorrow, '拉伸', 500, 25),
      expected: first,
    );
    expect(decodePlans(next).keys, [tomorrow]);
    await login(b, 'other');
    await expectLater(repo.dailyPlans(a, save: walk, expected: next), denied);
    await expectLater(repo.dailyPlans(b), denied);
    mode = 'ok';
    expect(await repo.dailyPlans(b), other);
    await login(a, 'again');
    mode = 'offline';
    await expectLater(repo.dailyPlans(a), denied);
    for (final refusal in ['child', 'deny']) {
      mode = 'ok';
      expect(await repo.dailyPlans(a), next);
      mode = refusal;
      await expectLater(repo.dailyPlans(a, save: walk, expected: next), denied);
      mode = 'offline';
      await expectLater(repo.dailyPlans(a), denied);
    }
    mode = 'ok';
    await login(b, 'other2');
    expect(await repo.dailyPlans(b), other);
  });
}
