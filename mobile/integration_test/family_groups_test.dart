import 'dart:convert';

import 'artwork_test.dart' show fixture;

import 'package:uuid/uuid.dart';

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
    if (delay && path.endsWith('/family-groups/image')) {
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
  testWidgets('亲友空间逐人预览、撤回与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);

    const number = int.fromEnvironment('YY_FIXTURE');
    expect(number, inInclusiveRange(1000, 9999));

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

    final me = IdentityRepository(api, store('friendsMe$number'));
    final elder = IdentityRepository(api, store('friendsElder$number'));
    const cold = bool.fromEnvironment('READ_BACK');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    if (!cold) {
      final p = await testAccount(me, '139000${number}1', '青禾');
      final e = await testAccount(elder, '139000${number}2', '春兰');
      final png = base64Encode(await (await fixture())!.readAsBytes());
      await me.authenticated((a, token) async {
        await a.confirmSoloChild(
          ConfirmedChild(
            requestId: const Uuid().v4(),
            nickname: '小禾',
            parentRole: 'father',
            guardianConsent: true,
          ),
          token,
        );
        final h = (await a.myFamilies(token)).items.single;
        final inv = await a.inviteElder(
          ElderRequest(
            familyId: h.familyId,
            childRef: h.children.single.childRef,
            rosterVersion: h.rosterVersion,
            yangyangId: e.profile.yangyangId,
            role: 'maternal_grandmother',
            requestId: const Uuid().v4(),
          ),
          token,
        );
        await elder.authenticated(
          (a, t) => a.decideElder(
            ElderDecision(invitationId: inv.invitationId, decision: 'accept'),
            t,
          ),
        );
        final c = (await a.managedChildren(token)).items.single;
        await a.changeArtwork(
          ArtworkRequest(
            requestId: const Uuid().v4(),
            familyId: h.familyId,
            childRef: c.childRef,
            authorizationRef: c.authorizationRef,
            created: '2026-01-02',
            words: '树',
            original: png,
            remove: false,
          ),
          token,
        );
        await a.writePrivateRecords(
          RecordChanges(
            importing: false,
            items: [
              RecordUpdate(
                kind: 'diary',
                record: const Uuid().v4(),
                version: 0,
                payload: jsonEncode({
                  'author': p.profile.yangyangId,
                  'kind': '时光日记',
                  'subject': '自己',
                  'body': '不共享正文',
                  'time': '2026-02-01T12:00:00',
                  'photo': png,
                }),
              ),
            ],
          ),
          token,
        );
      });
    }
    Future<void> open(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
      await hit('亲友空间');
      if (const bool.fromEnvironment('CHECK_CLOSED')) {
        await see('亲友空间暂未开放');
        expect(find.text('建组并加入'), findsNothing);
        await hit('停止本人的亲友分享');
        await hit('确认停止');
        await see('已停止本人');
        Navigator.of(t.element(find.textContaining('已停止本人'))).pop();
        await hit('我的');
        await hit('公开经验治理');
        await see('演练未开放');
        return;
      }
      await see('收到的分享');
    }

    if (!cold) {
      await open(me);
      if (const bool.fromEnvironment('CHECK_CLOSED')) return;
      await hit('建组并加入');
      await hit('按此人预览');
      await hit('旅行');
      await hit('预览');
      await hit('确认给此人看');
      await see('已分享 · 旅行');
      await hit('伴侣的父母');
      await hit('建组并加入');
      await hit('按此人预览');
      expect(find.text('已分享 · 旅行'), findsNothing);
      await hit('孩子作品');
      await hit('预览');
      await hit('确认给此人看');
      await see('已分享 · 孩子作品');
      await hit('长辈网页查看');
      await see('生成专属链接');
      for (final name in ['旅行', '孩子作品']) {
        final box = find.widgetWithText(CheckboxListTile, name);
        await Scrollable.ensureVisible(t.element(box), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(box);
        await t.pumpAndSettle();
      }
      await hit('评论');
      await hit('下载预览图');
      await hit('复制转发链接');
      await hit('1 小时');
      await hit('生成专属链接（2 项）');
      await see('复制专属链接');
      await hit('刷新邀请与记录');
      await see('撤销网页邀请');
      await open(elder);
      await hit('查看旅行');
      await see('查看孩子作品');
      return;
    }
    await open(elder);
    await hit('查看孩子作品');
    await see('查看旅行');
    link.offline = true;
    await hit('查看旅行');
    await see('重新核对');
    link.offline = false;
    await hit('重新核对');
    await see('查看旅行');
    await open(me);
    await hit('按此人预览');
    await hit('长辈网页查看');
    await see('撤销网页邀请');
    await hit('撤销网页邀请');
    await see('网页邀请已撤销');
    await hit('移除');
    await hit('建组并加入');
    await see('按此人预览');
    await open(elder);
    await see('查看孩子作品');
    expect(find.text('查看旅行'), findsNothing);
    final family = await me.authenticated(
      (a, t) async => (await a.myFamilies(t)).items.single.familyId,
    );
    link.delay = true;
    await t.tap(find.text("查看孩子作品"));
    await t.pump(const Duration(milliseconds: 400));
    await me.authenticated((a, t) async {
      final g = (await a.familyGroups(
        GroupRequest(family: family),
        t,
      )).groups.last;
      await a.familyGroups(
        GroupRequest(
          family: family,
          side: g.side,
          action: 'remove',
          reader: g.people.single.ref,
          revision: g.revision,
        ),
        t,
      );
    });
    await see('重新核对');
    await hit('重新核对');
    await see('暂无分享');
  });
}
