import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/medication_alert.dart';
import 'package:yangyang/features/medication_plan.dart';

class _Repo extends Fake implements IdentityRepository {
  String data = '';
  bool offline = false, revoked = false, conflict = false;
  int reads = 0;
  @override
  dynamic noSuchMethod(Invocation call) {
    if (call.memberName != #medication) return super.noSuchMethod(call);
    final args = call.namedArguments;
    if (revoked) throw StateError('revoked');
    if (offline) throw const ApiFailure('network');
    reads++;
    if (args[#nextPlan] != null) {
      if (conflict) throw const ApiFailure('changed');
      data = args[#nextPlan];
    }
    args[#readPlan]?.call(data);
    return Future.value(<MedicationData>[]);
  }
}

void main() {
  testWidgets('离线不补发，恢复后新时点重新核权，冲突不重发，撤权停止', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var now = DateTime(2026, 12, 25, 9);
    final plan = MedicationPlan({})..add('虚构甲', '09:00 09:01 09:02 09:03', now);
    final repo = _Repo()
      ..data = jsonEncode(plan.data)
      ..offline = true;
    int sent = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MedicationAlert.channel,
      (call) async {
        if (call.method == 'showLocal') sent++;
        return call.method == 'clearLocal' ? null : true;
      },
    );
    final alert = MedicationAlert(repo, 'self', '本人', clock: () => now)
      ..start();
    addTearDown(alert.stop);
    await alert.check();
    repo.offline = false;
    await alert.check();
    expect(sent, 0);
    expect(alert.valid, isTrue);
    now = now.add(const Duration(minutes: 1));
    await alert.check();
    expect(sent, 1);
    expect(repo.reads, greaterThan(1));
    now = now.add(const Duration(minutes: 1));
    repo.conflict = true;
    await alert.check();
    repo.conflict = false;
    await alert.check();
    expect(sent, 1);
    now = now.add(const Duration(minutes: 1));
    await alert.check();
    await alert.check();
    expect(sent, 2);
    repo.revoked = true;
    await alert.check();
    expect(MedicationAlert.current, isNull);
  });
}
