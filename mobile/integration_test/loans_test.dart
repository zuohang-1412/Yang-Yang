import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/expenses.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/ledger.dart';

import 'accounts.dart';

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
  testWidgets('登记家庭消费 · 借还报销与冷启', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Uri.parse(Transport.origin).port, 18334);
    const cold = bool.fromEnvironment('READ_BACK');
    final link = _Link();
    addTearDown(link.close);
    final repo = IdentityRepository(
      ApiClient(link),
      const FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final phone = Platform.isAndroid ? '13900033461' : '13900033462';
    if (!cold) {
      await testAccount(repo, phone, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    link.offline = cold;
    Future<void> hit(String s) async {
      final matches = find.text(s);
      for (int i = 0; i < 100 && matches.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(matches, findsWidgets);
      final f = matches.last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open(String who) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Expenses(key: ValueKey(who), repo: repo, owner: who),
            ),
          ),
        ),
      );
      await hit('登记家庭消费');
      await hit('多账本与账户');
      for (int i = 0; i < 100 && find.text('家庭合计').evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> fill(String name, String v) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == name,
      );
      await t.ensureVisible(f);
      await t.enterText(f, v);
      await t.pumpAndSettle();
    }

    final other = Platform.isAndroid ? '13900033463' : '13900033464';
    if (!cold) {
      for (final id in ['A', 'B', 'C', 'D']) {
        await repo.ledger(
          owner,
          Posting(
            id,
            '日常',
            id,
            '支出',
            id == 'D' ? 300 : 12000,
            20261201,
            [id, '', '', ''],
            '',
            private: id == 'C',
          ),
        );
      }
    }
    await open(owner);
    await hit('借还与报销');
    Future<void> press(String op) async {
      await hit('确认$op');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    if (!cold) {
      for (final id in ['A', 'B', 'D']) {
        final fx = id == 'D';
        await hit('20261201 $id ¥${fx ? "3.00" : "120.00"} · $id');
        await fill('业务单号', id);
        if (fx) {
          await fill('币种（默认 CNY）', 'KWD');
          await fill('每单位折人民币（默认 1）', '3.00499999');
        }
        await fill('原币总额', fx ? '1.000' : '120');
        await fill('付款人及金额', fx ? '乙:1' : '甲:70,乙:50');
        await fill('用途及金额', fx ? '食:1' : '食:80,住:40');
        await fill('承担人及金额', fx ? '甲:1' : '甲:20,乙:100');
        if (id == 'A') {
          await fill('用途及金额', '食:80,住:39');
          await press('垫付');
          expect(find.textContaining('请核对单号'), findsOneWidget);
          await fill('用途及金额', '食:80,住:40');
        }
        await press('垫付');
      }
      Future<void> change(
        String kind,
        String bill,
        String amount,
        String lines,
      ) async {
        await hit(kind);
        await fill('业务单号', bill);
        await fill('原币总额', amount);
        await fill('欠款人', '乙');
        await fill('垫款人', '甲');
        await fill('垫付单号及分配金额', lines);
        await press(kind);
      }

      await change('报销', '票', '30', 'A:10,B:19');
      expect(find.textContaining('请核对单号'), findsOneWidget);
      await fill('垫付单号及分配金额', 'A:10,B:20');
      await press('报销');
      await change('归还', '还', '10', 'A:10');
      await change('调增', '调', '2', 'A:2');
      await change('调减', '超', '33', 'A:33');
      expect(find.textContaining('请核对单号'), findsOneWidget);
    }
    expect(find.text('合计 · 乙 欠 甲 · CNY 62.00'), findsOneWidget);
    expect(find.text('乙 欠 甲 · CNY 32.00'), findsOneWidget);
    expect(find.text('乙 欠 甲 · CNY 30.00'), findsOneWidget);
    expect(find.text('甲 欠 乙 · KWD 1.000'), findsOneWidget);
    expect(find.textContaining('3.00499999'), findsOneWidget);
    expect(find.textContaining('20261201 C ¥'), findsNothing);
    Posting retry(String op) => Posting(
      op,
      '日常',
      '',
      '报销',
      0,
      20261202,
      ['票', 'CNY', '30', '乙', '甲', 'A:10,B:20'],
      '',
      private: false,
    );
    await Future.wait([
      for (final id in ['r', 'r', 'r2']) repo.ledger(owner, retry(id)),
    ]);
    final ledger = await repo.ledger(owner);
    expect(ledger.advances[('日常', false, 'A')]!.history, hasLength(3));
    expect(ledger.balance('日常', 'A'), -12000);
    final rows = ledger.find('日常', '', null, 1, [], family: true);
    expect(total(rows, '支出'), 24300);
    expect(total(rows, '收入'), 0);
    if (!cold) {
      const storage = FlutterSecureStorage(
        iOptions: IOSOptions(
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      );
      final scope = IdentityRepository.sessionKey.replaceFirst(
        RegExp(r'\.session$'),
        '',
      );
      await storage.write(
        key: '$scope.ledger.v1.$owner.pending',
        value: jsonEncode(retry('r')),
      );
    } else {
      link.offline = false;
      await t.pumpWidget(const SizedBox.shrink());
      await testAccount(repo, other, '远');
      link.offline = true;
      await open((await repo.diaryOwner())!);
      await hit('借还与报销');
      expect(find.textContaining('乙 欠 甲'), findsNothing);
    }
  });
}
