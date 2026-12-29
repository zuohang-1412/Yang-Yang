import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/recurring.dart';

void main() {
  test('月末、闰日从原始日期计算', () {
    expect(seriesDates(DateTime.utc(2024, 1, 31), '每月').take(3), [
      DateTime.utc(2024, 1, 31),
      DateTime.utc(2024, 2, 29),
      DateTime.utc(2024, 3, 31),
    ]);
    expect(
      seriesDates(DateTime.utc(2024, 2, 29), '每年').elementAt(4),
      DateTime.utc(2028, 2, 29),
    );
  });
  test('纽约跳时和回拨', () {
    expect(
      resolveWall(DateTime.utc(2026, 3, 8, 2, 30), 'America/New_York'),
      isEmpty,
    );
    expect(resolveWall(DateTime.utc(2026, 11, 1, 1, 30), 'America/New_York'), [
      DateTime.utc(2026, 11, 1, 5, 30),
      DateTime.utc(2026, 11, 1, 6, 30),
    ]);
  });
  test('农历春节与闰六月', () {
    expect(
      seriesDates(DateTime.utc(2025, 1, 29), '农历每年').elementAt(1),
      DateTime.utc(2026, 2, 17),
    );
    expect(lunarLabel(DateTime.utc(2025, 7, 25)), contains('闰六'));
  });
  test('Foundation Chinese calendar 对照大小月和闰月回退', () {
    for (final (start, end) in [
      ('2024-02-09', '2025-01-28'),
      ('2025-07-25', '2026-07-14'),
      ('2023-03-22', '2024-03-10'),
    ]) {
      expect(
        seriesDates(DateTime.parse('${start}T00:00Z'), '农历每年').elementAt(1),
        DateTime.parse('${end}T00:00Z'),
      );
    }
  });
  test('单次改期和跳过持久化，回拨只取首次，过期不补发', () {
    final p = RepeatPlan(
      '虚构',
      '',
      '每周',
      'America/New_York',
      DateTime.utc(2026, 10, 25, 1, 30),
      true,
    );
    final saved = RepeatPlan.read(
      p.change(0, DateTime.utc(2026, 10, 26)).change(2, null).toJson(),
    );
    expect(saved.wall(1), p.wall(1));
    expect(saved.wall(2), isNull);
    expect(saved.wall(3), p.wall(3));
    final time = DateTime.utc(2026, 11, 1, 5, 30);
    expect({...saved.due(time), ...p.due(time)}, hasLength(1));
    expect(saved.due(time.add(const Duration(minutes: 1))), isEmpty);
    expect(saved.due(time.add(const Duration(hours: 1))), isEmpty);
  });
}
