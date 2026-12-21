import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/reminders.dart';

void main() {
  test('跨午夜延后、重启去重和下一窗口', () {
    final r = ReminderRule()
      ..enabled = true
      ..personal = true
      ..check = 1380;
    DateTime at(int day, int hour) => DateTime(2026, 12, day, hour);
    expect(r.window(at(1, 23)), isNull);
    expect(r.window(at(2, 6)), isNull);
    final restored = ReminderRule()..load(jsonDecode(jsonEncode(r)));
    expect(restored.window(at(2, 7)), isNotNull);
    expect(restored.window(at(2, 7)), r.window(at(2, 21)));
    expect(restored.window(at(3, 7)), isNot(r.window(at(2, 7))));
    restored.interval = 360;
    expect(restored.window(at(2, 11)), isNot(restored.window(at(2, 7))));
    restored.enabled = false;
    expect(restored.window(at(2, 11)), isNull);
  });
  test('检查前不提前提示，同窗口只用一个标识', () {
    final r = ReminderRule()
      ..enabled = true
      ..personal = true;
    expect(r.window(DateTime(2026, 1, 1, 9, 29)), isNull);
    expect(
      r.window(DateTime(2026, 1, 1, 9, 30)),
      r.window(DateTime(2026, 1, 1, 18)),
    );
  });
  test('默认关闭，跨午夜左闭右开', () {
    final r = ReminderRule();
    expect(r.allows(720), isFalse);
    r.enabled = true;
    expect([1319, 1320, 0, 419, 420].map(r.allows), [
      true,
      false,
      false,
      false,
      true,
    ]);
  });

  test('同日静默、独立设置及恢复', () {
    final rules = List.generate(3, (_) => ReminderRule());
    rules[1].load([true, 600, 720]);
    final restored = ReminderRule()..load(jsonDecode(jsonEncode(rules[1])));
    expect([599, 600, 719, 720].map(restored.allows), [
      true,
      false,
      false,
      true,
    ]);
    expect(rules[0].allows(720), isFalse);
    expect(rules[2].allows(720), isFalse);
    restored.end = restored.start;
    expect(restored.allows(600), isTrue);
  });

  for (final failure in ['退出', '静默', '保存', '撤权', '发送', '正常']) {
    test('异步保存后重验与去重 · $failure', () async {
      final seen = <String>{};
      var calls = 0;
      var active = true;
      var minute = 1319;
      final rule = ReminderRule()..enabled = true;
      await deliverReminder(
        seen: seen,
        fresh: {'event'},
        save: () async {
          if (failure == '退出') active = false;
          if (failure == '静默') minute = 1320;
          return failure != '保存';
        },
        verify: () async => failure != '撤权',
        allowed: () => active && rule.allows(minute),
        show: () async {
          calls++;
          return failure != '发送';
        },
      );
      expect(calls, ['正常', '发送'].contains(failure) ? 1 : 0);
      expect(seen.contains('event'), failure == '正常');
    });
  }
}
