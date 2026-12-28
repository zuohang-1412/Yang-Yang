import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:yangyang/features/legacy.dart';
import 'package:yangyang/features/reminders.dart' as storage;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/family_gift.dart'
    show ContributionPlayer, ContributionPlayerState;

import 'accounts.dart';
import 'backup_sample.dart';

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
    if (path.endsWith('/legacy')) debugPrint('核验 ${body?["action"]}');
    if (delay && path.endsWith('/legacy')) {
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
  testWidgets('按人预览、单独核对健康、改意愿及撤回', (t) async {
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

    final vault = store('newHome$fixture');

    final originalParent = store('originalParent$fixture');

    final fatherStore = store('originalFather$fixture');
    final father = IdentityRepository(api, fatherStore);
    final parent = IdentityRepository(api, originalParent);
    final me = IdentityRepository(api, vault);

    Future<String> token(FlutterSecureStorage v) async =>
        (await v.read(key: IdentityRepository.sessionKey))!;
    const cold = bool.fromEnvironment('READ_BACK');
    Future<List<Map<String, dynamic>>> rows(String id) async {
      final data = await originalParent.read(key: 'diary.$id');
      return [if (data != null) jsonDecode(data) as Map<String, dynamic>];
    }

    Future<void> mount(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            identityProvider.overrideWithValue(user),
            legacyRowsProvider.overrideWithValue(rows),
          ],
          child: const YangYangApp(),
        ),
      );
      await t.pumpAndSettle();
      for (
        var i = 0;
        i < 160 && find.byTooltip('个人空间').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.tap(find.byTooltip('个人空间'));
      await hit('时光传承');
      await hit('家庭 · 七人原家');
    }

    if (!cold) {
      final mom = await testAccount(parent, '139000${fixture}3', '小禾');
      final kid = await testAccount(me, '139000${fixture}1', '豆豆');

      await link.send(
        'POST',
        '/new-home/$fixture',
        body: {
          'id': kid.profile.yangyangId,
          'parent': mom.profile.yangyangId,

          'father': (await testAccount(
            father,
            '139000${fixture}4',
            '阿远',
          )).profile.yangyangId,
        },
      );
    }
    final family = (await api.localFamilies(await token(vault)))
        .items
        .single
        .familyId;
    final owner = (await parent.diaryOwner())!;
    final auth = await token(originalParent);
    final child = await token(vault);
    final roster = await api.oralHistory(
      OralRequest(family: family, action: 'list'),
      auth,
    );
    final first = roster.peers.singleWhere((p) => p.name.startsWith('豆豆'));
    final second = roster.peers.singleWhere((p) => p.name.startsWith('阿远'));
    final mine = (await api.oralHistory(
      OralRequest(family: family, action: 'list'),
      child,
    )).peers.singleWhere((p) => p.name.startsWith('小禾'));
    const letter = '春天的第一封信';
    const words = '小时候在河边放风筝';
    const diary = '只给豆豆的那一页';
    final voices = await link.send('GET', '/fixture-voices');
    if (!cold) {
      await originalParent.write(
        key: 'diary.$owner',
        value: jsonEncode({
          'author': owner,
          'subject': '自己',
          'id': 'page',
          'recipients': [],
          'kind': '日记',
          'body': diary,
          'time': DateTime.now().toIso8601String(),
        }),
      );
      const ref = 'b41afc48-c13e-4f28-aa19-8ff347ea18bd';
      await api.oralHistory(
        OralRequest(
          family: family,
          action: 'invite',
          ref: ref,
          recipient: mine.ref,
        ),
        child,
      );
      await api.oralHistory(
        OralRequest(
          family: family,
          action: 'save',
          ref: ref,
          audio: voices['VOICE1'] as String,
          transcript: words,
          solo: true,
        ),
        auth,
      );
      await api.oralHistory(
        OralRequest(
          family: family,
          action: 'plan',
          ref: ref,
          recipient: first.ref,
          expected: first.name,
          condition: 'review',
        ),
        auth,
      );
      Future<void> add(
        OralPeer target,
        String kind,
        String raw, {
        bool joint = false,
      }) async {
        final digest = sha256
            .convert(
              ['影像', '视频', '语音'].contains(kind)
                  ? base64Decode(raw)
                  : utf8.encode(raw),
            )
            .toString();
        final health = kind == '身高体重变化';
        await storage.vault.write(
          key: 'gift.v1.$owner.$family.${target.ref}.$digest',
          value: raw,
        );
        var item = await api.giftAction(
          GiftAction(
            family: family,
            recipient: target.ref,
            digest: digest,
            kind: kind,
            action: 'register',
            occurred: '2025-01-02',
            people: joint ? [GiftPerson(ref: second.ref)] : [],
            subject: health ? mine.ref : '',
          ),
          auth,
        );
        Future<void> allow(String session) async {
          item = await api.giftAction(
            GiftAction(
              family: family,
              recipient: target.ref,
              digest: digest,
              creator: mine.ref,
              stamp: item.stamp,
              action: health ? 'healthAllow' : 'allow',
            ),
            session,
          );
        }

        await allow(auth);
        if (joint) {
          expect(item.ready, isFalse);
          await allow(await token(fatherStore));
        }
        expect(item.ready, isTrue);
      }

      await add(first, '家书', letter, joint: true);
      await add(first, '视频', base64Encode(sampleVideo()));
      await add(first, '语音', voices['VOICE2'] as String);
      await add(
        first,
        '影像',
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      await add(first, '成长里程碑', '我的回忆录首页');
      await add(first, '身高体重变化', '160/50 → 161/51');
      await add(second, '家书', '阿远专属');
    }
    Future<void> choose(OralPeer p) async {
      await hit('查看 · ${p.name}');
      await see('接收人 · ${p.name}');
    }

    Future<ContributionPlayerState> playback({required bool video}) async {
      final player = find.byWidgetPredicate(
        (w) => w is ContributionPlayer && w.video == video,
      );
      final button = find.descendant(of: player, matching: find.text('播放核对'));
      expect(button, findsOneWidget);
      final state = t.state<ContributionPlayerState>(player);
      await Scrollable.ensureVisible(t.element(button), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(button);
      for (var i = 0; i < 100; i++) {
        await t.pump(const Duration(milliseconds: 100));
        final v = state.player?.value;
        if (v != null && v.position > Duration.zero) break;
      }
      final value = state.player!.value;
      expect(value.hasError, isFalse);
      expect(value.position, greaterThan(Duration.zero));
      debugPrint(
        '实际播放 video=$video ${value.position.inMilliseconds} / ${value.duration.inMilliseconds}',
      );
      return state;
    }

    await mount(parent);
    await choose(first);
    await see(words);
    if (!cold) {
      await hit('按人预览');
      await see('口述史已逐段确认');
      await see('整理人 豆豆');
      expect(find.text('确认本组安排'), findsNothing);
      final speech = await playback(video: false);
      await hit('返回修改');
      expect(speech.mounted, isFalse);
      await hit('仅指定篇目');
      await hit('确认日记意愿 · 仅指定篇目');
      await see(diary);
      for (final choice in [
        '选择家书',
        '选择语音',
        '选择影像',
        '选择视频',
        '作为回忆录篇章',
        '单独授权这份健康资料',
        '选择日记',
      ]) {
        await hit(choice);
      }
      await hit('核验通过且已满一周年');
      await hit('按人预览');
      await see('副本预览');
      await see('健康资料另行核验');
      await playback(video: true);
      await hit('确认本组安排');
      await see('已确认 7 项');
      await hit('按人预览');
      final movie = await playback(video: true);
      await choose(second);
      expect(movie.mounted, isFalse);
      expect(find.textContaining(words), findsNothing);
      expect(find.textContaining(letter), findsNothing);
      await hit('选择家书');
      await hit('按人预览');
      await see('阿远专属');
      expect(find.textContaining(diary), findsNothing);
      await hit('确认本组安排');
      await see('已确认 1 项');
      await choose(first);
      await hit('选择语音');
      await hit('按人预览');
      await hit('确认本组安排');
      await see('已确认 6 项');
      link.offline = true;
      await see('暂时无法核对');
      expect(find.textContaining(words), findsNothing);
      link.offline = false;
      await mount(parent);
      await choose(first);
      link.delay = true;
      await see('暂时无法核对');
      await t.pump(const Duration(seconds: 3));
      expect(find.textContaining(letter), findsNothing);
      link.delay = false;
    } else {
      await see('已确认 6 项');
      final old = await api.legacyIntent(
        LegacyRequest(
          family: family,
          recipient: first.ref,
          expected: first.name,
          action: 'list',
        ),
        auth,
      );
      final replay = LegacyRequest(
        family: family,
        recipient: first.ref,
        expected: first.name,
        action: 'save',
        revision: old.revision,
        entries: old.entries,
      );
      await expectLater(
        api.legacyIntent(replay, child),
        throwsA(isA<ApiFailure>()),
      );
      await hit('身后删除');
      await hit('确认日记意愿 · 身后删除');
      await see('已确认 5 项');
      await expectLater(
        api.legacyIntent(replay, auth),
        throwsA(isA<ApiFailure>()),
      );
      final source =
          'gift.v1.$owner.$family.${first.ref}.${sha256.convert(utf8.encode(letter))}';
      await storage.vault.write(key: source, value: '原稿已变');
      await see('暂时无法核对');
      expect(find.textContaining(letter), findsNothing);
      await storage.vault.write(key: source, value: letter);
      await mount(parent);
      await choose(first);
      await see('已确认 5 项');
      expect(find.textContaining(diary), findsNothing);
      expect((await rows(owner)).any((r) => r['body'] == diary), isTrue);
      await choose(second);
      await see('已确认 1 项');
      await hit('撤回本组安排');
      await see('已撤回本组安排');
      await choose(first);
      await hit('按人预览');
      final activeVideo = await playback(video: true);
      final item = (await api.giftBoard(auth)).items
          .singleWhere((i) => i.recipient == first.ref && i.kind == '家书');
      await api.giftAction(
        GiftAction(
          family: family,
          recipient: first.ref,
          digest: item.digest,
          creator: mine.ref,
          stamp: item.stamp,
          action: 'revoke',
        ),
        await token(fatherStore),
      );
      await see('暂时无法核对');
      expect(activeVideo.mounted, isFalse);
      expect(find.textContaining(letter), findsNothing);
      await mount(parent);
      await choose(first);
      await see('已暂停');
      await hit('撤回本组安排');
      await see('已撤回本组安排');
    }
    await mount(father);
    await choose(mine);
    expect(find.textContaining(letter), findsNothing);
    expect(find.textContaining(words), findsNothing);
    if (cold) {
      final replacement = IdentityRepository(api, store('newPeer$fixture'));
      final other = await testAccount(replacement, '139000${fixture}7', '阿远');
      await mount(parent);
      await choose(second);
      await hit('选择家书');
      await hit('按人预览');
      await see('阿远专属');
      await link.send(
        'POST',
        '/rebind/$family',
        body: {'id': other.profile.yangyangId},
      );
      await see('暂时无法核对');
      expect(find.textContaining('阿远专属'), findsNothing);
      await expectLater(
        api.legacyIntent(
          LegacyRequest(
            family: family,
            recipient: second.ref,
            expected: second.name,
            action: 'list',
          ),
          auth,
        ),
        throwsA(isA<ApiFailure>()),
      );
    }
  });
}
