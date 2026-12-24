import 'dart:convert';

import 'routine.dart';

String planDay(DateTime d) => d.toIso8601String().split('T').first;

enum Outcome {
  complete('全部完成'),
  partial('部分完成'),
  skipped('跳过');

  const Outcome(this.label);
  final String label;
}

class Training {
  final Outcome outcome;
  final int minutes;
  final String note;
  Training(this.outcome, this.minutes, String feeling) : note = feeling.trim() {
    if ((outcome == Outcome.skipped
            ? minutes != 0
            : minutes < 1 || minutes > 1440) ||
        note.runes.length > 200) {
      throw const FormatException();
    }
  }
  List<Object> toJson() => [outcome.name, minutes, note];
}

class DailyPlan {
  static const activities = ['散步', '慢跑', '拉伸', '力量训练', '瑜伽', '骑行'];
  final String day, activity;
  final int start, minutes;
  final Training? training;
  final Routine? routine;
  DailyPlan(
    this.day,
    this.activity,
    this.start,
    this.minutes, [
    this.training,
    this.routine,
  ]) {
    final date = DateTime.tryParse(day);
    if (!RegExp(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$").hasMatch(day) ||
        date == null ||
        date.year < 1 ||
        planDay(date) != day ||
        (routine == null
            ? !activities.contains(activity)
            : activity != '组合训练' ||
                  routine!.issue != null ||
                  routine!.seconds != minutes * 60) ||
        start < 0 ||
        minutes < 1 ||
        start + minutes > 1440) {
      throw const FormatException();
    }
  }
  String get summary {
    String time(int m) =>
        '${(m ~/ 60).toString().padLeft(2, "0")}:${(m % 60).toString().padLeft(2, "0")}';
    return '$activity · ${time(start)}–${time(start + minutes)} · $minutes 分钟';
  }

  List<Object?> toJson() => [
    day,
    activity,
    start,
    minutes,
    if (routine != null) ...[training, routine] else ?training,
  ];
}

Map<String, DailyPlan> decodePlans(String? raw) {
  final plans = <String, DailyPlan>{};
  for (final row in jsonDecode(raw ?? '[]') as List) {
    if (row is! List || row.length < 4 || row.length > 6) {
      throw const FormatException();
    }
    Training? training;
    if (row.length == 5 || row.length == 6 && row[4] != null) {
      final t = row[4];
      if (t is! List || t.length != 3) throw const FormatException();
      training = Training(Outcome.values.byName(t[0]), t[1], t[2]);
    }
    final p = DailyPlan(
      row[0],
      row[1],
      row[2],
      row[3],
      training,
      row.length == 6 ? Routine.read(row[5]) : null,
    );
    if (plans.containsKey(p.day)) throw const FormatException();
    plans[p.day] = p;
  }
  return plans;
}

String revisePlans(
  String? raw,
  String? original,
  DailyPlan next,
  DateTime now, {
  bool adopting = false,
}) {
  final plans = decodePlans(raw);
  if (adopting) {
    if (next.day != planDay(now) ||
        next.routine == null ||
        original != null && original != next.day) {
      throw StateError('草稿已过期，请重新生成');
    }
  } else if (jsonEncode(plans[original]?.routine) != jsonEncode(next.routine)) {
    throw StateError('请保留组合训练的动作和时长');
  }
  if (next.training != null) throw const FormatException();
  if (original != null && plans[original]?.training != null) {
    throw StateError("已有实练登记，原计划已保留");
  }
  if (next.day.compareTo(planDay(now)) < 0) throw const FormatException();
  if (original != null && plans.remove(original) == null) {
    throw StateError('计划已变化');
  }
  if (plans.containsKey(next.day)) throw StateError('这天已有计划，请另选日期');
  plans[next.day] = next;
  return jsonEncode(plans.values.toList());
}

String recordTraining(
  String? raw,
  String day,
  Training training,
  DateTime now,
) {
  final plans = decodePlans(raw);
  final p = plans[day];
  if (p == null || day.compareTo(planDay(now)) > 0) {
    throw StateError('只能登记今天或过去已有的计划');
  }
  plans[day] = DailyPlan(
    day,
    p.activity,
    p.start,
    p.minutes,
    training,
    p.routine,
  );
  return jsonEncode(plans.values.toList());
}

int totalMinutes(String? raw) =>
    decodePlans(raw).values
        .fold(0, (sum, p) => sum + (p.training?.minutes ?? 0));

class TrainingWeek {
  final days = <String, DailyPlan?>{};
  TrainingWeek(String? raw, DateTime today) : this._(decodePlans(raw), today);

  TrainingWeek._(this._plans, this._end) {
    final today = _end;
    final plans = _plans;
    for (var i = 0; i < 7; i++) {
      final day = planDay(DateTime(today.year, today.month, today.day - i));
      days[day] = plans[day];
    }
  }
  final Map<String, DailyPlan> _plans;
  final DateTime _end;
  TrainingWeek get previous =>
      TrainingWeek._(_plans, DateTime(_end.year, _end.month, _end.day - 7));
  String get range => '${days.keys.last} 至 ${days.keys.first}';
  int get pending => days.values.nonNulls.length - records.length;
  String get priorSummary => records.isEmpty
      ? '上周暂无记录'
      : '上周登记 ${records.length} 次，实练 $minutes 分钟，跳过 ${count(Outcome.skipped)} 次';

  Iterable<Training> get records =>
      days.values.map((p) => p?.training).nonNulls;
  int count(Outcome outcome) =>
      records.where((t) => t.outcome == outcome).length;
  int get minutes => records.fold(0, (sum, t) => sum + t.minutes);
}
