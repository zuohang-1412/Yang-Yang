part of 'anniversary.dart';

bool get usesAnniversaryAlerts =>
    serverRecordsEnabled && defaultTargetPlatform == TargetPlatform.iOS;

String _clockLabel(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

// Subtract calendar days before converting to a local clock. The anniversary
// year can differ from the alert year (e.g. January 1 minus seven days).
DateTime _alertInYear(SpecialDay row, int year) {
  final d = nextAnniversary(
    row.date,
    DateTime.utc(year),
  ).subtract(Duration(days: row.lead!));
  return DateTime(d.year, d.month, d.day, row.minute! ~/ 60, row.minute! % 60);
}

DateTime nextAnniversaryAlert(SpecialDay row, DateTime now) {
  final candidate = _alertInYear(row, now.year);
  if (candidate.isAfter(now)) return candidate;
  final next = _alertInYear(row, now.year + 1);
  return next.isAfter(now) ? next : _alertInYear(row, now.year + 2);
}

String _alertLabel(SpecialDay row, DateTime now) {
  final d = nextAnniversaryAlert(row, now);
  return '${_day(d)}  ${_clockLabel(d.hour * 60 + d.minute)}';
}

typedef AnniversaryAlert = ({DateTime time, bool yearly});

List<AnniversaryAlert> planAnniversaryAlerts(
  Iterable<SpecialDay> rows,
  DateTime now,
) {
  final plans = <DateTime, bool>{};
  for (final row in rows) {
    if (row.minute == null || row.lead == null) continue;
    final first = nextAnniversaryAlert(row, now);
    final firstYear = DateTime.utc(
      first.year,
      first.month,
      first.day,
    ).add(Duration(days: row.lead!)).year;
    final start = firstYear + (4 - firstYear % 4) % 4;
    final common = _alertInYear(row, start + 1);
    final leap = _alertInYear(
      row,
      DateTime.utc(start, 2, 29).month != 2 ? start + 4 : start,
    );
    final thisYear = DateTime(
      now.year,
      first.month,
      first.day,
      first.hour,
      first.minute,
    );
    final canRepeat =
        common.month == leap.month &&
        common.day == leap.day &&
        first.year == (thisYear.isAfter(now) ? now.year : now.year + 1);
    // A fixed month/day repeats indefinitely. For a leap-sensitive date
    // or a later start, fill the next four years and replenish on foreground.
    if (canRepeat) {
      plans[first] = true;
    } else {
      for (var i = 0; i < 4; i++) {
        plans.putIfAbsent(_alertInYear(row, firstYear + i), () => false);
      }
    }
  }
  final times = plans.keys.toList()..sort();
  // A repeating request also covers matching one-off dates in later years.
  final recurring = <(int, int, int, int)>{};
  final alerts = <AnniversaryAlert>[];
  for (final time in times) {
    final key = (time.month, time.day, time.hour, time.minute);
    if (recurring.contains(key)) continue;
    if (plans[time]!) recurring.add(key);
    alerts.add((time: time, yearly: plans[time]!));
  }
  return alerts;
}

Future<void>? _lastSchedule;
bool _watchingDates = false;
Future<T> _serialDates<T>(Future<T> Function() run) async {
  final previous = _lastSchedule;
  final done = Completer<void>();
  _lastSchedule = done.future;
  try {
    if (previous != null) await previous;
    return await run();
  } finally {
    if (identical(_lastSchedule, done.future)) _lastSchedule = null;
    done.complete();
  }
}

void watchAnniversarySession() {
  if (_watchingDates || !usesAnniversaryAlerts) return;
  _watchingDates = true;
  IdentityRepository.sessionRevision.addListener(() {
    unawaited(
      _serialDates(() async {
        try {
          await _notifications.invokeMethod<void>('clearAnniversaries');
        } catch (_) {
          // Reconcile the owner's full set after the next verified sign-in.
        }
      }),
    );
  });
}

Future<String?> syncAnniversaryAlerts(
  String owner, {
  required Future<bool> Function() verify,
  bool requestPermission = false,
  Future<List<SpecialDay>> Function(String) read = specialDays,
  DateTime Function() clock = DateTime.now,
}) async {
  if (!usesAnniversaryAlerts) return null;
  watchAnniversarySession();
  final revision = IdentityRepository.sessionRevision.value;
  Future<bool> current() async =>
      revision == IdentityRepository.sessionRevision.value &&
      await verify() &&
      revision == IdentityRepository.sessionRevision.value;
  return _serialDates(() async {
    const failure = '未能更新本机提醒，请点此重试';
    try {
      if (!await current()) return null;
      final rows = await read(owner);
      if (!await current()) return null;
      if (rows.any((d) => d.minute != null)) {
        var allowed =
            await _notifications.invokeMethod<bool>('authorized') == true;
        if (!allowed && requestPermission && await current()) {
          allowed = await _notifications.invokeMethod<bool>('request') == true;
        }
        if (!await current()) return null;
        if (!allowed) {
          await _notifications.invokeMethod<void>('clearAnniversaries');
          return '纪念日已保存。请在系统设置中允许秧秧发送通知';
        }
      }
      final plan = planAnniversaryAlerts(rows, clock());
      final pending = await _notifications.invokeMapMethod<String, int>(
        'anniversaryReminders',
      );
      if (pending == null) return failure;
      if (!await current()) return null;
      final desired = <String, AnniversaryAlert>{};
      // Keep room for individual tasks and other app notifications.
      const dateSlots = 48;
      for (final alert in plan.take(dateSlots)) {
        final id = _key(
          owner,
          '${alert.time.toIso8601String()}:${alert.yearly}',
        );
        desired[sha256.convert(utf8.encode(id)).toString()] = alert;
      }
      var changed = false;
      for (final key in pending.keys.where((k) => !desired.containsKey(k))) {
        final removed = await _notifications.invokeMethod<bool>(
          'setAnniversary',
          {'id': key, 'dueMs': 0},
        );
        if (removed != true) return failure;
        changed = true;
      }
      for (final item in desired.entries) {
        final due = item.value.time.millisecondsSinceEpoch;
        if (pending[item.key] == due) continue;
        if (revision != IdentityRepository.sessionRevision.value) return null;
        final ok = await _notifications.invokeMethod<bool>('setAnniversary', {
          'id': item.key,
          'dueMs': due,
          'yearly': item.value.yearly,
        });
        if (ok != true) return failure;
        changed = true;
      }
      if (changed && await current()) {
        final actual = await _notifications.invokeMapMethod<String, int>(
          'anniversaryReminders',
        );
        if (actual == null ||
            actual.length != desired.length ||
            desired.entries.any(
              (e) => actual[e.key] != e.value.time.millisecondsSinceEpoch,
            )) {
          return failure;
        }
      }
      return plan.length > desired.length
          ? '本机已安排最近的 $dateSlots 个提醒时间，打开应用时会继续更新'
          : null;
    } catch (_) {
      return failure;
    }
  });
}
