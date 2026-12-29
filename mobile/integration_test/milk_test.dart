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
import 'package:yangyang/features/feeding.dart';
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
    if (path.endsWith('/milk-record') && body?['kind'] == '取用' && drop) {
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
  testWidgets('分侧计时、冷启与取用重试', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      aOptions: AndroidOptions(storageNamespace: 'milk322'),

      iOptions: IOSOptions(
        accountName: 'milk322',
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
    const marker = 'milk-session-check';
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
    final child = (await repo.authenticated((api, t) => api.managedChildren(t)))
        .items
        .single;
    final target =
        '${child.familyId}/${child.childRef}/${child.authorizationRef}';
    Future<void> open() async {
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => FeedingPage(repo, target, '豆豆'),
                ),
              ),
              child: const Text('喂养'),
            ),
          ),
        ),
      );
      await hit('喂养');
      await hit('亲喂和吸奶计时');
    }

    await open();
    if (!cold) {
      if (const bool.fromEnvironment('LOCK_TEST')) {
        await hit('左侧开始');
        await Future<void>.delayed(const Duration(seconds: 2));
        await hit('换到右侧');
        await see('换到左侧');
        await hit('开启锁屏计时');
        if (const bool.fromEnvironment('LOCK_ANDROID')) {
          await see('关闭锁屏计时');
          debugPrint('LOCK_ACTIVE');
          await Future<void>.delayed(const Duration(seconds: 8));
          await hit('关闭锁屏计时');
          await see('开启锁屏计时');
        } else {
          await see('当前无法显示');
          if (const bool.fromEnvironment('KILL_ACTIVE')) {
            debugPrint('KILL_ACTIVE_READY');
            await Future<void>.delayed(const Duration(seconds: 45));
          }
        }
        return;
      }
      await hit('吸奶');
      await hit('左侧开始');
      await see('换到右侧');
      await Future<void>.delayed(const Duration(seconds: 2));
      await hit('换到右侧');
      await see('换到左侧');
      debugPrint('MILK_READY');
      await Future<void>.delayed(const Duration(seconds: 15));
      await hit('喂养');
      await hit('亲喂和吸奶计时');
      await see('换到左侧');
      debugPrint('MILK_RESUMED');
      await Future<void>.delayed(const Duration(seconds: 45));
      return;
    }
    await see('换到左侧');
    final finish = t
        .widget<FilledButton>(find.widgetWithText(FilledButton, '结束计时'))
        .onPressed!;
    await hit('结束计时');
    await see('待确认');
    if (const bool.fromEnvironment('LOCK_TEST')) {
      finish();
      await t.pumpAndSettle();
      expect(find.text('结束计时'), findsNothing);
      expect(
        (await repo.authenticated(
          (a, t) => a.milkHistory(FeedScope(target: target), t),
        )).items,
        isEmpty,
      );
      await hit('确认实记');
      await see('上次亲喂');
      expect(
        (await repo.authenticated(
          (a, t) => a.milkHistory(FeedScope(target: target), t),
        )).items.length,
        1,
      );
      return;
    }
    await t.enterText(find.byType(TextField).first, '30');
    await t.enterText(find.byType(TextField).last, '50');
    await hit('确认实记');
    await see('剩余 80 毫升');
    await hit('取用这批');
    await t.enterText(find.byType(TextField).first, '25');
    await hit('确认取用');
    await see('回执未确认');
    await hit('联网核对');
    await hit('原单重试');
    await see('剩余 55 毫升');
    await hit('右侧开始');
    await see('换到左侧');
    await Future<void>.delayed(const Duration(seconds: 2));
    await hit('结束计时');
    await hit('确认实记');
    await see('上次亲喂');
    await t.drag(find.byType(ListView).first, const Offset(0, -480));
    await t.pumpAndSettle();
    await see('剩余 55 毫升');
  });
}
