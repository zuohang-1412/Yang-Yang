import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/food_batch.dart';

void main() {
  const can = ['甲', '星豆', '东', '二段', '原味', 'A', '罐底 A', '2024-02-29'];
  const mix = ['甲', '2024-02-29 12:30', '12.5', '克', '90'];
  test('回拨后按原钟面回读和重试，拒绝新增未来记录和损坏历史', () {
    final now = DateTime.utc(2024, 2, 28);
    final b = FoodBook()
      ..restore(can)
      ..restore(mix)
      ..add(can, now: now)
      ..add(mix, now: now);
    expect(b.rows, hasLength(2));
    expect(() => b.add(['乙', ...can.skip(1)], now: now), throwsFormatException);
    expect(
      () => b.add([...mix]..[1] = '2024-02-29 12:31', now: now),
      throwsFormatException,
    );
    for (final time in [
      '2024-02-28 12:30',
      '2024-02-30 12:30',
      '2024-02-29 25:00',
      '2024-2-29 11:00',
    ]) {
      expect(() => b.restore([...mix]..[1] = time), throwsFormatException);
    }
  });
  test('同批独立，重放不新增，冲突不覆盖', () {
    final book = FoodBook()
      ..add(can)
      ..add(mix)
      ..add(mix);
    book.add(['乙', ...can.skip(1).take(5), '背标 A', '2024-03-01']);
    expect(book.rows, hasLength(3));
    expect(
      () => book.add([...can.take(4), '新配方', ...can.skip(5)]),
      throwsFormatException,
    );
    expect(() => book.add([...mix.take(4), '100']), throwsFormatException);
    expect(book.rows.first, can);
  });
  test('拒绝缺项、错日、未来、无包装、开封前、错单位及异常量', () {
    final book = FoodBook()..add(can);
    for (final row in [
      for (int i = 0; i < 8; i++) [...can]..[i] = ' ',
      [...can.take(7), '2023-02-29'],
      [...can.take(7), '2999-01-01'],
      ['乙', ...mix.skip(1)],
      for (final date in [
        '2024-02-28 23:59',
        '2024-02-29 24:00',
        '2999-01-01 00:00',
      ])
        ['甲', date, ...mix.skip(2)],
      for (final value in ['0', 'NaN', '1e2', '-10', '0.0001', '12克']) ...[
        [...mix]..[2] = value,
        [...mix]..[4] = value,
      ],
      [...mix]..[3] = '毫升',
    ]) {
      expect(
        () => book.add(row),
        throwsFormatException,
        reason: row.toString(),
      );
    }
  });
}
