import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/transport.dart';
import 'identity/data/identity_repository.dart';
import 'medication_plan.dart';

/// Only the currently selected person can have an armed foreground check.
/// No target, time, or text is passed to the OS.
class MedicationAlert {
  static const channel = MethodChannel('yangyang/reminders');
  static MedicationAlert? current;
  final IdentityRepository repo;
  final String target, label;
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  Timer? timer;
  bool busy = false;
  final DateTime Function() clock;
  DateTime? suppressed;
  MedicationAlert(
    this.repo,
    this.target,
    this.label, {
    this.clock = DateTime.now,
  });
  void handleFailure(Object error) {
    if (!valid) return;
    if (error is ApiFailure &&
        (error.code == 'network' || error.code == 'changed')) {
      suppressed = clock();
      clear();
    } else {
      stop();
    }
  }

  bool get valid =>
      identical(this, current) &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  bool get active =>
      valid &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void start() {
    current?.stop();
    current = this;
    IdentityRepository.sessionRevision.addListener(stop);
    IdentityRepository.receiptScope.addListener(stop);
    timer = Timer.periodic(const Duration(seconds: 15), (_) => check());
  }

  static Future<void> clear() async {
    try {
      await channel.invokeMethod<void>('clearLocal');
    } catch (_) {}
  }

  void stop() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(stop);
    IdentityRepository.receiptScope.removeListener(stop);
    if (identical(current, this)) {
      current = null;
      clear();
    }
  }

  Future<void> check() async {
    if (!active || busy) return;
    busy = true;
    final started = clock();
    try {
      if (await channel.invokeMethod<bool>('authorized') != true) {
        stop();
        return;
      }
      late String before;
      final rows = await repo.medication(
        target,
        label,
        revision,
        () => active,
        readPlan: (s) => before = s,
      );
      final plan = MedicationPlan(jsonDecode(before));
      final now = clock();
      if (!sameMinute(started, now) ||
          (suppressed != null && sameMinute(suppressed!, now))) {
        return;
      }
      final due = plan.pendingAlerts(now, rows);
      if (due.isEmpty) return;
      bool live() => active && sameMinute(now, clock());
      Future<void> record(String result) async {
        for (final slot in due) {
          slot.log[result] = clock().toIso8601String();
        }
        final next = jsonEncode(plan.data);
        await repo.medication(
          target,
          label,
          revision,
          () => active,
          expected: rows,
          expectedPlan: before,
          nextPlan: next,
        );
        before = next;
      }

      // Claim this minute before submitting. A lost receipt must not cause replay.
      await record('尝试');
      if (!live()) return;
      final accepted = await channel.invokeMethod<bool>('showLocal') == true;
      if (!active) {
        await clear();
        return;
      }
      await record(accepted ? '系统受理' : '未受理');
    } catch (error) {
      if (active) handleFailure(error);
    } finally {
      busy = false;
    }
  }
}
