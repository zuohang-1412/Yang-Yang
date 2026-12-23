import 'accounts.dart';

import 'package:yangyang/features/anniversary.dart';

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
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页独立确认领证日与称呼', (t) async {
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
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const marker = 'wedding.136';
    final last = await vault.read(key: marker);
    if (last != null) {
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      expect(find.text('小雨先生'), findsNothing);
      expect(find.textContaining('2020-05-20'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      final id = (await repo.diaryOwner())!;
      expect(await anniversary(id, '领证'), '2019-01-01');
      expect(await anniversaryLead(id, '领证'), 7);
      await hit('家人');
      await hit('共同领证日');
      expect(find.text('双方已确认 · 2020-05-20'), findsOneWidget);
      expect(find.text('小雨先生'), findsOneWidget);
      final api = ApiClient(Transport());
      final peer = await testSession(api, '139${last}2', '虚构小雨');
      final family = (await api.myFamilies(peer.token)).items.single;
      await api.managePartnership(
        PartnershipAction(
          familyId: family.familyId,
          rosterVersion: family.rosterVersion,
          action: 'end',
        ),
        peer.token,
      );
      await hit('刷新确认状态');
      expect(find.textContaining('未能核对'), findsOneWidget);
      expect(find.textContaining('虚构小雨'), findsNothing);
      expect(find.text('小雨先生'), findsNothing);
      await repo.login('139${last}2', testPassword);
      await t.pumpAndSettle();
      expect(find.text('小雨先生'), findsNothing);
      await vault.delete(key: marker);
      debugPrint('M09 cold passed');
      return;
    }
    final suffix = DateTime.now().microsecondsSinceEpoch.toString().substring(
      9,
    );
    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;
    final api = ApiClient(Transport());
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
    final h = await repo.authenticated(
      (a, t) async => (await a.localFamilies(t)).items.single,
    );
    final id = (await repo.diaryOwner())!;
    await saveDateField(id, '领证', '2019-01-01');
    await saveDateField(id, 'lead.领证', '7');
    final scope = HouseholdSelection(familyId: h.familyId);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    await hit('家人');
    await hit('共同领证日');
    await t.enterText(find.byType(TextField).first, '2020-05-20');
    await hit('确认我的日期');
    expect(find.text('已提交，等待对方确认'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, '小雨先生');
    await hit('保存称呼');
    expect(find.text('称呼已保存'), findsOneWidget);
    final peer = await api.readWedding(scope, author.token);
    expect(peer.label, isEmpty);
    expect(peer.myDay, isEmpty);
    Future<void> vote(String day, int revision) async {
      await api.confirmWedding(
        WeddingConfirmation(
          familyId: h.familyId,
          relation: peer.relation,
          revision: revision,
          day: day,
        ),
        author.token,
      );
      await hit('刷新确认状态');
    }

    await vote('2020-05-21', 0);
    expect(find.textContaining('日期不一致'), findsOneWidget);
    await vote('2020-05-20', 1);
    expect(find.text('双方已确认 · 2020-05-20'), findsOneWidget);
    expect(await anniversary(id, '领证'), '2019-01-01');
    expect(await anniversaryLead(id, '领证'), 7);
    link.offline = true;
    await hit('刷新确认状态');
    expect(find.textContaining('未能核对'), findsOneWidget);
    expect(find.text('小雨先生'), findsNothing);
    link.offline = false;
    await hit('刷新确认状态');
    expect(find.text('小雨先生'), findsOneWidget);
    await vault.write(key: marker, value: suffix);
    debugPrint('M09 first passed');
  });
}
