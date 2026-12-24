part of 'diary_store.dart';

const shiftTasks = ['代班 · 做饭', '代班 · 洗衣', '代班 · 照看宝宝'];
typedef RecoveryNote = ({String kind, int at, String feeling, String epoch});

Future<List<RecoveryNote>> recoveryNotes(
  String owner,
  Future<bool> Function() verify, {
  RecoveryNote? add,
  RecoveryNote? toggle,
  String? nextEpoch,
  String? shift,
  int? due,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS recovery(kind TEXT, at_ms INTEGER, feeling TEXT, epoch TEXT, PRIMARY KEY(kind,at_ms))',
  );
  if (add != null) {
    if (!{'休息', '随访', '心情'}.contains(add.kind) ||
        add.at <= 0 ||
        (add.kind == '心情' && (add.feeling.isEmpty || add.epoch.isNotEmpty)) ||
        add.feeling.length > 400) {
      throw StateError('invalid');
    }
    await db.customStatement('INSERT INTO recovery VALUES(?,?,?,?)', [
      add.kind,
      add.at,
      add.feeling,
      add.epoch,
    ]);
  }
  if (toggle != null) {
    if (toggle.kind == '心情') throw StateError('invalid');
    final changed = await db.customUpdate(
      "UPDATE recovery SET epoch=? WHERE kind=? AND at_ms=? AND epoch=?",
      variables: [
        Variable(nextEpoch!),
        Variable(toggle.kind),
        Variable(toggle.at),
        Variable(toggle.epoch),
      ],
    );
    if (changed != 1) throw StateError('changed');
  }
  if (shift != null) {
    if (!shiftTasks.contains(shift) || due == null || due <= 0) {
      throw StateError('invalid');
    }
    final pending = await db
        .customSelect(
          'SELECT id FROM todos WHERE author=? AND title=? AND due_ms=? AND deleted_ms=0 AND mine=0 AND peer=0',
          variables: [Variable(owner), Variable(shift), Variable(due)],
        )
        .get();
    if (pending.isNotEmpty) throw StateError('duplicate');
    await db.customStatement(
      'INSERT INTO todos(id,author,title,due_ms) VALUES(?,?,?,?)',
      [const Uuid().v4(), owner, shift, due],
    );
  }
  final rows = await db
      .customSelect('SELECT * FROM recovery ORDER BY at_ms')
      .get();
  if (!await verify()) throw StateError('session');
  return [
    for (final r in rows)
      (
        kind: r.read<String>('kind'),
        at: r.read<int>('at_ms'),
        feeling: r.read<String>('feeling'),
        epoch: r.read<String>('epoch'),
      ),
  ];
});
