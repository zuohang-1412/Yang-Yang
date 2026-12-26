import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/system_sample.dart';
import 'package:yangyang/features/plan.dart';

import 'accounts.dart';

import 'package:crypto/crypto.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/health_profiles.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class Audit extends Transport {
  bool checking = false;
  final requests = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (checking) requests.add('$method $path ${jsonEncode(body)}');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('本人趋势冷启和换号', (t) async {
    expect(
      const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'),
      isTrue,
      reason: '仅在新建空白模拟器和独立回环服务中运行',
    );
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Audit();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 120));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.first), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      await t.tap(chip.evaluate().isEmpty ? f.last : chip.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'trend-session-check';
    Future<void> open(String uid) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: HealthProfiles(uid, repo, key: UniqueKey()),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<String> digest() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    final now = DateTime.now();
    final day = planDay(now);
    final uid = cold
        ? (await repo.diaryOwner())!
        : (await testAccount(
            repo,
            const String.fromEnvironment('PHONE'),
            '虚构小禾',
          )).profile.yangyangId;
    if (cold) {
      expect(await vault.read(key: marker), await digest());
    } else {
      await open(uid);
      await t.enterText(find.byType(TextField).first, 'other');
      await t.pumpAndSettle();
      expect(find.text('整理健康趋势与就诊问题'), findsNothing);
      await repo.systemSamples(
        uid,
        IdentityRepository.sessionRevision.value,
        () => true,
        expected: '[]',
        next: jsonEncode([
          for (final v in [2, 1])
            SystemSample(
              '体重',
              'fixture',
              'weight',
              now.millisecondsSinceEpoch,
              50.0 + v,
              v,
            ).json,
          SystemSample(
            '体重',
            'fixture',
            'last',
            DateTime(now.year - 1, 12, 31, 23, 59).millisecondsSinceEpoch,
            43,
            1,
          ).json,
        ]),
      );
      final old = Visit('体温', now, '36', '℃', '家庭');
      Future<bool> verify() async => await repo.diaryOwner() == uid;
      await localVisits(uid, 'self', verify, entry: old);
      await localVisits(
        uid,
        'self',
        verify,
        entry: Visit('体温', now, '98', '℉', '家庭', previous: old.id),
      );
      final initial = await repo.dailyPlans(
        uid,
        save: DailyPlan(day, '散步', 0, 30),
      );
      await repo.dailyPlans(
        uid,
        expected: initial,
        original: day,
        training: Training(Outcome.partial, 13, ''),
      );
      await repo.authenticatedOwner(
        uid,
        (api, token) => api.healthProfile(
          HealthRequest(
            owner: uid,
            category: '体检',
            action: '代记',
            value: '虚构核对单',
            requestId: const Uuid().v4(),
          ),
          token,
        ),
      );
    }
    await open(uid);
    link.checking = true;
    await hit('整理健康趋势与就诊问题');
    await see('实练 1 天');
    await see('52.0 kg');
    await see('98 ℉');
    expect(find.textContaining('51.0 kg'), findsNothing);
    expect(find.textContaining('36 ℃'), findsNothing);
    if (!cold) {
      await t.enterText(find.byType(TextField).last, '虚构豆饭一碗');
      await hit('保存当天饮食');
      await see('已核对当天饮食');
    }
    await see('虚构豆饭一碗');
    await hit('月');
    await see('13 分钟');
    await hit('年');
    expect(find.textContaining('43.0 kg'), findsNothing);
    await hit('上一年');
    await see('43.0 kg');
    expect(find.textContaining('52.0 kg'), findsNothing);
    await hit('上一年');
    await see('本期暂无可汇总记录');
    await hit('手动整理');
    await hit('放弃草稿');
    await hit('回到本年');
    await hit('本次加入本人档案手记');
    await see('虚构核对单');
    await hit('生成摘要和就诊问题');
    await see('这份体检');
    await t.enterText(find.byType(TextField).last, '虚构提问');
    expect(
      link.requests.where((e) => e.startsWith('POST /v1/health ')).length,
      5,
    );
    for (final r in link.requests) {
      expect(
        r.startsWith('GET /v1/me/chat-eligibility null') ||
            r.startsWith('POST /v1/health '),
        isTrue,
        reason: r,
      );
      expect(r, isNot(contains('虚构')));
    }
    link.checking = false;
    if (cold) {
      await repo.signOut();
      await see('已锁定');
      expect(find.textContaining('虚构提问'), findsNothing);
      final other = await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构小林',
      );
      await open(other.profile.yangyangId);
      await hit('整理健康趋势与就诊问题');
      await see('本期暂无可汇总记录');
      expect(find.textContaining('虚构豆饭'), findsNothing);
    } else {
      await vault.write(key: marker, value: await digest());
      expect(await vault.read(key: marker), await digest());
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  });
}
