part of 'diary_store.dart';

const bodySubjects = ['本人', '孩子一', '孩子二'];
const weightUnits = ['千克', '斤', '磅'];
double convertWeight(String raw, String from, String to) {
  const kg = {'千克': 1.0, '斤': 0.5, '磅': 0.45359237};
  return double.parse(raw) * kg[from]! / kg[to]!;
}

DateTime _minute(String value) {
  // 用 UTC 容器保存钟面分量，不按设备当前时区转换历史手填时间。
  final t = DateTime.tryParse('${value}Z');
  if (t == null || t.year < 1900 || t.toString().substring(0, 16) != value) {
    throw const FormatException();
  }
  return t;
}

String freeSlot(String start, String end) {
  final duration = _minute(end).difference(_minute(start));
  if (duration.inMinutes <= 0 || duration > const Duration(hours: 24)) {
    throw const FormatException();
  }
  return '$start 至 $end';
}

// 按开始时间扫描，只累加尚未覆盖的部分，跨午夜按本地日期拆分。
Map<String, int> restDays(List<List<String>> sleeps) {
  final days = <String, int>{};
  DateTime? covered;
  for (final row in sleeps.toList()..sort((a, b) => a[1].compareTo(b[1]))) {
    var start = _minute(row[1]);
    final end = _minute(row[2]);
    if (covered != null && start.isBefore(covered)) start = covered;
    while (start.isBefore(end)) {
      final midnight = DateTime.utc(start.year, start.month, start.day + 1);
      final stop = midnight.isBefore(end) ? midnight : end;
      final day = start.toString().substring(0, 10);
      days[day] = (days[day] ?? 0) + stop.difference(start).inMinutes;
      start = stop;
    }
    covered = start;
  }
  return days;
}

// 睡眠为对象、起止分钟。称量为对象、实测分钟、原值、单位和来源。
void _validateBody(List<String> v) {
  if (![3, 5].contains(v.length) || !bodySubjects.contains(v.first)) {
    throw const FormatException();
  }
  if (v.length == 3) {
    freeSlot(v[1], v[2]);
  } else if (!RegExp(r'^\d{1,6}(\.\d{1,3})?$').hasMatch(v[2]) ||
      double.parse(v[2]) <= 0 ||
      !weightUnits.contains(v[3]) ||
      v[4].trim().isEmpty ||
      v[4].length > 60) {
    throw const FormatException();
  }
  if (_minute(v[v.length == 3 ? 2 : 1])
      .isAfter(_minute(DateTime.now().toString().substring(0, 16)))) {
    throw const FormatException();
  }
}

@visibleForTesting
void Function()? afterBodyRestWrite;

Future<List<List<String>>> bodyRest(
  String owner,
  Future<bool> Function() verify, {
  String? id,
  List<String>? values,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS body_rest_log(owner TEXT,id TEXT,body TEXT,measured TEXT,PRIMARY KEY(owner,id))',
  );
  if (values != null) {
    if (id == null || id.isEmpty) throw const FormatException();
    _validateBody(values);
    final body = jsonEncode(values);
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT OR IGNORE INTO body_rest_log VALUES(?,?,?,?)',
      [owner, id, body, values[1]],
    );
    final stored = await db
        .customSelect(
          'SELECT body FROM body_rest_log WHERE owner=? AND id=?',
          variables: [Variable(owner), Variable(id)],
        )
        .getSingle();
    if (stored.read<String>('body') != body) throw StateError('receipt');
  }
  assert(() {
    if (values != null) afterBodyRestWrite?.call();
    return true;
  }());
  final rows = await db
      .customSelect(
        'SELECT body FROM body_rest_log WHERE owner=? ORDER BY measured, rowid',
        variables: [Variable(owner)],
      )
      .get();
  if (!await verify()) throw StateError('session');
  return [
    for (final row in rows) [...jsonDecode(row.read<String>('body')) as List],
  ];
});
