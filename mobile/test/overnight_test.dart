import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/sleep_totals.dart';

void main() {
  test('跨年夜醒重叠只扣一次，秒数跨午夜累计，冲突时间不参与', () {
    String at(int seconds) => DateTime(
      2025,
      1,
      1,
    ).add(Duration(seconds: seconds)).toUtc().toIso8601String();
    NightNote note(int a, int b, {bool conflict = false}) => NightNote(
      occurred: at(a),
      resumed: at(b),
      author: '阿远',
      disputed: conflict,
    );
    final row = FinishedSleep(
      sleepId: '1',
      author: '小禾',
      endAuthor: '阿远',
      occurred: at(-110),
      ended: at(110),
      notes: [note(-20, 5), note(-10, 20), note(40, 40, conflict: true)],
    );
    expect(sleepMinutes(row), {'2024-12-31': 1, '2025-01-01': 2});
  });
}
