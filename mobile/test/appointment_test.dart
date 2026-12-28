import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/appointment_alert.dart';
import 'package:yangyang/features/reminders.dart';

void main() {
  test('跨时区的两端指向同一时刻，静默按各自本地时间', () {
    final east = DateTime.parse('2026-12-30T08:01:00+08:00');
    final west = DateTime.parse('2026-12-29T16:01:00-08:00');
    expect(appointmentTime(east.millisecondsSinceEpoch ~/ 1000).toUtc(), west);
    final rule = ReminderRule()..enabled = true;
    final morning = DateTime(2026, 12, 30, 8, 1);
    final night = DateTime(2026, 12, 29, 23, 1);
    expect(appointmentEnd(rule, morning, morning), isNotNull);
    expect(appointmentEnd(rule, night, night), isNull);
  });
  test('未授权和过期不排程，系统延迟不得越过静默边界', () {
    final rule = ReminderRule();
    final due = DateTime(2026, 12, 30, 21, 59, 45);
    expect(appointmentEnd(rule, due, due), isNull);
    rule.enabled = true;
    expect(appointmentEnd(rule, due, due), DateTime(2026, 12, 30, 22));
    expect(
      appointmentEnd(rule, due, due.add(const Duration(seconds: 11))),
      isNull,
    );
    rule.end = rule.start;
    expect(
      appointmentEnd(rule, due, due.add(const Duration(seconds: 56))),
      isNull,
    );
    expect(
      appointmentEnd(rule, due, due.add(const Duration(minutes: 1))),
      isNull,
    );
  });
  testWidgets('拒权不领取，未接受只提醒发起人，提交后短暂断网不重播或抹除', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'fictional',
      'reminders.v1.me': jsonEncode({
        'rules': [
          [false, 0, 0],
          [true, 0, 0],
        ],
      }),
    });
    final messages = <String>[];
    var permission = false;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(alerts, (call) async {
      if (call.method == 'authorized') return permission;
      if (call.method == 'showAppointment') {
        expect(call.arguments['silent'], false);
        messages.add('sent');
        return true;
      }
      messages.add(call.method);
      return null;
    });
    final link = _AppointmentLink();
    final repo = IdentityRepository(ApiClient(link), vault);
    final alert = AppointmentAlert(
      'me',
      repo,
      AppointmentEdit(
        family: 'family',
        member: 'me',
        relation: 'pair',
        revision: 1,
        action: 'read',
        due: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        kind: 'meet',
      ),
    );
    alert.start();
    await t.pump();
    expect(link.actions, isEmpty);
    permission = true;
    await alert.check();
    expect(link.actions, ['read', 'claim']);
    link.offline = true;
    await t.pump(const Duration(seconds: 6));
    await alert.check();
    expect(messages, ['sent']);
    expect(link.actions, ['read', 'claim']);
    IdentityRepository.sessionRevision.value++;
    await t.pump();
    expect(messages.last, 'clearAppointment');
    expect(AppointmentAlert.current, isNull);
    messenger.setMockMethodCallHandler(alerts, null);
    link.close();
  });
}

class _AppointmentLink extends Transport {
  bool offline = false;
  final actions = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final edit = AppointmentEdit.fromJson(body!);
    actions.add(edit.action);
    if (offline) throw const ApiFailure('network');
    return AppointmentBoard(
      relation: edit.relation,
      revision: 1,
      mine: true,
      kind: edit.kind,
      due: edit.due,
      mode: 'pending',
      deliver: edit.action == 'claim',
      ready: edit.action == 'read',
    ).toJson();
  }
}
