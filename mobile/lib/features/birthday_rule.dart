int? parseLead(String text) {
  final match = RegExp(r'^生日提前\s*([0-9]{1,3})\s*天提醒我$').firstMatch(text.trim());
  return match == null ? null : int.parse(match[1]!);
}

String dayCode(DateTime date) =>
    date.toIso8601String().substring(0, 10).replaceAll('-', '');
bool inTerm(DateTime date, String end) => dayCode(date).compareTo(end) <= 0;

DateTime nextBirthdayAlert(DateTime now, String md, int days, int hour) {
  final m = int.parse(md.substring(0, 2)), d = int.parse(md.substring(2));
  final valid = DateTime.utc(2000, m, d);
  if (valid.month != m || valid.day != d) throw const FormatException();
  for (var y = now.year; y <= now.year + 2; y++) {
    final observed = DateTime.utc(y, m, d).month == m ? d : 28;
    final due = DateTime(y, m, observed - days, hour);
    if (!due.isBefore(DateTime(now.year, now.month, now.day))) return due;
  }
  throw const FormatException();
}

typedef BirthdayRule = ({String md, int days, int hour, String end});

// Wall-clock rules keep their identity across time-zone changes and renewals.
String birthdayReceipt(String owner, BirthdayRule rule, DateTime due) =>
    '$owner/${rule.md}/${rule.days}/${rule.hour}/${dayCode(due)}';
