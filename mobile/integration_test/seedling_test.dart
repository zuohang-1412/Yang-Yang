import 'accounts.dart';

import 'package:uuid/uuid.dart';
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
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页共同养一株苗、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'seed315$fixture'),
      iOptions: IOSOptions(
        accountName: 'seed315$fixture',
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
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 80 && find.text('正在核对伴侣权限').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 80));
      }
      await t.pumpAndSettle();
    }

    expect(fixture, inInclusiveRange(1000, 9999));
    final suffix = '315$fixture';
    const cold = bool.fromEnvironment('READ_BACK');
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    final peerLink = Transport();
    addTearDown(peerLink.close);
    final api = ApiClient(peerLink);
    Future<void> start() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
    }

    if (cold) {
      expect(
        await vault.containsKey(key: IdentityRepository.sessionKey),
        isTrue,
      );
      link.offline = true;
      await start();
      expect(find.text('新芽纪念贴纸'), findsNothing);
      expect(find.text('已解锁新芽贴纸'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      await hit('家人');
      await hit('家庭管理');
      await hit('共同养一株苗');
      await hit('取下贴纸');
      await hit('贴到共同封面');
      expect(find.text('新芽纪念贴纸'), findsOneWidget);
      final peer = await testSession(api, '139${suffix}2', '虚构小雨');
      final home = (await api.myFamilies(peer.token)).items.single;
      await api.managePartnership(
        PartnershipAction(
          familyId: home.familyId,
          rosterVersion: home.rosterVersion,
          action: 'stop',
        ),
        peer.token,
      );
      await hit('刷新小苗');
      expect(find.text('新芽纪念贴纸'), findsNothing);
      expect(find.text('已解锁新芽贴纸'), findsNothing);
      return;
    }
    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;

    final author = await testSession(api, '139${suffix}2', '虚构小雨');
    if ((await api.myFamilies(author.token)).items.isEmpty) {
      final invitation = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        author.token,
      );
      await repo.authenticated(
        (a, t) => a.acceptPartner(
          InvitationAction(invitationId: invitation.invitationId),
          t,
        ),
      );
    }

    final h = (await api.localFamilies(author.token)).items.single;

    final relation = (await api.dailyQuestion(
      PhotoScope(family: h.familyId, member: h.member),
      author.token,
    )).relation;
    final scope = PhotoScope(family: h.familyId, member: h.member);
    final day = (await api.dailyQuestion(scope, author.token)).day;
    QuestionChoice answer(String member) => QuestionChoice(
      family: h.familyId,
      member: member,
      relation: relation,
      day: day,
      action: 'answer',
      answer: '虚构答案',
    );
    const useWish = bool.fromEnvironment('YY_SEED_WISH');
    final source = useWish ? const Uuid().v4() : day;
    if (useWish) {
      WishEdit wish(String member, String action, int revision) => WishEdit(
        family: h.familyId,
        member: member,
        relation: relation,
        action: action,
        ref: source,
        title: '虚构踏青',
        day: day,
        revision: revision,
      );
      await api.coupleWishes(wish(h.member, 'add', 0), author.token);
      await api.coupleWishes(wish(h.member, 'plan', 0), author.token);
      await repo.authenticated((a, t) async {
        final self = (await a.localFamilies(t)).items.single;
        return a.coupleWishes(wish(self.member, 'accept', 1), t);
      });
      await api.coupleWishes(wish(h.member, 'finish', 2), author.token);
    } else {
      await api.chooseQuestion(answer(h.member), author.token);
      await repo.authenticated((a, t) async {
        final self = (await a.localFamilies(t)).items.single;
        return a.chooseQuestion(answer(self.member), t);
      });
    }
    await api.sharedSeedling(
      SeedEdit(
        family: h.familyId,
        member: h.member,
        relation: relation,
        action: 'join',
        source: source,
        revision: 0,
      ),
      author.token,
    );
    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('共同养一株苗');
    await hit(useWish ? '确认完成 · $day · 虚构踏青' : '确认完成 · 今天的双人问答');
    await hit('贴到共同封面');
    expect(find.text('新芽纪念贴纸'), findsOneWidget);
    expect(find.text('虚构答案'), findsNothing);
    expect(
      (await api.sharedSeedling(
        SeedEdit(
          family: h.familyId,
          member: h.member,
          relation: relation,
          action: 'read',
          source: '',
          revision: 0,
        ),
        author.token,
      )).decorated,
      isTrue,
    );
  });
}
