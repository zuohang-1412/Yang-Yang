part of 'diary_store.dart';

@visibleForTesting
void Function()? afterNutritionWrite;

const nutritionLabels = [
  '本次菜名',
  '实际份量（克）',
  '饮水（毫升）',
  '食物标签',
  '数据来源',
  '本份能量（千卡，可留空）',
];
// 只提交本人明确确认的快照。最后一列是首次确认时刻，重试不重排。
Future<List<List<String>>> nutrition(
  String owner,
  Future<bool> Function() verify, {
  String? id,
  List<String>? values,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS nutrition_log(owner TEXT,id TEXT,body TEXT,stamp TEXT,PRIMARY KEY(owner,id))',
  );
  if (values != null) {
    if (id == null ||
        id.isEmpty ||
        values.length != 7 ||
        values.take(5).any((v) => v.trim().isEmpty) ||
        values.any((v) => v.length > 80 || v.contains('\n')) ||
        !['估算', '实测'].contains(values[6])) {
      throw const FormatException();
    }
    _amount(values[1]);
    if (values[2] != '0') _amount(values[2]);
    if (values[5].isNotEmpty && values[5] != '0') _amount(values[5]);
    final body = jsonEncode(values);
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT OR IGNORE INTO nutrition_log VALUES(?,?,?,?)',
      [owner, id, body, DateTime.now().toIso8601String()],
    );
    final stored = await db
        .customSelect(
          'SELECT body FROM nutrition_log WHERE owner=? AND id=?',
          variables: [Variable(owner), Variable(id)],
        )
        .getSingle();
    if (stored.read<String>('body') != body) throw StateError('receipt');
  }
  assert(() {
    if (values != null) afterNutritionWrite?.call();
    return true;
  }());
  final rows = await db
      .customSelect(
        'SELECT body,stamp FROM nutrition_log WHERE owner=? ORDER BY rowid DESC',
        variables: [Variable(owner)],
      )
      .get();
  if (!await verify()) throw StateError('session');
  return [
    for (final row in rows)
      [
        ...jsonDecode(row.read<String>('body')) as List,
        row.read<String>('stamp'),
      ],
  ];
});
