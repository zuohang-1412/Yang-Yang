import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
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
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('相机耐用品成本', (t) async {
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
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    final base = Platform.isAndroid ? '1390014811' : '1390014820';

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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await repo.signOut();
        await testAccount(repo, '$base$account', '小树');
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();

      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
    }

    Future<void> type(int i, String text) async {
      final f = find.byKey(ValueKey('item$i'));
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.enterText(f, text);
      expect(t.widget<TextField>(f).controller!.text, text);
      await t.pumpAndSettle();
    }

    Future<void> fillBatch(String day, String price, String end) async {
      final values = ['2026-01-$day', price, '2026-01-$end', '1'];
      for (int i = 0; i < (day == '01' ? 3 : 4); i++) {
        final f = find.byKey(ValueKey('batch$i'));
        await Scrollable.ensureVisible(t.element(f), alignment: .5);
        await t.pumpAndSettle();
        await t.enterText(f, values[i]);
        await t.pumpAndSettle();
      }
    }

    final cold = await repo.diaryOwner() != null;
    await open(cold ? null : 0);
    if (!cold) {
      await type(0, '相机');
      await type(1, '摄影柜');
      await type(2, '1');
      await type(3, '台');
      await hit('同时登记首批购入信息');
      await fillBatch('01', '600', '10');
      await hit('登记物品');
    }
    await hit('摄影柜');
    await hit('核算耐用品成本');
    await see('手录单价 ¥600.00');
    await see('转售仅用于核算');
    if (!cold) {
      await see('暂无次均');
      for (final (i, v) in ['60', '260', '40'].indexed) {
        final f = find.byKey(ValueKey('cost$i'));
        await Scrollable.ensureVisible(t.element(f), alignment: .5);
        await t.pumpAndSettle();
        await t.enterText(f, v);
        await t.pumpAndSettle();
      }
      await hit('保存累计值');
    }
    await see('已保存');
    await see('累计使用 40 次');
    await see('购入 ¥600.00 ＋ 维修 ¥60.00 − 转售 ¥260.00');
    await see('净投入 ¥400.00 · 次均 ¥10.00');
    await see('剩余 1 台');
    if (cold) {
      await open(1);
      await see('还没有物品');
      expect(find.textContaining('净投入'), findsNothing);
      await open(0);
      await hit('摄影柜');
      await hit('核算耐用品成本');
      await see('净投入 ¥400.00 · 次均 ¥10.00');
    }
    debugPrint('DURABLE_OK cold=$cold');
  });
}
