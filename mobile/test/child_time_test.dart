import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/child_time.dart';

void main() {
  final day = DateTime.utc(2026, 12, 31);
  ReadingSpan span(String device, int start, int minutes) =>
      ReadingSpan(device, day.add(Duration(minutes: start)), minutes);

  test('两端相邻合计25分钟，重复不入账，重叠先核对', () {
    final ledger = ReadingLedger();
    expect(ledger.add(span('平板', 0, 10)), EntryResult.saved);
    expect(ledger.add(span('手机', 10, 15)), EntryResult.saved);
    expect(ledger.add(span('手机 ', 10, 15)), EntryResult.duplicate);
    expect(ledger.add(span('第三台', 9, 20)), EntryResult.overlap);
    expect(ledger.minutesOn(day), 25);
    expect(ledger.add(span('第三台', 9, 20), reviewed: true), EntryResult.saved);
    expect(ledger.minutesOn(day), 29);
  });
  test('跨年按日拆分，包含关系不重复计时', () {
    final ledger = ReadingLedger();
    ledger.add(span('甲', 1435, 20));
    expect(ledger.add(span('乙', 1440, 5)), EntryResult.overlap);
    ledger.add(span('乙', 1440, 5), reviewed: true);
    expect(ledger.minutesOn(day), 5);
    expect(ledger.minutesOn(DateTime.utc(2027)), 15);
  });
}
