part of 'diary_store.dart';

// 基本单位的千分之一。大单位先移位，禁止静默截断。
int _amount(String value, [bool large = false]) {
  if (!RegExp(r'^[0-9]{1,6}(\.[0-9]{1,6})?$').hasMatch(value)) {
    throw const FormatException();
  }
  final parts = value.split('.');
  final micro =
      int.parse(parts.first) * 1000000 +
      (parts.length == 1 ? 0 : int.parse(parts.last.padRight(6, '0')));
  if (micro == 0 || (!large && micro % 1000 != 0)) {
    throw const FormatException();
  }
  return large ? micro : micro ~/ 1000;
}

String _showAmount(int n) => n % 1000 == 0
    ? '${n ~/ 1000}'
    : '${n ~/ 1000}.${(n % 1000).toString().padLeft(3, '0').replaceFirst(RegExp(r'0+$'), '')}';
Map<String, int> portions(String lines, int people) {
  if (people < 1 || people > 99 || lines.length > 1000) {
    throw const FormatException();
  }
  final totals = <String, int>{};
  for (final line in lines.trim().split('\n')) {
    final p = line.trim().split(RegExp(r'\s+'));
    if (p.length != 3) throw const FormatException();
    final unit = switch (p.last.toLowerCase()) {
      'kg' || '千克' || '公斤' => '克',
      'g' || '克' => '克',
      'l' || '升' || 'ml' || '毫升' => '毫升',
      _ => p.last,
    };
    final key = '${p.first} $unit';
    totals[key] =
        (totals[key] ?? 0) +
        people *
            _amount(
              p[1],
              ['kg', '千克', '公斤', 'l', '升'].contains(p.last.toLowerCase()),
            );
  }
  return totals;
}

class MenuWeek {
  MenuWeek(this.data);
  final Map<String, dynamic> data;
  Map<String, dynamic> get meals => data['meals'] ??= <String, dynamic>{};
  Map<String, dynamic> get receipts => data['receipts'] ??= <String, dynamic>{};
  bool get ready => data['ready'] == true;
  void split() => data['ready'] = true;
  void plan(
    String slot,
    String title,
    String scene,
    String source,
    int people,
    String lines,
    String prep,
    String cook,
  ) {
    if ([slot, title, scene, source, prep, cook].any((s) => s.trim().isEmpty)) {
      throw const FormatException();
    }
    portions(lines, people);
    final recipe = {
      'title': title,
      'scene': scene,
      'source': source,
      'people': people,
      'lines': lines,
      '准备': prep,
      '烹饪': cook,
    };
    final old = meals[slot];
    if (old != null && recipe.entries.every((e) => old[e.key] == e.value)) {
      return;
    }
    meals[slot] = {...recipe, 'revision': (old?['revision'] ?? 0) + 1};
  }

  bool done(String slot, String step) => meals[slot]?['tasks']?[step] == true;
  void finish(String slot, String step, bool value, int revision) {
    if (!ready || meals[slot]?['revision'] != revision) {
      throw StateError('meal');
    }
    (meals[slot]['tasks'] ??= <String, dynamic>{})[step] = value;
  }

  Map<String, int> get needs {
    final result = <String, int>{};
    if (ready) {
      for (final meal in meals.values) {
        portions(
          meal['lines'],
          meal['people'],
        ).forEach((k, v) => result[k] = (result[k] ?? 0) + v);
      }
    }
    return result;
  }

  int _paid(String key) => receipts.values
      .where((r) => r['key'] == key)
      .fold<int>(0, (n, r) => n + (r['amount'] as int));
  String bought(String key) => _showAmount(_paid(key));
  int _left(String key) =>
      ((needs[key] ?? 0) - _paid(key)).clamp(0, 0x7fffffffffffffff);
  String remaining(String key) => _showAmount(_left(key));
  void buy(String key, String quantity, String id) {
    final n = _amount(quantity);
    if (receipts.containsKey(id)) {
      if (receipts[id]['key'] != key || receipts[id]['amount'] != n) {
        throw StateError('receipt');
      }
      return;
    }
    if (n > _left(key)) throw const FormatException();
    receipts[id] = {'key': key, 'amount': n};
  }
}

Future<MenuWeek> weeklyMenu(
  String owner,
  int week,
  Future<bool> Function() verify, [
  void Function(MenuWeek)? change,
]) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS weekly_menu(owner TEXT,week INTEGER,payload TEXT,PRIMARY KEY(owner,week))',
  );
  final row = await db
      .customSelect(
        'SELECT payload FROM weekly_menu WHERE owner=? AND week=?',
        variables: [Variable(owner), Variable(week)],
      )
      .getSingleOrNull();
  final menu = MenuWeek(jsonDecode(row?.read<String>('payload') ?? '{}'));
  if (change != null) {
    change(menu);
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT OR REPLACE INTO weekly_menu VALUES(?,?,?)',
      [owner, week, jsonEncode(menu.data)],
    );
  }
  return menu;
});
