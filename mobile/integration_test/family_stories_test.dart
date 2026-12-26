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

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('邀请补写、单篇分享、换号与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = StoryTransport();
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
                parentRole: 'father',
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
      final peer = await testSession(api, otherPhone, '阿兰');
      if ((await api.myFamilies(peer.token)).items.isEmpty) {
        await repo.authenticated((api, token) async {
          final h = (await api.myFamilies(token)).items.single;
          final invite = await api.inviteElder(
            ElderRequest(
              familyId: h.familyId,
              childRef: h.children.single.childRef,
              rosterVersion: h.rosterVersion,
              yangyangId: peer.profile.yangyangId,
              role: 'maternal_grandmother',
              requestId: const Uuid().v4(),
            ),
            token,
          );
          await api.decideElder(
            ElderDecision(
              invitationId: invite.invitationId,
              decision: 'accept',
            ),
            peer.token,
          );
        });
      }
      await api.signOut(peer.token);
    }
    Future<void> open([String? number]) async {
      if (number != null) {
        await repo.signOut();
        await t.pump();
        expect(find.textContaining('穿鞋'), findsNothing);
        await repo.login(number, testPassword);
        await repo.authenticated((api, t) async {
          final device = (await api.deviceBoard(t)).here;
          expect(
            (await api.approveDevice(
              DeviceApproval(
                code: device.code,
                recover: true,
                password: testPassword,
              ),
              t,
            )).trusted,
            isTrue,
          );
        });
      }
      final me = (await repo.diaryOwner())!;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(key: UniqueKey(), home: LifeTimeline(me, repo)),
        ),
      );
      await hit('同一天的两种讲法');
      await see('豆豆');
    }

    const dad = '我要自己穿鞋', gran = '穿鞋去看云';
    await open();
    if (!restore) {
      await hit('选择孩子和家人');
      await t.enterText(find.byType(TextField).first, '2025-01-01');
      await t.enterText(find.byType(TextField).last, dad);
      await hit('仅自己保存');
      await see(dad);
      await hit('邀请补写');
      await hit('确认邀请');
      await see('已邀请');
      await open(otherPhone);
      expect(find.textContaining(dad), findsNothing);
      await hit("补写我的版本");
      await t.enterText(find.byType(TextField).last, gran);
      await hit('保存我的版本');
      await see(gran);
      await open(phone);
      expect(find.textContaining(gran), findsNothing);
      await hit('只分享这一篇');
      await hit('确认分享');
      await see('已分享给');
      final mine = await repo.authenticated((api, t) => api.familyStories(t));
      final event = mine.items.single.event;
      expect(link.share, {
        'event': event,
        'action': 'share',
        'day': '',
        'quote': '',
        'target': '',
      });
      expect(mine.items.single.received, isEmpty);
      expect(mine.items.single.source, isEmpty);
      await repo.authenticated(
        (api, t) =>
            api.changeStory(StoryAction(event: event, action: 'share'), t),
      );
      final archive = await repo.authenticated((api, t) => api.archiveTexts(t));
      expect(archive.texts, isEmpty);
      await open(otherPhone);
      await see(dad);
      await see(gran);
      final received = (await repo.authenticated(
        (api, t) => api.familyStories(t),
      )).items.single;
      expect(received.mine, gran);
      expect(received.shared, isFalse);
      expect(received.received, dad);
      expect(received.source, '爸爸 · 小禾');
      expect(received.event, event);
      await see('爸爸 · 小禾');
      await see('姥姥 · 阿兰');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await hit('导出预览');
      await see('没有符合条件的素材');
      expect(find.textContaining('穿鞋'), findsNothing);
      await open(phone);
    } else {
      await see(dad);
      expect(find.textContaining(gran), findsNothing);
      await hit('撤回我的版本');
      await hit('确认撤回');
      await see('我的版本已撤回');
      final event = (await repo.authenticated((api, t) => api.familyStories(t)))
          .items
          .single
          .event;
      Future<void> replay() async {
        await expectLater(
          repo.authenticated(
            (api, t) =>
                api.changeStory(StoryAction(event: event, action: 'share'), t),
          ),
          throwsA(
            isA<ApiFailure>().having(
              (e) => e.code,
              'code',
              'story_unavailable',
            ),
          ),
        );
      }

      await replay();
      await open(otherPhone);
      await see(gran);
      expect(find.textContaining(dad), findsNothing);
      if (const bool.fromEnvironment('EXPIRE_STORY')) {
        // The external fixture expires only the test child's management after withdrawal.
        for (
          var i = 0;
          i < 30 && find.textContaining(gran).evaluate().isNotEmpty;
          i++
        ) {
          await t.pump(const Duration(seconds: 1));
          if (find.text('刷新').evaluate().isNotEmpty) await hit('刷新');
        }
        await see('还没有可邀请');
        expect(find.textContaining(gran), findsNothing);
        await replay();
      }
    }
    await t.pumpWidget(const SizedBox());
  });
}

class StoryTransport extends Transport {
  Map<String, dynamic>? share;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (path == '/v1/stories' && body?['action'] == 'share') share = body;
    return super.send(method, path, body: body, token: token);
  }
}
