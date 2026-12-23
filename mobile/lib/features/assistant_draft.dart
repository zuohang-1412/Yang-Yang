import 'calendar.dart' show localMinute, parseTodo;
import 'diary_store.dart' show todoTitle;

/// A draft never schedules anything by itself. A correction can refer only to
/// the one draft on screen, and its date is kept unless explicitly changed.
typedef PersonalDraft = ({String title, DateTime? date, bool exact});

int _number(String v) {
  const chars = '零一二三四五六七八九';
  if (v == '两') return 2;
  final p = v.split('十');
  if (p.length == 1) return chars.indexOf(v);
  return (p[0].isEmpty ? 1 : chars.indexOf(p[0])) * 10 +
      (p[1].isEmpty ? 0 : chars.indexOf(p[1]));
}

PersonalDraft? personalDraft(
  String raw,
  DateTime now, [
  PersonalDraft? previous,
]) {
  final input = raw.trim().replaceFirst(
    RegExp(r'^(?:请)?(?:帮我)?(?:记一下|记一件事|记个待办|提醒我)\s*'),
    '',
  );
  final correction = RegExp(r'^(?:时间)?(?:改到|改成|改为|换到|推迟到)\s*');
  final change = correction.hasMatch(input);
  if (change && previous == null) return null;
  var value = input.replaceFirst(correction, '');
  if (value.isEmpty) return null;
  // Normalize only the time prefix. Never rewrite numerals in the actual title.
  final words = RegExp(
    r'^((?:今天|明天|后天|明早|今晚|明晚|今早)?\s*(?:上午|下午|早上|晚上|中午)?\s*)([一二三四五六七八九两]|[一二]?十[一二三四五六七八九]?)(?=\s*点)',
  );
  value = value.replaceFirstMapped(
    words,
    (m) => m[1]! + _number(m[2]!).toString(),
  );
  if (RegExp(r'^(上午|下午|早上|晚上|中午|\d{1,2}[:：点])').hasMatch(value)) {
    final base = change ? previous?.date ?? now : now;
    value = '${localMinute(base).substring(0, 10)} $value';
  }
  value = value.replaceFirstMapped(
    RegExp(
      r'^((?:今天|明天|后天|明早|今晚|明晚|今早|\d{4}-\d\d-\d\d)\s*(?:上午|下午|早上|晚上|中午)?\s*\d{1,2})\s+(?=点)',
    ),
    (m) => m[1]!,
  );
  final parsed = parseTodo(value, now);
  final when = DateTime.tryParse(parsed.$1);
  final text = parsed.$2.replaceFirst(RegExp(r'^[，,、\s]+'), '');
  if (when == null &&
      (change || RegExp(r'^(今天|明天|后天|明早|今晚|明晚|今早|\d{4}-)').hasMatch(value))) {
    return null;
  }
  if (when != null && (when.year < 1971 || when.year > 2100)) return null;
  final task = todoTitle(change && text.isEmpty ? previous!.title : text);
  if (task == null) return null;
  final exact = parsed.$1.length == 16;
  if (change && !exact && previous!.exact && when != null) {
    final old = previous.date!;
    return (
      title: task,
      date: DateTime(when.year, when.month, when.day, old.hour, old.minute),
      exact: true,
    );
  }
  return (title: task, date: when, exact: exact);
}
