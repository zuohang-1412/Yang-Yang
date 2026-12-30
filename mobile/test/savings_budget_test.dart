import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('收入按用途分配，结转随上期更正重算，试算快照失效', () {
    final l = Ledger();
    void cash(String id, String kind, int cents) => l.post(
      Posting(id, '家', '卡', kind, cents, 20261201, ['', '', '', ''], ''),
    );
    cash('a', '收入', 1000);
    const dec = ('家', '卡', 202612), jan = ('家', '卡', 202701);
    PlanOrder cmd(String op, int n, [String name = '餐']) =>
        l.order('$op$n', op, '家', '卡', 20261201, n, 2, name);
    l.post(cmd('月预算', 900));
    expect(l.available(dec), 900);
    l.post(cmd('分配', 800));
    expect(l.unassigned(dec), 200);
    expect(() => l.post(cmd('分配', 201, '衣')), throwsStateError);
    l.post(cmd('周期支出', 100));
    final raw = l.encode();
    final draft = cmd('储蓄', 300);
    expect((Ledger(raw)..post(draft)).available(dec), 650);
    expect(l.encode(), raw);
    cash('b', '支出', 100);
    expect(() => l.post(draft), throwsStateError);
    l.post(cmd('储蓄', 300));
    final carry = cmd('结转', 1);
    l
      ..post(carry)
      ..post(carry);
    expect(l.available(dec), 0);
    expect(l.incoming(jan), 550);
    expect(l.available(jan), 300);
    cash('c', '支出', 50);
    expect(Ledger(l.encode()).available(jan), 250);
    expect(l.balance('家', '卡'), 850);
    l.post(l.order('adjust', '本次', '家', '卡', 0, 120, 0, '周期支出100/0'));
    expect(l.incoming(jan), 480);
    expect(l.available(jan), 230);
    expect(l.available(dec), 0);
    expect(() => l.post(cmd('结转', 2)), throwsStateError);
  });

  test('同名按首月独立，缩期和取消释放，拒绝零额', () {
    final l = Ledger()
      ..post(Posting('i', '家', '卡', '收入', 100, 20261201, ['', '', '', ''], ''));
    void plan(String id, int date, int n, int amount, [String op = '储蓄']) =>
        l.post(l.order(id, op, '家', '卡', date, amount, n, '旅行'));
    const dec = ('家', '卡', 202612), jan = ('家', '卡', 202701);
    plan('a', 20261201, 3, 10);
    expect(l.saved(dec), 4);
    plan('b', 20270101, 1, 5);
    expect(l.saved(jan), 8);
    plan('c', 20261201, 1, 8);
    expect(l.saved(jan), 5);
    expect(() => plan('d', 20261201, 2, 1), throwsStateError);
    expect(() => plan('e', 20261201, 1, 0), throwsStateError);
    plan('f', 20261201, 1, 1, '释放储蓄');
    expect(l.saved(dec), 0);
    expect(l.saved(jan), 5);
  });
}
