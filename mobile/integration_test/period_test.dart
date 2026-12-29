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
  testWidgets('登记家庭消费 · 周期计划与冷启', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Uri.parse(Transport.origin).port, 18332);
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
    final phone = Platform.isAndroid ? '13900033231' : '13900033232';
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

    if (!cold) {
      Posting row(
        String id,
        String a,
        int cents, {
        String to = '',
        bool hidden = false,
        String b = '日常',
      }) => Posting(
        id,
        b,
        a,
        to.isEmpty ? '收入' : '转账',
        cents,
        20240229,
        ['禾', '春', '店', '蓝'],
        to,
        private: hidden,
      );
      await repo.ledger(owner, row('0', '藏', 999, hidden: true, b: '隐私本'));
      await repo.ledger(owner, row('a', '卡', 400));
      final l = await repo.ledger(owner, row('b', '秘密', 999, hidden: true));
      final private = await repo.ledger(
        owner,
        l.order('priv', '周期收入', '日常', '秘密', 20240101, 999, 1),
      );
      final seeded = await repo.ledger(
        owner,
        Posting(
          'c',
          '日常',
          '卡',
          '支出',
          45,
          20240301,
          ['', '', '', ''],
          '',
          private: false,
        ),
      );
      expect(private.dues, hasLength(1));
      final initial = seeded.order('s', '周期支出', '日常', '秘密', 20240101, 10, 1);
      await Future.wait([
        repo.ledger(owner, initial),
        repo.ledger(owner, initial),
      ]);
    }
    await open(owner);
    await hit(cold ? '家庭 · 卡 ¥3.15' : '家庭 · 卡 ¥3.55');
    await hit('周期收支与分期');
    Future<void> amount(String n) => fill('计划或实收付金额（元）', n);
    Future<void> save(String s) async {
      await hit(s);
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.textContaining('秘密'), findsNothing);
      expect(find.textContaining('9.99'), findsNothing);
    }

    await fill('预计截止日 YYYYMMDD', '20240229');
    if (!cold) {
      await fill('预计截止日 YYYYMMDD', '20240131');
      await amount('0.50');
      await save('设截止月预算');
      await fill('预计截止日 YYYYMMDD', '20240229');
      await amount('0.10');
      await fill('首期或实收付日 YYYYMMDD', '20240101');
      await fill('期数 1–120', '1');
      await save('周期支出');
      await amount('1.01');
      await fill('首期或实收付日 YYYYMMDD', '20231231');
      await fill('期数 1–120', '3');
      await save('分期');
      expect(find.text('20240229 · 分期 第3期 ¥0.35'), findsOneWidget);
      await amount('1');
      await fill('首期或实收付日 YYYYMMDD', '20240229');
      await fill('期数 1–120', '1');
      await save('周期收入');
      await hit('20231231 · 分期 第1期 ¥0.33');
      await amount('0.40');
      await save('仅改本次');
      await amount('0.50');
      await save('修改未来');
      await amount('0.40');
      await fill('首期或实收付日 YYYYMMDD', '20231231');
      await save('已核对，补记实际支出');
      await hit('20240229 · 分期 第3期 ¥0.50');
      await save('关联 20240301 支出 ¥0.45     · c');
      await hit('20240101 · 周期支出 第1期 ¥0.10');
      expect(find.textContaining('关联 20240301'), findsNothing);
      await hit('取消计划');
      await save('确认取消全部未确认期');
    }
    expect(find.text('预计余额（截至 20240229） ¥4.10'), findsOneWidget);
    expect(find.text('已核对 20240301 ¥0.45'), findsOneWidget);
    expect(find.text('已取消'), findsOneWidget);
    expect(find.text('20240131 · 分期 第2期 ¥0.50'), findsOneWidget);
    await fill('预计截止日 YYYYMMDD', '20240131');
    expect(find.text('202401 自然月 · 已花 ¥0.00 · 计划预留 ¥0.50'), findsOneWidget);
    expect(find.text('可安排 ¥0.00'), findsOneWidget);
    expect(find.text('已花与预留曾达到月预算'), findsOneWidget);
    await hit('遮挡金额');
    expect(find.textContaining('曾达到'), findsNothing);
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('预计余额'), findsNothing);
    expect(find.textContaining('分期 第'), findsNothing);
    await hit('遮挡金额');
    await t.pump(const Duration(seconds: 1));
    if (cold) {
      if (find.text('家庭合计').evaluate().isEmpty) {
        await hit('多账本与账户');
      }
      if (find.text('周期收支与分期').evaluate().isEmpty) {
        await hit('家庭 · 卡 ¥3.15');
      }
      if (find.text('刷新计划').evaluate().isEmpty) {
        await hit('周期收支与分期');
      }
      await fill('预计截止日 YYYYMMDD', '20240131');
      await save('知道了');
      await hit('刷新计划');
      await t.pump(const Duration(seconds: 1));
      expect(find.textContaining('曾达到'), findsNothing);
      link.offline = false;
      await testAccount(
        repo,
        Platform.isAndroid ? '13900033233' : '13900033234',
        '远',
      );
      await expectLater(repo.ledger(owner), throwsA(isA<ApiFailure>()));
      await open((await repo.diaryOwner())!);
      expect(find.text('日常'), findsNothing);
    }
  });
}
