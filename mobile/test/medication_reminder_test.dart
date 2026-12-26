import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/medication_plan.dart';

void main() {
  final today = DateTime(2026, 12, 25);
  final facts = [
    {'name': '虚构甲', 'confirmed': 'a', 'at': '2026-12-24 23:30:00'},
  ];
  test('每日多点按日展开，重复或无效输入整次拒绝', () {
    final p = MedicationPlan({});
    p.add('虚构甲', '23:55，00:00', today);
    expect(p.slots(today).map((s) => s.time), ['00:00', '23:55']);
    for (final input in ['02:00,00:00', '24:00', '09:60', '09:00 09:00', '']) {
      expect(() => p.add('虚构甲', input, today), throwsFormatException);
    }
    expect(p.slots(today).length, 2);
    expect(p.slots(today.subtract(const Duration(days: 1))), isEmpty);
  });
  test('明确关联有效事实，跨日边界保留，撤销回待确认', () {
    final p = MedicationPlan({})..add('虚构甲', '00:00 00:01', today);
    final slot = p.slots(today).first;
    expect(slot.status(facts), '待确认');
    expect(slot.accepts(facts.first), isTrue);
    expect(p.slots(today).last.accepts(facts.first), isFalse);
    expect(slot.accepts({...facts.first, 'name': '虚构乙'}), isFalse);
    p.link(slot, facts.first);
    expect(slot.status(facts), '已记录');
    for (final key in ['undone', 'withdrawing']) {
      expect(
        slot.status([
          {...facts.first, key: key == 'undone' ? 'x' : true},
        ]),
        '待确认',
      );
    }
  });
  test('跳过只影响当次，取消后保留历史', () {
    final p = MedicationPlan({})..add('虚构甲', '12:00', today);
    final slot = p.slots(today).single;
    slot.skip();
    expect(slot.status([]), '跳过');
    final tomorrow = DateTime(2026, 12, 26);
    expect(p.slots(tomorrow).single.status([]), '待确认');
    slot.cancel(today);
    expect(p.slots(tomorrow), isEmpty);
    expect(p.slots(today).single.status([]), '跳过');
  });

  test('日界旧按钮失效，取消再建不重复关联', () {
    final p = MedicationPlan({})..add('虚构甲', '00:00', today);
    final old = p.slots(today).single;
    expect(() => old.cancel(DateTime(2026, 12, 26)), throwsFormatException);
    p.link(old, facts.first);
    old.cancel(today);
    p.add('虚构甲', '00:00', today);
    final fresh = p.slots(today).firstWhere((s) => !s.cancelled);
    expect(() => p.link(fresh, facts.first), throwsStateError);
    expect(fresh.status(facts), '待确认');
  });
  test('仅到点当分钟，已提示、跳过和取消不重发，次日独立', () {
    final p = MedicationPlan({})..add('虚构甲', '00:00', today);
    final slot = p.slots(today).single;
    expect(p.pendingAlerts(today, []), hasLength(1));
    expect(p.pendingAlerts(today.add(const Duration(minutes: 1)), []), isEmpty);
    slot.skip();
    expect(p.pendingAlerts(today, []), isEmpty);
    slot.reset();
    slot.log['尝试'] = 'x';
    expect(p.pendingAlerts(today, []), isEmpty);
    expect(p.pendingAlerts(DateTime(2026, 12, 26), []), hasLength(1));
    slot.cancel(today);
    expect(p.pendingAlerts(DateTime(2026, 12, 26), []), isEmpty);
  });
}
