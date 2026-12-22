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

void main() => runSync();
void runSync({bool deletion = false}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets(deletion ? '同步删除' : '共同记录同步编辑', (t) async {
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
    final marker = deletion ? 'test.sync813' : 'test.sync812';
    const legacyKey = 'yy.edit.fixture.editor.author.spring.0.0';
    const legacy = '{"operation":"old","text":"旧版散步","version":0}';
    Future<void> remove(
      ApiClient api,
      String authorToken,
      ContentRow row,
    ) async {
      final r = (await api.contentList(authorToken)).items.singleWhere(
        (r) => r.outgoing && r.creator == row.creator && r.asset == row.asset,
      );
      await api.deleteRecord(
        RecordDelete(
          familyId: r.familyId,
          creator: r.creator,
          recipient: r.recipient,
          asset: r.asset,
          version: r.recordVersion,
          scope: r.scope,
          localOnly: false,
          viewRevision: 0,
          trashDays: 7,
        ),
        authorToken,
      );
    }

    final key = await vault.read(key: marker);
    if (key != null) {
      if (deletion) link.close();
      final local = jsonDecode((await vault.read(key: key))!);
      expect(local['text'], '本机看花');
      expect(local['version'], 0);
      expect(await vault.read(key: legacyKey), legacy);
      if (deletion) {
        debugPrint('COLD813 OFFLINE OK');
        final state = jsonDecode((await vault.read(key: '$marker.state'))!);
        final authorToken = state[0] as String;
        final peerToken = state[1] as String;
        final row = ContentRow.fromJson(state[2]);
        final change = RecordEdit.fromJson({
          ...state[3] as Map<String, dynamic>,
          "operation": local["operation"],
          "text": local["text"],
        });
        final reconnect = Transport();
        addTearDown(reconnect.close);
        final api = ApiClient(reconnect);
        expect((await api.contentList(authorToken)).trash.single.version, 1);
        Future<void> blocked() async {
          expect(
            (await api.contentList(peerToken)).items
                .any((r) => r.creator == row.creator && r.asset == row.asset),
            false,
          );
          await expectLater(
            api.editRecord(change, peerToken),
            throwsA(
              isA<ApiFailure>().having(
                (e) => e.code,
                'code',
                'content_unavailable',
              ),
            ),
          );
        }

        await blocked();
        final restore = RestoreRecord(
          familyId: row.familyId,
          creator: row.creator,
          asset: row.asset,
          version: 1,
        );
        await api.restoreRecord(restore, authorToken);
        expect(
          (await api.contentList(authorToken)).items
              .singleWhere(
                (r) =>
                    r.outgoing &&
                    r.creator == row.creator &&
                    r.asset == row.asset,
              )
              .grants,
          isEmpty,
        );
        await blocked();
        await remove(api, authorToken, row);
        await api.eraseRecord(
          EraseRecord(
            familyId: row.familyId,
            creator: row.creator,
            asset: row.asset,
            version: 3,
            reason: 'permanent',
          ),
          authorToken,
        );
        await blocked();
        await expectLater(
          api.restoreRecord(restore, authorToken),
          throwsA(isA<ApiFailure>()),
        );

        await expectLater(
          api.contentAction(
            ContentAction(
              familyId: row.familyId,
              creator: row.creator,
              recipient: row.recipient,
              key: 'view',
              mode: 'allow',
            ),
            authorToken,
          ),
          throwsA(isA<ApiFailure>()),
        );
        await blocked();
        await vault.delete(key: '$marker.state');
        debugPrint('ERASE813 OK');
      }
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
      text: deletion ? '本机看花' : '另一端散步',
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
    if (deletion) link.close();
    await t.enterText(field, '本机看花');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    if (deletion) {
      await remove(api, author.token, row);
      await tap('保存共同记录');
      expect(find.byType(TextField), findsNothing);
      final k = draftKey(row);
      await acknowledgeDraft(k, change.operation);
      expect(jsonDecode((await vault.read(key: k))!)['text'], '本机看花');
      await vault.write(
        key: '$marker.state',
        value: jsonEncode([
          author.token,
          await vault.read(key: IdentityRepository.sessionKey),
          row.toJson(),
          change.toJson(),
        ]),
      );
      await vault.write(key: marker, value: k);
      debugPrint('WARM813 OK');
      return;
    }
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
