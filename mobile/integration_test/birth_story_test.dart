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
import 'package:yangyang/app/yangyang_app.dart';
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
    if (RegExp(
      '虚构晨光|虚构纸飞机|preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      fail('意外外发个人选择');
    }
    if (offline) throw const ApiFailure('network');

    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('出生故事', (t) async {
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

    const restore = bool.fromEnvironment('RESTORE');
    const phone = String.fromEnvironment('PHONE');
    const marker = 'birth-session-check';
    if (!restore) {
      await testAccount(repo, phone, '小禾');
      await repo.authenticated((api, token) async {
        if ((await api.managedChildren(token)).items.isNotEmpty) return;
        for (var i = 0; i < 30; i++) {
          try {
            final consent = await api.checkSoloChild(token);
            await api.registerSoloChild(
              SoloChildRequest(
                consentId: consent.consentId,
                requestId: const Uuid().v4(),
                nickname: '豆豆',
                parentRole: 'mother',
              ),
              token,
            );
            return;
          } on ApiFailure catch (e) {
            if (e.code != 'registration_consent_required') rethrow;
            await t.pump(const Duration(seconds: 1));
          }
        }
        fail('缺少模拟同意');
      });
    }
    if (!restore) {
      final owner = (await repo.diaryOwner())!;
      final rev = IdentityRepository.sessionRevision.value;
      final child = (await repo.letterChildren(owner, rev)).single;
      final rows = await repo.letters(owner, rev);
      if (rows.isEmpty) {
        final written = await repo.letters(
          owner,
          rev,
          expected: rows,
          body: '虚构纸飞机',
        );
        await repo.letters(
          owner,
          rev,
          expected: written,
          index: 0,
          child: child,
        );
      }
    }
    final token = (await vault.read(key: IdentityRepository.sessionKey))!;
    final digest = sha256.convert(token.codeUnits).toString();
    if (restore) {
      expect(await vault.read(key: marker) == digest, isTrue);
    } else {
      await vault.write(key: marker, value: digest);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('家人');
    await hit('家人');
    await hit('孩子的档案');
    await hit('给宝宝留出生故事');
    await see(' · 豆豆（');
    final label = t.widget<Text>(find.textContaining(' · 豆豆（')).data!;
    await hit(label);
    await see('保存出生故事');
    if (!restore) {
      await t.enterText(find.byType(TextField).last, '虚构晨光');
      link.offline = true;
      await hit('保存出生故事');
      await see('无法确认权限');
      link.offline = false;
      await hit('重新查找已有档案');
      await hit(label);
      await see('保存出生故事');
      await hit('保存出生故事');
    }
    await see('虚构晨光');
    expect(find.text('虚构晨光'), findsOneWidget);
    await hit('查看本人已关联的信件');
    await see('虚构纸飞机');
    if (restore && const bool.fromEnvironment('CHECK_EXPIRY')) {
      link.offline = true;
      await hit('查看本人已关联的信件');
      await see('无法确认权限');
      expect(find.text('虚构晨光'), findsNothing);
      expect(find.textContaining('虚构纸飞机'), findsNothing);
      debugPrint('等待本机测试库结束代管');
      await t.pump(const Duration(seconds: 5));
      link.offline = false;
      await hit('重新查找已有档案');
      await see('这里只显示你能代管的档案');
      expect(find.text(label), findsNothing);
      expect(find.text('虚构晨光'), findsNothing);
      expect(find.textContaining('虚构纸飞机'), findsNothing);
    }
    if (restore) await vault.delete(key: marker);
  });
}
