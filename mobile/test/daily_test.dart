import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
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
