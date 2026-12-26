import 'accounts.dart';

import 'package:yangyang/features/timeline.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/child_home.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('补记第一次、常用入口与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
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
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.tap(f.last);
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

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    if (!restore) {
      await testAccount(repo, phone, '小禾');
      await repo.authenticated((api, token) async {
        if ((await api.managedChildren(token)).items.isNotEmpty) return;
        for (var i = 0; i < 30; i++) {
          try {
            final consent = await api.checkSoloChild(token);
            await api.registerSoloChild(
              SoloChildRequest(
                consentId: consent.consentId,
                requestId: const Uuid().v4(),
                nickname: '豆豆',
                parentRole: 'mother',
              ),
              token,
            );
            return;
          } on ApiFailure catch (e) {
            if (e.code != 'registration_consent_required') rethrow;
            await t.pump(const Duration(seconds: 1));
          }
        }
        fail('缺少模拟同意');
      });
    }

    final otherPhone = phone.replaceRange(8, 9, '2');
    if (!restore) {
      final api = ApiClient(link);
      final peer = await testSession(api, otherPhone, '虚构阿远');
      if ((await api.managedChildren(peer.token)).items.isEmpty) {
        Future<String> invite(String kind) =>
            repo.authenticated((api, t) async {
              final kid = (await api.managedChildren(t)).items.single;
              return (await api.inviteParent(
                ParentRequest(
                  familyId: kid.familyId,
                  rosterVersion: kid.rosterVersion,
                  childRef: kid.childRef,
                  recipientId: peer.profile.yangyangId,
                  requestId: const Uuid().v4(),
                  kind: kind,
                ),
                t,
              )).invitationId;
            });
        if ((await api.myFamilies(peer.token)).items.isEmpty) {
          await api.decideParent(
            ParentDecision(
              invitationId: await invite('parent'),
              decision: 'father',
            ),
            peer.token,
          );
        }
        await Future<void>.delayed(const Duration(seconds: 2));
        final joint = await invite('joint_basic');
        await api.decideParent(
          ParentDecision(invitationId: joint, decision: 'accept_joint'),
          peer.token,
        );
        await repo.authenticated(
          (api, t) => api.decideParent(
            ParentDecision(invitationId: joint, decision: 'approve'),
            t,
          ),
        );
      }
      await api.signOut(peer.token);
    }
    final owner = (await repo.diaryOwner())!;
    final rev = IdentityRepository.sessionRevision.value;
    final child = (await repo.letterChildren(owner, rev)).single;
    expect(child.label, contains('豆豆'));
    Future<void> show(Widget page) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(key: UniqueKey(), home: page),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> care() async {
      await show(ChildHomePage(repo, owner, records: true));
      await hit(child.label);
      await see('新建并记一次');
    }

    if (!restore) {
      await care();
      if ((await repo.customEvents(
        owner,
        rev,
        child,
        active: () => true,
      )).isEmpty) {
        await t.enterText(find.byType(TextField).last, '洗澡');
        await hit('新建并记一次');
      }
      await see('第 1 次 · 洗澡');
      await show(ChildHomePage(repo, owner));
      await hit(child.label);
      await hit('阅读');
      await see('正在设置');
      await show(
        Scaffold(body: SingleChildScrollView(child: ChildHome(repo, owner))),
      );
      await hit('调整常用入口');
      await hit('显示阅读');
      await hit('完成调整');
      await see('调整常用入口');
      expect(find.text('首页入口 · 阅读'), findsNothing);
    }
    expect(
      (await repo.homeChoices(owner, rev, settings: true))[child]?.entry,
      HomeEntry.reading,
    );
    expect(
      (await repo.homeChoices(owner, rev, settings: true))[child]?.hidden,
      isTrue,
    );
    await care();
    await see('第 1 次 · 洗澡');
    await show(LifeTimeline(owner, repo));
    await hit('人生第一次');
    await hit(child.label);
    await see('✓ ${child.label}');
    const shoes = '第一次独立穿鞋', bag = '第一次背起小书包';
    Future<void> add(String what, String when) async {
      await t.enterText(find.byType(TextField).first, what);
      await t.enterText(find.byType(TextField).last, when);
      await hit('保存并标记');
      await see(what);
    }

    Future<void> switchTo(String number) async {
      await t.pumpWidget(const SizedBox());
      await repo.signOut();
      await repo.login(number, testPassword);
      final me = (await repo.diaryOwner())!;
      expect(me == owner, number == phone);
      final kid = (await repo.letterChildren(
        me,
        IdentityRepository.sessionRevision.value,
      )).single;
      expect(kid.target.split('/').take(2), child.target.split('/').take(2));
      await show(LifeTimeline(me, repo));
      await hit('人生第一次');
      await hit(kid.label);
      await see('✓ ${kid.label}');
    }

    if (!restore) {
      await add(bag, '2024-02-29');
      await switchTo(otherPhone);
      expect(find.text(bag), findsNothing);
      await add(bag, '2024-02-29');
      await switchTo(phone);
      await hit('取消标记');
      await see('标记第一次');
      await add(shoes, '2024-03-01');
    }
    await switchTo(otherPhone);
    await see(bag);
    expect(find.text('取消标记'), findsOneWidget);
    expect(find.text(shoes), findsNothing);
    await switchTo(phone);
    await see(shoes);
    await see(bag);
    expect(find.text('取消标记'), findsOneWidget);
    expect(find.text('标记第一次'), findsOneWidget);
    final rows = await repo.firstMoments(
      owner,
      IdentityRepository.sessionRevision.value,
      child,
      active: () => true,
    );
    expect(rows.map((e) => e.day), ['2024-03-01', '2024-02-29']);
    expect(rows.map((e) => e.marked), [true, false]);
    await hit('自己');
    await see('✓ 自己');
    expect(find.text(shoes), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
