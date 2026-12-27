import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/card_opening.dart';

void main() {
  test('购课按总次数分摊到分，独立于出席余次', () {
    expect(lessonUnitCost(120000, 12), '100.00 元');
    expect(lessonUnitCost(101, 2), '0.51 元');
  });
  test('最近一场撤销后回退到上一场，重新判断闲置', () {
    LessonEvent event(String slot, {bool undone = false}) => LessonEvent(
      slot: slot,
      recorded: '2025-02-01',
      mine: true,
      both: true,
      corrected: undone ? '2025-02-02' : '',
    );
    final now = DateTime.utc(2025, 2, 3);
    final old = event('2025-01-01 10:00');
    const recent = '2025-02-01 10:00';
    expect(lessonDue(latestLesson([event(recent), old]), true, now), isFalse);
    final cancelled = event(recent, undone: true);
    expect(lessonDue(latestLesson([cancelled, old]), true, now), isTrue);
    expect(latestLesson([cancelled]), isNull);
  });

  test('北京时间第30天才提示，未知与关闭不提示', () {
    final boundary = DateTime.utc(2024, 3, 29, 16);
    const slot = '2024-02-29 09:30';
    expect(lessonDue(null, true, boundary), isFalse);
    expect(lessonDue(slot, false, boundary), isFalse);
    expect(
      lessonDue(slot, true, boundary.subtract(const Duration(seconds: 1))),
      isFalse,
    );
    expect(lessonDue(slot, true, boundary), isTrue);
  });

  test('整数分与整次不舍入', () {
    expect(openingAmount('80', true), 8000);
    expect(openingAmount('0.01', true), 1);
    expect(openingAmount('12.3', true), 1230);
    expect(openingAmount('5', false), 5);
    expect(openingAmount('21474836.47', true), 2147483647);
    for (final v in ['-1', '1e3', '1.001', '21474836.48', 'NaN', '1.', '']) {
      expect(openingAmount(v, true), isNull);
    }
    expect(openingAmount('5.0', false), isNull);
  });
}
