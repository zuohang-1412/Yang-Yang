import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/anniversary.dart';

void main() {
  test('按自然日计算，闰日与跨年', () {
    expect(daysSince('2024-02-29', DateTime(2024, 2, 29, 23)), 0);
    expect(daysSince('2024-02-28', DateTime(2024, 3, 1)), 2);
    expect(daysSince('2024-02-29', DateTime(2025, 3, 1)), 366);
    expect(daysSince('2024-12-31', DateTime(2025)), 1);
    for (final s in [
      '2023-02-29',
      '2025-01-02',
      '0000-01-01',
      '2024-1-1',
      '',
    ]) {
      expect(daysSince(s, DateTime(2025)), isNull);
    }
  });
}
