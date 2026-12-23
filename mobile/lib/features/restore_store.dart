part of 'diary_store.dart';

const _restoreVault = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);
String _baselineKey(String owner, String id) =>
    'restore-${sha256.convert(utf8.encode(jsonEncode([owner, id])))}';
String _stamp(String owner, Map<String, dynamic> row) =>
    (SourceManifest()..personal({...row, 'version': row['version'] ?? 0})).code(
      'baseline',
      owner,
      '个人',
    );

Future<void> _saveBaseline(String owner, Map<String, dynamic> row) async {
  try {
    final stamp = _stamp(owner, row);
    await _restoreVault.write(
      key: _baselineKey(owner, row['id']),
      value: stamp,
    );
  } on FormatException {
    // The backup screen reports malformed originals by position.
    return;
  }
}

const _allowed = {
  'id',
  'version',
  'kind',
  'body',
  'time',
  'occurredAt',
  'subject',
  'date',
  'shopping',
  'temperature',
  'cents',
  'starts',
  'photo',
  'photoHash',
  'clip',
  'video',
  'videoBytes',
};

Future<Uint8List?> checkAttachments(Map<String, dynamic> row) async {
  if (row.containsKey('photo') ||
      row.containsKey('photoHash') ||
      row['kind'] == '影像') {
    final encoded = row['photo'] as String;
    if (sha256.convert(utf8.encode(encoded)).toString() != row['photoHash']) {
      throw const FormatException();
    }
    (await decodePhoto(base64Decode(encoded), preview: true)).dispose();
  }
  if (['video', 'videoBytes', 'clip'].any(row.containsKey)) {
    final bytes = base64Decode(row['clip'] as String);
    if (bytes.length < 12 ||
        bytes.length > clipLimit ||
        bytes.length != row['videoBytes'] ||
        String.fromCharCodes(bytes, 4, 8) != 'ftyp' ||
        sha256.convert(bytes).toString() != row['video']) {
      throw const FormatException();
    }
    return bytes;
  }
  return null;
}

typedef RestoreReport = ({
  List<String> originals,
  List<String> missing,
  List<String> stale,
});
Future<RestoreReport> restorePersonal(
  String owner,
  List<Map<String, dynamic>> items, {
  RestoreReport? approved,
  Future<void> Function()? approveTarget,
  Future<bool> Function(Future<void> Function())? acquire,
  bool localAuthority = true,
  required Future<bool> Function() verify,
}) => _queued(owner, (db) async {
  final report = (
    originals: <String>[],
    missing: <String>[],
    stale: <String>[],
  );
  final seen = <String>{};
  final pending = <Map<String, dynamic>>[];
  for (final (i, row) in items.indexed) {
    final id = row['id'];
    if (id is! String ||
        id.isEmpty ||
        !seen.add(id) ||
        row['body'] is! String ||
        row.keys.any((k) => !_allowed.contains(k))) {
      throw const FormatException();
    }
    final label = '第${i + 1}篇';
    final args = [Variable.withString(id)];
    final erased = await db
        .customSelect(
          "SELECT 1 FROM erased WHERE kind='diary' AND id=?",
          variables: args,
        )
        .getSingleOrNull();
    final current = await db
        .customSelect('SELECT payload FROM diary WHERE id=?', variables: args)
        .getSingleOrNull();
    if (erased != null) {
      report.stale.add('$label · 已删除或到期');
      continue;
    }
    if (row['version'] is! int || (row['version'] as int) < 0) {
      report.stale.add('$label · 旧包无版本，待核对');
      continue;
    }
    try {
      await checkAttachments(row);
    } catch (_) {
      report.missing.add('$label · 附件缺失或损坏，请重试');
      continue;
    }
    final stamp = _stamp(owner, row);
    if (current != null) {
      final local =
          jsonDecode(current.read<String>('payload')) as Map<String, dynamic>;
      if (personalEligible(owner, {...local, 'id': id, 'backup': true}) &&
          _stamp(owner, {...local, 'id': id}) == stamp) {
        if (row['video'] != null) {
          try {
            await _checkClip(db, row, (_) async {});
          } on FormatException {
            report.missing.add('$label · 本机视频缺块或损坏');
            continue;
          }
        }
        if (approveTarget != null &&
            (!personalEligible(owner, {...local, 'id': id}) ||
                await _restoreVault.read(key: _baselineKey(owner, id)) !=
                    stamp)) {
          throw StateError('withdrawn');
        }
        report.originals.add('$label · 已存在，跳过');
      } else {
        report.stale.add('$label · 版本冲突或已撤回');
      }
      continue;
    }
    if (!localAuthority) {
      report.stale.add('$label · 需原设备在线核对');
      pending.add(row);
      continue;
    }
    if (await _restoreVault.read(key: _baselineKey(owner, id)) != stamp) {
      report.stale.add('$label · 无最新删除依据或版本已变，待核对');
      continue;
    }
    report.originals.add(
      '$label · 可恢复${row.containsKey("video")
          ? "（视频）"
          : row.containsKey("photo")
          ? "（照片）"
          : ""}',
    );
    pending.add(row);
  }
  if (approveTarget != null) {
    if (report.originals.length != items.length ||
        pending.isNotEmpty ||
        !await verify()) {
      throw StateError('stale');
    }
    // Hold the serialized diary queue until the server's short approval expires.
    await approveTarget();
    return report;
  }
  if (approved != null) {
    if (!_sameEntries(approved.originals, report.originals) ||
        !_sameEntries(approved.stale, report.stale) ||
        !_sameEntries(approved.missing, report.missing) ||
        !await verify()) {
      throw StateError('changed');
    }
    for (final row in pending) {
      final payload = {...row, 'author': owner, 'backup': false};
      final id = payload.remove('id');
      final clip = payload.remove('clip');
      await db.customStatement('INSERT INTO diary VALUES(?,?,?)', [
        id,
        owner,
        jsonEncode(payload),
      ]);
      if (clip != null) {
        final raw = base64Decode(clip);
        for (var pos = 0; pos < raw.length; pos += 131072) {
          await db.customStatement('INSERT INTO journal_clip VALUES(?,?,?)', [
            id,
            pos ~/ 131072,
            Uint8List.sublistView(raw, pos, min(pos + 131072, raw.length)),
          ]);
        }
      }
    }
    // Stage inserts in this uncommitted transaction. Persist the validated
    // recovery baseline before consuming the one-shot grant so a lost reply
    // or failed SQL commit can be retried by the same trusted session.
    if (!localAuthority) {
      if (pending.length != items.length ||
          acquire == null ||
          !await acquire(() async {
            for (final row in pending) {
              await _saveBaseline(owner, row);
            }
          })) {
        throw StateError('not granted');
      }
    }
    if (!await verify()) throw StateError('revoked');
  }
  return report;
});

bool _sameEntries(List<String> a, List<String> b) =>
    jsonEncode(a) == jsonEncode(b);
