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
    if (path == '/v1/questions' && hold != null) {
      if (!arrived.isCompleted) arrived.complete();
      await hold!.future;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页双人问答、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'questions$fixture'),
      iOptions: IOSOptions(
        accountName: 'questions$fixture',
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
    final suffix = '311$fixture';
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
      await hit('双人问答');
      expect(find.text(skip ? '今天已跳过' : '一起赏花'), findsOneWidget);
      if (skip) {
        await repo.signOut();
        await testAccount(repo, '139${suffix}3', '虚构新账号');
        await t.pumpAndSettle();
        expect(find.text('今天已跳过'), findsNothing);
        expect(find.text('一起赏花'), findsNothing);
        return;
      }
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
      await hit('刷新问答');
      expect(find.text('一起赏花'), findsNothing);
      expect(find.text('一起散步'), findsNothing);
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
    final scope = PhotoScope(family: h.familyId, member: h.member);
    final board = await api.dailyQuestion(scope, author.token);
    Future<void> answer() async {
      await api.chooseQuestion(
        QuestionChoice(
          family: h.familyId,
          member: h.member,
          relation: board.relation,
          day: board.day,
          action: 'answer',
          answer: '一起赏花',
        ),
        author.token,
      );
    }

    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('双人问答');
    if (skip) {
      await answer();
      await hit('跳过今天');
      await hit('确认跳过');
      expect(find.text('今天已跳过'), findsOneWidget);
      expect(find.text('一起赏花'), findsNothing);
      expect((await api.dailyQuestion(scope, author.token)).peer, isEmpty);
    } else {
      await t.enterText(find.byType(TextField).last, '一起散步');
      await hit('自愿提交');
      await hit('取消');
      expect((await api.dailyQuestion(scope, author.token)).peer, isEmpty);
      await hit('自愿提交');
      await hit('确认提交');
      expect(find.text('一起散步'), findsOneWidget);
      expect((await api.dailyQuestion(scope, author.token)).peer, isEmpty);
      await answer();
      await hit('刷新问答');
      expect(find.text('一起赏花'), findsOneWidget);
      link.offline = true;
      await hit('刷新问答');
      expect(find.text('一起赏花'), findsNothing);
      link.offline = false;
      await hit('刷新问答');
      expect(find.text('一起赏花'), findsOneWidget);
      link.hold = Completer<void>();
      await t.tap(find.text('刷新问答'));
      await t.pump();
      await link.arrived.future.timeout(const Duration(seconds: 8));
      IdentityRepository.sessionRevision.value++;
      link.hold!.complete();
      await t.pumpAndSettle();
      expect(find.text('一起赏花'), findsNothing);
    }
    expect(await vault.containsKey(key: IdentityRepository.sessionKey), isTrue);
  });
}
