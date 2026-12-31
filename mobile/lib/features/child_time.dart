// 家长输入的日历分钟用 UTC 容纳，跨时区不改变登记的钟面。
class ReadingSpan {
  ReadingSpan(String device, this.start, this.minutes)
    : device = device.trim() {
    if (this.device.isEmpty ||
        minutes < 1 ||
        minutes > 1440 ||
        !start.isUtc ||
        start.millisecondsSinceEpoch % 60000 != 0 ||
        start.microsecond != 0) {
      throw const FormatException();
    }
  }
  final String device;
  final DateTime start;
  final int minutes;
  DateTime get end => start.add(Duration(minutes: minutes));
  List<Object> toJson() => [device, start.toIso8601String(), minutes];
}

enum EntryResult { saved, duplicate, overlap }

class ReadingLedger {
  final _entries = <ReadingSpan>[];
  List<ReadingSpan> get entries => List.unmodifiable(_entries);

  EntryResult add(ReadingSpan next, {bool reviewed = false}) {
    var conflict = false;
    for (final old in _entries) {
      if (old.device == next.device &&
          old.start == next.start &&
          old.minutes == next.minutes) {
        return EntryResult.duplicate;
      }
      if (old.start.isBefore(next.end) && next.start.isBefore(old.end)) {
        conflict = true;
      }
    }
    if (conflict && !reviewed) return EntryResult.overlap;
    _entries.add(next);
    _entries.sort((a, b) => a.start.compareTo(b.start));
    return EntryResult.saved;
  }

  int minutesOn(DateTime date) {
    var cursor = DateTime.utc(date.year, date.month, date.day);
    final end = cursor.add(const Duration(days: 1));
    var total = 0;
    for (final entry in _entries) {
      if (!entry.start.isBefore(end)) break;
      if (entry.start.isAfter(cursor)) cursor = entry.start;
      final until = entry.end.isBefore(end) ? entry.end : end;
      if (until.isAfter(cursor)) {
        total += until.difference(cursor).inMinutes;
        cursor = until;
      }
    }
    return total;
  }
}
