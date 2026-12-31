class ObjectBook {
  ObjectBook(this.rows);
  final List<dynamic> rows;

  static bool validDate(String value) {
    final day = DateTime.tryParse(value);
    return day != null &&
        day.year > 0 &&
        day.toString().split(' ').first == value &&
        !day.isAfter(DateTime.now());
  }

  void apply(Map<String, dynamic> change, String author) {
    final kind = change['kind'], id = change['id'], op = change['op'];
    final row = rows.where((r) => r['id'] == id).singleOrNull;
    if (kind == 'delete') {
      rows.remove(row);
      return;
    }
    if (kind == 'card' && row != null) return;
    if ((kind == 'card' || kind == 'edit') &&
        (change['text'] as String).trim().isEmpty) {
      throw const FormatException();
    }
    if (kind == 'card') {
      if (!validDate(change['date'])) throw const FormatException();
      rows.add({...change, 'author': author, 'events': []});
      return;
    }
    if (row == null) throw StateError('missing card');
    if (kind == 'edit') {
      for (final field in ['text', 'language', 'photo', 'audio']) {
        row[field] = change[field];
      }
      return;
    }
    final events = row['events'] as List;
    if (events.any((e) => e['op'] == op)) return;
    if (kind == 'remove') {
      events.removeWhere((e) => e['op'] == change['event']);
      return;
    }
    if (kind != 'heard' && kind != 'said') throw const FormatException();
    if (!validDate(change['date']) ||
        (kind == 'said' && (change['text'] as String).trim().isEmpty)) {
      throw const FormatException();
    }
    events.add({
      ...change,
      'author': author,
      'object': row['text'],
      'language': row['language'],
    });
  }
}
