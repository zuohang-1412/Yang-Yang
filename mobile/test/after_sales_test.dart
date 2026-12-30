import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('日期单调，全额价保不阻断验收，穿插追评不改变换新来源', () {
    final l = Ledger()
      ..post(
        Posting('a', '家', '卡', '支出', 100, 20261201, ['杯', '', '', ''], ''),
      );
    void save(
      int date,
      String action,
      String batch, [
      String note = '',
      int amount = 0,
    ]) => l.post(
      Posting('$date$action$batch', '家', '卡', '售后', amount, date, [
        action,
        batch,
        note,
      ], 'a'),
    );
    expect(() => save(20261130, '发货', '甲'), throwsStateError);
    save(20261202, '发货', '甲');
    expect(() => save(20261201, '验收', '甲'), throwsStateError);
    save(20261202, '价保', '甲', '', 100);
    save(20261202, '验收', '甲');
    save(20261203, '换新', '乙', '划痕');
    save(20261204, '验收', '乙');
    save(20261205, '追评', '甲', '退回');
    save(20261206, '换新', '丙', '裂纹');
    final h = Ledger(l.encode()).sales['a']!;
    expect(h.describe(h.events[3]), '换新 · 甲 → 乙 · 旧件问题：划痕');
    expect(h.describe(h.events.last), '换新 · 乙 → 丙 · 旧件问题：裂纹');
    expect(() => save(20261206, '退款', '丙', '', 1), throwsStateError);
  });

  test('同款按实付隔离，保留旧件问题，拒绝错批、重放冲突及超退', () {
    var l = Ledger();
    for (final id in ['a', 'b']) {
      l.post(
        Posting(id, '家', '卡', '支出', 9000, 20261201, ['纸巾', '', '', ''], ''),
      );
    }
    Posting event(
      String id,
      String action,
      String batch, {
      int amount = 0,
      String note = '',
      String order = 'a',
    }) => Posting(id, '家', '卡', '售后', amount, 20261202, [
      action,
      batch,
      note,
    ], order);
    void reject(Posting p) => expect(() => l.post(p), throwsStateError);
    reject(event('0', '验收', '甲'));
    l.post(event('1', '发货', '甲'));
    l.post(event('b1', '发货', '甲', order: 'b'));
    expect(l.editable(l.saleOrders.first), isFalse);
    expect(l.purchaseExpenses.length, 2);
    reject(event('wrong', '退货', '甲', amount: 1, note: '破损'));
    reject(event('wrong', '价保', '甲', amount: 9001));
    reject(event('wrong', '价保', '甲', amount: 0));
    reject(event('wrong', '追评', '未知', note: '评价'));
    reject(event('wrong', '发货', '乙', order: '不存在'));
    l.post(event('2', '验收', '甲', note: '破损'));
    reject(event('3', '换新', '甲', note: '破损'));
    l.post(event('3', '换新', '乙', note: '破损'));
    reject(event('4', '验收', '甲'));
    l.post(event('4', '验收', '乙'));
    l.post(event('5', '追评', '甲', note: '漏液'));
    l.post(event('6', '复购', '乙', note: '好用'));
    final p = event('7', '价保', '乙', amount: 500);
    l.post(p);
    l = Ledger(l.encode());
    l.post(p);
    reject(event('7', '价保', '乙', amount: 501));
    reject(event('8', '退款', '乙', amount: -1));
    reject(event('8', '退款', '乙', amount: 0));
    reject(event('8', '退款', '乙', amount: 8501));
    l.post(event('8', '退货', '乙', note: '不合适'));
    reject(event('wrong', '价保', '乙', amount: 1));
    reject(event('wrong', '换新', '丙', note: '损坏'));
    l.post(event('9a', '退款', '乙', amount: 1));
    reject(event('wrong', '退款', '乙', amount: 8500));
    l.post(event('9', '退款', '乙', amount: 8499));
    reject(event('10', '退款', '乙', amount: 1));
    expect(l.sales['a']!.returnedCents, 9000);
    expect(l.sales['a']!.events[1].fields.last, '破损');
    expect(l.sales['b']!.returnedCents, 0);
    expect(l.balance('家', '卡'), -18000);
    expect(l.purchaseExpenses.single.id, 'b');
  });
}
