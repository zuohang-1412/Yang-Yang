import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/health_trend_data.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/system_sample.dart';
import 'package:yangyang/features/plan.dart';

void main() {
  test('自然周跨年，闰月及年末不吞下一天', () {
    final d = DateTime(2025, 1, 1);
    expect(Period(d, '周').range, '2024-12-30 至 2025-01-05');
    expect(
      Period(DateTime(2024, 3), '月').move(-1).range,
      '2024-02-01 至 2024-02-29',
    );
    expect(Period(d, '年').contains('2026-01-01'), false);
  });
  test('先更正再筛日期，分开来源和原单位，不计未来', () {
    final d = DateTime(2025, 1, 1);
    SystemSample sample(int v, int day, String src) => SystemSample(
      '体重',
      src,
      'x',
      DateTime(2025, 1, day).millisecondsSinceEpoch,
      50,
      v,
    );
    final old = Visit('体温', d, '37', '℃', 'a');
    final rows = trendFacts(
      DateTime(2025, 2, 10),
      [
        sample(2, 32, 'a'),
        sample(1, 1, 'a'),
        sample(1, 1, 'b'),
        sample(3, 61, 'c'),
      ],
      [old, Visit('体温', DateTime(2025, 2), '98', '℉', 'a', previous: old.id)],
      {},
      {},
      [],
    );
    expect(
      rows.where((e) => Period(d, '月').contains(e.day)).single.source,
      'b',
    );
    expect(rows.where((e) => e.unit == '℉').length, 1);
    expect(rows.length, 3);
  });
  test('实练取更正后分钟，跳过、计划和食谱不计入', () {
    final d = DateTime(2025, 1, 3);
    final rows = trendFacts(
      d,
      [],
      [],
      {
        for (int i = 1; i <= 3; i++)
          'day$i': DailyPlan(
            '2025-01-0$i',
            '散步',
            0,
            60,
            [
              null,
              Training(Outcome.skipped, 0, ''),
              Training(Outcome.partial, 13, ''),
            ][i - 1],
          ),
      },
      {'2025-01-01': '豆饭'},
      [],
    );
    expect(rows.length, 2);
    expect(rows.singleWhere((e) => e.unit == '分钟').value, '13');
  });
}
