import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/children/presentation/growth_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/tooth') && drop) {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }

  bool drop = true;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('乳牙更正、脱落、冷启补填恒牙与丢回执', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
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

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'teeth-session-check';
    if (!cold) {
      await testAccount(repo, const String.fromEnvironment('PHONE'), '虚构小禾');
      await repo.authenticated((api, token) async {
        if ((await api.myGrowth(token)).items.isEmpty) {
          await api.confirmSoloChild(
            ConfirmedChild(
              requestId: const Uuid().v4(),
              nickname: '豆豆',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
        final family = (await api.myFamilies(token)).items.single;
        if (family.children.length == 1) {
          await api.confirmFamilyChild(
            ConfirmedFamilyChild(
              familyId: family.familyId,
              rosterVersion: family.rosterVersion,
              requestId: const Uuid().v4(),
              nickname: '小麦',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
      });
    }
    final digest = sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    link.offline = cold;
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    if (cold) {
      await see("无法核对");
      expect(find.textContaining("乳牙图"), findsNothing);
      link.offline = false;
      await t.tap(find.byIcon(Icons.refresh));
    }
    await see('豆豆');
    await hit('豆豆');
    await see('登记身高体重');

    if (!cold) {
      await hit('记长牙');
      await hit('上左1');
      await t.enterText(find.byType(TextFormField), '2025-02-04');
      await hit('保存长牙');
      await see('未收到回执');
      await hit('记长牙');
      await hit('上左1✓');
      await see('原日期 2025-02-04');
      await hit('上右2');
      await t.enterText(find.byType(TextFormField), '2025-03-02');
      await hit('保存长牙');
      await see('已保存长牙');
      await hit('记长牙');
      await hit('上左1✓');
      await hit('更正牙位');
      expect(
        t.widget<TextButton>(find.byKey(const ValueKey('UR2'))).onPressed,
        isNull,
      );
      await hit('下右3');
      await see('从上左1移到下右3');
      await t.enterText(find.byType(TextFormField), '2025-02-05');
      await hit('保存更正');
      await see('已保存长牙');
    }
    await hit('记长牙');
    expect(find.text('上左1'), findsOneWidget);
    expect(find.text('上左1✓'), findsNothing);
    await hit('下右3✓');
    await see('原日期 2025-02-05');
    await hit('上右2✓');
    await see('原日期 2025-03-02');
    await hit('关闭牙位图');
    await hit('记换牙');
    await hit('下右3✓');
    await see('上左1 · 乳牙长出 2025-02-04 · 我');
    await see('下右3 · 更正 2025-02-05 · 我');
    if (!cold) {
      await t.enterText(find.byType(TextFormField), '2025-02-03');
      await hit('保存脱落');
      await see('不能早于');
      await t.enterText(find.byType(TextFormField), '2026-01-04');
      await hit('保存脱落');
      await see('保存后无法修改');
      await hit('确认保存');
      await see('已保存换牙');
      await hit('记换牙');
      await hit('下右3✓');
    }
    await see('下右3 · 乳牙脱落 2026-01-04 · 我');
    await see('恒牙萌出可日后补填');
    if (cold) {
      await t.enterText(find.byType(TextFormField), '2026-02-10');
      await hit('保存萌出');
      await see('保存后无法修改');
      await hit('确认保存');
      await see('未收到回执');
      await hit('记换牙');
      await hit('下右3✓');
      await see('下右3 · 恒牙萌出 2026-02-10 · 我');
      await see('下右3 · 乳牙脱落 2026-01-04 · 我');
      await see('上左1 · 乳牙长出 2025-02-04 · 我');
    }
    await hit('上右2✓');
    expect(find.textContaining('2026-01-04'), findsNothing);
    await see('保存脱落');
    await hit('关闭牙位图');
    await hit('小麦');
    await see('小麦 · 代管中');
    await hit('记长牙');
    expect(find.text('下右3'), findsOneWidget);
    expect(find.text('上右2'), findsOneWidget);
    await hit('关闭牙位图');
    if (cold) {
      await repo.signOut();
      await testAccount(
        repo,
        const String.fromEnvironment('OTHER_PHONE'),
        '虚构阿禾',
      );
      await t.pumpAndSettle();
      expect(find.textContaining('豆豆'), findsNothing);
      expect(
        (await repo.authenticated((api, t) => api.myGrowth(t))).items,
        isEmpty,
      );
    }
  });
}
