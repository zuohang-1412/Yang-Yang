import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  Posting row(
    String id,
    int day, [
    String kind = '支出',
    String a = '甲',
    String to = '',
  ]) => Posting(id, '本', a, kind, 100, day, ['=1', '私密', '', ''], to);
  test('跨月抵消仍逐月预览，重试和过期', () {
    final l = Ledger()
      ..post(row('a', 20251231))
      ..post(row('b', 20260101));
    final before = l.encode();
    final p = l.preview('x', '本', '甲', '本人', '原因', {'a': 50, 'b': 150});
    expect(p.delta, {202512: 50, 202601: -50});
    expect(l.encode(), before);
    final stale = l.preview('y', '本', '甲', '本人', '原因', {'a': 0});
    l.post(p.order);
    final cold = Ledger(l.encode())..post(p.order);
    expect(cold.balance('本', '甲'), -200);
    expect(() => cold.post(stale.order), throwsStateError);
  });
  test('删空恢复和单账户转账脱敏', () {
    final l = Ledger()..post(row('a', 20251231));
    void change(String id, int n) =>
        l.post(l.preview(id, '本', '甲', '本人', '原因', {'a': n}).order);
    change('d', 0);
    expect(l.books, contains('本'));
    expect(l.report('本', '甲', 20251231, 20260101).csv, isNot(contains('私密')));
    change('r', 100);
    l.post(row('b', 20260101, '收入', '乙'));
    l.post(row('c', 20260101, '转账', '甲', '乙'));
    final report = l.report('本', '甲', 20251231, 20260101);
    expect(report.zero, [20260101]);
    expect(report.csv, contains("'=1"));
    for (final s in ['乙', '原因', '本人']) {
      expect(report.csv, isNot(contains(s)));
    }
    expect(
      () => l.preview('z', '本', '甲', '本人', '原因', {'c': 0}),
      throwsStateError,
    );
  });
  test('先校验日期，闰日及未来，兼容四五字段混合', () {
    final l = Ledger()
      ..post(row('old', 20240229))
      ..post(
        Posting('new', '本', '甲', '支出', 200, 20240301, [
          '',
          '旅行',
          '',
          '',
          '交通',
        ], ''),
      );
    final cold = Ledger(l.encode());
    for (final pair in [
      (20250229, 20250301),
      (20240301, 20240229),
      (999999999999999, 999999999999999),
      (20240101, 20250101),
    ]) {
      expect(() => cold.report('本', '甲', pair.$1, pair.$2), throwsStateError);
    }
    expect(cold.report('本', '甲', 20240229, 20240301).rows.map(category), [
      '未分类',
      '交通',
    ]);
    expect(cold.report('本', '甲', 99991230, 99991231).zero, isEmpty);
  });
  test('保护已分收入，结转重算，计划和垫付只读', () {
    final l = Ledger()
      ..post(row('i', 20251201, '收入'))
      ..post(row('a', 20251202));
    void order(String op, int n, [String name = '餐', String link = '']) =>
        l.post(l.order(op, op, '本', '甲', 20251201, n, 1, name, link));
    order('分配', 80);
    order('月预算', 200);
    order('结转', 1);
    for (final n in [0, 79]) {
      expect(
        () => l.preview('d', '本', '甲', '本人', '更正', {'a': 0, 'i': n}),
        throwsStateError,
      );
    }
    l.post(l.preview('x', '本', '甲', '本人', '更正', {'a': 50}).order);
    expect(Ledger(l.encode()).incoming(('本', '甲', 202601)), 150);
    order('周期支出', 50);
    order('关联', 0, '周期支出/0', 'a');
    l.post(row('b', 20251203));
    l.post(
      Posting('p', '本', '甲', '垫付', 0, 20251203, [
        '票',
        'CNY',
        '1',
        '1',
        '甲:1',
        '食:1',
        '乙:1',
      ], 'b'),
    );
    for (final id in ['a', 'b']) {
      expect(
        () => Ledger(l.encode()).preview('d', '本', '甲', '本人', '改', {id: 0}),
        throwsStateError,
      );
    }
  });
}
