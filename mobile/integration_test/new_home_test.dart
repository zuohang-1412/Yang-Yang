import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/invitations_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/family_gift.dart';

import 'personal_calendars_test.dart' as calendar;
import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const cross = bool.fromEnvironment('YY_CROSS');
  if (cross) calendar.main();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('沿用原账号开始自己的小家', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    final link = Transport();
    addTearDown(link.close);
    final api = ApiClient(link);
    Future<void> hit(String label) async {
      debugPrint('点击 $label');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );

      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 50),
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
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    FlutterSecureStorage store(String name) => FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: name),
      iOptions: IOSOptions(
        accountName: name,
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );

    final vault = store('newHome$fixture');
    final peer = store('peer$fixture');
    final me = IdentityRepository(api, vault);
    final other = IdentityRepository(api, peer);
    Future<String> token(FlutterSecureStorage v) async =>
        (await v.read(key: IdentityRepository.sessionKey))!;
    const cold = bool.fromEnvironment('READ_BACK');
    Future<void> mount(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const MaterialApp(home: InvitationsScreen()),
        ),
      );
      await see('家人');
    }

    if (!cold) {
      final kid = await testAccount(me, '139000${fixture}1', '豆豆');
      final partner = await testAccount(other, '139000${fixture}2', '安安');
      await link.send(
        'POST',
        '/new-home/$fixture',
        body: {'id': kid.profile.yangyangId},
      );
      final original = (await api.localFamilies(await token(vault)))
          .items
          .single;
      expect(original.name, '七人原家');
      Future<void> invite() async {
        await mount(me);
        await see('七人原家');
        await see('普通成员');
        expect(find.text('家庭管理'), findsNothing);
        await hit('邀请伴侣');
        await t.enterText(
          find.byType(TextField).last,
          partner.profile.yangyangId,
        );
        await hit('核对身份');
        await see('不用先收礼');
        await hit('确认发送');
        expect((await api.localFamilies(await token(peer))).items, isEmpty);
        expect(
          (await api.localFamilies(await token(vault))).items.single.member,
          original.member,
        );
      }

      if (cross) {
        await t.pumpWidget(
          MaterialApp(home: FamilyGift(me, kid.profile.yangyangId)),
        );
        await hit('七人原家');
        await hit('预览成长礼');
        await see('愿你自在成长');
        expect(find.byType(Image), findsWidgets);
        await hit('拒绝接收');
        await see('已拒收，不再提醒');
      } else {
        await invite();
        await mount(me);
        await hit('查看邀请');
        await hit('撤回邀请');
        await hit('确认撤回');
        await invite();
        await mount(other);
        await hit('查看邀请');
        await hit('拒绝邀请');
        await hit('确认拒绝');
      }
      await invite();
      await mount(other);
      await hit('查看邀请');
      await hit('接受并建家');
      await hit('确认接受并建家');
      await see('2 位家人');
      if (cross) {
        final audit = await link.send(
          'POST',
          '/audit/$fixture',
          body: {'id': kid.profile.yangyangId},
        );
        expect(audit['state'], 'declined');
        expect(audit['counts'], {'七人原家': 7, '我们的小家': 2});
        expect(
          (await api.localFamilies(await token(vault))).items
              .singleWhere((x) => x.familyId == original.familyId)
              .member,
          original.member,
        );
        final gifts = await link.send(
          'GET',
          '/v1/gifts',
          token: await token(peer),
        );
        expect(gifts.toString(), isNot(contains('七人原家')));
        expect(gifts.toString(), isNot(contains('愿你自在成长')));
      }
    }
    final homes = (await api.localFamilies(await token(vault))).items;
    expect(homes, hasLength(2));
    final pair = (await api.localFamilies(await token(peer))).items.single;
    expect(pair.names, contains('豆豆'));
    expect(pair.names, contains('安安'));
    final old = homes.singleWhere((x) => x.familyId != pair.familyId);
    await mount(me);
    await see('我的家庭 · 2');
    await hit('切换家庭');
    await hit('七人原家');
    await see('普通成员');
    expect(find.textContaining('安安'), findsNothing);
    expect(find.text('家庭管理'), findsNothing);
    await hit('切换家庭');
    await hit('我们的小家');
    await see('2 位家人');
    expect(old.names, '豆豆');
    if (const bool.fromEnvironment('YY_ADULT_WISHES')) {
      await hit('家庭管理');
      await hit('共同心愿清单');
      await see('加入共同心愿');
      await t.enterText(find.byType(TextField).last, '一起看海');
      await hit('加入共同心愿');
      await see('一起看海');
    }
    if (const bool.fromEnvironment('YY_ADULT_QUESTIONS')) {
      await hit('家庭管理');
      await hit('双人问答');
      await see('自愿提交');
      await hit('跳过今天');
      await hit('确认跳过');
      await see('今天已跳过');
      expect(
        (await api.dailyQuestion(
          PhotoScope(family: pair.familyId, member: pair.member),
          await token(peer),
        )).skipped,
        isFalse,
      );
    }
    await mount(other);
    await see('2 位家人');
    expect(find.textContaining('七人原家'), findsNothing);
    if (cold) {
      final auth = await token(vault);
      final home = (await api.myFamilies(auth)).items.single;
      await api.managePartnership(
        PartnershipAction(
          familyId: home.familyId,
          rosterVersion: home.rosterVersion,
          action: 'end',
        ),
        auth,
      );
      final exit = (await api.myDepartures(auth)).items
          .singleWhere((d) => d.familyId == home.familyId);
      await api.changeRoster(
        RosterChange(
          familyId: home.familyId,
          rosterVersion: exit.rosterVersion,
          action: 'leave',
          target: exit.target,
        ),
        auth,
      );
      await mount(me);
      await see('七人原家');
      await see('普通成员');
      expect(find.text('家庭管理'), findsNothing);
      expect(find.text('切换家庭'), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
