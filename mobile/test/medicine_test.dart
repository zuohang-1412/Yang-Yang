import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/medicine.dart';

void main() {
  test('有效期只采纳单一完整标签', () {
    expect(expiryCandidate('有效期至：2028年02月29日'), '2028-02-29');
    for (final s in [
      '',
      '生产日期 2028-02-29',
      'EXP 2027-02-29',
      'EXP 2028-02-??',
      'EXP 2028-02-29\nEXP 2029-02-28',
      'EXP 2028-02',
      'EXP 2028-13-01',
    ]) {
      expect(expiryCandidate(s), '', reason: s);
    }
  });
  test('精确计量', () {
    for (final s in ['0.001', '1.01', '10', '999999999.999']) {
      expect(balance(medicineAmount(s, '毫升')), s);
    }
    for (final s in ['0', '-1', '0.5', '1e2', '1000000000', '1.0001']) {
      expect(medicineAmount(s, '片'), 0);
    }
  });
}
