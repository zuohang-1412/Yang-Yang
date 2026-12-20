import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
  test('同名、跨家、旧文字和回收站按对象隔离，署名不参与筛选', () {
    final a = memberKey('家一', '甲');
    final rows = <Map<String, dynamic>>[
      for (final key in [a, memberKey('家一', '乙'), memberKey('家二', '甲'), null])
        {
          'subject': '小禾',
          'author': '小禾',
          'time': '2026-01-01',
          'memberKey': ?key,
        },
      {'memberKey': a, 'subject': '旧名', 'author': '阿远', 'time': '2026-01-02'},
      {'memberKey': a, 'trashedAt': 'deleted'},
    ];
    expect(onDay(rows, null, a), [rows.first, rows[4]]);
    expect(onDay(rows, DateTime(2026), a), [rows.first]);
    expect(onDay(rows, DateTime(2026, 1, 3), a), isEmpty);
    expect(onDay(rows, null, 'text:小禾'), [rows[3]]);
  });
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
