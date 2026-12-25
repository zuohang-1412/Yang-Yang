import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/features/medication.dart';

import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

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
    if (path.endsWith('/link') && body?['action'] == 'new') {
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
  testWidgets('实际用药关联批次', (t) async {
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
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      if (label.startsWith('登记出库') && f.evaluate().isEmpty) {
        await t.scrollUntilVisible(
          f,
          300,
          scrollable: find.byType(Scrollable).first,
        );
      }
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 &&
            find.textContaining(text, skipOffstage: false).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining(text, skipOffstage: false),
        findsWidgets,
        reason: text,
      );
    }

    final base = Platform.isAndroid ? '1390022181' : '1390022185';
    final a = '${base}1', b = '${base}2';
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold && !const bool.fromEnvironment("REUSE")) {
      await testAccount(repo, a, '小禾');
    }
    final api = ApiClient(link);

    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    final token = (await vault.read(key: IdentityRepository.sessionKey))!;
    final digest = sha256.convert(token.codeUnits).toString();
    const marker = 'integration.stock.session';
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    SignIn? peer;
    if ((await board()).people.isEmpty) {
      peer = await testSession(api, b, "虚构阿远");
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        peer.token,
      );
      await repo.authenticated(
        (api, t) => api.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
    }

    final home = (await api.myFamilies(token)).items.single;
    final key = CabinetKey(
      family: home.familyId,
      actor: owner,
      roster: home.rosterVersion,
    );
    final label = '本人药箱 · ${home.name} · ${home.familyId.substring(0, 8)}';
    if (!cold) {
      await api.changeCabinet(
        CabinetChange(
          family: key.family,
          actor: owner,
          roster: key.roster,
          version: 0,
          enabled: true,
        ),
        token,
      );
      for (final lot in ['A', 'B']) {
        await api.medicineIntake(
          MedicineEntry(
            family: key.family,
            actor: owner,
            roster: key.roster,
            version: 1,
            batch: MedicineBatch(
              request: const Uuid().v4(),
              name: '虚构样本',
              specification: '10片',
              lot: lot,
              location: '上层',
              unit: '盒',
              thousandths: 3000,
              expiry: '',
            ),
          ),
          token,
        );
      }
    }
    await t.pumpWidget(MaterialApp(home: MedicationPage(repo, 'self', '本人')));
    Future<void> open() async {
      await hit('核对库存关联');
      await hit(label);
    }

    Future<void> check(int n) async {
      final book = await api.checkCabinet(key, token);
      expect(
        {for (final item in book.items) item.lot: item.thousandths},
        {'A': 3000, 'B': n},
      );
    }

    if (cold) {
      await see('本机历史 · 1');
      await open();
      await see('已出库并关联');
      await check(2000);
      await hit('解除关联');
      await hit('确认解除关联');
      await see('已解除');
      await hit('已有流水 · 虚构样本 · 10片 · 批号 B · 上层 · 出库 1盒（3 → 2盒）');
      await hit('确认关联已有流水');
      await see('当前已关联');
      await check(2000);
      return;
    }
    await see('本机历史 · 0');
    await t.enterText(find.byType(TextField).first, '虚构样本');
    await t.enterText(find.byType(TextField).last, '2025-01-01 10:00:00');
    await hit('核对用药');
    await hit('确认已用药');
    await see('本机历史 · 1');
    await check(3000);
    await open();
    await see('尚未关联');
    await hit('新出库 · 批号 B');
    await t.enterText(find.byType(TextField).last, '4');
    await hit('核对本次出库');
    await see('请核对库存单位');
    await t.enterText(find.byType(TextField).last, '1');
    await hit('核对本次出库');
    await hit('取消操作');
    await check(3000);
    await hit('核对本次出库');
    await hit('确认关联并出库');
    await see('结果待核对');
    await check(2000);
    await hit('返回用药记录');
    await see('本机历史 · 1');
    await hit('核对库存关联');
    await see(label);
    link.offline = true;
    await hit(label);
    await see('结果待核对');
    link.offline = false;
    await hit('返回用药记录');
    await open();
    await see('已出库并关联');
    await check(2000);
  });
}
