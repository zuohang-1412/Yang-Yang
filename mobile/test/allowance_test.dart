import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/allowance.dart';

void main() {
  test('零花钱按分精确解析，拒绝舍入、负数、指数和越界金额', () {
    expect(allowanceCents('0.01'), 1);
    expect(allowanceCents('1.2'), 120);
    expect(allowanceCents('9999999.99'), 999999999);
    for (final input in [
      '',
      '0',
      '-1',
      '0.00',
      '1.002',
      '1.',
      '00.1',
      '1e3',
      'NaN',
      '10000000',
    ]) {
      expect(allowanceCents(input), isNull, reason: input);
    }
  });
}
