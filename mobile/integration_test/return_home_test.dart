import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

class _Link extends Transport {
  Completer<void>? gate;
  bool held = false, offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline && path == "/v1/home-view") throw const ApiFailure("network");
    final data = await super.send(method, path, body: body, token: token);
    if (path == '/v1/home-view' && gate != null && !held) {
      held = true;
      await gate!.future;
    }
    return data;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('回到原家庭，逐家查看', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    final link = _Link();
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
        i < 200 && find.textContaining(text).evaluate().isEmpty;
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
    final originalParent = store('originalParent$fixture');
    final parent = IdentityRepository(api, originalParent);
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
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
    }

    if (!cold) {
      final mom = await testAccount(parent, '139000${fixture}3', '小禾');
      final kid = await testAccount(me, '139000${fixture}1', '豆豆');
      final partner = await testAccount(other, '139000${fixture}2', '安安');
      await link.send(
        'POST',
        '/new-home/$fixture',
        body: {'id': kid.profile.yangyangId, 'parent': mom.profile.yangyangId},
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

      await invite();
      await mount(other);
      await hit('查看邀请');
      await hit('接受并建家');
      await hit('确认接受并建家');
      await see('2 位家人');
    }
    final homes = (await api.localFamilies(await token(vault))).items;
    expect(homes, hasLength(2));
    final pair = (await api.localFamilies(await token(peer))).items.single;
    expect(pair.names, contains('豆豆'));
    expect(pair.names, contains('安安'));
    final old = homes.singleWhere((x) => x.familyId != pair.familyId);

    final fresh = homes.singleWhere((x) => x.familyId == pair.familyId);
    expect(old.member, isNot(fresh.member));
    final own = await api.homeView(
      PhotoScope(family: old.familyId, member: old.member),
      await token(vault),
    );
    expect(own.owner, await me.diaryOwner());
    expect(own.profileNumber, startsWith('P'));
    final number = '我的档案号 · ${own.profileNumber}';
    const show = '核对并查看本家家书、相册和账本';
    const money = '新家餐桌 · ¥268.50';
    const letter = '七岁的夏天';
    const empty = '本家暂无可查看的内容';
    Future<void> choose(String name) async {
      await hit('切换家庭');
      await hit(name);
      expect(find.textContaining(letter), findsNothing);
      expect(find.text(money), findsNothing);
      expect(find.text('查看原图'), findsNothing);
      expect(find.text(number), findsNothing);
    }

    if (!cold) {
      await link.send(
        'POST',
        '/seed/$fixture',
        body: {
          'parent': await token(originalParent),
          'me': await token(vault),
          'peer': await token(peer),
        },
      );
    }
    await mount(me);
    await see('我的家庭 · 2');
    await choose('七人原家');
    await see('普通成员');
    expect(find.text('家庭管理'), findsNothing);
    await hit(show);
    await see(letter);
    await see(number);
    await hit('查看原图');
    await see(letter);
    expect(find.text(money), findsNothing);
    await choose('我们的小家');
    await hit(show);
    await see(money);
    await see(number);
    expect(find.textContaining(letter), findsNothing);
    expect(find.text('查看原图'), findsNothing);
    await mount(other);
    await hit(show);
    await see(money);
    expect(find.textContaining(letter), findsNothing);
    expect(find.text('查看原图'), findsNothing);
    await mount(parent);
    await hit(show);
    await see(empty);
    expect(find.text(money), findsNothing);
    if (!cold) {
      await mount(me);
      await see('我的家庭 · 2');
      await choose('七人原家');
      await hit(show);
      await see(letter);
      await hit('查看原图');
      await see(letter);
      link.offline = true;
      await see('未能核对权限');
      expect(find.textContaining(letter), findsNothing);
      expect(find.text('查看原图'), findsNothing);
      link.offline = false;
      return;
    }
    await mount(me);
    await see('我的家庭 · 2');
    await choose('七人原家');
    link.gate = Completer();
    await hit(show);
    for (int i = 0; i < 80 && !link.held; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(link.held, isTrue);
    await choose('我们的小家');
    await hit(show);
    await see(money);
    await choose('七人原家');
    await hit(show);
    await see(letter);
    await hit('查看原图');
    await see(letter);
    await link.send(
      'POST',
      '/stop/$fixture',
      body: {'parent': await token(originalParent)},
    );
    await see('未能核对权限');
    expect(find.textContaining(letter), findsNothing);
    expect(find.text('查看原图'), findsNothing);
    await hit(show);
    await see(empty);
    link.gate!.complete();
    await t.pumpAndSettle();
    expect(find.textContaining(letter), findsNothing);
    expect(find.text(money), findsNothing);
    expect(find.text('查看原图'), findsNothing);
    expect(find.text(empty), findsOneWidget);
    await choose('我们的小家');
    await hit(show);
    await see(money);
    final session = await token(peer);
    final state = await api.managePartnership(
      PartnershipAction(
        familyId: pair.familyId,
        rosterVersion: 1,
        action: 'preview',
      ),
      session,
    );
    await api.managePartnership(
      PartnershipAction(
        familyId: pair.familyId,
        rosterVersion: state.rosterVersion,
        action: 'stop',
      ),
      session,
    );
    await see('未能核对权限');
    expect(find.text(money), findsNothing);
    await hit(show);
    await see(empty);
  });
}
