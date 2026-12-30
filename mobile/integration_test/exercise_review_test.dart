import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

import 'package:yangyang/features/plan.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  List<String> members = [];
  int roster = 1;
  String? adult;
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
    if (path == '/v1/me/chat-eligibility' && adult != null) {
      return Future.value({'owner': adult, 'eligible': true});
    }
    if (path == '/v1/families' && members.isNotEmpty) {
      return Future.value({
        'items': [
          {
            'familyId': 'fixture',
            'name': '家',
            'members': [
              for (final id in members)
                {
                  'profile': {'yangyangId': id, 'nickname': '禾'},
                  'relation': 'partner',
                },
            ],
            'rosterVersion': roster,
            'children': [],
          },
        ],
      });
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('个人运动回顾', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = label.startsWith('记已购 ')
          ? find.byKey(ValueKey(label))
          : find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const fixture = String.fromEnvironment('FIXTURE', defaultValue: '0');
    final base = Platform.isAndroid
        ? '13900348${fixture}1'
        : '13900348${fixture}2';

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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        link.adult = null;
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await hit('整理成人清单');
      await hit('运动课程与陪伴');
      await see('保存课程');
    }

    Future<void> input(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('READ_BACK');
    const pause = bool.fromEnvironment('PAUSE_FIRST');
    await open(pause ? 0 : null);

    final owner = (await repo.diaryOwner())!;
    link.adult = owner;
    if (pause) {
      final date = planDay(DateTime.now());
      final raw = await repo.dailyPlans(
        owner,
        save: DailyPlan(date, '慢跑', 60, 25),
      );
      await repo.dailyPlans(
        owner,
        expected: raw,
        original: date,
        training: Training(Outcome.partial, 12, '虚构实练'),
      );
    }
    if (pause) {
      await input('课程来源', '虚构私课');
      await hit('保存课程');
      await see('当前课程 · 虚构私课');
      await hit('开始计时');
      await see('暂停计时');
      await Future<void>.delayed(const Duration(seconds: 2));
      await hit('暂停计时');
      await see('继续计时');
      return;
    }
    if (!cold) {
      final paused = await exercise(owner, '力量训练', () async => true);
      expect(paused['firstAt'], isA<int>());
      expect(paused['start'], isNull);
      await hit('继续计时');
      await see('暂停计时');
      await hit('暂停计时');
      await see('继续计时');
      expect(
        (await exercise(owner, '力量训练', () async => true))['firstAt'],
        paused['firstAt'],
      );
      await input('路线', '虚构私路');
      await input('步数', '4321');
      await input('心率', '123');
      await hit('完成打卡');
    }
    await see('打卡 1 次 · 共 4321 步');
    final log = await exercise(owner, '力量训练', () async => true);
    final row = log['history'].single;
    final seconds = row['seconds'] as int;
    expect(seconds, greaterThan(0));
    expect(row['endedAt'] - row['firstAt'], greaterThan((seconds + 1) * 1000));
    if (!cold) {
      final revision = IdentityRepository.sessionRevision.value;
      await repo.systemSamples(
        owner,
        revision,
        () => true,
        expected: '[]',
        next: jsonEncode([
          {
            'category': '步数',
            'source': '虚构设备',
            'id': 'demo',
            'time': row['firstAt'] + 1000,
            'value': 999,
            'version': 1,
          },
        ]),
      );
    }
    await hit('个人运动回顾');
    await see('打卡手记 · 力量训练');
    if (!cold) {
      expect(find.textContaining('虚构设备'), findsNothing);
      await hit('允许读取本人摘要');
      await see('日计划实练 · 慢跑');
      await hit('慢跑');
      await see('重叠待核对');
      expect(find.text('只分享时长'), findsNothing);
      await hit('全部类型');
      expect(find.text('请先核对重叠摘要'), findsNWidgets(2));
      expect(find.text('只分享时长'), findsNothing);
      afterExerciseWrite = () {
        afterExerciseWrite = null;
        throw StateError('receipt');
      };
      await hit('标记为同一次');
      await see('操作未确认');
      await hit('重试回顾');
    }
    await see('已关联，不重复计算');
    expect(find.textContaining('虚构设备'), findsOneWidget);
    await hit('今天回顾');
    await hit('运动距离');
    expect(find.textContaining('打卡手记'), findsNothing);
    expect(find.textContaining('虚构设备'), findsNothing);
    await hit('全部类型');
    await see('打卡手记 · 力量训练');
    if (!cold) return;
    final prefs = await exercise(owner, '个人运动回顾', () async => true);
    expect(prefs['checks'].keys.single, matches(RegExp(r'^[a-f0-9]{64}$')));
    await hit('保留为独立记录');
    await see('已核对为独立记录');
    await hit('撤销摘要授权');
    await see('允许读取本人摘要');
    expect(find.textContaining('虚构设备'), findsNothing);
    expect(
      (await exercise(owner, '个人运动回顾', () async => true))['checks'],
      isEmpty,
    );
    await hit('允许读取本人摘要');
    await see('重叠待核对');
    await hit('撤销摘要授权');
    await see('允许读取本人摘要');
    await open(1);
    final peer = (await repo.diaryOwner())!;
    link.members = [owner, peer];
    await hit('个人运动回顾');
    await see('允许读取本人摘要');
    expect(find.textContaining('虚构私路'), findsNothing);
    await hit('允许读取本人摘要');
    await see('撤销摘要授权');
    expect(find.textContaining('虚构设备'), findsNothing);
    await open(0);
    await repo.trainingInvite(
      owner,
      peer,
      slot: ('2027-01-02 10:00', '2027-01-02 11:00'),
    );
    await hit('个人运动回顾');
    await see('允许读取本人摘要');
    final strength = find.widgetWithText(ChoiceChip, '力量训练').first;
    await Scrollable.ensureVisible(t.element(strength), alignment: 0.5);
    await t.pumpAndSettle();
    await t.tap(strength);
    await t.pumpAndSettle();
    await see('打卡手记 · 力量训练');
    expect(find.text('只分享时长'), findsOneWidget);
    const label = '回顾家人 ID';
    await input(label, peer);
    for (var i = 0; i < 2; i++) {
      await hit('只分享时长');
      await see('已仅共享 $seconds 秒');
    }
    final scope = jsonEncode(['fixture', link.roster, owner, peer]);
    final key = IdentityRepository.sessionKey.replaceFirst(
      RegExp(r'\.session$'),
      '.exerciseDuration.${sha256.convert(utf8.encode(scope))}',
    );
    expect(await vault.read(key: key), '$seconds');
    await open(1);
    await hit('个人运动回顾');
    await see('撤销摘要授权');
    await hit('家人');
    await input(label, owner);
    await hit('查看家人时长');
    await see('家人 $owner · $seconds 秒');
    for (final marker in ['虚构私路', '虚构私课', '4321', '心率 123', '虚构设备']) {
      expect(find.textContaining(marker), findsNothing);
    }
    expect(
      await repo.trainingInvite(peer, owner),
      '2027-01-02 10:00 至 2027-01-02 11:00',
    );
    link.offline = true;
    await hit('查看家人时长');
    await see('操作未确认');
    link.offline = false;
    await open(0);
    await hit('个人运动回顾');
    await see('允许读取本人摘要');
    await input(label, peer);
    await hit('撤销时长共享');
    await see('时长共享已撤销');
    await open(1);
    expect(await repo.sharedDuration(peer, owner), isNull);
    expect(await repo.trainingInvite(peer, owner), isNotNull);
    await open(0);
  });
}
