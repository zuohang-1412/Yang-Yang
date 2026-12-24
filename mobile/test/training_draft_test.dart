import 'dart:convert';

import 'package:yangyang/features/plan.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/training_draft.dart';
import 'package:yangyang/features/chat_service.dart';

void main() {
  const base = {
    '目标': '日常活动',
    '可用时间': '5 分钟',
    '器材': '无器材',
    '经验': '有基础',
    '排除项': '排除跳跃',
  };
  final request = TrainingRequest(base);
  const valid = '[300,[["原地踏步",80,30],["左右移步",80,30],["站姿伸展",80,0]]]';
  test('封闭选项，不接受额外资料', () {
    expect(() => TrainingRequest({...base, '备注': '感受'}), throwsFormatException);
    expect(
      () => TrainingRequest({...base, '目标': '个人记录'}),
      throwsFormatException,
    );
    expect(
      () => TrainingRequest({...base}..remove('经验')),
      throwsFormatException,
    );
  });
  test('所有选项组合均有符合整分钟和间歇的解', () {
    void visit(Map<String, String> current) {
      if (current.length < fields.length) {
        final key = fields.keys.elementAt(current.length);
        for (final value in fields[key]!) {
          visit({...current, key: value});
        }
        return;
      }
      final req = TrainingRequest(current);
      expect(sensitiveChat(req.prompt), false);
      final n = req.seconds ~/ 75;
      final rows = [
        for (int i = 0; i < n - 1; i++)
          [req.allowed[i % req.allowed.length], 60, 15],
        [req.allowed.first, 75, 0],
      ];
      expect(
        req.verify(jsonEncode([req.seconds, rows])),
        isNotNull,
        reason: req.prompt,
      );
    }

    visit({});
  });
  test('拒绝跳跃、器材、未知动作、额外文本和无法复核的时间', () {
    expect(request.verify(valid), contains('总时长 5 分钟'));
    for (final bad in [
      for (final name in ['哑铃弯举', '开合跳', '未知', '原地踏步加跳跃'])
        valid.replaceFirst('原地踏步', name),
      '$valid 另加一组',
      valid.replaceFirst('80,30', '80,30,"附注"'),
      valid.replaceFirst('300', '301'),
      valid.replaceFirst('80,30', '81,30'),
      valid.replaceFirst('80,30', '80,29'),
      valid.replaceFirst('80,0', '75,5'),
      valid.replaceFirst('80,30', '110,0'),
      valid.replaceFirst('80,30', '80.0,30'),
      valid.replaceAll('80', '90').replaceFirst('300', '330'),
      '[]',
      'null',
      '[300,{}]',
    ]) {
      expect(request.verify(bad), isNull, reason: bad);
    }
  });
  test('器材和经验分别控制动作范围', () {
    final jump = valid.replaceFirst('原地踏步', '开合跳');
    for (final level in fields['经验']!) {
      final req = TrainingRequest({...base, '经验': level, '排除项': '不排除跳跃'});
      expect(req.verify(jump), level == '入门' ? isNull : isNotNull);
    }
    final power = TrainingRequest({
      ...base,
      '目标': '力量练习',
      '经验': '入门',
      '器材': '有哑铃',
    });
    expect(power.verify(valid), isNull);
    expect(
      power.verify('[300,[["哑铃弯举",80,30],["徒手半蹲",80,30],["站姿提踵",80,0]]]'),
      isNotNull,
    );
  });

  test('替换动作保留顺序和间歇，校验上限、整分钟与午夜', () {
    final r = request.parse(valid)!;
    for (final name in ['开合跳', '哑铃弯举', '其他']) {
      expect(() => r.replace(1, name), throwsFormatException);
    }
    for (final work in [14, 91]) {
      expect(() => r.replace(1, '站姿提踵', work: work), throwsFormatException);
    }
    final changed = r.replace(1, '站姿提踵', work: 20);
    expect(changed.steps, [r.steps.first, ('站姿提踵', 20, 30), r.steps.last]);
    expect(changed.seconds, 240);
    expect(r.seconds, 300);
    for (final work in [19, 21, 90]) {
      final bad = r.replace(1, '站姿提踵', work: work);
      expect(bad.issue, isNotNull);
      expect(() => Routine.read(bad.toJson()), throwsFormatException);
    }
    final now = DateTime(2026, 12, 31);
    final day = planDay(now);
    DailyPlan plan(int start) =>
        DailyPlan(day, '组合训练', start, 4, null, changed);
    expect(() => plan(1437), throwsFormatException);
    expect(plan(1436).summary, contains('24:00'));
    expect(
      () => revisePlans(null, null, plan(1436), DateTime(2027), adopting: true),
      throwsStateError,
    );
    var raw = revisePlans(null, null, plan(1436), now, adopting: true);
    expect(
      () => revisePlans(raw, day, DailyPlan(day, '散步', 0, 4), now),
      throwsStateError,
    );
    final tomorrow = DailyPlan('2027-01-01', '组合训练', 0, 4, null, changed);
    raw = revisePlans(raw, day, tomorrow, now);
    for (final outcome in Outcome.values) {
      raw = recordTraining(
        raw,
        tomorrow.day,
        Training(outcome, outcome == Outcome.skipped ? 0 : 2, '虚构'),
        DateTime(2027),
      );
      expect(decodePlans(raw).values.single.routine!.steps, changed.steps);
      expect(
        () => revisePlans(
          raw,
          tomorrow.day,
          tomorrow,
          DateTime(2027),
          adopting: true,
        ),
        throwsStateError,
      );
    }
  });
  test('采用复核身份，拒绝后离线失效，重登旧稿、并发与重复确认不覆盖', () async {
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

    await login(a, 'one');
    final revision = IdentityRepository.sessionRevision.value;
    final plan = DailyPlan(today, '组合训练', 0, 5, null, request.parse(valid));
    Future<String?> adopt(int rev) =>
        repo.dailyPlans(a, save: plan, draftRevision: rev);
    await repo.dailyPlans(a);
    mode = 'child';
    await expectLater(adopt(revision), denied);
    mode = 'offline';
    await expectLater(adopt(revision), denied);
    mode = 'ok';
    await login(b, 'two');
    await expectLater(adopt(revision), denied);
    await login(a, 'three');
    await expectLater(adopt(revision), throwsStateError);
    expect(await repo.dailyPlans(a), isNull);
    mode = 'offline';
    final rev = IdentityRepository.sessionRevision.value;
    final results = await Future.wait([
      for (var i = 0; i < 2; i++)
        adopt(rev).catchError((Object e) => null, test: (e) => e is StateError),
    ]);
    expect(results.nonNulls.length, 1);
    await expectLater(adopt(rev), throwsStateError);
    final saved = await repo.dailyPlans(a);
    expect(saved, results.nonNulls.single);
    expect(decodePlans(saved).values.single.routine!.seconds, 300);
  });
}
