import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/photo_copies.dart';

void main() {
  test('跨年首尾都收，同日按来源稳定排序，去重且不串人', () {
    final pages = [
      for (final id in ['b', 'a', 'a']) YearPage('甲', '2025-01-01', id, '本人'),
      const YearPage('甲', '2024-12-31', 'c', '本人'),
      const YearPage('乙', '2024-12-31', 'd', '本人'),
      const YearPage('甲', '2025-01-02', 'e', '本人'),
    ];
    expect(
      bookRange(pages, '甲', '2024-12-31', '2025-01-01').map((p) => p.source),
      ['c', 'a', 'b'],
    );
    expect(bookRange(pages, '甲', '2025-01-01', '2024-12-31'), isEmpty);
  });
  test('发生日按北京时间跨月跨年，保留无时区日期', () {
    expect(yearbookDay('2024-12-31T16:00:00Z'), '2025-01-01');
    expect(yearbookDay('2025-02-01T01:00:00+10:00'), '2025-01-31');
    expect(yearbookDay('2024-12-31T23:30:00'), '2024-12-31');
  });
  test('人物和年份先筛选，再按来源去重，往年对比只含上一年', () {
    final items = [
      for (final (person, day, source) in [
        ('b', '2025-01-01', 'x'),
        ('a', '2023-02-01', 'z'),
        ('a', '2025-01-01', 'x'),
        ('a', '2025-01-02', 'x'),
        ('a', '2024-03-01', 'y'),
      ])
        YearPage(person, day, source, '署名'),
    ];
    expect(yearPages(items, 'a', 2025, false).single.day, '2025-01-01');
    expect(yearPages(items, 'a', 2025, true).map((p) => p.source), ['y', 'x']);
    expect(yearPages(items, 'c', 2025, true), isEmpty);
  });
}
