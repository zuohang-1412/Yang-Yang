import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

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
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (offline) throw const ApiFailure('network');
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
  testWidgets('身体指标和休息', (t) async {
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
        ? '13900345${fixture}1'
        : '13900345${fixture}2';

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
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      if (account == null) {
        final bound = (await repo.diaryOwner())!;
        Future<bool> valid() async => await repo.diaryOwner() == bound;
        expect((await bodyRest(bound, valid)).length, 6);
        expect((await nutrition(bound, valid)).single.first, '旧餐测试');
      }
      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await hit('整理成人清单');
      await hit('身体指标和休息');
      await see('记实测体重');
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
    await open(cold ? null : 0);

    final owner = (await repo.diaryOwner())!;
    Future<void> weigh(String time, String amount, {bool retry = false}) async {
      await hit('记实测体重');
      await input('实测时间', '2025-01-01 $time');
      await input('实测体重', amount);
      await input('称量来源', '虚构私秤');
      await hit('斤');
      if (retry) {
        afterBodyRestWrite = () {
          throw StateError('lost');
        };
        addTearDown(() {
          afterBodyRestWrite = null;
        });
        await hit('确认保存本次');
        await see('按原内容重试');
        afterBodyRestWrite = null;
      }
      await hit('确认保存本次');
      await see('已保存本次记录');
    }

    if (!cold) {
      await nutrition(
        owner,
        () async => await repo.diaryOwner() == owner,
        id: 'prior',
        values: ['旧餐测试', '100', '0', '主食', '虚构', '', '实测'],
      );
      await weigh('20:00', '121');
      await weigh('08:00', '121', retry: true);
      for (final pair in [
        ('01 23:00', '02 06:00'),
        ('02 12:00', '02 12:30'),
        ('02 12:15', '02 13:00'),
      ]) {
        await hit('记睡眠或小憩');
        await input('睡眠开始', '2025-01-${pair.$1}');
        await input('睡眠结束', '2025-01-${pair.$2}');
        await hit('确认保存本次');
        await see('已保存本次记录');
      }
      await hit('孩子一');
      await see('孩子一 · 实测趋势 0 点');
      await weigh('09:00', '42');
      await hit('本人');
    }
    await see('本人 · 实测趋势 2 点');
    await see('第1点 · 2025-01-01 08:00');
    await see('第2点 · 2025-01-01 20:00');
    await see('60.5000 千克');
    await hit('磅');
    await see('原值 121 斤');
    await see('本人 · 实测趋势 2 点');
    await see('2025-01-01 共 60 分钟');
    await see('2025-01-02 共 420 分钟');
    await hit('孩子一');
    await see('孩子一 · 实测趋势 1 点');
    await see('原值 42 斤');
    for (final key in ['目标', '121 斤', '420 分钟']) {
      expect(find.textContaining(key), findsNothing);
    }
    await hit('孩子二');
    await see('孩子二 · 实测趋势 0 点');
    await hit('本人');
    if (cold) {
      await open(1);
      final peer = (await repo.diaryOwner())!;
      link.members = [owner, peer];
      await see('本人 · 实测趋势 0 点');
      await open(0);
      const label = '家人秧秧 ID';
      await repo.sharedDish(owner, peer, publish: '旧餐测试');
      await input(label, peer);
      await input('空闲开始', '2027-01-02 10:00');
      await input('空闲结束', '2027-01-02 11:00');
      await hit('仅共享所填空闲');
      await see('已共享所选时段');
      await open(1);
      await input(label, owner);
      await hit('查看家人空闲');
      const slot = '2027-01-02 10:00 至 2027-01-02 11:00';
      await see('家人空闲 · $slot');
      expect(await repo.sharedFreeTime(peer, owner), slot);
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      for (final marker in [
        '虚构私秤',
        '2025-01-01 23:00',
        '121 斤',
        '42 斤',
        '420 分钟',
      ]) {
        expect(find.textContaining(marker), findsNothing);
      }
      await expectLater(repo.sharedFreeTime(peer, '非家人'), throwsStateError);
      await expectLater(repo.sharedFreeTime(owner, peer), throwsA(anything));
      link.offline = true;
      await expectLater(
        repo.sharedFreeTime(peer, owner),
        throwsA(isA<ApiFailure>()),
      );
      link.offline = false;
      link.roster++;
      await hit('查看家人空闲');
      await see('暂无共享空闲');
      expect(find.textContaining(slot), findsNothing);
      link.roster--;
      await open(0);
      await input(label, peer);
      await hit('撤销空闲');
      await see('已撤销共享');
      await open(1);
      await input(label, owner);
      await hit('查看家人空闲');
      await see('暂无共享空闲');
      expect(await repo.sharedDish(peer, owner), '旧餐测试');
      await open(0);
      await see('本人 · 实测趋势 2 点');
    }
  });
}
