import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/card_alerts.dart';

class _Wallet extends Fake implements IdentityRepository {
  String raw = jsonEncode({
    '免费试用:fixture': AlertRule('虚构试用', DateTime(2035, 3, 17), null, 1, false),
  });
  @override
  Future<String?> readCardAlerts(String owner, int revision) async => raw;
  @override
  Future<void> writeCardAlerts(
    String owner,
    int revision,
    String raw, {
    required String? expected,
  }) async {
    this.raw = raw;
  }
}

void main() {
  testWidgets('已登记后拒权撤销，恢复重排，再核对不重复', (t) async {
    const channel = MethodChannel('yangyang/reminders');
    var allowed = true;
    final alarms = <String, int>{};
    final writes = <int>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      switch (call.method) {
        case 'authorized':
        case 'request':
          return allowed;
        case 'cardReminders':
          return alarms;
        case 'setCard':
          final id = call.arguments['id'] as String;
          final due = call.arguments['dueMs'] as int;
          writes.add(due);
          if (due == 0) {
            alarms.remove(id);
          } else {
            alarms[id] = due;
          }
          return true;
        default:
          fail(call.method);
      }
    });
    final repo = _Wallet();
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: CardAlerts(repo, 'owner', const []))),
    );
    await t.pumpAndSettle();
    final due = DateTime(2035, 3, 16, 9).millisecondsSinceEpoch;
    expect(alarms.values, [due]);
    Future<void> check() async {
      await t.tap(find.text('核对通知权限'));
      await t.pumpAndSettle();
    }

    allowed = false;
    await check();
    expect(alarms, isEmpty);
    expect(repo.raw, isNot(contains('scheduled')));
    allowed = true;
    await check();
    await check();
    expect(writes, [due, 0, due]);
    expect(alarms.length, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('课程与约会通道异常不阻断卡包清理', (t) async {
    const channel = MethodChannel('yangyang/reminders');
    final calls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      if (call.method != 'clearCards') {
        throw PlatformException(code: 'injected');
      }
      return null;
    });
    await IdentityRepository.clearSessionAlarms();
    expect(calls, ['clearCourses', 'clearAppointment', 'clearCards']);
  });

  test('午夜后保留当天九点闹钟，拒权清空恢复重排，到点无新闹钟', () {
    final due = DateTime(2028, 3, 1, 9);
    for (final now in [
      DateTime(2028, 2, 29, 23, 59),
      DateTime(2028, 3, 1, 8),
    ]) {
      expect(cardAlarmTime(due, now, true), due.millisecondsSinceEpoch);
      expect(cardAlarmTime(due, now, false), 0);
      expect(cardAlarmTime(null, now, true), 0);
      expect(cardAlarmTime(due, now, true), due.millisecondsSinceEpoch);
    }
    expect(cardAlarmTime(due, due, true), 0);
  });

  final day = DateTime(2028, 2, 29);
  test('临界含等号，更正后解除，开关独立', () {
    expect(cardWarnings(801, 800, null, null, day), isEmpty);
    expect(cardWarnings(800, 800, null, null, day), ['余量不足']);
    expect(cardWarnings(0, null, day, null, day), isEmpty);
  });
  test('按日历跨闰日，不按小时取整', () {
    final end = DateTime(2028, 3);
    expect(
      cardWarnings(0, null, end, 1, DateTime(2028, 2, 28, 23, 59)),
      isEmpty,
    );
    expect(cardWarnings(0, null, end, 1, day), ['还有 1 天到期']);
    expect(cardWarnings(0, 0, end, 0, end), ['余量不足', '今天到期']);
    expect(cardWarnings(0, null, end, 0, DateTime(2028, 3, 2)), ['已到期']);
  });
  test('未付款试用取消和撤销可重复执行', () {
    final trial = AlertRule('试用', day, 1, 2, false);
    expect(trial.cancel(true).cancel(true).warnings(0, day), isEmpty);
    expect(
      trial.cancel(true).cancel(false).warnings(0, day),
      trial.warnings(0, day),
    );
  });
}
