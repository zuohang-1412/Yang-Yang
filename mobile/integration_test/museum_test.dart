import 'dart:convert';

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

    const title = '旧车站', story = '第一次坐火车去海边';
    if (cold && const bool.fromEnvironment('YY_MUSEUM_REBIND')) {
      final family = await me.authenticated(
        (a, t) async => (await a.localFamilies(t)).items.single.familyId,
      );
      await page(parent);
      await hit('管理我的故事');
      await hit('授权展示关系、故事和照片');
      await see('撤销展示');
      await page(me);
      await hit(title);
      await see(story);
      final other = await link.send(
        'POST',
        '/museum-fixture',
        body: {'family': family, 'op': 'other'},
      );
      Future<MuseumBoard> query(String home) => me.authenticated(
        (a, t) => a.museum(MuseumRequest(family: home, action: 'list'), t),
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
              action: 'detail',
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
      await hit('保存本人原作');
      await hit('分享原记录');
      await see('授权展示关系');
      await page(me);
      await see('暂无获准展示');
      expect(find.text(title), findsNothing);
      await page(parent);
      await hit('管理我的故事');
      await hit('授权展示关系、故事和照片');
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
      await see('分享原记录');
      await hit('分享原记录');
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
