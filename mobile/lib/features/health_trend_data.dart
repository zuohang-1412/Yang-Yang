import 'diary_store.dart';
import 'plan.dart';
import 'system_sample.dart';

class Period {
  Period(DateTime d, this.kind)
    : start = switch (kind) {
        '周' => DateTime.utc(d.year, d.month, d.day - d.weekday + 1),
        '月' => DateTime.utc(d.year, d.month),
        '年' => DateTime.utc(d.year),
        _ => throw ArgumentError(kind),
      };
  // Calendar coordinates only. Convert timestamps to local time before grouping.
  final DateTime start;
  final String kind;
  Period move(int n) => Period(switch (kind) {
    '周' => start.add(Duration(days: 7 * n)),
    '月' => DateTime.utc(start.year, start.month + n),
    _ => DateTime.utc(start.year + n),
  }, kind);
  late final end = move(1).start.subtract(const Duration(days: 1));
  String get range => '${planDay(start)} 至 ${planDay(end)}';
  bool contains(String day) =>
      day.compareTo(planDay(start)) >= 0 && day.compareTo(planDay(end)) <= 0;
}

class TrendFact {
  TrendFact(
    this.at,
    this.kind,
    this.value,
    this.unit,
    this.source,
    this.reference,
  );
  final String at, kind, value, unit, source, reference;
  String get day => at.substring(0, 10);
  String get detail => '$at · $kind $value $unit\n$source · $reference';
}

// Reserved for an on-device implementation. No client or model is registered.
abstract interface class LocalHealthModel {
  String draft(List<TrendFact> reviewed);
}

List<TrendFact> trendFacts(
  DateTime now,
  List<SystemSample> samples,
  List<Visit> visits,
  Map<String, DailyPlan> plans,
  Map<String, String> meals,
  List<TrendFact> profile,
) {
  final latest = <(String, String, String), SystemSample>{};
  for (final s in samples) {
    final key = (s.category, s.source, s.id);
    if ((latest[key]?.version ?? -1) < s.version) latest[key] = s;
  }
  final replaced = visits.map((v) => v.previous).toSet();
  final facts = [...profile];
  for (final s in latest.values) {
    final time = DateTime.fromMillisecondsSinceEpoch(s.time);
    if (!time.isAfter(now)) {
      facts.add(
        TrendFact(
          time.toString(),
          s.category,
          s.value.toString(),
          s.unit,
          s.source,
          '#${s.id} · 版本 ${s.version}',
        ),
      );
    }
  }
  for (final v in {for (final v in visits) v.id: v}.values) {
    if (replaced.contains(v.id) ||
        v.at.isAfter(now) ||
        !(visitUnits.containsKey(v.kind) ||
            ['检查单', '影像', '实际就诊'].contains(v.kind))) {
      continue;
    }
    facts.add(
      TrendFact(
        v.at.toLocal().toString(),
        v.kind,
        v.value,
        v.unit,
        v.source,
        '#${v.id}${v.previous == null ? "" : " 更正自 #${v.previous}"}',
      ),
    );
  }
  for (final p in plans.values) {
    final t = p.training;
    if (t != null && t.outcome != Outcome.skipped) {
      facts.add(
        TrendFact(
          p.day,
          '实练',
          '${t.minutes}',
          '分钟',
          '运动手记',
          '${p.activity} · ${t.outcome.label}',
        ),
      );
    }
  }
  for (final e in meals.entries) {
    facts.add(TrendFact(e.key, '实吃', e.value, '', '饮食手记', '当天核对稿'));
  }
  return facts.where((e) => e.day.compareTo(planDay(now)) <= 0).toList()
    ..sort((a, b) => a.at.compareTo(b.at));
}

class TrendReport {
  TrendReport(this.period, List<TrendFact> all)
    : rows = all.where((f) => period.contains(f.day)).toList();
  final Period period;
  final List<TrendFact> rows;
  late final groups = () {
    final map = <(String, String), List<TrendFact>>{};
    for (final f in rows) {
      (map[(f.kind, f.unit)] ??= []).add(f);
    }
    return map;
  }();
  String summary(List<TrendFact> group) {
    final first = group.first, last = group.last;
    if (first.kind == '实练') {
      return '实练 ${group.length} 天 · 合计 ${group.fold<int>(0, (s, e) => s + int.parse(e.value))} 分钟';
    }
    if (first.kind == '实吃') return '实吃手记 ${group.length} 天';
    String item(TrendFact f) => '${f.day} ${f.value} ${f.unit}';
    return '${first.kind} ${group.length} 条 · ${item(first)}${group.length > 1 ? " → ${item(last)}" : ""}';
  }

  String get draft => [
    period.range,
    for (final g in groups.values) summary(g),
    '按发生日或手记登记日整理，缺记不代表零。请逐条对照下方来源。',
  ].join('\n');
  String get questions => [
    for (final kind in rows.map((e) => e.kind).toSet())
      switch (kind) {
        '实吃' => '饮食记录还需要补充哪些食物和分量？',
        '实练' => '就诊时还需要说明哪些运动细节？',
        '检查单' || '影像' || '体检' => '这份$kind中哪些项目需要请您解释？',
        _ => '$kind的记录需要怎样核对或补充？',
      },
  ].join('\n');
}
