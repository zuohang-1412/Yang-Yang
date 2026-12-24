import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/plan.dart';

void main() {
  test('跨年相邻两期，上周仅计划、跳过与更正分别统计', () {
    final today = DateTime(2027, 1, 7);
    final raw = jsonEncode([
      for (final day in ['2026-12-24', '2027-01-01', '2027-01-08'])
        [
          day,
          '散步',
          0,
          20,
          ['complete', 20, ''],
        ],
      ['2026-12-25', '散步', 0, 20],
      ['2026-12-31', '散步', 0, 20],
    ]);
    final current = TrainingWeek(raw, today);
    expect(current.minutes, 20);
    expect(current.previous.range, '2026-12-25 至 2026-12-31');
    expect(current.previous.pending, 2);
    expect(current.previous.priorSummary, '上周暂无记录');
    final skipped = recordTraining(
      raw,
      '2026-12-25',
      Training(Outcome.skipped, 0, '感受'),
      today,
    );
    expect(
      TrainingWeek(skipped, today).previous.priorSummary,
      '上周登记 1 次，实练 0 分钟，跳过 1 次',
    );
    final updated = recordTraining(
      skipped,
      '2026-12-25',
      Training(Outcome.partial, 12, '感受'),
      today,
    );
    expect(
      TrainingWeek(updated, today).previous.priorSummary,
      '上周登记 1 次，实练 12 分钟，跳过 0 次',
    );
  });
  test('七个本地自然日含闰日，旧计划未登记，排除两端窗口外实练', () {
    final raw = jsonEncode([
      for (final d in ['2024-02-23', '2024-02-24', '2024-03-02'])
        [
          d,
          '散步',
          1080,
          20,
          ['complete', 20, '轻松'],
        ],
      ['2024-02-25', '散步', 1080, 20],
      [
        '2024-02-29',
        '散步',
        1080,
        20,
        ['partial', 12, '休息'],
      ],
      [
        '2024-03-01',
        '散步',
        1080,
        20,
        ['skipped', 0, ''],
      ],
    ]);
    final now = DateTime(2024, 3, 1, 23, 59);
    final w = TrainingWeek(raw, now);
    expect(w.days.length, 7);
    expect(w.days.keys.last, '2024-02-24');
    expect(w.days['2024-02-25']!.training, isNull);
    expect(Outcome.values.map(w.count), [1, 1, 1]);
    expect(w.minutes, 32);
    expect(w.previous.range, '2024-02-17 至 2024-02-23');
    expect(w.previous.minutes, 20);
    final corrected = recordTraining(
      raw,
      '2024-02-29',
      Training(Outcome.complete, 18, '更正'),
      now,
    );
    final updated = TrainingWeek(corrected, now);
    expect(updated.minutes, 38);
    expect(Outcome.values.map(updated.count), [2, 0, 1]);
    expect(
      TrainingWeek(raw, DateTime(2024, 3, 2)).days.containsKey('2024-02-24'),
      isFalse,
    );
  });
  test('跨年午夜与空状态', () {
    final week = TrainingWeek(null, DateTime(2027, 1, 1));
    expect(week.days.keys.last, '2026-12-26');
    expect(week.days.keys.first, '2027-01-01');
    expect(week.days.values.nonNulls, isEmpty);
    expect(week.minutes, 0);
  });
}
