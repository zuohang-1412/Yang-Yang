import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('旧账、截止日、跨月认领、并发快照与尾差', () {
    final l = Ledger();
    Posting row(String id, int date, String kind) =>
        Posting(id, '家', '卡', kind, 100, date, ['', '', '', ''], '');
    l.post(row('a', 20231201, '收入'));
    l.post(row('b', 20240201, '支出'));
    final old = Ledger(l.encode());
    old.post(old.order('p', '分期', '家', '卡', 20231231, 101, 3));
    expect(old.dues.values.map((d) => d.date), [20231231, 20240131, 20240229]);
    expect(old.dues.values.map((d) => d.cents), [33, 33, 35]);
    expect(old.forecast('家', '卡', 20240131), 34);
    final stale = old.order('e', '以后', '家', '卡', 0, 50, 0, 'p/0');
    final pay = old.order('q', '关联', '家', '卡', 0, 0, 0, 'p/1', 'b');
    old.post(pay);
    final next = Ledger(old.encode())..post(pay);
    expect(() => next.post(stale), throwsStateError);
    expect(
      () => next.post(next.order('z', '关联', '家', '卡', 0, 0, 0, 'p/2', 'b')),
      throwsStateError,
    );
    expect(next.forecast('家', '卡', 20240131), 67);
    next.post(next.order('x', '以后', '家', '卡', 0, 50, 0, 'p/0'));
    expect(next.dues.values.map((d) => d.cents), [33, 33, 50]);
    expect(next.balance('家', '卡'), 0);
  });
  test('月阈值只提示一次，差额替换与取消释放，重放不再提示', () {
    final l = Ledger()
      ..post(
        Posting(
          'a',
          '家',
          '卡',
          '收入',
          500,
          20260101,
          ['', '', '', ''],
          '',
          private: false,
        ),
      );
    l.post(l.order('limit', '月预算', '家', '卡', 20260101, 100, 0));
    l.post(l.order('s', '周期支出', '家', '卡', 20260101, 100, 2));
    expect(l.alerts, hasLength(1));
    final n = Ledger(l.encode());
    expect(n.alerts, contains(('家', '卡', 202601)));
    n.post(n.order('ack', '知道了', '家', '卡', 20260101, 0, 0));
    expect(Ledger(n.encode()).alerts, isEmpty);
    n.post(n.order('pay', '实付', '家', '卡', 20260115, 110, 0, 's/0'));
    expect(n.budget('家', '卡', 202601), (110, 0));
    expect(n.alerts, isEmpty);
    n.post(n.order('cancel', '取消计划', '家', '卡', 0, 0, 0, 's/1'));
    expect(n.budget('家', '卡', 202602), (0, 0));
    expect(n.forecast('家', '卡', 20260228), 390);
    expect(n.find('家', '卡', null, 1, [], family: true), hasLength(2));
  });
  test('普通支出与跨月预留各自保留预警，按月确认', () {
    final l = Ledger();
    void spend(String id, int cents) => l.post(
      Posting(id, '家', '卡', '支出', cents, 20260101, ['', '', '', ''], ''),
    );
    spend('a', 10);
    for (final month in [1, 2]) {
      l.post(
        l.order('m$month', '月预算', '家', '卡', 20260001 + month * 100, 100, 0),
      );
    }
    spend('b', 90);
    l.post(l.order('p', '周期支出', '家', '卡', 20260201, 110, 2));
    final n = Ledger(l.encode());
    expect(n.alerts, hasLength(2));
    n.post(n.order('ack', '知道了', '家', '卡', 20260201, 0, 0));
    expect(Ledger(n.encode()).alerts, {('家', '卡', 202601)});
  });
  test('非闰年短月恢复原日，实际收入和双向转账按日期截断', () {
    final l = Ledger();
    void cash(String id, String a, int date, [String to = '']) => l.post(
      Posting(id, '本', a, to.isEmpty ? '收入' : '转账', 100, date, [
        '',
        '',
        '',
        '',
      ], to),
    );
    cash('x', '甲', 20250101);
    cash('y', '乙', 20250101);
    cash('z', '甲', 20250301, '乙');
    l.post(l.order('i', '周期收入', '本', '甲', 20250131, 50, 3));
    expect(l.dues.values.map((d) => d.date), [20250131, 20250228, 20250331]);
    expect(l.forecast('本', '甲', 20250228), 200);
    expect(l.forecast('本', '乙', 20250228), 100);
    expect(l.forecast('本', '乙', 20250301), 200);
    l.post(l.order('r', '实付', '本', '甲', 20250202, 55, 0, 'i/0'));
    expect(l.forecast('本', '甲', 20250131), 100);
    expect(l.forecast('本', '甲', 20250331), 155);
    expect(
      () => l.post(l.order('u', '本次', '本', '甲', 0, 10, 0, 'i/0')),
      throwsStateError,
    );
    expect(
      () => l.post(l.order('v', '关联', '本', '甲', 0, 0, 0, 'i/1', 'y')),
      throwsStateError,
    );
    expect(
      () => l.post(l.order('w', '分期', '本', '甲', 20250101, 1, 3)),
      throwsStateError,
    );
  });
}
