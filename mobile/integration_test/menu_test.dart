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
  testWidgets('菜谱和周菜单', (t) async {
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
      final f = label.startsWith('记已购 ')
          ? find.byKey(ValueKey(label))
          : find.text(label);
      for (var i = 0; i < 240 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    const fixture = String.fromEnvironment('FIXTURE', defaultValue: '0');
    final base = Platform.isAndroid
        ? '13900343${fixture}1'
        : '13900343${fixture}2';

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
      await hit('汇总补货建议');
      await hit('整理成人清单');
      await hit('菜谱和周菜单');
      await see('保存周一午餐');
    }

    Future<void> input(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    const cold = bool.fromEnvironment('READ_BACK');
    await open(cold ? null : 0);
    const lines = '每人食材，每行如 豆腐 0.2 千克';
    if (!cold) {
      await input('菜名', '豆腐汤');
      await input('用餐场景', '家常');
      await input('食谱出处', '虚构小册');
      await input('人数', '2');
      await input(lines, '豆腐 150 克\n豆腐 1 盒');
      await input('准备步骤', '切块');
      await input('烹饪步骤', '煮汤');
      await hit('保存周一午餐');
      await hit('周二');
      await hit('复用周一午餐 菜谱到周二午餐');
      await input('人数', '1');
      await input(lines, '豆腐 0.2 千克');
      await hit('保存周二午餐');
      await hit('拆分采购、准备和烹饪');
      await see('豆腐 克 · 已购 0 · 待购 500');
      await input('本次已购 豆腐 克', '250');
      await input('本次已购 豆腐 盒', '1');
      await hit('周二午餐准备');
      await hit('记已购 豆腐 克');
      await see('豆腐 克 · 已购 250 · 待购 250');
      await hit('记已购 豆腐 盒');
      await see('豆腐 盒 · 已购 1 · 待购 1');
      await hit('周一');
      await input(lines, '白菜 150 克');
      await hit('保存周一午餐');
      await see('白菜 克 · 已购 0 · 待购 300');
      await see('豆腐 克 · 已购 250 · 待购 0');
      await see('豆腐 盒 · 已购 1 · 待购 0');
      await input(lines, '豆腐 150 克\n豆腐 1 盒');
      await hit('保存周一午餐');
      await hit('拆分采购、准备和烹饪');
      await hit('下周');
      expect(find.textContaining('虚构小册'), findsNothing);
      await hit('上周');
    }
    await see('豆腐 克 · 已购 250 · 待购 250');
    expect(
      t
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, '周二午餐准备'),
          )
          .value,
      isTrue,
    );
    if (cold) {
      await open(1);
      expect(find.textContaining('虚构小册'), findsNothing);
      await open(0);
      await see('豆腐 克 · 已购 250 · 待购 250');
    }
  });
}
