import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
  test('往年同日保留间隔年份，闰日不顺延', () {
    final leap = DateTime(2028, 2, 29);
    expect(recallYear('2020-02-29', leap), 2020);
    for (final day in [
      '2028-02-29',
      '2032-02-29',
      '2023-02-29',
      '2024-03-01',
      '',
      null,
    ]) {
      expect(recallYear(day, leap), isNull);
    }
    expect(recallYear('2023-02-29', DateTime(2025, 3, 1)), isNull);
    expect(recallYear('2024-02-29', DateTime(2025, 2, 28)), isNull);
  });
  test('有时区的记录按设备日历换日', () {
    const stamp = '2022-12-31T23:30:00-11:00';
    final local = DateTime.parse(stamp).toLocal();
    expect(
      recallYear(stamp, DateTime(2028, local.month, local.day)),
      local.year,
    );
    expect(
      recallYear(stamp, DateTime(2028, local.month, local.day + 1)),
      isNull,
    );
  });
  test('本人照片按家隔离，排除回收站、代看和别人的原文', () {
    final row = <String, dynamic>{
      'kind': '时光日记',
      'author': 'a',
      'photo': 'png',
      'id': 'x',
    };
    expect(recallSource(row, 'a', null), isTrue);
    expect(recallSource(row, 'a', 'b'), isFalse);
    row['journalFamily'] = 'b';
    expect(recallSource(row, 'a', 'b'), isTrue);
    expect(recallSource(row, 'a', 'c'), isFalse);
    expect(recallSource(row, 'a', null), isFalse);
    for (final change in [
      {'author': 'b'},
      {'viewOnly': true},
      {'trashedAt': 'x'},
      {'memberKey': 'member:c:x'},
      {'kind': '日记'},
      {'photo': null},
    ]) {
      expect(recallSource({...row, ...change}, 'a', 'b'), isFalse);
    }
  });
}
