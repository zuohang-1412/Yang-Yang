import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';
import 'reminders.dart' show ReminderRule, alerts, vault;

DateTime appointmentTime(int seconds) =>
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000);

Future<ReminderRule> _rule(String owner) async {
  final raw = await vault.read(key: 'reminders.v1.$owner');
  final rule = ReminderRule();
  if (raw != null) rule.load(jsonDecode(raw)['rules'][1]);
  return rule;
}

Future<bool> appointmentAllowed(String owner, DateTime time) async {
  return (await _rule(owner)).allows(time.hour * 60 + time.minute) &&
      await alerts.invokeMethod<bool>('authorized') == true;
}

// The one-minute window can cross one local minute boundary, including
// a DST jump. Compute the next boundary on the instant timeline.
DateTime? appointmentEnd(ReminderRule rule, DateTime due, DateTime now) {
  final end = due.add(const Duration(minutes: 1));
  bool allows(DateTime t) => rule.allows(t.hour * 60 + t.minute);
  if (!allows(due) || !allows(now) || now.isBefore(due)) return null;
  final boundary = due.add(Duration(seconds: 60 - due.second));
  final limit = boundary.isBefore(end) && !allows(boundary) ? boundary : end;
  return now.add(const Duration(seconds: 4)).isBefore(limit) ? limit : null;
}

// A saved scope only starts a check. It never authorizes a notification.
class AppointmentAlert {
  AppointmentAlert(this.owner, this.repo, this.edit);
  final String owner;
  final IdentityRepository repo;
  final AppointmentEdit edit;
  final session = IdentityRepository.sessionRevision.value;
  static AppointmentAlert? current;
  static int generation = 0;
  Timer? timer;
  bool busy = false, claimed = false;
  bool get valid =>
      identical(current, this) &&
      session == IdentityRepository.sessionRevision.value;
  bool get active =>
      valid &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  static String key(String owner) => 'appointment.v1.$owner';

  static Future<void> restore(String owner, IdentityRepository repo) async {
    final ticket = generation;
    final session = IdentityRepository.sessionRevision.value;
    try {
      final raw = await vault.read(key: key(owner));
      if (raw == null ||
          ticket != generation ||
          session != IdentityRepository.sessionRevision.value) {
        return;
      }
      final edit = AppointmentEdit.fromJson(jsonDecode(raw));
      if (edit.due + 60 > DateTime.now().millisecondsSinceEpoch ~/ 1000) {
        AppointmentAlert(owner, repo, edit).start();
      } else {
        await clear();
      }
    } catch (_) {}
  }

  static Future<void> clear() async {
    try {
      await alerts.invokeMethod<void>('clearAppointment');
    } catch (_) {}
  }

  static Future<void> remember(
    String owner,
    IdentityRepository repo,
    AppointmentEdit edit,
    AppointmentBoard board,
  ) async {
    final enabled =
        board.due > 0 &&
        (board.mine || board.mode == 'ring' || board.mode == 'mute');
    final old = current;
    if (enabled &&
        old != null &&
        old.valid &&
        old.owner == owner &&
        old.edit.relation == edit.relation &&
        old.edit.due == edit.due &&
        (old.edit.revision == edit.revision || board.mine)) {
      return;
    }
    generation++;
    old?.stop();
    if (enabled) {
      AppointmentAlert(owner, repo, edit).start();
      await vault.write(key: key(owner), value: jsonEncode(edit));
    } else {
      await clear();
      await vault.delete(key: key(owner));
    }
  }

  void start() {
    current?.stop();
    current = this;
    IdentityRepository.sessionRevision.addListener(stop);
    timer = Timer.periodic(const Duration(seconds: 2), (_) => check());
    check();
  }

  Future<void> forget() async {
    if (!valid) return;
    generation++;
    stop();
    try {
      await vault.delete(key: key(owner));
    } catch (_) {}
  }

  void stop() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(stop);
    if (identical(current, this)) {
      current = null;
      unawaited(clear());
    }
  }

  Future<void> check() async {
    if (!active || busy || claimed) return;
    final now = DateTime.now();
    final due = appointmentTime(edit.due);
    if (now.isBefore(due)) return;
    final end = due.add(const Duration(minutes: 1));
    if (!now.isBefore(end)) {
      stop();
      return;
    }
    busy = true;
    try {
      if (appointmentEnd(await _rule(owner), due, DateTime.now()) == null ||
          await alerts.invokeMethod<bool>('authorized') != true ||
          !active) {
        return;
      }
      final result = await repo.authenticated((api, token) async {
        final board = await api.coupleAppointment(edit, token);
        if (!active || !board.ready || board.due != edit.due) return board;
        return api.coupleAppointment(
          AppointmentEdit(
            family: edit.family,
            member: edit.member,
            relation: edit.relation,
            action: 'claim',
            revision: board.revision,
            due: board.due,
            kind: board.kind,
          ),
          token,
        );
      });
      if (!active) return;
      if (result.due != edit.due) {
        stop();
        return;
      }
      if (!result.deliver) return;
      claimed = true;
      timer?.cancel();
      if (await alerts.invokeMethod<bool>('authorized') != true) return;
      final limit = appointmentEnd(await _rule(owner), due, DateTime.now());
      if (!active || limit == null) return;
      await alerts.invokeMethod<bool>('showAppointment', {
        'silent': !result.mine && result.mode == 'mute',
        'end': limit.millisecondsSinceEpoch,
      });
      if (!valid) await clear();
    } on ApiFailure catch (error) {
      if (valid && error.code == 'partner_unavailable') await forget();
    } catch (_) {
      // A lost receipt must neither replay nor cancel an accepted alert.
    } finally {
      busy = false;
    }
  }
}
