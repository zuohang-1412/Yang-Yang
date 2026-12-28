import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:yangyang/features/oral_history.dart';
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
    if (path.endsWith('/oral-history')) debugPrint('核验 ${body?["action"]}');
    if (delay && path.endsWith('/oral-history')) {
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
  testWidgets('小禾生前逐段指定豆豆，撤回一段且不交付', (t) async {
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
    Future<void> mount(IdentityRepository user) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(user)],
          child: const YangYangApp(),
        ),
      );
      await hit('家人');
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
    Future<OralBoard> board() async => api.oralHistory(
      OralRequest(family: family, action: 'list'),
      await token(vault),
    );
    Future<void> page(IdentityRepository who) async {
      await mount(who);
      await hit('家庭口述史');
      await see('邀请讲述人');
    }

    const one = '小时候我在河边放风筝', two = '我第一次乘火车去看海';
    final voices = await link.send('GET', '/fixture-voices');
    final first = base64Decode(voices['VOICE1'] as String);
    final second = base64Decode(voices['VOICE2'] as String);
    expect(first, isNot(equals(second)));
    Future<void> invite() async {
      await page(me);
      final name = (await board()).peers
          .singleWhere((x) => x.name.startsWith('小禾'))
          .name;
      await hit('邀请 $name');
      await see('撤销邀请');
      await page(parent);
      await see('选择原声');
    }

    Future<void> save(String words) async {
      await invite();
      oralPicker = () async =>
          XFile.fromData(words == one ? first : second, name: '阿远.wav');
      await hit('选择原声');
      await see('只有我的讲述');
      await t.enterText(find.byType(TextField).last, words);
      await hit('只有我的讲述，不含其他亲友信息');
      await hit('同意保存这段原声和文字');
      await see(words);
    }

    addTearDown(() {
      oralPicker = null;
      oralDestination = null;
    });
    if (!cold) {
      final peer = (await api.oralHistory(
        OralRequest(family: family, action: 'list'),
        await token(originalParent),
      )).peers.singleWhere((p) => p.name.startsWith('豆豆'));
      Future<void> plan(String words, String condition) async {
        await save(words);
        await hit('纪念与授权留存');
        await hit('指定 ${peer.name}');
        await hit(condition);
        await see('预览 · $words');
        await see('接收人 · ${peer.name}');
        if (words == one) {
          // A competing client completes both changes before the next list.
          final owner = await token(originalParent);
          final clip = (await api.oralHistory(
            OralRequest(family: family, action: 'list'),
            owner,
          )).items.single;
          await api.oralHistory(
            OralRequest(
              family: family,
              action: 'plan',
              ref: clip.ref,
              recipient: peer.ref,
              expected: peer.name,
              condition: 'review',
            ),
            owner,
          );
          await api.oralHistory(
            OralRequest(
              family: family,
              action: 'withdraw',
              ref: clip.ref,
              revision: 1,
            ),
            owner,
          );
          await see('纪念与授权留存');
          expect(find.text('确认留存安排'), findsNothing);
          expect(find.textContaining('预览 ·'), findsNothing);
          await hit('纪念与授权留存');
          await hit('指定 ${peer.name}');
          await hit(condition);
          await see('预览 · $words');
        }
        await hit('确认留存安排');
        await see('已指定 · ${peer.name}');
      }

      await plan(one, '身后人工核验通过');
      await plan(two, '核验通过且已满一周年');
      await see('已留存 2 项');
      await hit('撤回这项安排');
      await see('已留存 1 项');
      link.offline = true;
      await see('暂时无法核对');
      expect(find.textContaining('已指定'), findsNothing);
      link.offline = false;
      await see('已留存 1 项');
      link.delay = true;
      await see('暂时无法核对');
      await t.pump(const Duration(seconds: 3));
      expect(find.textContaining('已指定'), findsNothing);
      link.delay = false;
    }
    await page(parent);
    await see('已留存 1 项');
    await see('已指定 · 豆豆');
    await page(me);
    await see(two);
    expect(find.textContaining('已指定'), findsNothing);
    expect(
      (await board()).items.every((x) => x.condition.isEmpty && !x.transfer),
      isTrue,
    );
    await page(father);
    await see('暂无口述片段');
    expect(find.text(two), findsNothing);
    if (cold) {
      final owner = await token(originalParent);
      final current = await api.oralHistory(
        OralRequest(family: family, action: 'list'),
        owner,
      );
      final target = current.peers.singleWhere((p) => p.name.startsWith('豆豆'));
      final removed = current.items.singleWhere((x) => x.condition.isEmpty);
      final remaining = current.items.singleWhere(
        (x) => x.condition.isNotEmpty,
      );
      expect(removed.revision, removed.transcript == one ? 4 : 2);
      expect(remaining.revision, remaining.transcript == one ? 3 : 1);
      final replay = OralRequest(
        family: family,
        action: 'plan',
        ref: removed.ref,
        expected: target.name,
        recipient: target.ref,
        condition: removed.transcript == one ? 'review' : 'anniversary',
      );
      Future<bool> attempt(OralRequest request, String session) async {
        try {
          await api.oralHistory(request, session);
          return true;
        } on ApiFailure {
          return false;
        }
      }

      expect(await attempt(replay, owner), isFalse);
      final withdraw = OralRequest(
        family: family,
        action: 'withdraw',
        ref: remaining.ref,
        revision: remaining.revision,
      );
      expect(await attempt(withdraw, await token(vault)), isFalse);
      await page(parent);
      await see('已留存 1 项');
      await link.send('POST', '/lose-editor/$family');
      await see('成员资格待复核');
      expect(find.textContaining('已指定'), findsNothing);
      expect(find.text(two), findsNothing);
      final results = await Future.wait([
        attempt(withdraw, owner),
        attempt(withdraw, owner),
      ]);
      expect(results.where((x) => x).length, 1);
      await see('暂无口述片段');
      expect(await attempt(replay, owner), isFalse);
    } else {
      await mount(me);
    }
  });
}
