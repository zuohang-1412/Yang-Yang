import 'dart:math';

DateTime stockDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);

({int count, String basis}) stockAdvice(
  Map<String, dynamic> row,
  DateTime now,
) {
  final quantity = row['quantity'] as int;
  var sealed = quantity;
  for (final b in row['batches'] ?? []) {
    sealed -= (b['opened'] ?? 0) as int;
  }
  var total = 0, span = 0;
  for (final u in row['uses'] ?? []) {
    if (u['returned'] == 1 ||
        u['discarded'] == 1 ||
        u['used_ms'] > now.millisecondsSinceEpoch) {
      continue;
    }
    final day = stockDay(DateTime.fromMillisecondsSinceEpoch(u['used_ms']));
    final age = stockDay(now).difference(day).inDays + 1;
    if (age > 30) continue;
    total += u['quantity'] as int;
    span = max(span, age);
  }
  final days = row['days'] as int? ?? 0;
  final limit = row['sealed'] as int? ?? 0;
  var count = max(0, (row['minimum'] as int? ?? 0) - quantity);
  count = max(count, limit - sealed);
  final estimate = total == 0
      ? '近30天无实际领用，暂不估算'
      : '近30天内从首笔起 $span 天领用 $total，日均 ${(total / span).toStringAsFixed(2)}，约剩 ${(quantity * span / total).toStringAsFixed(1)} 天';
  if (days > 0 && total > 0 && quantity * span <= days * total) {
    count = max(count, days * total ~/ span + 1 - quantity);
  }
  return (count: min(count, 99999999), basis: '未开封 $sealed · $estimate');
}

typedef StockLimits = ({String item, int days, int sealed});
typedef BatchChange = ({
  String batch,
  int revision,
  int remaining,
  String date,
  int life,
  int lead,
  String undo,
});

String effectiveExpiry(Map<String, dynamic> b) {
  final opened = DateTime.parse("${b['date']}T00:00:00Z");
  return opened
      .add(Duration(days: b['life'] - 1))
      .toIso8601String()
      .substring(0, 10);
}

String? expiryNotice(Map<String, dynamic> b, DateTime now) {
  if (b['remaining'] == 0 || (b['lead'] ?? -1) < 0) return null;
  final end = expiryEnd(b);
  final left = DateTime.parse('${end}T00:00:00Z')
      .difference(stockDay(now))
      .inDays;
  if (left > b['lead']) return null;
  return "${left < 0
      ? '已过期'
      : left == 0
      ? '今日到期'
      : '临期 · 还剩 $left 天'} · $end";
}

String expiryEnd(Map<String, dynamic> b) {
  var end = b['expires'] as String;
  for (final entry in b['openings']) {
    final day = effectiveExpiry(entry);
    if (day.compareTo(end) < 0) end = day;
  }
  return end;
}
