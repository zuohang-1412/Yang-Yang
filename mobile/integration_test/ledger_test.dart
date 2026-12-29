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
  testWidgets('登记家庭消费 · 本机账户与冷启', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(Uri.parse(Transport.origin).port, 18331);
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
    final phone = Platform.isAndroid ? '13900033121' : '13900033122';
    if (!cold) {
      await testAccount(repo, phone, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    link.offline = cold;
    Future<void> hit(String s) async {
      final f = find.text(s).last;
      for (int i = 0; i < 100 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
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
      await repo.ledger(owner, row('1', '卡', 400));
      await repo.ledger(owner, row('2', '零钱', 200));
      await repo.ledger(owner, row('3', '秘密', 999, hidden: true));
      await repo.ledger(owner, row('4', '卡', 800, b: '旅行'));
      final transfer = row('5', '卡', 100, to: '零钱');
      await Future.wait([
        repo.ledger(owner, transfer),
        repo.ledger(owner, transfer),
      ]);
      await open(owner);
      await hit('新增本机流水');
      await fill('账本', '日常');
      await fill('账户', '卡');
      await hit('私人账户');
      await fill('金额（元）', '0.30');
      await hit('确认登记');
      await t.pump(const Duration(seconds: 1));
      await hit('收入');
      await fill('账本', '日常');
      await fill('账户', '卡');
      await fill('金额（元）', '1');
      await hit('确认登记');
      await t.pump(const Duration(seconds: 1));
      await hit('转账');
      await fill('账本', '日常');
      await fill('账户', '零钱');
      await fill('转入账户', '卡');
      await fill('日期 YYYYMMDD', '20240229');
      await fill('金额（元）', '0.50');
      await hit('确认登记');
      await t.pump(const Duration(seconds: 1));
    } else {
      await open(owner);
    }
    expect(find.textContaining('秘密'), findsNothing);
    expect(find.textContaining('家庭 · 卡 ¥4.20'), findsOneWidget);
    expect(find.text('收入 ¥7.00 · 支出 ¥0.30'), findsOneWidget);
    expect(find.text('隐私本'), findsNothing);
    await hit('组合筛选');
    await fill('筛选人', '禾');
    await fill('筛选项目', '春');
    await fill('筛选商户', '店');
    await fill('筛选标签', '蓝');
    await fill('账月 YYYYMM', '202402');
    await fill('起始日 1–31', '31');
    await hit('家庭 · 卡 ¥4.20');
    expect(find.text('收入 ¥4.00 · 支出 ¥0.00'), findsOneWidget);
    expect(find.textContaining('卡 → 零钱'), findsOneWidget);
    await hit('清除筛选');
    await hit('旅行');
    expect(find.textContaining('家庭 · 卡 ¥8.00'), findsOneWidget);
    await hit('日常');
    await hit('家庭合计');
    expect(find.textContaining('私人 · 秘密 ¥9.99'), findsOneWidget);
    await hit('隐私本');
    await fill('筛选标签', '秘密');
    await hit('家庭合计');
    expect(find.textContaining('秘密'), findsNothing);
    expect(find.text('隐私本'), findsNothing);
    await hit('遮挡金额');
    expect(find.textContaining('¥4.20'), findsNothing);
    expect(find.textContaining('••••'), findsWidgets);
    await hit('遮挡金额');
    await hit('多账本与账户');
    await t.pump(const Duration(seconds: 1));
    await hit('家庭合计');
    expect(find.textContaining('秘密'), findsWidgets);
    if (cold) {
      link.offline = false;
      await testAccount(
        repo,
        Platform.isAndroid ? '13900033123' : '13900033124',
        '远',
      );
      await t.pumpAndSettle();
      expect(find.textContaining('秘密'), findsNothing);
      await expectLater(repo.ledger(owner), throwsA(isA<ApiFailure>()));
      await open((await repo.diaryOwner())!);
      expect(find.text('日常'), findsNothing);
    }
  });
}
