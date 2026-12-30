import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/exercise_review.dart';

void main() {
  test('两段各五分钟，暂停半小时，早段仍核对且只分享六百秒', () {
    final start = DateTime(2027, 1, 2, 10);
    int stamp(int minute) =>
        start.add(Duration(minutes: minute)).millisecondsSinceEpoch;
    final paused = const ExerciseClock(
      0,
      null,
    ).toggle(stamp(0)).toggle(stamp(5));
    final resumed = ExerciseClock(paused.saved, paused.start).toggle(stamp(35));
    final seconds = resumed.elapsed(stamp(40)) ~/ 1000;
    expect(seconds, 600);
    expect(
      overlapsTraining({
        'firstAt': stamp(0),
        'endedAt': stamp(40),
        'seconds': seconds,
      }, DateTime(2027, 1, 2, 10, 2)),
      isTrue,
    );
  });
  test('首次起点跨日保留，暂停不累计，完整区间含两端', () {
    final start = DateTime(2027, 1, 1, 23, 50);
    final end = start.add(const Duration(minutes: 40));
    final row = {
      'firstAt': start.millisecondsSinceEpoch,
      'endedAt': end.millisecondsSinceEpoch,
      'seconds': 600,
    };
    for (final m in [0, 2, 20, 39, 40]) {
      expect(overlapsTraining(row, start.add(Duration(minutes: m))), isTrue);
    }
    expect(
      overlapsTraining(row, start.subtract(const Duration(milliseconds: 1))),
      isFalse,
    );
    expect(
      overlapsTraining(row, end.add(const Duration(milliseconds: 1))),
      isFalse,
    );
  });
  test('旧打卡未知起点，覆盖结束分钟及之前，不能用有效秒数反推起点', () {
    final row = {'at': '2027-01-02 10:40', 'seconds': 600};
    expect(overlapsTraining(row, DateTime(2027, 1, 2, 10, 2)), isTrue);
    expect(overlapsTraining(row, DateTime(2027, 1, 1)), isTrue);
    expect(overlapsTraining(row, DateTime(2027, 1, 2, 10, 40, 59)), isTrue);
    expect(overlapsTraining(row, DateTime(2027, 1, 2, 10, 41)), isFalse);
  });
  test('时长只允许正整数秒', () {
    expect(readDuration('43'), 43);
    for (final s in ['0', '-1', '43 路线', '43\n', '1.2', '+2', '001']) {
      expect(() => readDuration(s), throwsFormatException);
    }
  });
}
