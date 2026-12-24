import 'dart:convert';

String planDay(DateTime d) => d.toIso8601String().split('T').first;

class DailyPlan {
  static const activities = ['散步', '慢跑', '拉伸', '力量训练', '瑜伽', '骑行'];
  final String day, activity;
  final int start, minutes;
  DailyPlan(this.day, this.activity, this.start, this.minutes) {
    final date = DateTime.tryParse(day);
    if (date == null ||
        planDay(date) != day ||
        !activities.contains(activity) ||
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

  List<Object> toJson() => [day, activity, start, minutes];
}

Map<String, DailyPlan> decodePlans(String? raw) {
  final plans = <String, DailyPlan>{};
  for (final row in jsonDecode(raw ?? '[]') as List) {
    final p = DailyPlan(row[0], row[1], row[2], row[3]);
    if (plans.containsKey(p.day)) throw const FormatException();
    plans[p.day] = p;
  }
  return plans;
}

String revisePlans(
  String? raw,
  String? original,
  DailyPlan next,
  DateTime now,
) {
  final plans = decodePlans(raw);
  if (next.day.compareTo(planDay(now)) < 0) throw const FormatException();
  if (original != null && plans.remove(original) == null) {
    throw StateError('计划已变化');
  }
  if (plans.containsKey(next.day)) throw StateError('这天已有计划，请另选日期');
  plans[next.day] = next;
  return jsonEncode(plans.values.toList());
}
