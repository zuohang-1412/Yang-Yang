import 'dart:convert';
import 'dart:typed_data';

import 'package:yangyang/features/family_gift.dart'
    show ContributionPlayer, ContributionPlayerState;

import 'package:uuid/uuid.dart';
import 'package:file_selector/file_selector.dart';
import 'package:yangyang/features/museum.dart';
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
  bool offline = false;

  bool delay = false;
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
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/museum')) debugPrint('核验 ${body?["action"]}');
    if (delay && path.endsWith('/museum')) {
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('记忆馆逐人授权、撤展与冷启', (t) async {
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

    final vault = store('museumMe$fixture');

    final museumAuthor = store('museumAuthor$fixture');

    final parent = IdentityRepository(api, museumAuthor);
    final me = IdentityRepository(api, vault);

    const cold = bool.fromEnvironment('READ_BACK');

    if (!cold) {
      final mom = await testAccount(parent, '139000${fixture}3', '小禾');
      await testAccount(me, '139000${fixture}1', '豆豆');
      await me.authenticated(
        (a, t) => a.invitePartner(
          PartnerRequest(
            yangyangId: mom.profile.yangyangId,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          t,
        ),
      );
      await parent.authenticated((a, t) async {
        final inv = (await a.myInvitations(t)).items.single;
        await a.acceptPartner(
          InvitationAction(invitationId: inv.invitationId),
          t,
        );
      });
    }
    Future<void> page(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
      await hit('家族记忆馆');
    }

    const memorial = bool.fromEnvironment('YY_MEMORIAL');
    Future<void> visit() async {
      await page(me);
      await hit('纪念空间 · 演练');
    }

    Future<void> desk(String family) async {
      await link.send('POST', '/desk-fixture', body: {'family': family});
    }

    Future<void> prepare(String family, String scope) async {
      await hit('演练 · 授权身后展示$scope');
      await see('撤销纪念展示');
      await visit();
      await see('暂无获准的纪念内容');
      expect(find.text('推荐回看'), findsNothing);
      final author = await me.authenticated(
        (a, t) async => (await a.oralHistory(
          OralRequest(family: family, action: 'list'),
          t,
        )).peers.single,
      );
      for (final (v, op) in ['apply', 'correct'].indexed) {
        await me.authenticated(
          (a, t) => a.legacyReview(
            Intake(
              family: family,
              subject: author.ref,
              expected: author.name,
              action: op,
              revision: v,
              nonce: const Uuid().v4(),
            ),
            t,
          ),
        );
      }
      await desk(family);
      await visit();
      await see('按年份查找');
      await see('推荐回看');
    }

    Future<void> withdraw(String family) async {
      await parent.authenticated((a, t) async {
        final board = await a.museum(
          MuseumRequest(family: family, action: 'manage'),
          t,
        );
        final item = board.items.single, peer = item.grants.single;
        await a.museum(
          MuseumRequest(
            family: family,
            action: 'undedicate',
            ref: item.ref,
            version: item.version,
            peer: peer.ref,
            expected: peer.name,
          ),
          t,
        );
      });
      await see('请联网');
      await hit('重新核对');
      await see('暂无获准的纪念内容');
      expect(find.text('推荐回看'), findsNothing);
      expect(find.text('按年份查找'), findsNothing);
    }

    if (!cold && const bool.fromEnvironment('YY_ARCHIVE')) {
      final family = await me.authenticated(
        (a, t) async => (await a.localFamilies(t)).items.single.familyId,
      );
      final clip = const Uuid().v4();
      Future<OralBoard> oral(
        IdentityRepository user,
        String action, {
        String recipient = '',
        int revision = 0,
        String audio = '',
      }) => user.authenticated(
        (a, token) => a.oralHistory(
          OralRequest(
            family: family,
            action: action,
            ref: clip,
            recipient: recipient,
            revision: revision,
            audio: audio,
            solo: audio.isNotEmpty,
            transcript: audio.isEmpty ? '' : '站台的汽笛',
          ),
          token,
        ),
      );
      final speaker = (await oral(me, 'list')).peers.single.ref;
      await oral(me, 'invite', recipient: speaker);
      final bytes = Uint8List(320044);
      final wav = ByteData.sublistView(bytes);
      for (final e in {0: 'RIFF', 8: 'WAVEfmt ', 36: 'data'}.entries) {
        bytes.setAll(e.key, e.value.codeUnits);
      }
      for (final e in {
        4: 320036,
        16: 16,
        24: 16000,
        28: 32000,
        40: 320000,
      }.entries) {
        wav.setUint32(e.key, e.value, Endian.little);
      }
      for (final e in {20: 1, 22: 1, 32: 2, 34: 16}.entries) {
        wav.setUint16(e.key, e.value, Endian.little);
      }
      await oral(parent, 'save', audio: base64Encode(bytes));
      await oral(parent, 'museum');
      await parent.authenticated(
        (a, token) => a.importPrivateLetters(
          ImportLetters(
            items: [
              LegacyLetter(
                letter: const Uuid().v4(),
                day: '2020-01-01',
                opensMs: 1577836800000,
                state: 'opened',
                body: '那年海边的信',
              ),
            ],
          ),
          token,
        ),
      );
      for (final voice in [true, false]) {
        await page(parent);
        await hit('管理我的故事');
        final name = voice ? '口述史 · 站台的汽笛' : '未来信 · 第1封';
        await see(name);
        final source = t.widget<Text>(find.textContaining(name).first).data!;
        await hit(source);
        final scope = voice ? '原声、文字、讲述人和整理人署名' : '信件全文';
        if (memorial) {
          await prepare(family, scope);
          await hit(name);
          await hit('播放核对');
          await see('毫秒');
          final playback = t.state<ContributionPlayerState>(
            find.byType(ContributionPlayer),
          );
          final dir = playback.dir!;
          expect(await dir.exists(), isTrue);
          await t.pump(const Duration(milliseconds: 500));
          expect(
            playback.player!.value.position.inMilliseconds,
            greaterThan(0),
          );
          await withdraw(family);
          for (var i = 0; i < 60 && await dir.exists(); i++) {
            await t.pump(const Duration(milliseconds: 50));
          }
          expect(await dir.exists(), isFalse);
          expect(find.byType(ContributionPlayer), findsNothing);
          expect(find.text(name), findsNothing);
          return;
        }
        await hit('分享原记录 · $scope');
        await see('授权展示关系');
        await page(me);
        await see('暂无获准展示');
        expect(find.text(name), findsNothing);
        await page(parent);
        await hit('管理我的故事');
        await hit('授权展示关系及$scope');
        await see('撤销展示');
        await page(me);
        await hit(name);
        if (voice) {
          await hit('播放核对');
          await see('毫秒');
          await t.pump(const Duration(milliseconds: 500));
          final player = t.state<ContributionPlayerState>(
            find.byType(ContributionPlayer),
          );
          expect(player.player!.value.position.inMilliseconds, greaterThan(0));
          await oral(parent, 'hide', revision: 1);
          await see('请联网重新核对');
          expect(player.mounted, isFalse);
          expect(find.byType(ContributionPlayer), findsNothing);
          await oral(parent, 'museum', revision: 2);
        } else {
          await see('那年海边的信');
          await page(parent);
          await hit('管理我的故事');
          await hit('撤销展示');
          await see('授权展示关系');
        }
        await page(me);
        await see('暂无获准展示');
        expect(find.text(name), findsNothing);
      }
      return;
    }
    const title = '旧车站', story = '第一次坐火车去海边';
    if (cold && const bool.fromEnvironment('YY_MUSEUM_REBIND')) {
      final family = await me.authenticated(
        (a, t) async => (await a.localFamilies(t)).items.single.familyId,
      );
      if (memorial) {
        await visit();
      } else {
        await page(parent);
        await hit('管理我的故事');
        await hit('授权展示关系及故事全文、照片预览、修复记录');
        await see('撤销展示');
        await page(me);
      }
      await hit(title);
      await see(story);
      await see('修复记录 · 修补右侧折痕');
      final other = await link.send(
        'POST',
        '/museum-fixture',
        body: {'family': family, 'op': 'other'},
      );
      Future<MuseumBoard> query(String home) => me.authenticated(
        (a, t) => a.museum(
          MuseumRequest(family: home, action: memorial ? 'memorial' : 'list'),
          t,
        ),
      );
      final old = (await query(family)).items.single;
      final empty = await query(other['family'] as String);
      expect(empty.items, isEmpty);
      expect(empty.peers, isEmpty);
      expect(empty.photo, isEmpty);
      await link.send(
        'POST',
        '/museum-fixture',
        body: {'family': family, 'op': 'rebind'},
      );
      await see('请联网');
      expect(find.text(story), findsNothing);
      expect(find.text(title), findsNothing);
      expect((await query(family)).items, isEmpty);
      await expectLater(
        me.authenticated(
          (a, t) => a.museum(
            MuseumRequest(
              family: family,
              action: memorial ? 'visit' : 'detail',
              ref: old.ref,
              version: old.version,
            ),
            t,
          ),
        ),
        throwsA(isA<ApiFailure>()),
      );
      return;
    }
    if (!cold) {
      await page(parent);
      await hit('管理我的故事');
      await see('保存本人原作');
      for (final (i, value) in ['1992-06-01', title, story].indexed) {
        await t.enterText(find.byType(TextField).at(i), value);
      }
      museumPicker = () async => XFile.fromData(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
        name: 'test.png',
      );
      await hit('选择照片');
      await see('老照片修复记录');
      await t.enterText(find.byType(TextField).at(3), '修补右侧折痕');
      await hit('保存本人原作');
    }
    if (memorial) {
      final family = await me.authenticated(
        (a, t) async => (await a.localFamilies(t)).items.single.familyId,
      );
      const scope = '故事全文、照片预览、修复记录';
      if (!cold) {
        await prepare(family, scope);
      } else {
        await visit();
        await see('推荐回看');
      }
      await hit(title);
      await see(story);
      final image =
          t.widget<Image>(find.byType(Image).last).image as MemoryImage;
      await t.pumpAndSettle();
      expect(PaintingBinding.instance.imageCache.containsKey(image), isTrue);
      if (!cold) {
        link.offline = true;
        await hit('返回列表');
        await see('请联网');
        expect(PaintingBinding.instance.imageCache.containsKey(image), isFalse);
        link.offline = false;
        await hit('重新核对');
        await see(title);
        await page(parent);
        await hit('纪念空间 · 演练');
        await see('暂无获准的纪念内容');
        expect(find.text(title), findsNothing);
        await visit();
        await see(title);
        link.delay = true;
        await hit('纪念空间 · 演练');
        IdentityRepository.sessionRevision.value++;
        await t.pump(const Duration(seconds: 6));
        expect(find.text(title), findsNothing);
        return;
      }
      await withdraw(family);
      expect(PaintingBinding.instance.imageCache.containsKey(image), isFalse);
      expect(find.text(title), findsNothing);
      await page(parent);
      await hit('管理我的故事');
      await hit('演练 · 授权身后展示$scope');
      await see('撤销纪念展示');
      await visit();
      await see('暂无获准的纪念内容');
      await desk(family);
      await visit();
      await see(title);
      await page(parent);
      await hit('管理我的故事');
      await hit('撤销纪念展示');
      await see('演练 · 授权身后展示');
      await visit();
      await see('暂无获准的纪念内容');
      await page(parent);
      await hit('管理我的故事');
      await hit('演练 · 授权身后展示$scope');
      await see('撤销纪念展示');
      await desk(family);
      return;
    }
    if (!cold) {
      await hit('分享原记录 · 故事全文、照片预览、修复记录');
      await see('授权展示关系');
      await page(me);
      await see('暂无获准展示');
      expect(find.text(title), findsNothing);
      await page(parent);
      await hit('管理我的故事');
      await hit('授权展示关系及故事全文、照片预览、修复记录');
      await hit('加入大事记');
      await see('移出大事记');
    }
    await page(me);
    await see('家庭大事记');
    await see('└─ 伴侣');
    await hit(title);
    await see(story);
    expect(find.byType(Image), findsWidgets);
    link.offline = true;
    await hit('返回列表');
    await see('请联网');
    expect(find.text(story), findsNothing);
    link.offline = false;
    await hit('重新核对');
    await see(title);
    if (cold) {
      await page(parent);
      await hit('管理我的故事');
      await hit('移出大事记');
      await see('加入大事记');
      await page(me);
      await see(title);
      expect(find.text('家庭大事记'), findsNothing);
      await page(parent);
      await hit('管理我的故事');
      await hit('撤回原分享');
      await see('分享原记录 · 故事全文、照片预览、修复记录');
      await hit('分享原记录 · 故事全文、照片预览、修复记录');
      await see('授权展示关系');
      await page(me);
      await see('暂无获准展示');
      expect(find.text(title), findsNothing);
    } else {
      link.delay = true;
      await hit('关系树与大事记');
      IdentityRepository.sessionRevision.value++;
      await t.pump(const Duration(seconds: 6));
      expect(find.text(title), findsNothing);
    }
  });
}
