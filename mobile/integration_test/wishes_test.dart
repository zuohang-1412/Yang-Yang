import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

import 'dart:async';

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
  Completer<void>? hold;
  final arrived = Completer<void>();
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/questions/wishes' && hold != null) {
      if (!arrived.isCompleted) arrived.complete();
      await hold!.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页共同心愿清单、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    const entry = bool.fromEnvironment('YY_ENTRY');
    if (entry) {
      FlutterSecureStorage.setMockInitialValues({});
    }
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'wishes$fixture'),
      iOptions: IOSOptions(
        accountName: 'wishes$fixture',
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
    final suffix = '312$fixture';
    const cold = bool.fromEnvironment('READ_BACK');
    const skip = bool.fromEnvironment('YY_SKIP');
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
      expect(find.text('一起散步'), findsNothing);
      expect(find.text('一起赏花'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      await hit('家人');
      await hit('家庭管理');
      await hit('共同心愿清单');
      expect(find.text('一起赏花'), findsOneWidget);
      if (skip) {
        await repo.signOut();
        await testAccount(repo, '139${suffix}3', '虚构新账号');
        await t.pumpAndSettle();
        expect(find.text('一起赏花'), findsNothing);
        return;
      }
      final peer = await testSession(api, '139${suffix}2', '虚构小雨');
      final home = (await api.myFamilies(peer.token)).items.single;
      await hit('在共享日历查看');
      for (
        var i = 0;
        i < 80 && find.text('约会 · 一起赏花').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('约会 · 一起赏花'), findsOneWidget);
      await api.managePartnership(
        PartnershipAction(
          familyId: home.familyId,
          rosterVersion: home.rosterVersion,
          action: 'stop',
        ),
        peer.token,
      );
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      expect(find.text('约会 · 一起赏花'), findsNothing);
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

    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('共同心愿清单');
    await t.enterText(find.byType(TextField).last, '一起赏花');
    await hit('加入共同心愿');
    await hit('安排约会');
    await hit('发出提议');
    final pair = await api.readWedding(
      HouseholdSelection(familyId: h.familyId),
      author.token,
    );
    final proposal = (await api.coupleWishes(
      WishEdit(
        family: h.familyId,
        member: h.member,
        relation: pair.relation,
        action: 'list',
        ref: const Uuid().v4(),
      ),
      author.token,
    )).items.single;
    expect(proposal.planned, isEmpty);
    await api.coupleWishes(
      WishEdit(
        family: h.familyId,
        member: h.member,
        relation: pair.relation,
        action: 'accept',
        day: proposal.proposed,
        revision: proposal.revision,
        ref: proposal.ref,
      ),
      author.token,
    );
    await hit('刷新心愿');
    await hit('标记今天实现');
    final board = await api.coupleWishes(
      WishEdit(
        family: h.familyId,
        member: h.member,
        relation: pair.relation,
        action: 'list',
        ref: const Uuid().v4(),
      ),
      author.token,
    );
    expect(board.items.single.done, board.day);
    expect(board.items.single.planned, board.day);
    expect(board.items.single.story, isEmpty);
    if (entry) {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await start();
      await t.tap(find.byTooltip('新建'));
      await t.pumpAndSettle();
      await hit('日记');
      for (final e in {'entryTitle': '虚构花园', 'entryBody': '一起记录虚构日记'}.entries) {
        final field = find.byKey(ValueKey(e.key));
        await t.ensureVisible(field);
        await t.enterText(field, e.value);
      }
      await hit('保存');
      await hit('虚构花园');
      await hit('关联共同心愿');
      await hit('关联这篇日记');
      expect(find.text('已关联这篇日记'), findsOneWidget);
      final rows = await diaryRows(owner);
      final story = rows.singleWhere((r) => r['title'] == '虚构花园')['id'];
      final linked = await repo.authenticated((a, tok) async {
        final me = (await a.localFamilies(tok)).items.single;
        return a.coupleWishes(
          WishEdit(
            family: me.familyId,
            member: me.member,
            relation: pair.relation,
            action: 'list',
            ref: proposal.ref,
          ),
          tok,
        );
      });
      expect(linked.items.single.story, story);
      final other = await api.coupleWishes(
        WishEdit(
          family: h.familyId,
          member: h.member,
          relation: pair.relation,
          action: 'list',
          ref: proposal.ref,
        ),
        author.token,
      );
      expect(other.items.single.story, isEmpty);
      await hit('解除关联');
      expect(find.text('关联这篇日记'), findsOneWidget);
      return;
    }
    link.offline = true;
    await hit('刷新心愿');
    expect(find.text('一起赏花'), findsNothing);
    link.offline = false;
    await hit('刷新心愿');
    expect(find.text('一起赏花'), findsOneWidget);
    link.hold = Completer<void>();
    await t.tap(find.text('刷新心愿'));
    await t.pump();
    await link.arrived.future.timeout(const Duration(seconds: 8));
    IdentityRepository.sessionRevision.value++;
    link.hold!.complete();
    await t.pumpAndSettle();
    expect(find.text('一起赏花'), findsNothing);
  });
}
