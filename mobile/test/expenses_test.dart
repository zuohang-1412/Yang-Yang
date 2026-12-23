import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/expenses.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Server extends Fake implements Transport {
  String error = 'network';
  final sent = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    sent.add(body!['operation'] as String);
    if (error.isNotEmpty) throw ApiFailure(error);
    return body;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('同操作编号按原作者和关系分别抵扣', () {
    ExpenseInput ticket(String author) => ExpenseInput(
      label: '车票',
      author: author,
      operation: 'shared',
      relation: 'r',
      cents: 30000,
      ownPaid: 30000,
      peerPaid: 0,
      beneficiary: 'both',
      uses: const [ExpenseUse(label: '旅行', cents: 30000)],
    );
    final book = ExpenseBook(
      settlements: [],
      splits: [],
      relation: 'r',
      owner: 'a',
      name: '甲',
      peer: '乙',
      active: false,
      entries: [ticket('a'), ticket('b')],
      reviews: [],
      refunds: [
        for (final id in ['1', '2', '3'])
          RefundReceipt(
            author: 'b',
            relation: id == '3' ? 'old' : 'r',
            operation: id,
            originalAuthor: 'a',
            originalOperation: 'shared',
            cents: 5000,
            recorded: '2026-12-23T00:00:00Z',
          ),
      ],
    );
    expect(net(book, book.entries.first), 20000);
    expect(net(book, book.entries.last), 30000);
    expect(totalNet(book), 50000);
    expect(candidates(book).length, 1);
    book.reviews.add(
      const ReviewInput(
        author: 'b',
        relation: 'r',
        operation: 'op',
        mine: 'shared',
        peer: 'shared',
        same: true,
        mineRefunded: 0,
        peerRefunded: 10000,
      ),
    );
    expect(candidates(book), isEmpty);
    expect(totalNet(book), 20000);
    expect(net(book, book.entries.last), 20000);
    expect(detail(book, book.entries.first), contains('甲 付款 300.00'));
  });
  test('同名同额按单号核对，两端一致，第三笔独立', () {
    ExpenseInput row(String author, String op) => ExpenseInput(
      label: '车票',
      author: author,
      operation: op,
      relation: 'r',
      cents: 16800,
      ownPaid: 16800,
      peerPaid: 0,
      beneficiary: 'both',
      uses: const [ExpenseUse(label: '旅行', cents: 16800)],
    );
    for (final owner in ['a', 'b']) {
      for (final same in [false, true]) {
        final b = ExpenseBook(
          settlements: [],
          splits: [],
          relation: 'r',
          owner: owner,
          name: '甲',
          peer: '乙',
          active: true,
          entries: [row('a', '1'), row('b', '2')],
          reviews: [],
          refunds: [],
        );
        expect(totalNet(b), 33600);
        expect(candidates(b).single.$1.author, owner);
        b.reviews.add(
          ReviewInput(
            author: 'b',
            operation: 'd',
            relation: 'r',
            mine: '2',
            peer: '1',
            same: same,
            mineRefunded: 0,
            peerRefunded: 0,
          ),
        );
        expect(candidates(b), isEmpty);
        expect(totalNet(b), same ? 16800 : 33600);
        b.entries.add(row('b', '3'));
        expect(totalNet(b), same ? 33600 : 50400);
        expect(candidates(b).length, same ? 0 : 1);
        expect(net(b, b.entries.last), 16800);
      }
    }
  });
  test('分摊方式、尾分、多人净差额', () {
    expect(shares(12000, 'amount', 7000, 4999, true), isNull);
    expect(shares(12000, 'amount', 7000, 5000, true), (7000, 5000));
    for (final m in ['units', 'ratio']) {
      expect(shares(11999, m, 1, 1, true), (6000, 5999));
      expect(shares(11999, m, 1, 1, false), (5999, 6000));
      expect(shares(11999, m, 0, 0, false), isNull);
    }
    expect(balance('小禾', 7000, 6000), contains('待收 10.00'));
    expect(balance('阿远', 5000, 6000), contains('待还 10.00'));
  });
  test('双方看到同一记账人方向，关联及退款使旧回执失效', () {
    for (final owner in ['a', 'b']) {
      ExpenseInput entry(String id) => ExpenseInput(
        label: '旅行',
        author: id,
        operation: id,
        relation: 'r',
        cents: 12000,
        ownPaid: 12000,
        peerPaid: 0,
        beneficiary: 'both',
        uses: const [ExpenseUse(label: '车', cents: 12000)],
      );
      final row = entry('a'), other = entry('b');
      final b = ExpenseBook(
        owner: owner,
        relation: 'r',
        name: owner == 'a' ? '小禾' : '阿远',
        peer: owner == 'a' ? '阿远' : '小禾',
        active: true,
        entries: [row, other],
        reviews: [],
        refunds: [],
        settlements: [],
        splits: [],
      );
      SplitInput receipt(bool linked) => SplitInput(
        author: 'b',
        operation: linked ? '2' : '1',
        relation: 'r',
        originalAuthor: 'a',
        originalOperation: 'a',
        linked: linked,
        net: 12000,
        ownReturned: 0,
        mode: 'amount',
        first: 7000,
        second: 5000,
        tailFirst: true,
        firstShare: 7000,
        secondShare: 5000,
      );
      b.splits.add(receipt(false));
      SettlementInput confirmation(String id) => SettlementInput(
        author: id,
        operation: id,
        relation: 'r',
        splitAuthor: 'b',
        splitOperation: '1',
        paying: id == 'b',
        cents: 5000,
      );
      b.settlements.add(confirmation('b'));
      expect(transferAdjustment(b, row), 0);
      b.settlements.addAll([confirmation('a'), confirmation('a')]);
      expect(transferAdjustment(b, row), -5000);
      final saved = activeSplit(b, row)!;
      expect(
        balance(
          row.author == owner ? b.name : b.peer,
          row.ownPaid,
          saved.firstShare,
        ),
        contains('小禾待收 50.00'),
      );
      expect(
        balance(
          row.author == owner ? b.peer : b.name,
          row.peerPaid,
          saved.secondShare,
        ),
        contains('阿远待还 50.00'),
      );
      b.reviews.add(
        const ReviewInput(
          author: 'a',
          operation: 'op',
          relation: 'r',
          mine: 'a',
          peer: 'b',
          same: true,
          mineRefunded: 0,
          peerRefunded: 0,
        ),
      );
      expect(activeSplit(b, row), isNull);
      b.splits.add(receipt(true));
      expect(activeSplit(b, row)!.operation, '2');
      expect(activeSplit(b, other), isNull);
      b.refunds.add(
        const RefundReceipt(
          author: 'a',
          relation: 'r',
          operation: 'f',
          originalAuthor: 'b',
          originalOperation: 'b',
          cents: 100,
          recorded: '2026-12-23T00:00:00Z',
        ),
      );
      b.splits.addAll([receipt(false), receipt(true)]);
      expect(activeSplit(b, row), isNull);
      expect(totalNet(b), 11900);
      expect(transferAdjustment(b, row), -5000);
      b.refunds.add(
        const RefundReceipt(
          author: 'a',
          relation: 'r',
          operation: 'rest',
          originalAuthor: 'a',
          originalOperation: 'a',
          cents: 11900,
          recorded: '2026-12-23T00:00:01Z',
        ),
      );
      expect(totalNet(b), 0);
      expect(
        balance('小禾', 0, 0, transferAdjustment(b, row)),
        contains('小禾待还 50.00'),
      );
    }
  });
  test('分与字符边界', () {
    expect(expenseCents('0.01'), 1);
    expect(expenseCents('99999999.99'), 9999999999);
    for (final raw in ['.1', '1.001', '1e2', '-1', '100000000']) {
      expect(expenseCents(raw), isNull);
    }
    expect(money(-1), '-0.01');
    expect(validExpenseLabel('👍🏽' * 24), isTrue);
    expect(validExpenseLabel('👍🏽' * 30), isFalse);
    expect(validExpenseLabel('a\u0000'), isFalse);
  });
  test('换号隔离，网络失败保留，明确拒绝解除阻塞', () async {
    const vault = FlutterSecureStorage();
    FlutterSecureStorage.setMockInitialValues({});
    final server = _Server();
    final repo = IdentityRepository(ApiClient(server), vault);
    Future<void> bind(String name) async {
      await vault.write(key: IdentityRepository.sessionKey, value: name);
      await vault.write(
        key: IdentityRepository.bindingKey,
        value: '${sha256.convert(utf8.encode(name))}:$name',
      );
      IdentityRepository.sessionRevision.value++;
    }

    ExpenseInput row(String op) => ExpenseInput(
      label: '车票',
      cents: 1,
      relation: 'r',
      operation: op,
      author: 'a',
      ownPaid: 1,
      peerPaid: 0,
      beneficiary: 'peer',
      uses: const [ExpenseUse(label: '旅行', cents: 1)],
    );
    await bind('a');
    final failure = throwsA(isA<ApiFailure>());
    await expectLater(repo.saveExpense('a', row('1')), failure);
    expect((await repo.pendingExpense('a'))!.operation, '1');
    await bind('b');
    expect(await repo.pendingExpense('b'), isNull);
    await expectLater(repo.saveExpense('a', row('1')), failure);
    await bind('a');
    await expectLater(repo.saveExpense('a', row('2')), failure);
    server.error = 'invalid_input';
    await expectLater(repo.saveExpense('a', row('1')), failure);
    expect(await repo.pendingExpense('a'), isNull);
    server.error = '';
    await repo.saveExpense('a', row('2'));
    expect(server.sent, ['1', '1', '2']);
    const refund = RefundInput(
      author: 'a',
      operation: '3',
      relation: 'r',
      originalAuthor: 'b',
      originalOperation: '1',
      cents: 1,
    );
    server.error = 'network';
    await expectLater(repo.saveRefund('a', refund), failure);
    await bind('b');
    expect(await repo.pendingRefund('b'), isNull);
    await expectLater(repo.saveRefund('a', refund), failure);
    await bind('a');
    expect((await repo.pendingRefund('a'))!.toJson(), refund.toJson());
    await expectLater(repo.saveExpense('a', row('4')), failure);
    server.error = 'refund_exceeded';
    await expectLater(repo.saveRefund('a', refund), failure);
    expect(await repo.pendingRefund('a'), isNull);
    expect(server.sent.last, '3');
    const review = ReviewInput(
      author: 'a',
      relation: 'r',
      operation: '5',
      mine: '1',
      peer: '2',
      same: false,
      mineRefunded: 0,
      peerRefunded: 0,
    );
    server.error = 'network';
    await expectLater(repo.saveReview('a', review), failure);
    await bind('b');
    expect(await repo.pendingReview('b'), isNull);
    await expectLater(repo.saveReview('a', review), failure);
    await bind('a');
    expect((await repo.pendingReview('a'))!.toJson(), review.toJson());
    await expectLater(repo.saveRefund('a', refund), failure);
    await expectLater(repo.saveExpense('a', row('6')), failure);
    server.error = 'expense_changed';
    await expectLater(repo.saveReview('a', review), failure);
    expect(await repo.pendingReview('a'), isNull);
    const split = SplitInput(
      author: 'a',
      operation: 's',
      relation: 'r',
      originalAuthor: 'b',
      originalOperation: '1',
      linked: false,
      net: 12000,
      ownReturned: 0,
      mode: 'amount',
      first: 7000,
      second: 5000,
      tailFirst: true,
      firstShare: 7000,
      secondShare: 5000,
    );
    server.error = 'network';
    await expectLater(repo.saveSplit('a', split), failure);
    await bind('b');
    expect(await repo.pendingSplit('b'), isNull);
    await expectLater(repo.saveSplit('a', split), failure);
    await bind('a');
    expect((await repo.pendingSplit('a'))!.toJson(), split.toJson());
    await expectLater(repo.saveReview('a', review), failure);
    server.error = '';
    await repo.saveSplit('a', split);
    expect(await repo.pendingSplit('a'), isNull);
    const payment = SettlementInput(
      author: 'a',
      operation: 'payment',
      relation: 'r',
      splitAuthor: 'b',
      splitOperation: '1',
      paying: true,
      cents: 5000,
    );
    server.error = 'network';
    await expectLater(repo.saveSettlement('a', payment), failure);
    await expectLater(repo.saveSplit('a', split), failure);
    await bind('b');
    expect(await repo.pendingSettlement('b'), isNull);
    await expectLater(repo.saveSettlement('a', payment), failure);
    await bind('a');
    expect((await repo.pendingSettlement('a'))!.toJson(), payment.toJson());
    server.error = '';
    await repo.saveSettlement('a', payment);
    expect(await repo.pendingSettlement('a'), isNull);
    for (final transfer in [false, true]) {
      final budget = BudgetAction(
        author: 'a',
        relation: 'r',
        operation: 'plan',
        month: 202612,
        category: '日用品',
        action: transfer ? 'transfer' : 'paid',
        label: transfer ? '旅行' : '洗衣液',
        cents: 3600,
        target: transfer ? 'r' : 'wish',
        creator: transfer ? 'a' : 'b',
      );
      server.error = 'network';
      await expectLater(repo.saveBudget('a', budget), failure);
      final cold = IdentityRepository(ApiClient(server), vault);
      await bind('b');
      expect(await cold.pendingBudget('b'), isNull);
      await expectLater(cold.saveBudget('a', budget), failure);
      await bind('a');
      expect((await cold.pendingBudget('a'))!.toJson(), budget.toJson());
      await expectLater(cold.saveSettlement('a', payment), failure);
      server.error = 'expense_changed';
      await expectLater(cold.saveBudget('a', budget), failure);
      expect(await cold.pendingBudget('a'), isNull);
    }
  });
}
