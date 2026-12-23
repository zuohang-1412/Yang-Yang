part of 'diary_store.dart';

enum ArchiveKind { diary, photo, video, gift }

typedef ArchiveEntry = ({
  String id,
  String label,
  ArchiveKind kind,
  bool missing,
});

// A personal record must have known provenance. New grant/attachment fields
// require review before they can participate in any export, including JSON.
bool personalSource(Map<String, dynamic> row, String owner) {
  const fields = {
    'id',
    'author',
    'body',
    'kind',
    'time',
    'occurredAt',
    'date',
    'subject',
    'backup',
    'version',
    'photo',
    'photoHash',
    'video',
    'videoBytes',
    'privateAttachment',
  };
  return row.keys.every(fields.contains) &&
      row['author'] == owner &&
      (row['subject'] ?? '自己') == '自己' &&
      const {'日记', '时光日记', '影像'}.contains(row['kind']);
}

Future<bool> _photoPresent(Map<String, dynamic> row) async {
  final raw = row['photo'];
  if (raw is! String ||
      (row['photoHash'] != null &&
          sha256.convert(utf8.encode(raw)).toString() != row['photoHash'])) {
    return false;
  }
  try {
    final bytes = base64Decode(raw);
    if (bytes.length < 8 || !{137, 255}.contains(bytes.first)) return false;
    (await decodePhoto(bytes, preview: true, legacy: true)).dispose();
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _clipPresent(
  _Database db,
  String id,
  Map<String, dynamic> row,
) async {
  var size = 0, index = 0;
  bool intact = true;
  Stream<Uint8List> parts() async* {
    while (size <= clipLimit) {
      final next = await db
          .customSelect(
            'SELECT part,bytes FROM journal_clip WHERE story=? AND part>=? ORDER BY part LIMIT 1',
            variables: [Variable.withString(id), Variable.withInt(index)],
          )
          .getSingleOrNull();
      if (next == null) break;
      final data = next.read<Uint8List>('bytes');
      if (next.read<int>('part') != index ||
          data.isEmpty ||
          (index == 0 &&
              (data.length < 12 ||
                  String.fromCharCodes(data, 4, 8) != 'ftyp'))) {
        intact = false;
        break;
      }
      index++;
      size += data.length;
      yield data;
    }
  }

  final hash = await sha256.bind(parts()).single;
  return intact &&
      size > 0 &&
      size <= clipLimit &&
      size == row['videoBytes'] &&
      hash.toString() == row['video'];
}

Future<List<ArchiveEntry>> archiveSources(
  String owner,
  ArchiveMarks marks,
  bool Function() active,
) => _queued(owner, (db) async {
  final entries = <ArchiveEntry>[];
  final ids = await db
      .customSelect(
        'SELECT id FROM diary WHERE author=? ORDER BY rowid DESC',
        variables: [Variable.withString(owner)],
      )
      .get();
  for (final key in ids) {
    if (!active()) throw StateError('session');
    final id = key.read<String>('id');
    if (marks.contains(id)) continue;
    final raw = await db
        .customSelect(
          'SELECT payload FROM diary WHERE author=? AND id=?',
          variables: [Variable.withString(owner), Variable.withString(id)],
        )
        .getSingle();
    final row = jsonDecode(raw.read<String>('payload')) as Map<String, dynamic>;
    if (!personalSource(row, owner)) continue;
    final date = (row['occurredAt'] ?? row['time'] ?? '')
        .toString()
        .split('T')
        .first;
    void add(ArchiveKind kind, String text, bool present) => entries.add((
      id: '$id/${kind.name}',
      label: '$date · $text',
      kind: kind,
      missing: !present,
    ));
    final body = row['body'];
    if (row['kind'] != '影像' && body is String && body.trim().isNotEmpty) {
      add(ArchiveKind.diary, body.characters.take(40).toString(), true);
    }
    if (row['privateAttachment'] != null && row['privateAttachment'] != false) {
      continue;
    }
    if (row['photoHash'] != null ||
        row['photo'] != null ||
        row['kind'] == '影像') {
      add(ArchiveKind.photo, '照片', await _photoPresent(row));
    }
    if (row['video'] != null || row['videoBytes'] != null) {
      add(ArchiveKind.video, '视频', await _clipPresent(db, id, row));
    }
  }
  return entries;
});
