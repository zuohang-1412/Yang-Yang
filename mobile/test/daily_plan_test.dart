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
  testWidgets('回顾跨午夜自动移窗，后台、拒绝和换号清除旧统计', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    const owner = 'YY0000000003';
    var allowed = true;
    final client = MockClient(
      (r) async =>
          http.Response(jsonEncode({'eligible': allowed, 'owner': owner}), 200),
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
    const store = FlutterSecureStorage();
    await repo.dailyPlans(
      owner,
      save: DailyPlan(planDay(DateTime.now()), '散步', 0, 20),
    );
    final key = (await store.readAll()).keys.singleWhere(
      (k) => k.endsWith('.plans'),
    );
    await store.write(
      key: key,
      value: '[["2026-12-25","组合训练",0,5,["complete",20,"本人感受"],[{"目标":"日常活动","可用时间":"5 分钟","器材":"无器材","经验":"有基础","排除项":"排除跳跃"},[["原地踏步",80,30],["左右移步",80,30],["站姿伸展",80,0]]]],["2026-12-31","拉伸",0,20,["partial",12,""]]]',
    );
    var now = DateTime(2026, 12, 31, 23, 59, 50);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PlanEntry(owner, repo, now: () => now)),
      ),
    );
    Future<void> tap(String label) async {
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('小家 · 运动');
    await tap('我已成年，查看本人计划');
    await tap('回顾七天进展');
    expect(find.text('七天实练 32 分钟'), findsOneWidget);
    now = DateTime(2027, 1, 1);
    await t.pump(const Duration(seconds: 10));
    expect(find.text('2026-12-26 至 2027-01-01'), findsOneWidget);
    expect(find.text('七天实练 12 分钟'), findsOneWidget);
    expect(find.text('上周 · 2026-12-19 至 2026-12-25'), findsOneWidget);
    expect(find.text('上周登记 1 次，实练 20 分钟，跳过 0 次'), findsOneWidget);
    Future<void> open(String label) async {
      await t.ensureVisible(find.text(label));
      await t.pumpAndSettle();
      await tap(label);
    }

    final before = await store.read(key: key);
    await open('回查上周记录');
    expect(find.text('本人感受'), findsNothing);
    await open('2026-12-25 · 组合训练');
    expect(find.textContaining('原地踏步 · 80 秒 · 间歇 30 秒'), findsOneWidget);
    expect(find.text('本人感受'), findsOneWidget);
    await open('回顾七天进展');
    expect(await store.read(key: key), before);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.textContaining('七天实练'), findsNothing);
    allowed = false;
    await tap('我已成年，查看本人计划');
    expect(find.textContaining('暂时无法打开'), findsOneWidget);
    expect(find.textContaining('拉伸'), findsNothing);
    expect(find.textContaining('七天实练'), findsNothing);
    allowed = true;
    await tap('我已成年，查看本人计划');
    await tap('回顾七天进展');
    expect(find.text('七天实练 12 分钟'), findsOneWidget);
    await login('YY0000000004', 'different');
    await t.pumpAndSettle();
    expect(find.textContaining('七天实练'), findsNothing);
    expect(find.textContaining('拉伸'), findsNothing);
    expect(find.text('账号已切换，请返回。'), findsOneWidget);
  });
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
  test('旧四字段跨午夜与闰日，重复、改期和分钟边界', () {
    const old = '[["2028-02-29","散步",1080,20],["2028-03-01","骑行",0,1]]';
    final midnight = DateTime(2028, 3, 1);
    final part = Training(Outcome.partial, 12, ' 轻松 ');
    const day = '2028-02-29';
    expect(totalMinutes(old), 0);
    expect(
      () => recordTraining(
        old,
        '2028-03-01',
        part,
        midnight.subtract(const Duration(seconds: 1)),
      ),
      throwsStateError,
    );
    expect(
      () => recordTraining(old, '2028-02-28', part, midnight),
      throwsStateError,
    );
    final saved = recordTraining(old, day, part, midnight);
    expect(recordTraining(saved, day, part, midnight), saved);
    expect(totalMinutes(saved), 12);
    expect(decodePlans(saved)[day]!.minutes, 20);
    expect(decodePlans(saved)[day]!.training!.note, '轻松');
    expect(
      () => revisePlans(
        saved,
        day,
        DailyPlan('2028-03-02', '瑜伽', 0, 5),
        midnight,
      ),
      throwsStateError,
    );
    final both = recordTraining(
      saved,
      '2028-03-01',
      Training(Outcome.complete, 1440, ''),
      midnight,
    );
    expect(totalMinutes(both), 1452);
    expect(
      totalMinutes(
        recordTraining(both, day, Training(Outcome.skipped, 0, ''), midnight),
      ),
      1440,
    );
    for (final n in [-1, 0, 1441]) {
      expect(() => Training(Outcome.partial, n, ''), throwsFormatException);
    }
    expect(() => Training(Outcome.skipped, 1, ''), throwsFormatException);
    expect(
      () => Training(Outcome.complete, 1, '感' * 201),
      throwsFormatException,
    );
    expect(
      () => decodePlans('[["2028-02-29","散步",0,20,null]]'),
      throwsFormatException,
    );
  });
  testWidgets('历史入口可补记更正，未来不可登记，过期编辑和儿童不可写', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    const owner = 'YY0000000005';
    var child = false;
    final client = MockClient((r) async {
      expect(r.body, isEmpty);
      expect(r.url.path, endsWith('chat-eligibility'));
      return http.Response(
        jsonEncode({'eligible': !child, 'owner': owner}),
        200,
      );
    });
    addTearDown(client.close);
    const store = FlutterSecureStorage();
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    await repo.saveSession(
      SignIn(
        token: 'test',
        profile: Profile(yangyangId: owner, nickname: '虚构'),
        created: false,
      ),
    );
    await repo.dailyPlans(
      owner,
      save: DailyPlan(planDay(DateTime.now()), '散步', 0, 20),
    );
    final key = (await store.readAll()).keys.singleWhere(
      (k) => k.endsWith('.plans'),
    );
    const legacy = '[["2020-01-01","散步",0,20],["2099-01-01","骑行",0,1]]';
    await store.write(key: key, value: legacy);
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: PlanEntry(owner, repo))),
    );
    Future<void> tap(String label) async {
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await tap('小家 · 运动');
    await tap('我已成年，查看本人计划');
    await tap('查看 2099-01-01 的计划');
    expect(find.text('登记实练'), findsNothing);
    await tap('查看 2020-01-01 的计划');
    expect(find.text('修改或改期'), findsNothing);
    await tap('登记实练');
    await tap('部分完成');
    await t.enterText(find.byType(TextField).first, '12');
    await t.enterText(find.byType(TextField).last, '轻松');
    await tap('保存实练');
    expect(find.text('累计实练 12 分钟'), findsOneWidget);
    final saved = await repo.dailyPlans(owner);
    Future<String?> skip(String? expected) => repo.dailyPlans(
      owner,
      original: '2020-01-01',
      training: Training(Outcome.skipped, 0, ''),
      expected: expected,
    );
    await expectLater(skip(legacy), throwsStateError);
    await tap('更正实练');
    await tap('跳过');
    await tap('保存实练');
    expect(find.text('累计实练 0 分钟'), findsOneWidget);
    await expectLater(skip(saved), throwsStateError);
    final current = await repo.dailyPlans(owner);
    child = true;
    await expectLater(skip(current), throwsA(isA<ApiFailure>()));
    expect(await store.read(key: key), current);
    child = false;
    await tap('更正实练');
    await t.enterText(find.byType(TextField).last, '私人草稿');
    await repo.saveSession(
      SignIn(
        token: 'other',
        profile: Profile(yangyangId: 'YY0000000006', nickname: '虚构乙'),
        created: false,
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('私人草稿'), findsNothing);
    expect(find.text('轻松'), findsNothing);
    expect(find.text('账号已切换，请返回。'), findsOneWidget);
    await expectLater(skip(current), throwsA(isA<ApiFailure>()));
    expect(await store.read(key: key), current);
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
