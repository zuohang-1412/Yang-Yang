import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'care_route.dart';
import 'accounts.dart';

class _Link extends Transport {
  bool offline = false;

  SleepRequest? saved;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) {
      throw const ApiFailure('network');
    }
    // 模拟器时钟稍快。延迟投递，不改变实记时间或服务端验时。
    if (path.endsWith('/sleep-start') || path.endsWith('/sleep-end')) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (path.endsWith('/sleep-start')) saved = SleepRequest.fromJson(body!);
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('在新家为暖暖建档，伴侣单独确认', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    const newCare = bool.fromEnvironment('NEW_CARE');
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
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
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
    const grandparents = bool.fromEnvironment('GRANDPARENTS');
    final fatherStore = store('originalFather$fixture');
    final father = IdentityRepository(api, fatherStore);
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
        body: {
          'id': kid.profile.yangyangId,
          'parent': mom.profile.yangyangId,
          if (grandparents)
            'father': (await testAccount(
              father,
              '139000${fixture}4',
              '阿远',
            )).profile.yangyangId,
        },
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
      if (newCare) {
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
    }

    final pair = (await api.localFamilies(await token(peer))).items.single;
    final dad = fixture.isEven;
    Future<void> newHome() async {
      await mount(me);
      await see('我的家庭 · 2');
      await hit('切换家庭');
      await hit(pair.name);
      await hit('家庭管理');
    }

    Future<void> access(bool allowed) async {
      final list = (await api.managedChildren(await token(peer))).items;
      expect(list.map((x) => x.childName), allowed ? ['暖暖'] : isEmpty);
    }

    if (!cold) {
      await newHome();
      await hit('添加孩子');
      await see('孩子的小名');
      await t.enterText(find.byType(TextField).last, '暖暖');
      await hit(dad ? '爸爸' : '妈妈');
      await hit('同时邀请另一位家长');
      await hit('下一步');
      await see('只在这个家庭建立档案');
      await hit('我已获得监护人同意，为孩子建立档案');
      await hit('确认添加并邀请');
      await see('暖暖');
      final created = (await api.myFamilies(await token(vault))).items
          .singleWhere((h) => h.familyId == pair.familyId)
          .children
          .single;
      expect(created.nickname, '暖暖');
      expect(created.parentInvitations, hasLength(1));
      await mount(other);
      await hit('暖暖有邀请待确认');
      await hit('确认亲子关系');
      await hit(dad ? '妈妈' : '爸爸');
      await hit('仅确认亲子关系');
      await see('暖暖');
      await access(false);
      await link.send('POST', '/guardian', body: {'family': pair.familyId});
      await newHome();
      await hit('管理');
      Future<void> inviteJoint() async {
        await hit('邀请共同代管');
        await hit('发送代管邀请');
        await see('撤回代管邀请');
      }

      if (!newCare) {
        await inviteJoint();
        await hit('撤回代管邀请');
        await hit('确认撤回');
        await access(false);
        await inviteJoint();
        await mount(other);
        await hit('暖暖有邀请待确认');
        await hit('拒绝代管邀请');
        await hit('确认拒绝');
        await access(false);
        await newHome();
        await hit('管理');
      }
      await inviteJoint();
      await mount(other);
      await hit('暖暖有邀请待确认');
      await hit('接受代管邀请');
      await hit('同意参与代管');
      await see('等待监护人确认');
      await access(false);
      await newHome();
      await hit('同意代管');
      await hit('确认同意');
      await see('已开启共同代管');
    }
    await access(true);
    if (grandparents) {
      final grandma = dad ? '奶奶' : '姥姥';
      final grandpa = dad ? '爷爷' : '姥爷';
      final momId = (await api.myProfile(await token(originalParent)))
          .yangyangId;
      final fatherId = (await api.myProfile(await token(fatherStore)))
          .yangyangId;
      Future<void> check(int accepted) async {
        final h = (await api.myFamilies(await token(vault))).items
            .singleWhere((e) => e.familyId == pair.familyId);
        expect(h.members, hasLength(2 + accepted));
        expect(h.boundChildren, 0);
        expect(h.children.single.parentRole, dad ? 'father' : 'mother');
        expect(
          h.children.single.otherParents.single.role,
          dad ? 'mother' : 'father',
        );
        expect(
          h.children.single.linkedElders.map((e) => e.profile.yangyangId),
          unorderedEquals([momId, fatherId].take(accepted)),
        );
        for (final (i, v) in [originalParent, fatherStore].indexed) {
          final login = await token(v);
          final homes = (await api.localFamilies(login)).items;
          expect(homes, hasLength(i < accepted ? 2 : 1));
          final old = homes.singleWhere((e) => e.name == '七人原家');
          expect(old.names.split('、'), hasLength(7));
          expect(old.names, isNot(contains('暖暖')));
          expect(
            (await api.myFamilies(login)).items.single.familyId,
            old.familyId,
          );
          expect((await api.managedChildren(login)).items, isEmpty);
          final grants = (await api.careGrants(login)).items;
          if (newCare && i == 0 && accepted == 2) {
            expect(grants.map((g) => g.status), ['revoked', 'revoked']);
          } else {
            expect(grants, isEmpty);
          }
          final ties = (await api.myElderFamilies(login)).items;
          expect(ties, hasLength(i < accepted ? 1 : 0));
          if (i < accepted) {
            expect(ties.single.familyId, pair.familyId);
            expect(ties.single.ties.single.childName, '暖暖');
          }
        }
      }

      Future<void> send(String role, String id) async {
        await newHome();
        await hit('管理');
        await hit('邀请长辈');
        await hit(role);
        await t.enterText(find.byType(TextField).last, id);
        await hit('核对长辈身份');
        await see('暖暖的$role');
        await hit('发送长辈邀请');
        await see('长辈邀请已发送');
      }

      Future<void> accept(IdentityRepository who, String role) async {
        await mount(who);
        await see('暖暖的$role');
        await hit('查看长辈邀请');
        await see('监护');
        await hit('确认加入');
        await see('我的家庭 · 2');
      }

      if (!cold) {
        if (!newCare) {
          await check(0);
          await send(grandma, momId);
          await mount(me);
          await hit('撤回长辈邀请');
          await hit('确认撤回');
          await check(0);
          await send(grandma, momId);
          await mount(parent);
          await hit('拒绝长辈邀请');
          await hit('确认拒绝');
          await check(0);
        }
        await send(grandma, momId);
        await check(0);
        expect(
          (await api.myElderInvitations(await token(fatherStore))).items,
          isEmpty,
        );
        await accept(parent, grandma);
        await check(1);
        await send(grandpa, fatherId);
        await check(1);
        await accept(father, grandpa);
      }
      if (newCare) {
        final mom = await token(originalParent);
        final own = await token(vault);
        final dadToken = await token(fatherStore);
        final original = (await api.localFamilies(own)).items
            .singleWhere((e) => e.name == '七人原家');
        Future<HomeView> read(String login, LocalFamily home) => api.homeView(
          PhotoScope(family: home.familyId, member: home.member),
          login,
        );
        final motherHome = (await api.localFamilies(mom)).items
            .singleWhere((e) => e.familyId == original.familyId);
        final old = await read(own, original);
        expect(old.letters.single.author, '小禾');
        expect(old.letters.single.text, contains('七岁的夏天'));
        expect(old.photos, isNotEmpty);
        final maternal = await read(mom, motherHome);
        expect(maternal.letters, isEmpty);
        expect(maternal.photos.single.asset, isNot(old.photos.single.asset));
        expect((await read(await token(peer), pair)).letters, isEmpty);
        Future<void> care(
          IdentityRepository user, {
          bool previous = false,
        }) async {
          await mount(user);
          await hit('切换家庭');
          await hit(previous ? '七人原家' : pair.name);
          await openGrantRoute(
            t,
            family: previous ? original.familyId : pair.familyId,
          );
        }

        Future<void> sleep() async {
          await care(me);
          await hit('记录暖暖的睡眠');
        }

        if (!cold) {
          await sleep();
          await hit('确认现在入睡');
          await see('记录人 · 豆豆');
          await hit('记录醒来');
          await see('已记录醒来');
          Future<void> inviteSleep() async {
            await care(me);
            await hit('为暖暖安排照护');
            await hit('小禾 · $grandma');
            await hit('查看和代记');
            await hit('预览照护范围');
            await hit('发送照护邀请');
            await see('等待对方接受');
            await care(parent);
            expect(find.text('睡眠记录'), findsNothing);
            await hit('接受照护');
            await hit('确认接受');
            await hit('确认接手');
            await see('照护中');
          }

          await inviteSleep();
          await see('照护中');
          final g = (await api.careGrants(mom)).items.single;
          expect((await api.careGrants(dadToken)).items, isEmpty);
          await expectLater(
            api.sleepCurrent(FeedScope(target: g.grantId), dadToken),
            throwsA(isA<ApiFailure>()),
          );
          await care(parent, previous: true);
          await see('目前没有可安排');
          expect(find.textContaining('暖暖'), findsNothing);
          await care(parent);
          await hit('睡眠记录');
          await hit('确认现在入睡');
          await see('记录人 · 小禾');
          final first = link.saved!;
          await hit('记录醒来');
          await see('已记录醒来');
          link.offline = true;
          await hit('确认现在入睡');
          await see('本机草稿待核验');
          final managerLink = Transport();
          addTearDown(managerLink.close);
          await ApiClient(managerLink)
              .revokeCare(CareRevocation(grantId: g.grantId), own);
          link.offline = false;
          await hit('重新核权');
          expect(find.text('按原时间重试'), findsNothing);
          final pending = await parent.sleepDraft(
            g.grantId,
            IdentityRepository.sessionRevision.value,
          );
          expect(pending, isNotNull);

          for (final request in [first, pending!.request]) {
            await expectLater(
              api.sleepStart(request, mom),
              throwsA(
                isA<ApiFailure>().having((e) => e.code, '撤权', 'care_inactive'),
              ),
            );
          }
          await inviteSleep();
          await hit('睡眠记录');
          await see('确认现在入睡');
          expect(find.textContaining('待核验草稿'), findsNothing);
          expect(
            (await parent.sleepDraft(
              g.grantId,
              IdentityRepository.sessionRevision.value,
            ))?.requestId,
            pending.requestId,
          );
          await expectLater(
            api.sleepStart(pending.request, mom),
            throwsA(isA<ApiFailure>()),
          );
          await care(me);
          await hit('撤销照护');
          await hit('确认撤销');
          await see('已撤销');
        }
        await care(parent);
        await see('已撤销');
        expect(find.text('睡眠记录'), findsNothing);
        await care(father);
        await see('目前没有可安排');
        await sleep();
        await see('当前没有可见的入睡记录');
        expect(find.textContaining(' · 小禾'), findsWidgets);
        expect(find.textContaining(' · 豆豆'), findsWidgets);
        expect((await read(own, original)).toJson(), old.toJson());
        expect((await read(mom, motherHome)).toJson(), maternal.toJson());
        final newSpace = (await api.localFamilies(own)).items
            .singleWhere((e) => e.familyId == pair.familyId);
        final fresh = await read(own, newSpace);
        expect(fresh.profileNumber, old.profileNumber);
        expect(fresh.letters, isEmpty);
        expect(fresh.photos, isEmpty);
        expect(fresh.expenses, isNotEmpty);
        await mount(me);
        await hit('切换家庭');
        await hit('七人原家');
        await hit('核对并查看本家家书、相册和账本');
        await see('原作者 · 小禾');
        await see('七岁的夏天');
        await see(old.profileNumber);
        await check(2);
      }
      await check(2);
      for (final (user, role) in [(parent, grandma), (father, grandpa)]) {
        await mount(user);
        await see('7 位成员 · 7 个账号');
        expect(find.textContaining('我是暖暖的'), findsNothing);
        await hit('家庭管理');
        await see('小禾是妈妈');
        await see('阿远是爸爸');
        await mount(user);
        expect(find.textContaining('我是暖暖的'), findsNothing);
        await hit('切换家庭');
        await hit(pair.name);
        await see('我是暖暖的$role');
        expect(find.text('家庭管理'), findsNothing);
        expect(find.textContaining('小禾是妈妈'), findsNothing);
      }
      await mount(me);
      await hit('切换家庭');
      await hit('七人原家');
      await see('普通成员');
      expect(find.textContaining('暖暖'), findsNothing);
      return;
    }
    for (final user in [me, other]) {
      await mount(user);
      await see('家庭管理');
      final home = (await api.myFamilies(
        await token(user == me ? vault : peer),
      )).items.singleWhere((x) => x.familyId == pair.familyId);
      expect(home.members, hasLength(2));
      final child = home.children.single;
      expect(child.nickname, '暖暖');
      expect(child.parentRole, dad ? 'father' : 'mother');
      expect(child.otherParents.single.role, dad ? 'mother' : 'father');
      expect(child.linkedElders, isEmpty);
      expect(child.parentInvitations, isEmpty);
    }
    await mount(me);
    await hit('切换家庭');
    await hit('七人原家');
    await see('普通成员');
    expect(find.text('家庭管理'), findsNothing);
    expect(find.textContaining('暖暖'), findsNothing);
    final old = (await api.localFamilies(await token(originalParent)))
        .items
        .single;
    expect(old.names.split('、'), hasLength(7));
    expect(old.names, isNot(contains('暖暖')));
  });
}
