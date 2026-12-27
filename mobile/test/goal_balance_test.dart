import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/goal.dart';

void main() {
  const old = Goal('吉他', '练习', '第三段', '进行中', 'a');
  test('旧档兼容，手调、关提醒与改名不丢进展', () {
    expect(Goal.fromJson(old.toJson()).toJson(), old.toJson());
    final g = old
        .plan(100, 200, true)
        .plan(200, 300, false)
        .edit('吉他', '练习', '第三段')
        .withStatus('已暂停');
    final copy = Goal.fromJson(g.toJson());
    expect(
      [copy.start, copy.end, copy.remind, copy.progress, copy.id],
      [200, 300, false, '第三段', 'a'],
    );
  });
  test('半开区间，相邻和未安排不冲突', () {
    final g = old.plan(100, 200, true);
    expect(g.overlaps(50, 100), isFalse);
    expect(g.overlaps(200, 220), isFalse);
    expect(g.overlaps(199, 210), isTrue);
    expect(g.overlaps(20, 300), isTrue);
    expect(old.overlaps(20, 300), isFalse);
    expect(g.due(100), isTrue);
    expect(g.due(200), isFalse);
    expect(g.withStatus('已完成').due(120), isFalse);
  });
  test('严格北京时间日期与时分', () {
    expect(goalTime('2027-02-29 10:00'), isNull);
    expect(goalTime('2027-02-28 24:00'), isNull);
    expect(
      goalTime('2027-02-28 09:30'),
      DateTime.utc(2027, 2, 28, 1, 30).millisecondsSinceEpoch,
    );
  });
}
