import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:yangyang/features/family/presentation/notes.dart';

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
  bool lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (lose && path.endsWith('/notes') && body?['action'] == 'send') {
      lose = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家人页双人留言、冷启和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    final vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'notes$fixture'),
      iOptions: IOSOptions(
        accountName: 'notes$fixture',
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
    final suffix = '314$fixture';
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
      expect(find.text('一起散步'), findsNothing);
      expect(find.text('一起赏花'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      await hit('家人');
      await hit('家庭管理');
      await hit('双人留言');
      await hit('重试原留言');
      expect(find.text('雨后散步'), findsOneWidget);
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
      await hit('刷新留言');
      expect(find.text('雨后散步'), findsNothing);
      expect(find.text('一起赏花'), findsNothing);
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
    final ref = const Uuid().v4();
    Future<NoteBoard> peer(String action) => api.coupleNotes(
      NoteEdit(
        family: h.familyId,
        member: h.member,
        ref: ref,
        relation: relation,
        action: action,
        kind: 'text',
        value: '一起赏花',
      ),
      author.token,
    );
    await peer('send');
    await start();
    await hit('家人');
    await hit('家庭管理');
    await hit('双人留言');
    await hit('回复');
    await hit('🌙');
    expect((await peer('list')).items.last.reply, ref);
    await peer('withdraw');
    await hit('刷新留言');
    expect(find.text('原留言已撤回'), findsOneWidget);
    expect(find.text('一起赏花'), findsNothing);
    await hit('撤回留言');
    final bytes = Uint8List(32044);
    bytes.setAll(0, 'RIFF'.codeUnits);
    bytes.setAll(8, 'WAVEfmt '.codeUnits);
    bytes.setAll(36, 'data'.codeUnits);
    final view = ByteData.sublistView(bytes);
    for (final e in {
      4: 32036,
      16: 16,
      24: 16000,
      28: 32000,
      40: 32000,
    }.entries) {
      view.setUint32(e.key, e.value, Endian.little);
    }
    for (final e in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
      view.setUint16(e.key, e.value, Endian.little);
    }
    for (int i = 44; i < bytes.length; i += 2) {
      view.setInt16(i, i % 80 < 40 ? 500 : -500, Endian.little);
    }
    notePicker = () async => XFile.fromData(bytes, name: 'tone.wav');
    addTearDown(() => notePicker = null);
    await hit('选择并发送语音');
    await hit('查看语音');
    await hit('播放核对');
    for (
      int i = 0;
      i < 30 && find.byKey(const Key('gift-playback')).evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('gift-playback')), findsOneWidget);
    await hit('撤回留言');
    expect(find.byKey(const Key('gift-playback')), findsNothing);
    await t.enterText(find.byType(TextField).last, '雨后散步');
    link.lose = true;
    await hit('发送文字');
    expect(
      (await peer('list')).items.where((n) => n.value == '雨后散步'),
      hasLength(1),
    );
  });
}
