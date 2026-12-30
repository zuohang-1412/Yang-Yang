import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('分配逐单校验后原子冲抵，业务单号独立去重', () {
    final l = Ledger(null);
    for (final id in ['A', 'B', 'C']) {
      l.post(
        Posting(
          id,
          '家',
          '卡$id',
          '支出',
          12000,
          20261201,
          ['', '', '', ''],
          '',
          private: id == 'C',
        ),
      );
      l.post(
        Posting(
          'op$id',
          '家',
          '卡$id',
          '垫付',
          0,
          20261202,
          [id, 'CNY', '1', '120', '甲:70,乙:50', '食:80,住:40', '甲:20,乙:100'],
          id,
          private: id == 'C',
        ),
      );
    }
    Posting claim(String op, String lines) => Posting(
      op,
      '家',
      '',
      '报销',
      0,
      20261203,
      ['票', 'CNY', '30', '乙', '甲', lines],
      '',
      private: false,
    );
    for (final lines in ['A:10,B:19', 'A:10,A:20', 'A:10,C:20', 'A:10,D:20']) {
      final before = l.encode();
      expect(() => l.post(claim('x', lines)), throwsStateError);
      expect(l.encode(), before);
    }
    l.post(claim('x', 'A:10,B:20'));
    l.post(claim('y', 'A:10,B:20'));
    expect(
      Ledger(l.encode()).advances[('家', false, 'A')]!.due[('乙', '甲')],
      4000,
    );
    void check(Ledger ledger) {
      for (final id in ['A', 'B']) {
        final a = ledger.advances[('家', false, id)]!;
        expect(a.history, hasLength(1));
        expect(a.due[('乙', '甲')], id == 'A' ? 4000 : 3000);
      }
    }

    for (final lines in ['A:1,B:31', 'A:1,C:31', 'A:1,A:31']) {
      expect(
        () => l.post(
          Posting(
            'bad',
            '家',
            '',
            '报销',
            0,
            20261203,
            ['错', 'CNY', '32', '乙', '甲', lines],
            '',
            private: false,
          ),
        ),
        throwsStateError,
      );
      check(l);
      check(Ledger(l.encode()));
    }
    expect(l.balance('家', '卡A'), -12000);
  });
  test('多方净额、原币精度和结清后调整', () {
    final l = Ledger(null);
    l.post(Posting('x', '本', '卡', '支出', 300, 20261201, ['', '', '', ''], ''));
    Posting advance(String n, String rate) => Posting(
      'op',
      '本',
      '卡',
      '垫付',
      0,
      20261201,
      ['单', 'KWD', rate, n, '甲:0.500,乙:0.500', '行:1', '丙:0.600,丁:0.400'],
      'x',
    );
    expect(() => l.post(advance('1.0001', '3')), throwsStateError);
    expect(() => l.post(advance('1', '3.000000001')), throwsStateError);
    expect(() => l.post(advance('1', '3.005')), throwsStateError);
    l.post(advance('1.000', '3.00499999'));
    final a = l.advances.values.single;
    expect(a.due, {('丙', '甲'): 500, ('丙', '乙'): 100, ('丁', '乙'): 400});
    Posting change(String id, String kind, String value) => Posting(
      id,
      '本',
      '',
      kind,
      0,
      20261202,
      [id, 'KWD', value, '丙', '乙', '单:$value'],
      '',
    );
    l.post(change('a', '归还', '0.100'));
    expect(a.due[('丙', '乙')], 0);
    expect(() => l.post(change('b', '调减', '0.001')), throwsStateError);
    l.post(change('c', '调增', '0.001'));
    expect(a.due[('丙', '乙')], 1);
    expect(() => l.post(change('d', '调增', '0.100')), throwsStateError);
    expect(a.history, hasLength(2));
    expect(loanMoney('KWD', 1), '0.001');
  });
}
