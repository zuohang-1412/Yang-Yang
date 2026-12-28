import 'dart:convert';

import 'package:archive/archive.dart';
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
  testWidgets('小禾逐段授权，豆豆只带走一段', (t) async {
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

    Future<void> play() async {
      await hit('播放核对');
      await see('毫秒');
      await t.pump(const Duration(milliseconds: 900));
      final progress = t.widget<Text>(find.textContaining('毫秒').last).data!;
      debugPrint('回放进度 $progress');
      expect(int.parse(progress.split(' ').first), greaterThan(0));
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
      await invite();
      await hit('拒绝');
      await see('暂无口述片段');
      await save(one);
      await hit('允许记忆馆展示');
      await see('撤回展示');
      await page(me);
      await see('仅供整理');
      await page(parent);
      await hit('允许整理人转交');
      await see('撤回转交');
      await save(two);
      await hit('允许整理人转交');
      await see('撤回转交');
      await page(me);
      await hit('勾选转交');
      await hit('勾选转交');
      await hit('导出试读');
      await see('转交清单');
      await hit('移出选段');
      expect(find.textContaining('转交清单'), findsNothing);
      await page(parent);
      Future<void> firstAction(String label) async {
        final target = find.descendant(
          of: find
              .ancestor(of: find.text(one), matching: find.byType(Card))
              .first,
          matching: find.text(label),
        );
        await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      await firstAction('撤回转交');
      await firstAction('删除片段');
      await hit('确认彻底删除');
      await page(me);
      await see(two);
      expect(find.text(one), findsNothing);
      await hit('读取原声');
      await play();
      await hit('勾选转交');
      await hit('导出试读');
      await see('转交清单');
      List<int>? payload;
      oralDestination = (file) async {
        payload = await file.readAsBytes();
        debugPrint('已读取转交包');
      };
      await hit('核对授权并导出 ZIP');
      await see('请核对接收端');
      final zip = ZipDecoder().decodeBytes(payload!);
      expect(zip.files.map((e) => e.name), ['clip-1.wav', 'index.json']);
      expect(zip.files.first.content, orderedEquals(second));
      final index = utf8.decode(zip.files.last.content);
      expect(index, contains(two));
      expect(index, contains('小禾'));
      expect(index, contains('豆豆'));
      for (final word in [one, '阿远', '爷爷', 'YY', 'family', 'ref']) {
        expect(index, isNot(contains(word)));
      }

      link.offline = true;
      await see('暂时无法核对');
      expect(find.text(two), findsNothing);
      link.offline = false;
      await see(two);
      link.delay = true;
      await see('暂时无法核对');
      await t.pump(const Duration(seconds: 3));
      expect(find.text(two), findsNothing);
      link.delay = false;
    }
    await page(me);
    await see(two);
    expect((await board()).items.single.transfer, isTrue);
    await page(father);
    await see('暂无口述片段');
    expect(find.text(two), findsNothing);
    await page(parent);
    await see(two);
    await see('撤回转交');
    await see('允许记忆馆展示');
    await mount(me);
  });
}
