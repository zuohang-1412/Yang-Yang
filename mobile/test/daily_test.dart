import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
  test('按发生日跨年归档，不修改创建时间', () {
    final now = DateTime(2026, 1, 1);
    final event = parseEvent('2025-12-31 23:55', now)!;
    final row = {
      'time': now.toIso8601String(),
      'occurredAt': event.toIso8601String(),
    };
    expect(onDay([row], now), isEmpty);
    expect(onDay([row], event), [row]);
    expect(row['time'], now.toIso8601String());
    expect(parseEvent('2026-01-01 00:00', now), now);
    for (final input in [
      '2026-01-01 00:01',
      '2025-02-29 23:55',
      '2025-12-31 24:00',
      '2025-01-01 12:60',
      '无效',
    ]) {
      expect(parseEvent(input, now), isNull);
    }
  });
  test('旧记录按本地自然日分开，排除删除和未知日期', () {
    final rows = [
      {'time': '2024-02-29T23:59:59.999'},
      {'time': '2024-03-01T00:00:00'},
      {'time': '2024-03-01', 'trashedAt': 'deleted'},
      {'time': 'unknown'},
    ];
    expect(onDay(rows, DateTime(2024, 3, 0)), [rows.first]);
    expect(onDay(rows, DateTime(2024, 3, 1)), [rows[1]]);
    expect(onDay(rows, DateTime(2024, 3, 2)), isEmpty);
    expect(onDay(rows, null), [rows.first, rows[1], rows.last]);
  });
}
