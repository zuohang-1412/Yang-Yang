import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/semester.dart';

void main() {
  test('春季二月至八月，秋季九月至次年一月，八月归春季', () {
    for (final day in ['2025-09-01', '2026-01-31']) {
      expect(term(day), '2025 秋');
    }
    for (final day in ['2026-02-01', '2026-08-31']) {
      expect(term(day), '2026 春');
    }
    expect(term('2026-09-01'), '2026 秋');
  });
}
