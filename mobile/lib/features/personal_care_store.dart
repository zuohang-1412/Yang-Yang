part of 'diary_store.dart';

String? careDiff(Map before, Map after) {
  if (before['product'] != after['product'] ||
      before['version'] == after['version']) {
    return null;
  }
  Set<String> items(Map row) => (row['label'] as String)
      .split(RegExp(r'[,，、;；\n]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();
  final a = items(before), b = items(after);
  String names(Set<String> set) => set.isEmpty ? '无' : set.join('、');
  return '新增 ${names(b.difference(a))} · 移除 ${names(a.difference(b))}';
}

String careOrder(List<(String, String, int)> items) {
  if (items.isEmpty || items.length > 20) throw const FormatException();
  final seen = <(String, String)>{};
  final valid = RegExp(r'^[一-龥a-zA-Z0-9][一-龥a-zA-Z0-9 +()（）.-]{0,29}$');
  for (final (name, version, count) in items) {
    if (!seen.add((name, version)) ||
        count < 1 ||
        count > 99 ||
        [name, version].any(
          (s) =>
              !valid.hasMatch(s) ||
              s.trim() != s ||
              RegExp(r'\.(?![0-9])').hasMatch(s),
        )) {
      throw const FormatException();
    }
  }
  return jsonEncode([
    for (final (n, v, c) in items) [n, v, c],
  ]);
}

String readCareOrder(String raw) {
  if (raw.length > 1600) throw const FormatException();
  final decoded = jsonDecode(raw);
  if (decoded is! List) throw const FormatException();
  final items = <(String, String, int)>[];
  for (final row in decoded) {
    if (row case [String name, String version, int count]) {
      items.add((name, version, count));
    } else {
      throw const FormatException();
    }
  }
  if (careOrder(items) != raw) throw const FormatException();
  return [for (final (n, v, c) in items) '$n · $v × $c'].join('\n');
}

// 每个目标一个快照。版本冲突不覆盖，原请求重放只确认原快照。
Future<Map<String, dynamic>> careJournal(
  String owner,
  String goal,
  Future<bool> Function() verify, {
  Map<String, dynamic>? next,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS care_journal(owner TEXT,goal TEXT,revision INTEGER,body TEXT,PRIMARY KEY(owner,goal))',
  );
  final body = jsonEncode(next);
  if (next != null) {
    final rev = next['revision'] as int;
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT INTO care_journal VALUES (?,?,?,?) ON CONFLICT(owner,goal) DO UPDATE SET revision=excluded.revision,body=excluded.body WHERE care_journal.revision=excluded.revision-1',
      [owner, goal, rev, body],
    );
  }
  final row = await db
      .customSelect(
        'SELECT body FROM care_journal WHERE owner=? AND goal=?',
        variables: [Variable(owner), Variable(goal)],
      )
      .getSingleOrNull();
  if (!await verify()) throw StateError('session');
  final raw = row?.read<String>('body');
  if (next != null && raw != body) throw StateError('conflict');
  assert(() {
    if (next != null) afterCareWrite?.call();
    return true;
  }());
  return raw == null
      ? <String, dynamic>{}
      : jsonDecode(raw) as Map<String, dynamic>;
});

@visibleForTesting
void Function()? afterCareWrite;
