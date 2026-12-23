part of 'diary_store.dart';

typedef MoveEntry = ({
  Map<String, dynamic> row,
  Original ref,
  Uint8List preview,
});
String sourceKey(Map<String, dynamic> row, String kind) => jsonEncode([
  row['id'],
  kind,
  kind == '照片'
      ? row['photo'] is String
            ? sha256.convert(utf8.encode(row['photo'])).toString()
            : row['photoHash']
      : row['video'],
]);

Future<void> _moveTables(_Database db) async {
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS originals(story TEXT,kind TEXT,source TEXT,ref TEXT,thumb BLOB,cleaned INTEGER DEFAULT 0,PRIMARY KEY(story,kind))',
  );
  await db.customStatement(
    'CREATE TRIGGER IF NOT EXISTS forget_original AFTER DELETE ON diary BEGIN DELETE FROM originals WHERE story=old.id; END',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS move_sources(plan TEXT,story TEXT,version INTEGER,target TEXT,grant_id TEXT,PRIMARY KEY(plan,story))',
  );
  await db.customStatement(
    'CREATE TRIGGER IF NOT EXISTS forget_move AFTER DELETE ON diary BEGIN DELETE FROM move_parts WHERE plan IN (SELECT plan FROM move_sources WHERE story=old.id); DELETE FROM move_sources WHERE story=old.id; END',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS move_parts(plan TEXT,block TEXT,PRIMARY KEY(plan,block))',
  );
}

Future<({Original ref, Uint8List thumb, bool cleaned})?> originalFor(
  String owner,
  Map<String, dynamic> row,
  String kind,
) => _queued(owner, (db) async {
  await _moveTables(db);
  final r = await db
      .customSelect(
        'SELECT ref,thumb,cleaned FROM originals WHERE story=? AND kind=? AND source=?',
        variables: [
          Variable.withString(row['id']),
          Variable.withString(kind),
          Variable.withString(sourceKey(row, kind)),
        ],
      )
      .getSingleOrNull();
  return r == null
      ? null
      : (
          ref: Original.decode(r.read<String>('ref')),
          cleaned: r.read<int>('cleaned') == 1,
          thumb: r.read<Uint8List>('thumb'),
        );
});

Future<void> startMove(
  String owner,
  String plan,
  List<MoveEntry> entries,
  String grant,
) => _queued(owner, (db) async {
  await _moveTables(db);
  // One active migration per account. Abandoned blocks are rediscovered by GET.
  await db.customStatement('DELETE FROM move_sources WHERE plan<>?', [plan]);
  await db.customStatement('DELETE FROM move_parts WHERE plan<>?', [plan]);
  for (final e in entries) {
    await db.customStatement(
      'INSERT OR REPLACE INTO move_sources VALUES(?,?,?,?,?)',
      [plan, e.row['id'], e.row['version'] ?? 0, e.ref.folder, grant],
    );
  }
});

Future<Set<String>> completedParts(String owner, String plan, {String? add}) =>
    _queued(owner, (db) async {
      await _moveTables(db);
      if (add != null) {
        await db.customStatement(
          'INSERT OR IGNORE INTO move_parts VALUES(?,?)',
          [plan, add],
        );
      }
      return (await db
              .customSelect(
                'SELECT block FROM move_parts WHERE plan=?',
                variables: [Variable.withString(plan)],
              )
              .get())
          .map((r) => r.read<String>('block'))
          .toSet();
    });

Future<void> commitMove(
  String owner,
  List<MoveEntry> entries,
  String plan,
  Guard allowed, {
  required bool clean,
}) => _queued(owner, (db) async {
  await _moveTables(db);
  for (final e in entries) {
    final id = e.row['id'] as String;
    final r = await db
        .customSelect(
          'SELECT payload FROM diary WHERE id=? AND author=? AND NOT EXISTS (SELECT 1 FROM drafts WHERE id=?)',
          variables: [
            Variable.withString(id),
            Variable.withString(owner),
            Variable.withString(id),
          ],
        )
        .getSingle();
    final data = jsonDecode(r.read<String>('payload')) as Map<String, dynamic>;
    final kind = e.ref.kind;
    final key = sourceKey(e.row, kind);
    if (data['version'] != e.row['version'] ||
        !personalEligible(owner, {...data, 'id': id}) ||
        key != sourceKey({...data, 'id': id}, kind)) {
      throw StateError('changed');
    }
    if (kind == '照片') {
      final bytes = base64Decode(data['photo']);
      if (bytes.length != e.ref.size ||
          sha256.convert(bytes).toString() != e.ref.hash) {
        throw StateError('photo');
      }
    } else {
      await _verifyMoveVideo(db, id, e.ref);
    }
    if (!clean) {
      await db.customStatement(
        'INSERT OR REPLACE INTO originals VALUES(?,?,?,?,?,0)',
        [id, kind, key, e.ref.encode(), e.preview],
      );
    } else {
      await db
          .customSelect(
            'SELECT story FROM originals WHERE story=? AND kind=? AND source=? AND ref=?',
            variables: [
              for (final v in [id, kind, key, e.ref.encode()])
                Variable.withString(v),
            ],
          )
          .getSingle();
      await db.customStatement(
        'UPDATE originals SET cleaned=1 WHERE story=? AND kind=?',
        [id, kind],
      );
      if (kind == '照片') {
        final raw = data.remove('photo') as String;
        data['photoHash'] ??= sha256.convert(utf8.encode(raw)).toString();
        await db.customStatement('UPDATE diary SET payload=? WHERE id=?', [
          jsonEncode(data),
          id,
        ]);
      } else {
        await db.customStatement('DELETE FROM journal_clip WHERE story=?', [
          id,
        ]);
      }
    }
  }
  await db.customStatement('DELETE FROM move_sources WHERE plan=?', [plan]);
  await db.customStatement('DELETE FROM move_parts WHERE plan=?', [plan]);
  if (entries.isEmpty || !await allowed()) throw StateError('scope');
});

Future<void> _verifyMoveVideo(_Database db, String id, Original ref) async {
  var count = 0;
  Stream<List<int>> parts() async* {
    for (var i = 0; count < ref.size; i++) {
      final r = await db
          .customSelect(
            'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
            variables: [Variable.withString(id), Variable.withInt(i)],
          )
          .getSingle();
      final b = r.read<Uint8List>('bytes');
      if (b.isEmpty) throw const FormatException();
      count += b.length;
      yield b;
    }
  }

  if ((await sha256.bind(parts()).single).toString() != ref.hash ||
      count != ref.size) {
    throw const FormatException();
  }
}

Future<void> viewRemoteClip(
  Uint8List bytes,
  bool Function() active,
  ClipViewer view,
) => _serveClip(null, '', bytes.length, active, view, remote: bytes);

Future<Uint8List?> readPreferred(
  String owner,
  Map<String, dynamic> row,
  String kind,
  Future<NasStore> Function(String) connect,
  Guard allowed,
) async {
  final saved = await originalFor(owner, row, kind);
  if (saved == null) return null;
  Future<bool> current() async =>
      await allowed() &&
      (await diaryRows(owner, recordId: row['id'])).any(
        (r) =>
            personalEligible(owner, {...r, 'backup': true}) &&
            sourceKey(r, kind) == sourceKey(row, kind),
      ) &&
      (await originalFor(owner, row, kind))?.ref.encode() == saved.ref.encode();
  if (!await current()) throw StateError('scope');
  final target = await connect(saved.ref.folder);
  return target.readOriginal(owner, saved.ref, current);
}
