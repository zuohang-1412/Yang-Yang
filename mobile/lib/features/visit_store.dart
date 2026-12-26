part of 'diary_store.dart';

const visitKinds = [
  '症状',
  '体温',
  '黄疸测量',
  '挂号',
  '实际就诊',
  '处方',
  '检查单',
  '影像',
  '复诊安排',
];
const visitUnits = {
  '体温': ['℃', '℉'],
  '黄疸测量': ['mg/dL', 'μmol/L', 'mg/L'],
};

class Visit {
  Visit(
    this.kind,
    this.at,
    this.value,
    this.unit,
    this.source, {
    this.previous,
    this.file,
    this.text = false,
    this.clinic = '',
    this.doctor = '',
    this.author = '',
    this.attached = false,
    String? id,
    DateTime? saved,
  }) : id = id ?? const Uuid().v4(),
       saved = saved ?? DateTime.now();
  final String id, kind, value, unit, source, clinic, doctor, author;
  final DateTime at, saved;
  final String? previous;
  final Uint8List? file;
  final bool text, attached;
  void validate() {
    final units = visitUnits[kind];
    final number = double.tryParse(value);
    if (!visitKinds.contains(kind) ||
        source.trim().isEmpty ||
        value.trim().isEmpty ||
        [source, value, clinic, doctor].any((s) => s.length > 2000) ||
        (kind != '复诊安排' && at.isAfter(DateTime.now())) ||
        (units == null
            ? unit.isNotEmpty
            : (!units.contains(unit) ||
                  number == null ||
                  !number.isFinite ||
                  number < 0))) {
      throw const FormatException('请核对内容、来源、原值和单位。只有复诊安排可以填未来时间。');
    }
    if (file != null &&
        (file!.isEmpty ||
            file!.length > (text ? 65536 : 4194304) ||
            (text && utf8.decode(file!).trim().isEmpty))) {
      throw const FormatException('附件内容为空或过大');
    }
  }

  factory Visit.row(Map<String, dynamic> r) => Visit(
    r['kind'],
    DateTime.fromMillisecondsSinceEpoch(r['occurred']),
    r['detail'],
    r['unit'],
    r['source'],
    previous: r['previous'],
    text: r['txt'] == 1,
    clinic: r['clinic'],
    doctor: r['doctor'],
    author: r['author'],
    attached: r['attached'] == 1,
    id: r['id'],
    saved: DateTime.fromMillisecondsSinceEpoch(r['saved']),
  );
}

class VisitConflict implements Exception {
  VisitConflict._(this.near, this.draft, this._owner, this._target);
  final Visit draft;
  final String _owner, _target;
  final List<Visit> near;
}

Future<List<Visit>> localVisits(
  String owner,
  String target,
  Future<bool> Function() verify, {
  Visit? entry,
  VisitConflict? approval,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    '''CREATE TABLE IF NOT EXISTS private_visit(
  id TEXT PRIMARY KEY NOT NULL,target TEXT NOT NULL,kind TEXT NOT NULL,occurred INTEGER NOT NULL,
  detail TEXT NOT NULL,unit TEXT NOT NULL,source TEXT NOT NULL,clinic TEXT NOT NULL,doctor TEXT NOT NULL,
  author TEXT NOT NULL,saved INTEGER NOT NULL, previous TEXT UNIQUE,txt INTEGER NOT NULL,report BLOB)''',
  );
  Future<List<Visit>> read() async =>
      (await db
              .customSelect(
                '''SELECT id,kind,occurred,detail,unit,source,clinic,doctor,author,saved,previous,txt,report IS NOT NULL AS attached
    FROM private_visit WHERE target=? ORDER BY occurred DESC,rowid DESC''',
                variables: [Variable.withString(target)],
              )
              .get())
          .map((r) => Visit.row(r.data))
          .toList();
  if (entry != null) {
    final e = entry;
    e.validate();
    final history = await read();
    final replaced = history.map((v) => v.previous).toSet();
    final current = history.where((v) => !replaced.contains(v.id));
    if (e.previous != null && !current.any((v) => v.id == e.previous)) {
      throw StateError('stale');
    }
    final near = List<Visit>.unmodifiable(
      current.where(
        (v) =>
            v.id != e.previous &&
            v.kind == e.kind &&
            v.at.difference(e.at).abs() <= const Duration(minutes: 30),
      ),
    );
    if (near.isNotEmpty &&
        (approval == null ||
            approval._owner != owner ||
            approval._target != target ||
            !identical(approval.draft, e) ||
            !listEquals(
              approval.near.map((v) => v.id).toList(),
              near.map((v) => v.id).toList(),
            ))) {
      if (!await verify()) throw StateError('session');
      throw VisitConflict._(near, e, owner, target);
    }
    await db.customStatement(
      'INSERT INTO private_visit VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        e.id,
        target,
        e.kind,
        e.at.millisecondsSinceEpoch,
        e.value,
        e.unit,
        e.source,
        e.clinic,
        e.doctor,
        owner,
        DateTime.now().millisecondsSinceEpoch,
        e.previous,
        e.text ? 1 : 0,
        e.file,
      ],
    );
  }
  final rows = await read();
  if (!await verify()) throw StateError('session');
  return rows;
});

Future<Uint8List> visitFile(
  String owner,
  String target,
  String id,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final row = await db
      .customSelect(
        'SELECT report FROM private_visit WHERE target=? AND id=? AND report IS NOT NULL',
        variables: [Variable.withString(target), Variable.withString(id)],
      )
      .getSingle();
  if (!await verify()) throw StateError('session');
  return row.read<Uint8List>('report');
});
