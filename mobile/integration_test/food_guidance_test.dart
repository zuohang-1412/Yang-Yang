import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'accounts.dart';

import 'package:yangyang/features/food_guidance.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;
  int blocked = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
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
  testWidgets('本机食材分阶段核对', (t) async {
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

    expect(Transport.origin, 'http://127.0.0.1:19353');
    expect(n, anyOf(9351, 9353));
    const key = 'guidance-session';
    Future<String> fingerprint() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (first) {
      await testAccount(repo, '1390000$n', '食材甲');
      await vault.write(key: key, value: await fingerprint());
    } else {
      expect(await fingerprint(), await vault.read(key: key));
    }
    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('个人空间'));
      await hit('个人工具');
      await hit('按人管理健康档案');
      await hit('能不能吃');
      await see('先选阶段');
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('NHS'), findsNothing);
    }

    await open();
    if (!first) {
      await t.pumpWidget(const SizedBox.shrink());
      await repo.signOut();
      await testAccount(repo, '1390000${n + 1}', '食材乙');
      await open();
    }
    link.offline = true;
    await hit('孕期');
    final input = find.byType(TextField);
    expect(t.widget<TextField>(input).controller!.text, isEmpty);
    Future<void> query(String name, String result) async {
      await t.enterText(input, name);
      await hit('查资料');
      await see(result);
    }

    await query('鲨鱼', '孕妇');
    await hit('宝宝辅食');
    expect(find.textContaining('孕妇'), findsNothing);
    await hit('查资料');
    await see('神经系统');
    await query('蜂蜜', '肉毒');
    await hit('孕期');
    await query('蜂蜜', '暂时没有可核对的资料');
    await query('虚构食材', '暂时没有可核对的资料');
    expect(link.blocked, 0);
    await t.pumpWidget(
      MaterialApp(home: FoodGuidance(clock: () => DateTime.utc(2027, 2))),
    );
    await hit('宝宝辅食');
    await query('鲨鱼', '暂时没有可核对的资料');
  });
}
