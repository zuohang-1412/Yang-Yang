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
    if (path.endsWith('/measurements') && drop) {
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
  testWidgets('身高体重同日实测和重试', (t) async {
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
    const marker = 'measurement-session-check';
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
      expect(find.textContaining("102.0 cm"), findsNothing);
      link.offline = false;
      await t.tap(find.byIcon(Icons.refresh));
    }
    await see('登记身高体重');
    Future<void> enter(String time, String cm, String kg) async {
      await hit('登记身高体重');
      final values = ['2025-02-01', time, cm, kg];
      for (var i = 0; i < 4; i++) {
        await t.enterText(find.byType(TextFormField).at(i), values[i]);
      }
      await hit('核对单位');
      await hit('确认记录');
    }

    if (!cold) {
      await enter('07:15', '102.0', '16.25');
      await see('未自动重发');
      link.offline = true;
      await t.tap(find.byIcon(Icons.refresh));
      await see('无法核对');
      link.offline = false;
      await t.tap(find.byIcon(Icons.refresh));
      await see('重试原笔');
      await hit(t.widget<Text>(find.textContaining('重试原笔')).data!);
      await see('已登记测量');
      await enter('19:15', '', '16.300');
      await see('16.300 kg');
      await enter('20:10', '103', '');
    }
    await see('体重 未记录');
    await see('16.300 kg');
    await see('102.0 cm');
    final rows = await repo.authenticated((api, t) => api.myGrowth(t));
    expect(rows.items.single.entries.length, 3);
  });
}
