part of 'diary_store.dart';

String trainingSlot(String value) {
  final parts = value.split(' 至 ');
  if (parts.length != 2 || freeSlot(parts.first, parts.last) != value) {
    throw const FormatException();
  }
  return value;
}

class ExerciseClock {
  const ExerciseClock(this.saved, this.start);
  final int saved;
  final int? start;
  int elapsed(int now) =>
      saved + (start == null || now < start! ? 0 : now - start!);
  ExerciseClock toggle(int now) =>
      ExerciseClock(elapsed(now), start == null ? now : null);
}

// 每个目标一个快照。版本冲突不覆盖，原请求重放只确认原快照。
Future<Map<String, dynamic>> exercise(
  String owner,
  String goal,
  Future<bool> Function() verify, {
  Map<String, dynamic>? next,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS exercise_log(owner TEXT,goal TEXT,revision INTEGER,body TEXT,PRIMARY KEY(owner,goal))',
  );
  final body = jsonEncode(next);
  if (next != null) {
    final rev = next['revision'] as int;
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT INTO exercise_log VALUES (?,?,?,?) ON CONFLICT(owner,goal) DO UPDATE SET revision=excluded.revision,body=excluded.body WHERE exercise_log.revision=excluded.revision-1',
      [owner, goal, rev, body],
    );
  }
  final row = await db
      .customSelect(
        'SELECT body FROM exercise_log WHERE owner=? AND goal=?',
        variables: [Variable(owner), Variable(goal)],
      )
      .getSingleOrNull();
  if (!await verify()) throw StateError('session');
  final raw = row?.read<String>('body');
  if (next != null && raw != body) throw StateError('conflict');
  assert(() {
    if (next != null) afterExerciseWrite?.call();
    return true;
  }());
  return raw == null
      ? <String, dynamic>{}
      : jsonDecode(raw) as Map<String, dynamic>;
});

@visibleForTesting
void Function()? afterExerciseWrite;
