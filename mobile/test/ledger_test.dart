import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('纯私人本不进入家庭候选', () {
    final l = Ledger();
    l.post(Posting('id', '秘密', '卡', '收入', 1, 20260101, ['', '', '', ''], ''));
    expect(l.visibleBooks(true), isEmpty);
    expect(l.visibleBooks(false), ['秘密']);
  });
  test('短月截到月末，跨年和闰年每一天只归一个账月', () {
    for (final start in [1, 29, 30, 31]) {
      for (int i = 0; i < 800; i++) {
        final date = DateTime.utc(2023, 1, i + 1);
        final month = ledgerMonth(date, start);
        final first = DateTime.utc(month ~/ 100, month % 100);
        DateTime boundary(int offset) {
          final end = DateTime.utc(first.year, first.month + offset + 1, 0);
          return DateTime.utc(
            end.year,
            end.month,
            start > end.day ? end.day : start,
          );
        }

        expect(date.isBefore(boundary(0)), false);
        expect(date.isBefore(boundary(1)), true);
      }
    }
  });
  test('同名隔离、单侧转账、组合筛选与重复冲突', () {
    final l = Ledger();
    void add(
      String id,
      String book,
      String account,
      String kind, {
      int cents = 500,
      String to = '',
    }) => l.post(
      Posting(id, book, account, kind, cents, 20261231, [
        '甲',
        '搬家',
        '店',
        '蓝',
      ], to),
    );
    add('1', '家', '卡', '收入');
    add('2', '私', '卡', '收入');
    add('3', '家', '现金', '支出', cents: 30);
    for (int i = 0; i < 2; i++) {
      add('4', '家', '卡', '转账', to: '现金', cents: 100);
    }
    expect(() => add('4', '家', '卡', '支出'), throwsStateError);
    expect(() => add('5', '家', '卡', '转账', to: '未知'), throwsStateError);
    expect(l.balance('家', '卡'), 400);
    expect(l.balance('家', '现金'), 70);
    expect(l.balance('私', '卡'), 500);
    final rows = l.find('家', '现金', 202612, 31, ['甲', '搬家', '店', '蓝']);
    expect(rows.length, 2);
    expect(total(rows, '收入'), 0);
    expect(total(rows, '支出'), 30);
    expect(l.find('家', '', 202612, 31, ['甲', '搬家', '店', '红']), isEmpty);
  });
  test('同一本家庭合计不含私人余额、明细或候选，拒绝跨范围转账', () {
    final l = Ledger();
    Posting row(String id, String name, bool hidden, [String to = '']) =>
        Posting(
          id,
          '日常',
          name,
          to.isEmpty ? '收入' : '转账',
          hidden ? 999 : 200,
          20260101,
          ['', '', '', ''],
          to,
          private: hidden,
        );
    l.post(row('1', '公卡', false));
    l.post(row('2', '私卡', true));
    expect(l.accounts('日常', family: true), {'公卡'});
    expect(l.find('日常', '私卡', null, 1, [], family: true), isEmpty);
    expect(total(l.find('日常', '', null, 1, [], family: true), '收入'), 200);
    expect(() => l.post(row('3', '私卡', false)), throwsStateError);
    expect(() => l.post(row('4', '公卡', false, '私卡')), throwsStateError);
    expect(Ledger(l.encode()).balance('日常', '私卡'), 999);
  });
}
