part of 'diary_store.dart';

typedef MediaReport = ({
  List<MediaGroup> groups,
  int missing,
  List<ArchiveFile> files,
});

// Keep only a bounded preview per photo. Never load a whole video.
Future<MediaRef> _readPhoto(
  Map<String, dynamic> row,
  String id,
  String location,
  bool archive,
) async {
  final raw = row['photo'];
  if (raw is! String ||
      raw.length > 5592408 ||
      (row['photoHash'] != null &&
          sha256.convert(utf8.encode(raw)).toString() != row['photoHash'])) {
    throw const FormatException();
  }
  final bytes = base64Decode(raw);
  final image = await decodePhoto(bytes, preview: true, legacy: true);
  try {
    if (archive) {
      return MediaRef(
        id,
        location,
        bytes.length,
        sha256.convert(bytes).toString(),
        row['backup'] == true,
        Uint8List(0),
      );
    }
    final rgba = (await image.toByteData())!.buffer.asUint8List();
    final colors = Uint8List(192);
    final counts = List.filled(64, 0), sums = List.filled(192, 0);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final cell = (y * 8 ~/ image.height) * 8 + x * 8 ~/ image.width;
        counts[cell]++;
        for (var c = 0; c < 3; c++) {
          sums[cell * 3 + c] += rgba[(y * image.width + x) * 4 + c];
        }
      }
    }
    for (var i = 0; i < 192; i++) {
      if (counts[i ~/ 3] > 0) colors[i] = sums[i] ~/ counts[i ~/ 3];
    }
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return MediaRef(
      id,
      location,
      bytes.length,
      sha256.convert(bytes).toString(),
      row['backup'] == true,
      colors,
      preview: png!.buffer.asUint8List(),
    );
  } finally {
    image.dispose();
  }
}

Future<MediaReport> scanMedia(
  String owner,
  ArchiveMarks marks,
  bool Function() active, {
  bool archive = false,
  List<MediaRef>? collected,
  Set<String>? eligible,
}) => _queued(owner, (db) async {
  if (owner != marks.owner) throw StateError('owner');
  final files = <MediaRef>[];
  int missing = 0;
  final keys = await db
      .customSelect(
        'SELECT id FROM diary WHERE author=? AND NOT EXISTS (SELECT 1 FROM drafts WHERE drafts.id=diary.id) ORDER BY rowid DESC',
        variables: [Variable.withString(owner)],
      )
      .get();
  for (final key in keys) {
    if (!active()) throw StateError('session');
    final id = key.read<String>('id');
    if (marks.contains(id)) continue;
    final record = await db
        .customSelect(
          'SELECT payload FROM diary WHERE author=? AND id=?',
          variables: [Variable.withString(owner), Variable.withString(id)],
        )
        .getSingle();
    final row =
        jsonDecode(record.read<String>('payload')) as Map<String, dynamic>;
    if (!personalSource(row, owner)) continue;
    if (eligible != null &&
        row["privateAttachment"] != null &&
        row["privateAttachment"] != false) {
      continue;
    }
    final date = (row['occurredAt'] ?? row['time'] ?? '日期未知')
        .toString()
        .split('T')
        .first;
    final location = '本机 · $date · ${row['kind']} · ${id.split('-').first}';
    if ((eligible == null || eligible.contains('$id/photo')) &&
        (row.containsKey('photo') || row.containsKey('photoHash'))) {
      try {
        files.add(await _readPhoto(row, id, location, archive));
      } catch (_) {
        missing++;
      }
    }
    if ((eligible == null || eligible.contains('$id/video')) &&
        (row.containsKey('video') || row.containsKey('videoBytes'))) {
      if (await _clipPresent(db, id, row)) {
        files.add(
          MediaRef(
            id,
            location,
            row['videoBytes'] as int,
            row['video'] as String,
            row['backup'] == true,
            null,
          ),
        );
      } else {
        missing++;
      }
    }
  }
  if (!active()) throw StateError('session');
  final history = <String, DateTime>{};
  if (archive) {
    await _usageTable(db);
    for (final r in await db.customSelect('SELECT * FROM media_usage').get()) {
      history[r.read<String>('key')] = DateTime.fromMillisecondsSinceEpoch(
        r.read<int>('opened'),
      );
    }
  }
  collected?.addAll(files);
  return (
    groups: archive ? <MediaGroup>[] : mediaGroups(files),
    missing: missing,
    files: archive
        ? archiveFiles(files, history, DateTime.now())
        : <ArchiveFile>[],
  );
});

Future<void> _usageTable(_Database db) => db.customStatement(
  'CREATE TABLE IF NOT EXISTS media_usage (key TEXT PRIMARY KEY, opened INTEGER NOT NULL)',
);

Future<void> recordMediaOpen(
  String owner,
  Map<String, dynamic> row,
  bool photo, {
  DateTime? at,
}) async {
  if (!personalSource(row, owner)) return;
  final hash = photo
      ? sha256.convert(base64Decode(row['photo'])).toString()
      : row['video'] as String;
  final key = usageKey(row['id'], photo, hash);
  final time = (at ?? DateTime.now()).millisecondsSinceEpoch;
  await _queued(owner, (db) async {
    await _usageTable(db);
    await db.customStatement(
      'INSERT OR REPLACE INTO media_usage VALUES (?,?)',
      [key, time],
    );
  });
}
