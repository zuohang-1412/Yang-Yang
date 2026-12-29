import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/subscription_calendar.dart';

void main() {
  test('年费按分折算，闰日不漂移，暂停仅一期', () {
    final plan = Subscription(DateTime(2028, 2, 29), 24000, 12);
    expect(plan.average, 2000);
    expect(plan.next(DateTime(2028, 12)), DateTime(2029, 2, 28, 9));
    expect(plan.next(DateTime(2032, 1)), DateTime(2032, 2, 29, 9));
    final paused = plan.pause(DateTime(2028, 1));
    final cold = Subscription.read(jsonDecode(jsonEncode(paused)));
    expect(cold.pause(DateTime(2028, 2)).skipped, paused.skipped);
    expect(cold.due(DateTime(2028, 1)), DateTime(2028, 2, 29, 9));
    expect(cold.pause(DateTime(2028, 3)).skipped, DateTime(2029, 2, 28, 9));
    expect(paused.next(DateTime(2028, 1)), DateTime(2029, 2, 28, 9));
    expect(paused.next(DateTime(2029, 1)), DateTime(2029, 2, 28, 9));
    expect(paused.resume().next(DateTime(2028, 1)), DateTime(2028, 2, 29, 9));
    expect(plan.idle(DateTime(2030)), false);
  });
  test('暂停仍显示月历，未到计划起算日不列，九十天才提示核对', () {
    final p = Subscription(
      DateTime(2026, 12, 31),
      24000,
      12,
      used: DateTime(2026, 1, 1),
    ).confirm('p', 202612, 24000).pause(DateTime(2026, 12, 1));
    expect(p.inMonth(DateTime(2026, 11)), isNull);
    expect(p.inMonth(DateTime(2026, 12))?.day, 31);
    expect(p.inMonth(DateTime(2027, 1)), isNull);
    expect(p.paid(202612), 24000);
    expect(p.idle(DateTime(2026, 3, 31)), false);
    expect(p.idle(DateTime(2026, 4, 1)), true);
  });
  test('月底跨年、过点顺延、已有实付按操作去重', () {
    final plan = Subscription(DateTime(2026, 12, 31), 101, 1);
    expect(plan.next(DateTime(2026, 12, 31, 9)), DateTime(2027, 1, 31, 9));
    expect(plan.next(DateTime(2027, 2)), DateTime(2027, 2, 28, 9));
    expect(plan.next(DateTime(2027, 3)), DateTime(2027, 3, 31, 9));
    expect(plan.paid(202701), 0);
    final paid = plan.confirm('a', 202701, 24000).confirm('a', 202701, 24000);
    expect(paid.paid(202701), 24000);
    expect(paid.paid(202702), 0);
  });
}
