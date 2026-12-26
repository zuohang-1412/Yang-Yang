typedef MedicationData = Map<String, dynamic>;

String medicationDay(DateTime d) => d.toString().split(' ').first;

bool sameMinute(DateTime a, DateTime b) =>
    medicationDay(a) == medicationDay(b) &&
    a.hour == b.hour &&
    a.minute == b.minute;

class MedicationPlan {
  List<MedicationSlot> pendingAlerts(DateTime now, List<MedicationData> rows) =>
      slots(now)
          .where(
            (s) =>
                sameMinute(now, s.due) &&
                s.status(rows) == '待确认' &&
                s.log.isEmpty,
          )
          .toList();

  MedicationPlan(this.data);
  final MedicationData data;
  List get rules => data.putIfAbsent('rules', () => []);
  void add(String name, String input, DateTime today) {
    final times = input.trim().split(RegExp(r'[,，\s]+'));
    if (name.trim().isEmpty ||
        times.toSet().length != times.length ||
        times.any(
          (t) =>
              !RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t) ||
              rules.any(
                (r) =>
                    r['end'] == null &&
                    r['name'] == name.trim() &&
                    r['time'] == t,
              ),
        )) {
      throw const FormatException();
    }
    for (final time in times) {
      rules.add(<String, dynamic>{
        'name': name.trim(),
        'time': time,
        'start': medicationDay(today),
        'days': <String, dynamic>{},
      });
    }
  }

  List<MedicationSlot> slots(DateTime date) {
    final day = medicationDay(date);
    return [
      for (final r in rules)
        if (day.compareTo(r['start']) >= 0 &&
            (r['end'] == null || day.compareTo(r['end']) <= 0))
          MedicationSlot(r, day),
    ]..sort((a, b) => a.time.compareTo(b.time));
  }

  bool linked(MedicationData fact) => rules.any(
    (r) =>
        (r['days'] as Map).values.any((v) => v['record'] == fact['confirmed']),
  );
  void link(MedicationSlot slot, MedicationData fact) {
    if (!slot.accepts(fact) || linked(fact)) throw StateError('changed');
    slot.days[slot.day] = {'record': fact['confirmed']};
  }
}

class MedicationSlot {
  MedicationSlot(this.rule, this.day);
  final MedicationData rule;
  final String day;
  String get time => rule['time'];
  String get name => rule['name'];
  MedicationData get days => rule['days'];
  DateTime get due => DateTime.parse('$day $time');
  MedicationData get log =>
      (rule.putIfAbsent('log', () => <String, dynamic>{}) as Map).putIfAbsent(
        day,
        () => <String, dynamic>{},
      );
  bool get cancelled => rule['end'] == day;
  bool accepts(MedicationData fact) {
    final actual = DateTime.parse(fact['at']).toLocal();
    return fact['name'] == name &&
        fact['confirmed'] != null &&
        fact['undone'] == null &&
        fact['withdrawing'] != true &&
        (medicationDay(actual) == day ||
            actual.difference(due).abs() <= const Duration(minutes: 30));
  }

  MedicationData? evidence(List<MedicationData> rows) {
    for (final row in rows) {
      if (row['confirmed'] == days[day]?['record'] && accepts(row)) return row;
    }
    return null;
  }

  String status(List<MedicationData> rows) {
    if (evidence(rows) != null) return '已记录';
    if (days[day]?['skip'] == true) return '跳过';
    return cancelled ? '已取消' : '待确认';
  }

  void skip() => days[day] = {'skip': true};
  void reset() => days.remove(day);
  void cancel(DateTime today) {
    if (day != medicationDay(today)) throw const FormatException();
    rule['end'] = day;
  }
}
