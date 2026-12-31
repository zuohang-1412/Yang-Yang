import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'care_route.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/play_book.dart';

class _Repo extends IdentityRepository {
  _Repo(super.api, super.vault);
  bool drop = false;
  bool revoke = false, other = true;
  @override
  Future<List<LetterChild>> letterChildren(String owner, int revision) async {
    final items = await super.letterChildren(owner, revision);
    if (items.isEmpty) return items;
    return [
      if (!revoke) ...items,
      if (other)
        (
          target: 'other/kid/grant',
          label: '虚构二家 · 云云',
          version: 1,
          storyRef: 'other',
        ),
    ];
  }

  @override
  Future<PlayBook> playBook(
    String owner,
    int revision,
    String family,
    List<LetterChild> people,
    bool Function() active, {
    Map<String, dynamic>? change,
  }) async {
    final result = await super.playBook(
      owner,
      revision,
      family,
      people,
      active,
      change: change,
    );
    if (drop && change != null) {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('亲子活动组合筛选与参与', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);

    const phase = int.fromEnvironment('PHASE');
    const first = phase == 1;
    const n = int.fromEnvironment('FIXTURE');

    final repo = _Repo(ApiClient(link), vault);
    ProviderContainer container() => ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    final c = container();
    addTearDown(() => c.dispose());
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
      if (f.last.hitTestable().evaluate().isEmpty) {
        await Scrollable.ensureVisible(t.element(f.last), alignment: 0.25);
        await t.pumpAndSettle();
      }
      await t.tap(f.last.hitTestable());
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await hit('家人');
      await openGrantRoute(t);
      await see('临时照护');
    }

    final account = n;
    const key = 'play-test-session';
    Future<String> fingerprint() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (first) {
      await repo.login('1390000$account', 'fictional-test-$account');
      await vault.write(key: key, value: await fingerprint());
    } else {
      expect(await fingerprint(), await vault.read(key: key));
    }

    await open();

    await hit('亲子活动库');
    await see('收藏 洗手小鼓');
    final owner = (await repo.diaryOwner())!;
    final rev = IdentityRepository.sessionRevision.value;
    final kids = (await repo.letterChildren(owner, rev)).take(2).toList();
    final names = kids.map((c) => c.label.split(' · ').last).toList();
    Future<void> date(String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '参与日 YYYY-MM-DD',
      );
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    if (first) {
      await hit('3–4岁');
      await hit('生活自理');
      await hit('纸笔');
      await see('没有符合条件');
      await hit('徒手');
      await hit('收藏 洗手小鼓');
      await see('取消收藏 洗手小鼓');
      await hit('仅看收藏');
      await see('暂无参与记录');
      for (final name in names) {
        await hit(name);
      }
      await date('2024-02-29');
      repo.drop = true;
      await hit('记一次 洗手小鼓');
      await see('核对并重试');
      await hit('核对并重试');
      await see('2024-02-29 · 共 1 场');
      await hit('查生活自理');
      await hit('查律动');
      await hit('查拼图');
      await see('暂无参与记录');
      await hit('查拼图');
      for (final name in names) {
        await hit('查 $name');
        await see('2024-02-29 · 共 1 场');
      }
      await hit('查 ${names.last}');
      await hit('记一次 洗手小鼓');
      await hit('取消登记');
      await see('2024-02-29 · 共 1 场');
      await hit('记一次 洗手小鼓');
      await hit('确实又做了一次');
      await see('2024-02-29 · 共 2 场');
      await date('2024-03-01');
      await hit('记一次 洗手小鼓');
    }
    await see('2024-03-01 · 共 1 场');
    await see('2024-02-29 · 共 2 场');
    await see('取消收藏 洗手小鼓');
    if (!first) {
      await hit('虚构二家');
      await see('暂无参与记录');
      expect(find.text('取消收藏 洗手小鼓'), findsNothing);
      await hit(kids.first.label.split(' · ').first);
      await see('2024-02-29 · 共 2 场');
      repo.other = false;
      await hit('取消收藏 洗手小鼓');
      await see('家庭授权有变化');
      expect(find.text('虚构二家'), findsNothing);
      await hit('重新核对');
      await see('2024-02-29 · 共 2 场');
      repo.drop = true;
      await hit('收藏 半边太阳');
      await see('核对并重试');
      repo.other = true;
      repo.revoke = true;
      await hit('核对并重试');
      await see('家庭授权有变化');
      expect(find.textContaining('共 2 场'), findsNothing);
      await hit('重新核对');
      await see('虚构二家');
      await see('暂无参与记录');
      expect(find.text('取消收藏 半边太阳'), findsNothing);
      await repo.signOut();
      await t.pumpAndSettle();
      await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
      await t.pumpAndSettle();
      expect(find.textContaining('共 2 场'), findsNothing);
      await expectLater(
        repo.playBook(
          owner,
          rev,
          kids.first.target.split('/').first,
          kids,
          () => true,
        ),
        throwsA(isA<ApiFailure>()),
      );
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
