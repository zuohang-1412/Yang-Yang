import '../api/client.g.dart';

// 先合并清醒区间。各日按累计分钟之差显示，跨午夜的余秒留给下一日。
Map<String, int> sleepMinutes(FinishedSleep row) {
  final days = <String, int>{};
  var elapsed = Duration.zero;
  var cursor = DateTime.parse(row.occurred).toLocal();
  void addUntil(DateTime end) {
    while (cursor.isBefore(end)) {
      final midnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final stop = end.isBefore(midnight) ? end : midnight;
      final key = cursor.toString().split(' ').first;
      final before = elapsed.inMinutes;
      elapsed += stop.difference(cursor);
      days[key] = (days[key] ?? 0) + elapsed.inMinutes - before;
      cursor = stop;
    }
  }

  for (final n in row.notes) {
    if (n.disputed) continue;
    addUntil(DateTime.parse(n.occurred).toLocal());
    final next = DateTime.parse(n.resumed).toLocal();
    if (next.isAfter(cursor)) cursor = next;
  }
  addUntil(DateTime.parse(row.ended).toLocal());
  return days;
}
