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
  });
}
