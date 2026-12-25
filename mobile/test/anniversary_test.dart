import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/reminders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/anniversary.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('同日双提醒按本人合并，静默结束与重启去重', () async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    FlutterSecureStorage.setMockInitialValues({
      for (final kind in ['相识', '领证']) ...{
        '$prefix.$kind': '2020-01-01',
        '$prefix.lead.$kind': '3',
      },
    });

    final rule = ReminderRule()..enabled = true;
    var shows = 0;
    final saved = <String>{};
    Future<void> check(int hour) async {
      final now = DateTime(2026, 12, 30, hour);
      final seen = Set<String>.of(saved);
      final current = await dueAnniversaries('A', now);
      expect(current, hasLength(2));
      await deliverReminder(
        seen: seen,
        fresh: current.difference(seen),
        save: () async {
          saved
            ..clear()
            ..addAll(seen);
          return true;
        },
        verify: () async =>
            (await dueAnniversaries('A', now)).containsAll(current),
        allowed: () => rule.allows(hour * 60),
        show: () async {
          shows++;
          return true;
        },
      );
    }

    await check(6);
    expect(shows, 0);
    expect(await dueAnniversaries('B', DateTime(2026, 12, 30)), isEmpty);
    await check(7);
    await check(8);
    expect(shows, 1);
    expect(saved, hasLength(2));
  });

  test('按设备日历跨年，窗口不含纪念日，当地日期改变后重新计算', () {
    String? check(DateTime now) => anniversaryWindow('2019-01-01', 3, now);
    expect(check(DateTime(2026, 12, 28, 23, 59)), isNull);
    expect(check(DateTime(2026, 12, 29)), '2027-01-01');
    expect(check(DateTime(2026, 12, 31, 23)), '2027-01-01');
    expect(check(DateTime(2027)), isNull);
    expect(check(DateTime.utc(2026, 12, 28, 18)), isNull);
    expect(
      check(DateTime.utc(2026, 12, 28, 18).add(const Duration(hours: 8))),
      '2027-01-01',
    );
  });
  test('平年二月末和闰年分别计算，日期更正后旧窗口失效', () {
    expect(
      anniversaryWindow('2024-02-29', 1, DateTime(2027, 2, 27)),
      '2027-02-28',
    );
    expect(
      anniversaryWindow('2024-02-29', 1, DateTime(2028, 2, 28)),
      '2028-02-29',
    );
    expect(anniversaryWindow('2024-03-02', 1, DateTime(2028, 2, 28)), isNull);
  });
  test('按自然日计算，闰日与跨年', () {
    expect(daysSince('2024-02-29', DateTime(2024, 2, 29, 23)), 0);
    expect(daysSince('2024-02-28', DateTime(2024, 3, 1)), 2);
    expect(daysSince('2024-02-29', DateTime(2025, 3, 1)), 366);
    expect(daysSince('2024-12-31', DateTime(2025)), 1);
    for (final s in [
      '2023-02-29',
      '2025-01-02',
      '0000-01-01',
      '2024-1-1',
      '',
    ]) {
      expect(daysSince(s, DateTime(2025)), isNull);
    }
  });

  testWidgets('旧日期和旧提醒保留，同日可添加多条，改名、删除仅影响所选条目', (t) async {
    final prefix = 'anniversary.${sha256.convert(utf8.encode("A"))}';
    FlutterSecureStorage.setMockInitialValues({
      '$prefix.相识': '2021-02-03',
      '$prefix.lead.相识': '3',
      '$prefix.领证': '2025-04-03',
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Anniversaries(owner: 'A', verify: () async => true),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(String text) async {
      final f = find.text(text).last;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.textContaining('往事归档'), findsNothing);
    expect(find.text('还没有归档的纪念日'), findsNothing);
    expect(find.text('相识日'), findsOneWidget);
    expect(find.text('领证日'), findsOneWidget);
    for (final name in ['搬家', '第一次旅行']) {
      await tap('添加纪念日');
      await tap('选择日期');
      await tap('确定');
      await t.enterText(find.byType(TextField).first, name);
      await tap('提前 7 天');
      await tap('保存纪念日');
    }
    final list = await specialDays('A');
    expect(list.length, 4);
    final now = DateTime.now();
    expect(
      (await dueAnniversaries(
        'A',
        DateTime(now.year, now.month, now.day - 2),
      )).length,
      greaterThanOrEqualTo(2),
    );
    expect(await specialDays('B'), isEmpty);
    await tap('搬家');
    await t.enterText(find.byType(TextField).first, '新家');
    await tap('保存纪念日');
    expect(
      (await specialDays('A')).singleWhere((e) => e.title == '新家').id,
      list[2].id,
    );
    await tap('新家');
    await tap('删除纪念日');
    await tap('确认删除');
    expect((await specialDays('A')).map((e) => e.title), [
      '相识日',
      '领证日',
      '第一次旅行',
    ]);
    expect(await anniversaryLead('A', '相识'), 3);
    expect(await anniversary('A', '领证'), '2025-04-03');
  });
  test('未来的纪念日不在起始年之前提醒', () {
    expect(anniversaryWindow('2030-01-02', 3, DateTime(2028, 12, 31)), null);
    expect(
      anniversaryWindow('2030-01-02', 3, DateTime(2030, 1, 1)),
      '2030-01-02',
    );
  });
}
