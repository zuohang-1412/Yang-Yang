part of 'diary_store.dart';

const clinicDirectories = {'东城': '33969', '西城': '33968'};
const clinicStates = ['预约', '缺苗', '改期', '取消', '到场'];

class ClinicEvent {
  ClinicEvent(
    this.area,
    this.place,
    this.proof,
    this.day,
    this.state,
    this.source, {
    String? saved,
  }) : saved = saved ?? DateTime.now().toIso8601String();
  final String area, place, proof, day, state, source, saved;
  bool matches(ClinicEvent other) =>
      area == other.area && place == other.place && proof == other.proof;
  void validate(List<ClinicEvent> history) {
    final date = DateTime.tryParse(day);
    if (area.isEmpty ||
        area.length > 40 ||
        area.trim() != area ||
        !clinicStates.contains(state) ||
        [
          place,
          proof,
          source,
        ].any((s) => s.trim().isEmpty || s != s.trim() || s.length > 150) ||
        date == null ||
        date.toIso8601String().split('T').first != day ||
        day.length != 10) {
      throw const FormatException('请填门诊、凭证、有效日期和核实来源');
    }
    final last = history.where(matches).firstOrNull;
    if (last == null) {
      if (state != '预约') throw const FormatException('请先登记原预约凭证');
      return;
    }
    if (['取消', '到场'].contains(last.state) ||
        state == '预约' ||
        state == last.state && day == last.day) {
      throw const FormatException('该凭证已结束或状态重复');
    }
    if ((state == '改期') == (day == last.day)) {
      throw const FormatException('仅改期需填新日期，其他状态沿用约定日');
    }
    if (state == '到场' && date.isAfter(DateTime.now())) {
      throw const FormatException('未来约定不能记为到场');
    }
  }
}

typedef ClinicBook = ({List<ClinicEvent> events, Set<String> stars});
Future<ClinicBook> clinicBook(
  String owner,
  String target,
  Future<bool> Function() verify, {
  ClinicEvent? event,
  String? area,
  int expected = 0,
  bool favorite = false,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS clinic_events(target TEXT,area TEXT,place TEXT,proof TEXT,day TEXT,state TEXT,source TEXT,saved TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS clinic_stars(target TEXT,area TEXT,PRIMARY KEY(target,area))',
  );
  final key = [Variable.withString(target)];
  final events =
      (await db
              .customSelect(
                'SELECT * FROM clinic_events WHERE target=? ORDER BY rowid DESC',
                variables: key,
              )
              .get())
          .map((r) {
            String get(String col) => r.read<String>(col);
            return ClinicEvent(
              get('area'),
              get('place'),
              get('proof'),
              get('day'),
              get('state'),
              get('source'),
              saved: get('saved'),
            );
          })
          .toList();
  final stars =
      (await db
              .customSelect(
                'SELECT area FROM clinic_stars WHERE target=?',
                variables: key,
              )
              .get())
          .map((r) => r.read<String>('area'))
          .toSet();
  if (event != null) {
    if (events.where(event.matches).length != expected) {
      throw const FormatException('凭证已登记或状态已变化，请重新沿用最新凭证');
    }
    event.validate(events);
    if (!await verify()) throw StateError('session');
    await db.customStatement(
      'INSERT INTO clinic_events VALUES(?,?,?,?,?,?,?,?)',
      [
        target,
        event.area,
        event.place,
        event.proof,
        event.day,
        event.state,
        event.source,
        event.saved,
      ],
    );
    events.insert(0, event);
  }
  if (area != null) {
    if (!clinicDirectories.containsKey(area) || !await verify()) {
      throw StateError('scope');
    }
    await db.customStatement(
      favorite
          ? 'INSERT OR IGNORE INTO clinic_stars VALUES(?,?)'
          : 'DELETE FROM clinic_stars WHERE target=? AND area=?',
      [target, area],
    );
    if (favorite) {
      stars.add(area);
    } else {
      stars.remove(area);
    }
  }
  if (!await verify()) throw StateError('session');
  return (events: events, stars: stars);
});
