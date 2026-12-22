String? windowWarning(int rule, DateTime now) {
  if (rule == 0 && (now.hour < 6 || now.hour >= 12)) {
    return '请在早晨 06:00–12:00 前查看';
  }
  if (rule == 1 && now.day != DateTime(now.year, now.month + 1, 0).day) {
    return '请在本月最后一天查看';
  }
  return null;
}

String spaceNotice(int used, int limit) {
  if (limit <= 0 || used < 0) return '容量数据不足';
  return used * 10 > limit * 9 ? '剩余空间低于 10%，请检查用量' : '剩余空间至少 10%，无需提醒';
}

String personalDraft(
  int rule,
  DateTime now,
  String owner,
  List<Map<String, dynamic>> rows,
) {
  final day = now.toIso8601String().substring(0, 10);
  final slots = <String>[];
  int count = 0, total = 0;
  for (final r in rows) {
    if (r['author'] != owner || r['memberKey'] != null) continue;
    if (rule == 0 && r['kind'] == '日程') {
      final start = DateTime.parse(r['starts']).toLocal();
      if (start.toString().startsWith(day)) {
        slots.add('${start.toString().substring(11, 16)} ${r["body"]}');
      }
    }
    if (rule == 1 && r['kind'] == '账目') {
      final date = DateTime.parse(r['occurredAt'] ?? r['time']).toLocal();
      if (date.year != now.year || date.month != now.month) continue;
      final cents = r['cents'] as int;
      if (cents < 0) throw const FormatException();
      count++;
      total += cents;
    }
  }
  if (rule == 0) return slots.isEmpty ? '今天没有本人日程' : (slots..sort()).join('\n');
  return '${day.substring(0, 7)} 本机个人消费草稿\n${count == 0 ? "暂无账目，支出未知" : "$count 笔 · ¥${(total / 100).toStringAsFixed(2)}"}';
}

String? conditionKey(int rule, DateTime now, {int? used, int? limit}) {
  if (windowWarning(rule, now) != null) return null;
  if (rule == 2) {
    if (used == null ||
        limit == null ||
        limit <= 0 ||
        used < 0 ||
        used * 10 <= limit * 9) {
      return null;
    }
    return 'low';
  }
  return now.toIso8601String().substring(0, rule == 0 ? 10 : 7);
}
