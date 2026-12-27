import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/habits.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/habit_values.dart';

class _Days extends Fake implements IdentityRepository {
  final writes = <String>[];
  @override
  Future<Map<String, String>> privateDay(
    String owner,
    String day, {
    String? field,
    String? value,
  }) async {
    if (field != null) writes.add(day);
    return day == '2026-12-31' ? {'心情': '轻松'} : {};
  }
}

void main() {
  testWidgets('跨午夜关闭未提交编辑，今天自动换日，回看保留昨天', (t) async {
    final repo = _Days();
    var now = DateTime(2026, 12, 31, 23, 59, 55);
    await t.pumpWidget(
      MaterialApp(home: HabitsScreen(repo, 'kid', now: () => now)),
    );
    await t.pumpAndSettle();
    expect(find.text('心情 · 轻松'), findsOneWidget);
    await t.tap(find.text('学习目标'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '42');
    now = DateTime(2027, 1, 1);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('2027-01-01'), findsOneWidget);
    expect(find.text('心情 · 轻松'), findsNothing);
    expect(repo.writes, isEmpty);
    await t.tap(find.byTooltip('前一天'));
    await t.pumpAndSettle();
    expect(find.text('心情 · 轻松'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  test('跨年按日分开，重试覆盖同项，目标不计入实记', () {
    final today = DateTime(2027, 1, 1);
    expect(habitDay(today, -1), '2026-12-31');
    expect(habitDay(today, 0), '2027-01-01');
    final values = habitValues({'阅读目标': '30'}, '阅读实际', '0');
    expect(habitValues(values, '阅读实际', '0'), values);
    expect(values, {'阅读目标': '30', '阅读实际': '0'});
    expect(() => habitValues(values, '运动实际', '1441'), throwsFormatException);
    expect(() => habitValues(values, '心情', '诊断'), throwsFormatException);
  });
}
