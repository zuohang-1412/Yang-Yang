import 'package:yangyang/features/family/presentation/content_screen.dart';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/family/presentation/roster_screen.dart';

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('共同记录同步编辑', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.sync812';
    const legacyKey = 'yy.edit.fixture.editor.author.spring.0.0';
    const legacy = '{"operation":"old","text":"旧版散步","version":0}';
    final key = await vault.read(key: marker);
    if (key != null) {
      final local = jsonDecode((await vault.read(key: key))!);
      expect(local['text'], '本机看花');
      expect(local['version'], 0);
      expect(await vault.read(key: legacyKey), legacy);
      await vault.delete(key: legacyKey);
      await vault.delete(key: marker);
      debugPrint('COLD812 OK');
      return;
    }
    await vault.write(key: legacyKey, value: legacy);
    final suffix = DateTime.now().microsecondsSinceEpoch.toString().substring(
      9,
    );
    final phone = '139${suffix}1';
    final owner = (await testAccount(repo, phone, '虚构禾')).profile.yangyangId;
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    final client = http.Client();
    addTearDown(client.close);
    final api = ApiClient(Transport(client));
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
    Future<ContentRow> shared() async =>
        (await api.contentList(author.token)).items
            .firstWhere((r) => r.outgoing && r.asset == 'spring');
    final original = await shared();
    Future<void> grant(String key, String mode) async {
      await api.contentAction(
        ContentAction(
          familyId: original.familyId,
          creator: original.creator,
          recipient: original.recipient,
          key: key,
          mode: mode,
        ),
        author.token,
      );
    }

    await grant('view', 'allow');
    await grant('edit', 'allow');
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: RosterScreen()),
      ),
    );
    await t.pumpAndSettle();
    await tap('内容权限');
    Future<void> waitFor(String label) async {
      for (int i = 0; i < 100 && find.text(label).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(label), findsWidgets);
    }

    await waitFor('修改共同记录');
    await tap('修改共同记录');
    final field = find.byType(TextField).first;
    await t.ensureVisible(field);
    await t.tap(field);
    await t.pumpAndSettle();

    final peer = await testSession(api, phone, '虚构禾');
    final target = (await api.deviceBoard(peer.token)).here;
    expect(target.trusted, false);
    final row = (await api.contentList(peer.token)).items
        .singleWhere((r) => !r.outgoing && r.asset == 'spring');
    expect(row.recordVersion, original.recordVersion);
    final change = RecordEdit(
      operation: const Uuid().v4(),
      familyId: row.familyId,
      creator: row.creator,
      recipient: row.recipient,
      asset: row.asset,
      text: '另一端散步',
      version: row.recordVersion,
      editRevision: row.grants.singleWhere((g) => g.key == 'edit').revision,
      viewRevision: row.grants.singleWhere((g) => g.key == 'view').revision,
    );
    await expectLater(
      api.editRecord(change, peer.token),
      throwsA(
        isA<ApiFailure>().having(
          (e) => e.code,
          'code',
          'trusted_device_required',
        ),
      ),
    );
    await repo.authenticated(
      (a, t) => a.approveDevice(
        DeviceApproval(
          password: testPassword,
          recover: false,
          code: target.code,
        ),
        t,
      ),
    );
    expect((await api.deviceBoard(peer.token)).here.trusted, true);
    await t.enterText(field, '本机看花');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await api.editRecord(change, peer.token);
    await api.editRecord(change, peer.token);
    await tap('保存共同记录');
    await waitFor('共同记录 · 另一端散步');
    expect((await shared()).recordVersion, row.recordVersion + 1);
    final k = draftKey(row);
    expect(jsonDecode((await vault.read(key: k))!)['text'], '本机看花');
    await acknowledgeDraft(k, change.operation);
    await tap('取消修改');
    await tap('修改共同记录');
    await tap('恢复本机私密草稿');
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, '本机看花');
    await vault.write(key: marker, value: k);
    debugPrint('WARM812 OK');
  });
}
