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

class _Link extends Transport {
  bool offline = false;
  int blocked = 0, writes = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/feed-record')) writes++;
    if (offline) {
      blocked++;
      throw const ApiFailure('network');
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('外婆记录辅食', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);

    const phase = int.fromEnvironment('PHASE');
    const first = phase == 1;
    const n = int.fromEnvironment('FIXTURE');

    final repo = IdentityRepository(ApiClient(link), vault);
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

    final account = n + 2;
    const key = 'food-test-session';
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
    await see('已接手 · 照护中');
    await hit('喂养记录');
    await see('最近同步');
    await see('豆豆');
    Future<void> enter(String label, String value) async {
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await t.ensureVisible(field);
      await t.enterText(field, value);
      await t.pumpAndSettle();
    }

    if (first) {
      await hit('克');
      await hit('辅食尝试');
      await enter('辅食名称', '清空再切换');
      await enter('辅食名称', '');
      await hit('辅食尝试');
      await hit('辅食尝试');
      await enter('辅食名称', '南瓜粥');
      await enter('食材', '南瓜、大米');
      await enter('实际吃下的量', '26');
      await enter('一句观察', '先闻了闻，吃了两口。');
      link.offline = true;
      await hit('暂存喂养草稿');
      await see('仅存本机');
      expect(link.writes, 0);
      link.offline = false;
      await hit('确认保存本次喂养');
      await see('喂养已保存');
    }
    await t.scrollUntilVisible(
      find.text('查辅食'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 10,
    );
    await hit('查辅食');
    await enter('搜索辅食、食材或观察', '南瓜');
    await see('进食次数 · 1');
    await see('记录人 · 家人$account');
    await see('先闻了闻，吃了两口。');
    await see('26.0 克');
    await enter('搜索辅食、食材或观察', '苹果');
    await see('进食次数 · 0');
    expect(find.textContaining('先闻了闻'), findsNothing);
    if (!first) {
      await repo.signOut();
      await t.pumpAndSettle();
      await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
      await t.pumpAndSettle();
      expect(find.text('查辅食'), findsNothing);
      expect(find.textContaining('先闻了闻'), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
