import 'dart:convert';

DateTime guideDate(String value) {
  if (RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(value)) {
    final d = DateTime.tryParse('${value}T00:00Z');
    if (d != null && d.toIso8601String().startsWith(value)) return d;
  }
  throw const FormatException('请输入有效日期 YYYY-MM-DD');
}

int gestation(String base, String date) =>
    guideDate(date).difference(guideDate(base)).inDays;
String weekLabel(int d) => d < 0 ? '早于基准日' : '${d ~/ 7} 周 ${d % 7} 天';

typedef WeekNote = ({String subject, String date, String text});

class WeekBook {
  WeekBook(this.version, this.bases, this.notes, this.hidden);
  final String version;
  final List<String> bases;
  final List<({WeekNote note, String base})> notes;
  final bool hidden;

  static WeekBook read(String? raw, String epoch) {
    final data = raw == null ? null : jsonDecode(raw) as Map;
    final bases = List<String>.unmodifiable(
      data == null ? [] : data['bases'] as List,
    );
    for (final base in bases) {
      guideDate(base);
    }
    final notes = <({WeekNote note, String base})>[];
    for (final row in data == null ? [] : data['notes'] as List) {
      final WeekNote note = (
        subject: row['subject'],
        date: row['date'],
        text: row['text'],
      );
      final String base = row['base'];
      if (!bases.contains(base)) throw const FormatException();
      check(base, note);
      notes.add((note: note, base: base));
    }
    return WeekBook(
      '$epoch:${data == null ? "empty" : data["version"] as String}',
      bases,
      List.unmodifiable(notes),
      data == null ? false : data['hidden'] as bool,
    );
  }

  static void check(String base, WeekNote note) {
    if (!['A', 'B'].contains(note.subject) ||
        gestation(base, note.date) < 0 ||
        note.text.trim().isEmpty ||
        note.text.length > 500) {
      throw const FormatException('请核对对象、查询日期和记录（1–500 字）');
    }
  }

  String append(String id, {String? base, WeekNote? note, bool? hidden}) {
    if ([base, note, hidden].nonNulls.length != 1) throw StateError('操作不完整');
    if (base != null) guideDate(base);
    if (note != null) check(bases.last, note);
    return jsonEncode({
      'version': id,
      'hidden': hidden ?? this.hidden,
      'bases': [...bases, ?base],
      'notes': [
        for (final row in [
          ...notes,
          if (note != null) (note: note, base: bases.last),
        ])
          {
            'base': row.base,
            'subject': row.note.subject,
            'date': row.note.date,
            'text': row.note.text,
          },
      ],
    });
  }
}
