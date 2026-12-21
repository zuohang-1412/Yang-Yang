import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/todo.dart';

void main() {
  test('严格校验日期和本地时间', () {
    expect(parseDue('2027-02-29 12:00'), isNull);
    expect(parseDue('2028-02-29 24:00'), isNull);
    expect(
      parseDue('2028-02-29 12:00'),
      DateTime(2028, 2, 29, 12).millisecondsSinceEpoch,
    );
    expect(parseDue('2028-02-29 12:00Z'), isNull);
  });
  test('当地日期与绝对时刻', () {
    final d = DateTime(2026, 12, 22, 0, 1);
    final ms = d.toUtc().millisecondsSinceEpoch;
    expect(dueLabel(ms, DateTime(2026, 12, 21, 23, 59)), contains('未到期'));
    expect(dueLabel(ms, DateTime(2026, 12, 22)), contains('今天到期'));
    expect(dueLabel(ms, d), contains('逾期'));
    expect(dueLabel(ms, d.add(const Duration(minutes: 1))), contains('逾期'));
    expect(dueLabel(0, d), '未设到期时间');
  });
}
