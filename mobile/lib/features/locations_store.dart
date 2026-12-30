part of 'diary_store.dart';

Future<void> _placeTables(_Database db) async {
  await db.customStatement('''CREATE TABLE IF NOT EXISTS place_events(
request TEXT PRIMARY KEY,item TEXT NOT NULL REFERENCES inventory(id),actor TEXT NOT NULL,
stamp INTEGER NOT NULL,action TEXT NOT NULL,prior TEXT NOT NULL,distribution TEXT NOT NULL,
labels TEXT NOT NULL,fingerprint TEXT NOT NULL)''');
  await db.customStatement(
    'CREATE INDEX IF NOT EXISTS place_item ON place_events(item)',
  );
  await db.customStatement('''CREATE TABLE IF NOT EXISTS place_photos(
item TEXT NOT NULL REFERENCES inventory(id), place TEXT NOT NULL, photo BLOB NOT NULL,
x REAL NOT NULL,y REAL NOT NULL,PRIMARY KEY(item,place))''');
}

Map<String, int> _distribution(String raw) =>
    Map<String, int>.from(jsonDecode(raw));
int _sum(Map<String, int> places) => places.values.fold(0, (a, b) => a + b);

Future<void> _recordPlaces(
  _Database db,
  String item,
  String request,
  String actor,
  String action,
  Map<String, int> before,
  Map<String, int> after,
  Map<String, String> labels,
  String fingerprint,
) async {
  after.removeWhere((k, v) => v == 0);
  if (after.values.any((n) => n < 0) || _sum(after) > 99999999) {
    throw StateError('stock');
  }
  labels.removeWhere((k, v) => !after.containsKey(k));
  for (final place in before.keys.where((k) => !after.containsKey(k))) {
    await db.customStatement(
      'DELETE FROM place_photos WHERE item=? AND place=?',
      [item, place],
    );
  }
  await db.customStatement(
    'INSERT INTO place_events VALUES(?,?,?,?,?,?,?,?,?)',
    [
      request,
      item,
      actor,
      DateTime.now().millisecondsSinceEpoch,
      action,
      jsonEncode(before),
      jsonEncode(after),
      jsonEncode(labels),
      fingerprint,
    ],
  );
  await db.customStatement('UPDATE inventory SET location=? WHERE id=?', [
    after.keys.firstOrNull ?? '待定位',
    item,
  ]);
}

// Existing purchase and consumption paths operate on the first stocked location.
Future<void> _adjustPlaces(
  _Database db,
  String item,
  int delta, {
  String? source,
}) async {
  await _placeTables(db);
  final last = await db
      .customSelect(
        'SELECT * FROM place_events WHERE item=? ORDER BY rowid DESC LIMIT 1',
        variables: [Variable.withString(item)],
      )
      .getSingleOrNull();
  if (last == null) return;
  final before = _distribution(last.read('distribution'));
  final total =
      (await db
              .customSelect(
                'SELECT quantity FROM inventory WHERE id=?',
                variables: [Variable.withString(item)],
              )
              .getSingle())
          .read<int>('quantity');
  if (_sum(before) + delta != total) throw StateError('distribution');
  final after = {...before};
  if (delta > 0) {
    final first = after.keys.firstOrNull ?? '待定位';
    after[first] = (after[first] ?? 0) + delta;
  } else {
    final held = await _reserved(db, item);
    var left = -delta;
    for (final key in before.keys) {
      if (source != null && source != key) continue;
      final n = min(
        before[key]! - (source == null ? (held[key] ?? 0) : 0),
        left,
      );
      after[key] = before[key]! - n;
      left -= n;
    }
    if (left != 0) throw StateError("reserved");
  }
  await _recordPlaces(
    db,
    item,
    const Uuid().v4(),
    '本人',
    delta > 0 ? '入库' : '出库',
    before,
    after,
    Map<String, String>.from(jsonDecode(last.read('labels'))),
    '',
  );
}

Future<void> placeStock(
  String owner,
  Future<bool> Function() verify, {
  required String item,
  required String request,
  required int revision,
  required String from,
  required String to,
  required int quantity,
  required String labels,
  List<int>? photo,
  double x = .5,
  double y = .5,
}) => _queued(owner, (db) async {
  if (!await verify() ||
      (await db
                  .customSelect('SELECT hidden FROM inventory_mask')
                  .getSingleOrNull())
              ?.data['hidden'] ==
          1) {
    throw StateError('session');
  }
  await _placeTables(db);
  final moving = from.isNotEmpty;
  if (request.isEmpty ||
      to.trim().isEmpty ||
      to.length > 128 ||
      labels.length > 256 ||
      from == to ||
      quantity < (moving ? 1 : 0) ||
      quantity > 99999999 ||
      !(x >= 0 && x <= 1 && y >= 0 && y <= 1)) {
    throw ArgumentError('place');
  }
  final hash = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            item,
            revision,
            from,
            to,
            quantity,
            labels,
            x,
            y,
            if (photo != null) sha256.convert(photo).toString(),
          ]),
        ),
      )
      .toString();
  final old = await db
      .customSelect(
        'SELECT fingerprint FROM place_events WHERE request=?',
        variables: [Variable.withString(request)],
      )
      .getSingleOrNull();
  if (old != null) {
    if (old.data['fingerprint'] != hash || !await verify()) {
      throw StateError('conflict');
    }
    return;
  }
  final vars = [Variable.withString(item)];
  final row =
      (await db
              .customSelect(
                'SELECT location,quantity FROM inventory WHERE id=?',
                variables: vars,
              )
              .getSingle())
          .data;
  final last = await db
      .customSelect(
        'SELECT rowid,* FROM place_events WHERE item=? ORDER BY rowid DESC LIMIT 1',
        variables: vars,
      )
      .getSingleOrNull();
  if ((last?.data['rowid'] ?? -(row['quantity'] as int)) != revision) {
    throw StateError('stale');
  }
  final total = row['quantity'] as int;
  final before = last == null
      ? <String, int>{if (total > 0) row['location']: total}
      : _distribution(last.read('distribution'));
  if (_sum(before) != total) throw StateError('distribution');
  final held = await _reserved(db, item);
  if ((moving ? (before[from] ?? 0) - quantity : quantity) <
      (held[moving ? from : to] ?? 0)) {
    throw StateError('reserved');
  }
  final after = {...before};
  if (moving) {
    if ((before[from] ?? 0) < quantity) throw StateError('stock');
    after[from] = before[from]! - quantity;
    after[to] = (after[to] ?? 0) + quantity;
  } else {
    after[to] = quantity;
    final delta = _sum(after) - total;
    if (delta < 0) {
      final batches = await db.customSelect(
        '''SELECT id,remaining AS left_count,reserved FROM unit_stock WHERE item=? ORDER BY bought,(SELECT rowid FROM inventory_batches WHERE id=unit_stock.id)''',
        variables: vars,
      ).get();
      final loose =
          total - batches.fold<int>(0, (n, b) => n + b.read<int>('left_count'));
      var loss = -delta;
      for (final (id, n) in [
        (null, loose),
        for (final b in batches)
          (
            b.read<String>('id'),
            b.read<int>('left_count') - b.read<int>('reserved'),
          ),
      ]) {
        if (n < 0) throw StateError('batch');
        if (n == 0 || loss == 0) continue;
        final amount = min(n, loss);
        await _consume(
          db,
          (
            item: item,
            id: 'count:${const Uuid().v4()}',
            batch: id,
            quantity: amount,
            discard: true,
          ),
          false,
          adjust: false,
        );
        loss -= amount;
      }
      if (loss != 0) throw StateError('loss');
    } else if (delta > 0) {
      await db.customStatement(
        'UPDATE inventory SET quantity=quantity+? WHERE id=?',
        [delta, item],
      );
    }
  }
  final tags = last == null
      ? <String, String>{}
      : Map<String, String>.from(jsonDecode(last.read('labels')));
  if (moving && before.containsKey(to)) {
    if (labels.trim().isNotEmpty && labels != tags[to]) {
      throw StateError('edit existing labels separately');
    }
  } else if (labels.isNotEmpty) {
    tags[to] = labels;
  }
  if (photo != null && after[to]! > 0) {
    await db.customStatement(
      'INSERT OR REPLACE INTO place_photos VALUES(?,?,?,?,?)',
      [item, to, Uint8List.fromList(photo), x, y],
    );
  }
  await _recordPlaces(
    db,
    item,
    request,
    owner,
    moving ? '移动' : '盘点',
    before,
    after,
    tags,
    hash,
  );
  if (!await verify()) throw StateError('session');
});
