part of 'diary_store.dart';

typedef GarmentRef = (String, int, int);
typedef Closet = ({
  Map<String, String> members,
  List<Map<String, dynamic>> units,
  List<Map<String, dynamic>> history,
});
GarmentRef garmentRef(Map<String, dynamic> row) =>
    (row['id'] as String, row['revision'] as int, row['version'] as int);

Future<Closet> wardrobe(
  String owner,
  Future<bool> Function() verify, {
  (String, String)? member,
  (GarmentRef, String, String, String)? assign,
  (String, String, List<GarmentRef>, Uint8List?)? wear,
}) => _queued(owner, (db) async {
  if (!await verify() ||
      (await db
                  .customSelect('SELECT hidden FROM inventory_mask')
                  .getSingleOrNull())
              ?.read<int>('hidden') ==
          1) {
    throw StateError('private');
  }
  await _unitTables(db);
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS closet_people(id TEXT PRIMARY KEY,name TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS garments(unit TEXT PRIMARY KEY,person TEXT,season TEXT,size TEXT,version INTEGER)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS outfits(id TEXT PRIMARY KEY,person TEXT,day TEXT,photo BLOB,signature TEXT,snapshot TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS outfit_units(outfit TEXT,unit TEXT,PRIMARY KEY(outfit,unit))',
  );
  if (member != null) {
    if (member.$1.isEmpty || member.$2.trim().isEmpty) throw ArgumentError();
    await db.customStatement('INSERT INTO closet_people VALUES(?,?)', [
      member.$1,
      member.$2.trim(),
    ]);
  }
  final people = {
    for (final r
        in await db
            .customSelect('SELECT id,name FROM closet_people ORDER BY rowid')
            .get())
      r.read<String>('id'): r.read<String>('name'),
  };
  Future<List<Map<String, dynamic>>> read() async => [
    for (final r in await db.customSelect("""
SELECT u.id,u.revision,json_extract(u.payload,'\$.name') AS name,g.person,g.season,g.size,coalesce(g.version,0) AS version,
(SELECT count(*) FROM outfit_units WHERE unit=u.id) AS uses
FROM stock_units u LEFT JOIN garments g ON u.id=g.unit WHERE u.state='在家' ORDER BY u.id
""").get())
      r.data,
  ];
  final rows = await read();
  Map<String, dynamic> resolve(GarmentRef ref) =>
      rows.singleWhere((r) => garmentRef(r) == ref);
  if (assign != null) {
    final (ref, person, season, size) = assign;
    resolve(ref);
    if (!people.containsKey(person) || season.isEmpty || size.trim().isEmpty) {
      throw ArgumentError();
    }
    await db.customStatement(
      'INSERT OR REPLACE INTO garments VALUES(?,?,?,?,?)',
      [ref.$1, person, season, size.trim(), ref.$3 + 1],
    );
  }
  if (wear != null) {
    final (key, person, refs, photo) = wear;
    if (key.isEmpty ||
        !people.containsKey(person) ||
        refs.isEmpty ||
        refs.map((r) => r.$1).toSet().length != refs.length) {
      throw ArgumentError();
    }
    final signature = jsonEncode([
      person,
      for (final r in refs) [r.$1, r.$2, r.$3],
      if (photo != null) sha256.convert(photo).toString(),
    ]);
    final prior = await db
        .customSelect(
          'SELECT signature FROM outfits WHERE id=?',
          variables: [Variable.withString(key)],
        )
        .getSingleOrNull();
    if (prior != null) {
      if (prior.read<String>('signature') != signature) {
        throw StateError('conflict');
      }
    } else {
      final selected = refs.map(resolve).toList();
      if (selected.any((r) => r['person'] != person)) {
        throw StateError('transfer');
      }
      await db.customStatement('INSERT INTO outfits VALUES(?,?,?,?,?,?)', [
        key,
        person,
        DateTime.now().toString().substring(0, 10),
        photo,
        signature,
        jsonEncode(selected),
      ]);
      for (final ref in refs) {
        await db.customStatement('INSERT INTO outfit_units VALUES(?,?)', [
          key,
          ref.$1,
        ]);
      }
    }
  }
  final result = (
    members: people,
    units: await read(),
    history: [
      for (final r
          in await db
              .customSelect(
                'SELECT id,person,day,photo IS NOT NULL AS pictured,snapshot FROM outfits ORDER BY rowid DESC',
              )
              .get())
        r.data,
    ],
  );
  if (!await verify()) throw StateError('session');
  return result;
});

Future<Uint8List> outfitPhoto(
  String owner,
  Future<bool> Function() verify,
  String person,
  String id,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final row = await db
      .customSelect(
        'SELECT photo FROM outfits WHERE person=? AND id=? AND photo IS NOT NULL AND NOT EXISTS(SELECT 1 FROM inventory_mask WHERE hidden=1)',
        variables: [Variable.withString(person), Variable.withString(id)],
      )
      .getSingleOrNull();
  if (row == null || !await verify()) throw StateError('private');
  return row.read<Uint8List>('photo');
});
