import 'package:yangyang/features/card_opening.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Network extends Transport {
  int writes = 0;
  bool offline = false, lose = true;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (path == '/v1/me/cards' && method == 'POST') writes++;
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token).then((
      result,
    ) async {
      if (lose && path.startsWith('/v1/me/cards') && method == 'POST') {
        lose = false;
        throw const ApiFailure('network');
      }
      return result;
    });
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('卡包与冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Network();
    addTearDown(link.close);
    const n = int.fromEnvironment('CARD_OWNER');
    expect([8611, 8621], contains(n));
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final api = ApiClient(link);
    final repo = IdentityRepository(api, vault);
    Future<SignIn> login(int number) async {
      final d = await link.send('GET', '/fixture/$number');
      return api.login(
        PasswordLogin(
          phone: d['phone'],
          password: d['password'],
          device: n == 8611 ? 'android' : 'ios',
        ),
      );
    }

    Future<void> see(String text) async {
      for (
        int i = 0;
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> hit(String text) async {
      await see(text);
      final f = find.textContaining(text).last;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> open([SignIn? user]) async {
      await t.pumpWidget(const SizedBox());
      if (user != null) await repo.saveSession(user);
      final owner = (await repo.diaryOwner())!;
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: CardLink(repo, owner))),
      );
      await hit('我的卡包');
    }

    Future<void> type(String label, String value) async {
      final f = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    if (const bool.fromEnvironment('READ_BACK')) {
      expect(await repo.restore(), isNotNull);
      link.offline = true;
      await open();
      await see('暂时无法核对');
      expect(find.textContaining('星云'), findsNothing);
      link.offline = false;
      await hit('刷新卡包');
      await see('星云');
      await see('210.00 元');
      await see('最近使用（按抵扣登记）');
      await see('关联付款 +200.00');
      await see('另付 20.00');
      await see('00123');
      await see('5 次');
      await see('虚构蓝卡');
      await t.pumpAndSettle();
      expect(find.byType(RawImage), findsOneWidget);
      await type('按卡名搜索', '星');
      expect(find.textContaining('5 次'), findsNothing);
      await repo.saveSession(await login(n + 1));
      await t.pumpAndSettle();
      expect(find.textContaining('星云'), findsNothing);
      await open();
      await see('没有匹配');
      await type('按卡名搜索', '星');
      expect(find.textContaining('虚构'), findsNothing);
      expect(find.textContaining('00123'), findsNothing);
      expect(find.byType(RawImage), findsNothing);
      if (n == 8621) {
        link.lose = false;
        await open(await login(8611));
        await see('另付 20.00');
        final owner = (await repo.diaryOwner())!;
        await repo.authenticatedOwner(owner, (api, t) async {
          final rows = (await api.myCards(t)).history;
          final r = rows.singleWhere((r) => r.original > 0);
          await api.redeemCard(
            CardRedemption(
              card: r.card,
              operation: r.operation,
              relation: r.relation,
              payment: r.payment,
              before: r.before,
              amount: r.amount,
              create: r.create,
              original: r.original,
              coupon: r.coupon,
              cash: r.cash,
            ),
            t,
          );
          expect(
            (await api.myCards(t)).items
                .singleWhere((c) => c.card == r.card)
                .amount,
            21000,
          );
          final paid = (await api.expenseBooks(t)).books.single.entries;
          expect(paid.length, 2);
          expect(paid.fold<int>(0, (a, e) => a + e.cents), 22000);
        });
      }
      await open(await login(8624));
      await see('没有匹配');
      await type('按卡名搜索', '虚构蓝卡');
      expect(find.byType(RawImage), findsNothing);
      expect(find.textContaining('虚构小店'), findsNothing);
      return;
    }
    await open(await login(n));
    await see('没有匹配');
    await hit('补录旧卡');
    await type('卡名', '星云');
    await type('商家或银行', '虚构小店');
    await type('手填条码（可选）', '00123');
    await type('剩余金额（元）', '80.001');
    await hit('保存旧卡');
    await see('两位小数');
    expect(link.writes, 0);
    await type('剩余金额（元）', '80');
    await hit('保存旧卡');
    await see('结果待核对');
    link.offline = true;
    await hit('重试同一张卡');
    await see('结果待核对');
    link.offline = false;
    await hit('重试同一张卡');
    await see('80.00 元');
    expect(link.writes, 3);
    expect(find.textContaining('80.00 元'), findsOneWidget);
    final id = (await repo.diaryOwner())!;
    Future<ExpenseBook> book() async => (await repo.authenticatedOwner(
      id,
      (api, t) => api.expenseBooks(t),
    )).books.single;
    final b = await book();
    await repo.authenticatedOwner(
      id,
      (api, t) => api.recordExpense(
        ExpenseInput(
          label: '虚构付款',
          cents: 20000,
          relation: b.relation,
          operation: '6d715dcf-04d0-4959-9257-5c42bc16d196',
          author: b.owner,
          ownPaid: 20000,
          peerPaid: 0,
          beneficiary: 'self',
          uses: const [ExpenseUse(label: '测试', cents: 20000)],
        ),
        t,
      ),
    );
    await hit('记录储值充值');
    await hit('关联 虚构付款');
    await see('280.00 元');
    await see('最近使用：未知');
    expect((await book()).entries.length, 1);
    await hit('组合抵扣');
    await see('确认新增实付');
    await type('原价（元）', '100');
    await type('券抵（元）', '10');
    await type('储值抵（元）', '70');
    await type('另付（元）', '20.001');
    await hit('确认新增实付');
    await see('最多两位小数');
    await type('另付（元）', '21');
    await hit('确认新增实付');
    await see('合计须等于原价');
    await type('另付（元）', '20');
    link.lose = true;
    await hit('确认新增实付');
    await see('核对并重试本次抵扣');
    link.offline = true;
    await hit('核对并重试本次抵扣');
    link.offline = false;
    await hit('核对并重试本次抵扣');
    await see('210.00 元');
    await see('最近使用（按抵扣登记）');
    final entries = (await book()).entries;
    expect(entries.length, 2);
    expect(entries.singleWhere((e) => e.label == '消费实付').cents, 2000);
    expect(entries.fold<int>(0, (a, e) => a + e.cents), 22000);
    await hit('次卡');
    await type('卡名', '云朵');
    await type('商家或银行', '虚构课堂');
    await type('剩余次数', '5.5');
    await hit('保存旧卡');
    await see('须为整数');
    await type('剩余次数', '5');
    await hit('保存旧卡');
    await see('5 次');
    expect(find.textContaining('最近使用：未知'), findsOneWidget);
    // Synthetic PNG supplied through the API. No access to the system photo library.
    await repo.authenticatedOwner(
      (await repo.diaryOwner())!,
      (api, token) => api.openCard(
        const CardOpening(
          card: 'eaa730fc-fab7-49b1-85a4-54277de56972',
          name: '虚构蓝卡',
          merchant: '虚构小店',
          face: 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAIAAAB/FOjAAAAAGElEQVR4nGNkYPjPQApgIkk1w6gGBqIAAJFSAQ8/9AtoAAAAAElFTkSuQmCC',
          barcode: '',
          amount: 1,
          unit: 'cent',
          form: '礼品',
        ),
        token,
      ),
    );
    await hit('刷新卡包');
    await see('0.01 元');
  });
}
