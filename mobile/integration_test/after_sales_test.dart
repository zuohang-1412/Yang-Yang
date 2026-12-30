import 'package:yangyang/features/group_purchase.dart';
import 'package:yangyang/features/ledger.dart';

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
  }) {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('收货与售后', (t) async {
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
      final f = label.startsWith('选择订单')
          ? find.textContaining(label)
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
        ? '13900351${fixture}1'
        : '13900351${fixture}2';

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
      await hit('收货与售后');
      await see('刷新订单');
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
    final owner = (await repo.diaryOwner())!;
    const batch = '批次（换新填新批次）', note = '问题或评价', amount = '到账金额（元）';
    final a = '选择订单 ${purchaseCode("one")}', b = '选择订单 ${purchaseCode("two")}';
    if (!cold) {
      for (final id in ['one', 'two']) {
        await repo.ledger(
          owner,
          Posting(id, '私账', '卡', '支出', 9000, 20261201, ['同款', '', '', ''], ''),
        );
      }
      await hit('刷新订单');
      await hit(a);
      await input(batch, '旧件甲');
      await hit('发货');
      await see('已记录发货');
      await hit('验收');
      await see('已记录验收');
      await input(batch, '新件乙');
      await input(note, '封口破损');
      await hit('换新');
      await see('已记录换新');
      await hit('验收');
      await see('已记录验收');
      await input(amount, '5');
      await hit('价保');
      await see('净付 85.00');
      await input(note, '不合适');
      await hit('退货');
      await see('已记录退货');
      await input(amount, '85.01');
      await hit('退款');
      await see('剩余可退金额');
      await input(amount, '85');
      await hit('退款');
      await see('净付 0.00');
      final row = (await repo.ledger(owner)).sales['one']!.events.last;
      await Future.wait([repo.ledger(owner, row), repo.ledger(owner, row)]);
      await input(batch, '旧件甲');
      await input(note, '旧批漏液');
      await hit('追评');
      await see('已记录追评');
      await input(note, '只选新批');
      await hit('复购');
      await see('已记录复购');
      await hit(b);
      await input(batch, '独立丙');
      await hit('发货');
      await see('已记录发货');
    } else {
      await hit(a);
      await see('封口破损');
      await see('追评 · 旧件甲 · 旧批漏液');
      await see('复购 · 新件乙 · 只选新批');
      await see('净付 0.00');
      await hit(b);
      await see('发货 · 独立丙');
      await see('净付 90.00');
      expect(find.textContaining('封口破损'), findsNothing);
      final book = await repo.ledger(owner);
      expect(book.balance('私账', '卡'), -18000);
      expect(book.sales['one']!.events.length, 9);
      await open(1);
      await see('暂无可关联支出');
      await expectLater(repo.ledger(owner), throwsA(anything));
      expect(find.textContaining('独立丙'), findsNothing);
    }
  });
}
