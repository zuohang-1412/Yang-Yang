part of 'diary_store.dart';

class UnitEdit {
  UnitEdit(
    this.id,
    this.batch,
    this.revision,
    this.action,
    Map<String, String> values,
  ) : fields = Map.unmodifiable(values);
  final String id, batch, action;
  final int revision;
  final Map<String, String> fields;
}

Future<void> _unitTables(_Database db) async {
  await db.customStatement(
    '''CREATE TABLE IF NOT EXISTS stock_units(
 id TEXT PRIMARY KEY,item TEXT,batch TEXT,place TEXT,opening TEXT,state TEXT,revision INTEGER,payload TEXT)''',
  );
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS unit_batch ON stock_units(batch,state)',
  );
  await db.customStatement(
    '''CREATE TABLE IF NOT EXISTS unit_edits(id TEXT,revision INTEGER,edit TEXT,PRIMARY KEY(id,revision))''',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS stock_openings(id TEXT PRIMARY KEY,batch TEXT,date TEXT,life INTEGER,closed INTEGER DEFAULT 0)',
  );
  await db.customStatement(
    """CREATE TEMP VIEW IF NOT EXISTS unit_stock AS SELECT b.*,
 b.quantity-COALESCE((SELECT SUM(quantity) FROM inventory_uses WHERE batch=b.id),0)
 -(SELECT count(*) FROM stock_units WHERE batch=b.id AND state='转赠') AS remaining,
 (SELECT count(*) FROM stock_units WHERE batch=b.id AND state IN ('在家','借出')) AS reserved FROM inventory_batches b""",
  );
}

Future<Map<String, int>> _reserved(_Database db, String item) async {
  await _unitTables(db);
  return {
    for (final r
        in await db
            .customSelect(
              "SELECT place,count(*) n FROM stock_units WHERE item=? AND state IN ('在家','借出') GROUP BY place",
              variables: [Variable.withString(item)],
            )
            .get())
      r.read<String>('place'): r.read<int>('n'),
  };
}

Future<void> _editUnit(_Database db, UnitEdit e) async {
  final id = e.id, f = e.fields, action = e.action;
  final fingerprint = jsonEncode([
    e.batch,
    action,
    {for (final k in f.keys.toList()..sort()) k: f[k]},
  ]);
  final prior = await db
      .customSelect(
        'SELECT edit FROM unit_edits WHERE id=? AND revision=?',
        variables: [Variable.withString(id), Variable.withInt(e.revision)],
      )
      .getSingleOrNull();
  if (prior != null) {
    if (prior.data['edit'] != fingerprint) throw StateError('stale');
    return;
  }
  final b =
      (await db
              .customSelect(
                'SELECT * FROM unit_stock WHERE id=?',
                variables: [Variable.withString(e.batch)],
              )
              .getSingle())
          .data;
  final item = b['item'] as String;
  final old =
      (await db
              .customSelect(
                'SELECT * FROM stock_units WHERE id=?',
                variables: [Variable.withString(id)],
              )
              .getSingleOrNull())
          ?.data;
  if (id.isEmpty ||
      (old?['revision'] ?? 0) != e.revision ||
      (old == null) != (action == '建档') ||
      old != null && old['batch'] != e.batch ||
      f.values.any((v) => v.length > 256)) {
    throw StateError('unit');
  }
  final data = jsonDecode(old?['payload'] ?? '{}') as Map<String, dynamic>;
  var state = old?['state'] ?? '在家';
  if (state != '在家' && state != '借出') throw StateError('closed');
  var opening = old?['opening'] as String?;
  var place = old?['place'] ?? f['place'];
  String requiredValue(String key) {
    final value = f[key]?.trim() ?? '';
    if (value.isEmpty) throw ArgumentError(key);
    return value;
  }

  String date(String key) {
    final v = requiredValue(key);
    if (!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(v) ||
        DateTime.parse(v).toIso8601String().substring(0, 10) != v ||
        v.compareTo(b['bought']) < 0) {
      throw FormatException(key);
    }
    return v;
  }

  var detail = '';
  if (action == '建档') {
    await _placeTables(db);
    final last = await db
        .customSelect(
          'SELECT distribution FROM place_events WHERE item=? ORDER BY rowid DESC LIMIT 1',
          variables: [Variable.withString(item)],
        )
        .getSingleOrNull();
    final row =
        (await db
                .customSelect(
                  'SELECT * FROM inventory WHERE id=?',
                  variables: [Variable.withString(item)],
                )
                .getSingle())
            .data;
    final places = last == null
        ? {row['location']: row['quantity']}
        : _distribution(last.read('distribution'));
    if ((places[place] ?? 0) <= ((await _reserved(db, item))[place] ?? 0) ||
        b['remaining'] <= b['reserved']) {
      throw StateError('stock');
    }
    final free = await db
        .customSelect(
          "SELECT id FROM stock_openings WHERE batch=? AND closed=0 AND id NOT IN (SELECT opening FROM stock_units WHERE opening IS NOT NULL AND state IN ('在家','借出'))",
          variables: [Variable.withString(e.batch)],
        )
        .get();
    opening = f['opening'];
    if (opening == null
        ? free.length >= b['remaining'] - b['reserved']
        : !free.any((r) => r.data['id'] == opening)) {
      throw StateError('opening');
    }
  }
  final today = DateTime.now().toIso8601String().substring(0, 10);
  switch (action) {
    case '开封':
    case '撤销开封':
      if (state != '在家') throw StateError('loan');
      if (action == '开封') {
        final life = int.parse(requiredValue('life'));
        detail = date('opened');
        if (opening != null ||
            detail.compareTo(today) > 0 ||
            life < 1 ||
            life > 3650) {
          throw StateError('opening');
        }
        opening = const Uuid().v4();
        await db.customStatement(
          'INSERT INTO stock_openings VALUES(?,?,?,?,0)',
          [opening, e.batch, detail, life],
        );
      } else {
        if (opening == null) throw StateError('sealed');
        await db.customStatement(
          'UPDATE stock_openings SET closed=1 WHERE id=?',
          [opening],
        );
        opening = null;
      }
      await db.customStatement(
        'UPDATE stock_expiry SET revision=revision+1 WHERE batch=?',
        [e.batch],
      );

    case '建档':
    case '保存':
      data['name'] = requiredValue('name');
      for (final key in ['manual', 'proof']) {
        data[key] = f[key] ?? '';
      }
      for (final key in ['care', 'warranty']) {
        data[key] = (f[key] ?? '').isEmpty ? '' : date(key);
      }
      final lead = int.parse(f['lead'] ?? '0');
      if (lead < 0 || lead > 365) throw ArgumentError('lead');
      data['lead'] = lead;
    case '借出':
      if (state != '在家') throw StateError('loan');
      state = '借出';
      detail = "${requiredValue('who')} · 应还 ${date('date')}";
      data['loan'] = detail;
    case '归还':
      if (state != '借出') throw StateError('return');
      state = '在家';
      detail = date('date');
      if (detail.compareTo(today) > 0) throw StateError('future');
      data.remove('loan');
    case '移动单件':
      final to = requiredValue('to');
      if (state != '在家' || to == place || to.length > 128) {
        throw StateError('move');
      }
      await _placeTables(db);
      final last = await db
          .customSelect(
            'SELECT * FROM place_events WHERE item=? ORDER BY rowid DESC LIMIT 1',
            variables: [Variable.withString(item)],
          )
          .getSingleOrNull();
      final total =
          (await db
                  .customSelect(
                    'SELECT quantity FROM inventory WHERE id=?',
                    variables: [Variable.withString(item)],
                  )
                  .getSingle())
              .read<int>('quantity');
      final before = last == null
          ? <String, int>{place: total}
          : _distribution(last.read('distribution'));
      if (_sum(before) != total || (before[place] ?? 0) < 1) {
        throw StateError('distribution');
      }
      final after = {
        ...before,
        place as String: before[place]! - 1,
        to: (before[to] ?? 0) + 1,
      };
      await _recordPlaces(
        db,
        item,
        const Uuid().v4(),
        '本人',
        '移动',
        before,
        after,
        Map<String, String>.from(jsonDecode(last?.data['labels'] ?? '{}')),
        '',
      );
      detail = '$place → $to';
      place = to;
    case '维修':
      detail = requiredValue('note');
    case '转赠':
    case '解除建档':
      if (state != '在家') throw StateError('loan');
      state = action;
      if (action == '转赠') {
        detail = requiredValue('who');
        await db.customStatement(
          'UPDATE inventory SET quantity=quantity-1 WHERE id=?',
          [item],
        );
        await _adjustPlaces(db, item, -1, source: place);
        await db.customStatement(
          'UPDATE stock_openings SET closed=1 WHERE id=?',
          [opening],
        );
      }
    default:
      throw ArgumentError('action');
  }
  data['history'] =
      "${data['history'] ?? ''}${DateTime.now().toString().substring(0, 16)} $action $detail\n";
  await db.customStatement(
    'INSERT OR REPLACE INTO stock_units VALUES(?,?,?,?,?,?,?,?)',
    [
      id,
      item,
      e.batch,
      place,
      opening,
      state,
      e.revision + 1,
      jsonEncode(data),
    ],
  );
  await db.customStatement('INSERT INTO unit_edits VALUES(?,?,?)', [
    id,
    e.revision,
    fingerprint,
  ]);
}
