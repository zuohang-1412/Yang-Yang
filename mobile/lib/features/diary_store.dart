import 'expiry.dart';
import 'inventory_batch.dart';
import 'intake.dart';
import 'nas_store.dart';
import 'migration.dart';

import 'dart:ui' as ui;

import 'media_groups.dart';

import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'backup_copy.dart' show EmitBytes;
import '../api/client.g.dart';
import 'account_storage.dart';
import 'identity/data/identity_repository.dart';

import 'package:flutter/foundation.dart' show visibleForTesting, listEquals;

import 'offline_record.dart' show decodePhoto, recordAcceptsEmptyBody;

import 'family_space.dart';
import 'birthday_rule.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'backup_scope.dart' show personalEligible;
import 'backup_manifest.dart';
import 'archive_marks.dart';

export 'account_storage.dart' show serverRecordsEnabled;

part 'private_records.dart';
part 'locations_store.dart';
part 'visit_store.dart';
part 'clinic_book.dart';
part 'favorite_store.dart';
part 'recovery_store.dart';
part 'story_export.dart';
part 'migration_store.dart';
part 'archive_source.dart';
part 'stock_alarms.dart';
part 'warranty_store.dart';
part 'menu_store.dart';
part 'nutrition_store.dart';
part 'body_rest_store.dart';
part 'exercise_store.dart';
part 'personal_care_store.dart';
part 'wardrobe_store.dart';
part 'media_scan.dart';
part 'restore_store.dart';

class _Database extends GeneratedDatabase {
  _Database(super.executor);
  final changedStock = <String>{};
  @override
  int get schemaVersion => 18;
  Future<void> createUses() async {
    await customStatement(
      '''CREATE TABLE IF NOT EXISTS inventory_uses(
      id TEXT PRIMARY KEY NOT NULL,item TEXT NOT NULL REFERENCES inventory(id),
      batch TEXT REFERENCES inventory_batches(id),
      quantity INTEGER NOT NULL CHECK(quantity BETWEEN 1 AND 99999999),
      used_ms INTEGER NOT NULL,discarded INTEGER NOT NULL DEFAULT 0 CHECK(discarded IN (0,1)))''',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS uses_source ON inventory_uses(item,batch)',
    );
  }

  Future<void> createBatches() => customStatement(
    'CREATE TABLE IF NOT EXISTS inventory_batches(id TEXT PRIMARY KEY NOT NULL,item TEXT NOT NULL REFERENCES inventory(id),quantity INTEGER NOT NULL CHECK(quantity BETWEEN 1 AND 99999999),bought TEXT NOT NULL,cents INTEGER NOT NULL CHECK(cents BETWEEN 0 AND 9999999999),expires TEXT NOT NULL)',
  );
  Future<void> createInventory() async {
    await customStatement(
      'CREATE TABLE IF NOT EXISTS inventory(id TEXT PRIMARY KEY NOT NULL,name TEXT NOT NULL,location TEXT NOT NULL,quantity INTEGER NOT NULL CHECK(quantity BETWEEN 0 AND 99999999),unit TEXT NOT NULL,photo BLOB)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS inventory_mask(id INTEGER PRIMARY KEY CHECK(id=1),hidden INTEGER NOT NULL)',
    );
  }

  Future<void> createRetention() async {
    await customStatement(
      "CREATE TABLE IF NOT EXISTS policy_log(event TEXT NOT NULL, at_ms INTEGER NOT NULL)",
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS todo_bin(id TEXT PRIMARY KEY,days INTEGER NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS retention(kind TEXT PRIMARY KEY, days INTEGER NOT NULL, start TEXT NOT NULL)',
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS recorded(kind TEXT,id TEXT,day TEXT,PRIMARY KEY(kind,id))',
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS erased(kind TEXT,id TEXT,reason TEXT NOT NULL,PRIMARY KEY(kind,id))",
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS copies(id TEXT PRIMARY KEY,content BLOB NOT NULL)",
    );
    await customStatement(
      "CREATE TABLE IF NOT EXISTS derivatives(kind TEXT,id TEXT,search TEXT,preview BLOB,recommendation TEXT,copy_id TEXT)",
    );
    await customStatement(
      'CREATE TABLE IF NOT EXISTS life_out(id TEXT PRIMARY KEY,pending INTEGER NOT NULL,generation INTEGER NOT NULL DEFAULT 0)',
    );
    final columns = await customSelect('PRAGMA table_info(life_out)').get();
    if (!columns.any((column) => column.read<String>('name') == 'generation')) {
      await customStatement(
        'ALTER TABLE life_out ADD COLUMN generation INTEGER NOT NULL DEFAULT 0',
      );
    }
    for (final event in ['INSERT', 'UPDATE']) {
      // A merge must admit an owned record and its reference before its bytes.
      await customStatement(
        "CREATE TRIGGER IF NOT EXISTS live_copy_$event BEFORE $event ON copies WHEN NOT EXISTS (SELECT 1 FROM derivatives WHERE copy_id=new.id) BEGIN SELECT RAISE(ABORT,'orphan'); END",
      );
      await customStatement(
        "CREATE TRIGGER IF NOT EXISTS live_reference_$event BEFORE $event ON derivatives WHEN NOT ((new.kind='diary' AND EXISTS(SELECT 1 FROM diary WHERE id=new.id)) OR (new.kind='todos' AND EXISTS(SELECT 1 FROM todos WHERE id=new.id))) BEGIN SELECT RAISE(ABORT,'orphan'); END",
      );
      for (final table in ['derivatives', 'recorded', 'drafts', 'todo_bin']) {
        final match = switch (table) {
          'drafts' =>
            "new.id=CASE WHEN kind='todos' THEN 'todo:'||id ELSE id END",
          'todo_bin' => "kind='todos' AND id=new.id",
          _ => "kind=new.kind AND id=new.id",
        };
        await customStatement(
          "CREATE TRIGGER IF NOT EXISTS block_${table}_$event BEFORE $event ON $table WHEN EXISTS(SELECT 1 FROM erased WHERE $match) BEGIN SELECT RAISE(ABORT,'erased'); END",
        );
      }
    }
    for (final kind in ['diary', 'todos']) {
      for (final event in ['INSERT', 'UPDATE']) {
        await customStatement(
          "CREATE TRIGGER IF NOT EXISTS block_${kind}_$event BEFORE $event ON $kind WHEN EXISTS(SELECT 1 FROM erased WHERE kind='$kind' AND id=new.id) BEGIN SELECT RAISE(ABORT,'erased'); END",
        );
      }
      await customStatement(
        "CREATE TRIGGER IF NOT EXISTS stamp_$kind AFTER INSERT ON $kind BEGIN INSERT OR REPLACE INTO recorded VALUES('$kind',new.id,date('now','localtime')); END",
      );
    }
  }

  Future<void> addTrash() => customStatement(
    'ALTER TABLE todos ADD COLUMN deleted_ms INTEGER NOT NULL DEFAULT 0',
  );
  Future<void> addPast() => customStatement(
    "ALTER TABLE todos ADD COLUMN past TEXT NOT NULL DEFAULT ''",
  );
  Future<void> addMarks() async {
    for (final field in ['mine', 'peer']) {
      await customStatement(
        'ALTER TABLE todos ADD COLUMN $field INTEGER NOT NULL DEFAULT 0',
      );
    }
  }

  Future<void> addDue() => customStatement(
    'ALTER TABLE todos ADD COLUMN due_ms INTEGER NOT NULL DEFAULT 0',
  );
  Future<void> addAssignment() =>
      customStatement('ALTER TABLE todos ADD COLUMN assignment_state TEXT');
  Future<void> createTodos() => customStatement(
    'CREATE TABLE todos(id TEXT PRIMARY KEY NOT NULL, author TEXT NOT NULL, title TEXT NOT NULL, assignee TEXT)',
  );
  Future<void> createDrafts() => customStatement(
    'CREATE TABLE drafts(id TEXT PRIMARY KEY, body TEXT NOT NULL)',
  );
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (_, from, to) async {
      if (from < 2) await createDrafts();
      if (from < 3) await createTodos();
      if (from < 4) await addAssignment();
      if (from < 5) await addDue();
      if (from < 6) await addMarks();
      if (from < 7) await addPast();
      if (from < 8) await addTrash();
      await createRetention();
      // Trial schema 14 added life_out.generation, while dev schema 14
      // added inventory. Both sets of tables can be created idempotently.
      if (from <= 14) await createInventory();
      if (from < 15) await createBatches();
      if (from >= 14 && from < 16) {
        // Rebuild both tables together so the batch FK follows the new parent.
        await transaction(() async {
          await customStatement(
            'ALTER TABLE inventory_batches RENAME TO old_batches',
          );
          await customStatement(
            'ALTER TABLE inventory RENAME TO old_inventory',
          );
          await createInventory();
          await createBatches();
          await customStatement(
            'INSERT INTO inventory SELECT * FROM old_inventory ORDER BY rowid',
          );
          await customStatement(
            'INSERT INTO inventory_batches SELECT * FROM old_batches ORDER BY rowid',
          );
          await customStatement('DROP TABLE old_batches');
          await customStatement('DROP TABLE old_inventory');
        });
      }
      if (from == 16) {
        await customStatement(
          'ALTER TABLE inventory_uses ADD COLUMN discarded INTEGER NOT NULL DEFAULT 0 CHECK(discarded IN (0,1))',
        );
      }
      await createUses();
    },
    onCreate: (_) async {
      await customStatement(
        'CREATE TABLE diary(id TEXT PRIMARY KEY, author TEXT NOT NULL, payload TEXT NOT NULL)',
      );
      await createDrafts();
      await createTodos();
      await addAssignment();
      await addDue();
      await addMarks();
      await addPast();
      await addTrash();
      await createRetention();
      await createInventory();
      await createBatches();
      await createUses();
    },
  );
}

// Serialize key creation as well as opening and closing each account file.
typedef DiaryEdit = ({
  String id,
  int version,
  String text,
  bool Function() active,
});
Future<void> restoreDiary(
  String owner,
  Map<String, dynamic> row,
  Future<bool> Function() verify, {
  DateTime Function()? clock,
}) => _queued(owner, (db) async {
  if (row['author'] != owner || !await verify()) throw StateError('owner');
  final found = await db
      .customSelect(
        'SELECT payload FROM diary WHERE id=? AND author=?',
        variables: [Variable.withString(row['id']), Variable.withString(owner)],
      )
      .getSingleOrNull();
  if (found == null) throw StateError('missing');
  final data =
      jsonDecode(found.read<String>('payload')) as Map<String, dynamic>;
  if (data['author'] != owner ||
      data['trashedAt'] == null ||
      data['version'] != row['version'] ||
      !await verify() ||
      !(clock ?? DateTime.now)().isBefore(DateTime.parse(data['expiresAt']))) {
    throw StateError('stale');
  }
  data
    ..remove('recipients')
    ..remove('trashedAt')
    ..remove('expiresAt')
    ..['version'] = (data['version'] as int) + 1
    ..['backup'] = false;
  await db.customStatement(
    'UPDATE diary SET payload=? WHERE id=? AND author=?',
    [jsonEncode(data), row['id'], owner],
  );
  if (!await verify()) throw StateError('session');
});

Future<void>? _tail;
Future<List<Map<String, dynamic>>> diaryRows(
  String owner, {
  Map<String, dynamic>? append,
  bool Function()? appendActive,
  String? approval,
  String? recordId,
  DiaryEdit? edit,
  Map<String, dynamic>? changes,
  bool trash = false,
  int trashDays = 30,
  bool includeTrash = false,
  bool checkpoint = false,
}) {
  return _queued(owner, (db) async {
    if (edit != null) {
      final text = edit.text.trim();
      if (append != null || !edit.active() || text.runes.length > 500) {
        throw StateError('invalid edit');
      }
      final old = await db
          .customSelect(
            'SELECT payload FROM diary WHERE id=? AND author=?',
            variables: [
              Variable.withString(edit.id),
              Variable.withString(owner),
            ],
          )
          .getSingle();
      final payload =
          jsonDecode(old.read<String>('payload')) as Map<String, dynamic>;
      if (payload.containsKey('trashedAt') ||
          payload['author'] != owner ||
          !edit.active()) {
        throw StateError('stale');
      }
      if (!trash &&
          text.isEmpty &&
          !(serverRecordsEnabled &&
              recordAcceptsEmptyBody(
                payload['kind'] as String? ?? '日记',
                appointment: payload['date'] == true,
                media: payload['photo'] != null || payload['video'] != null,
              ))) {
        throw StateError('invalid edit');
      }
      if ((payload['version'] ?? 0) != edit.version) {
        if (trash || changes != null) throw StateError('changed');
        await db.customStatement('INSERT OR REPLACE INTO drafts VALUES (?,?)', [
          edit.id,
          text,
        ]);
      } else if (serverRecordsEnabled && trash && trashDays == 0) {
        await _remove(db, 'diary', edit.id, 'confirmed');
      } else {
        await db.customStatement('DELETE FROM drafts WHERE id=?', [edit.id]);
        if (trash) {
          if (![7, 30].contains(trashDays)) throw StateError("days");
          final now = DateTime.now().toUtc();
          await db.customStatement('UPDATE life_out SET pending=1 WHERE id=?', [
            edit.id,
          ]);
          payload.remove('approval');
          payload['trashedAt'] = now.toIso8601String();
          payload['expiresAt'] = now
              .add(Duration(days: trashDays))
              .toIso8601String();
          payload['backup'] = false;
        } else {
          payload['body'] = text;
          if (changes != null) {
            // A field edit cannot transfer ownership, change the audience,
            // replace a granted attachment or authorize a pending share.
            final allowed = {
              'occurredAt',
              if (payload['date'] == true)
                'place'
              else if ((payload['kind'] ?? '日记') == '日记')
                'title',
              if (payload['kind'] == '购物清单') 'shopping',
              if (payload['kind'] == '账目') 'cents',
              if (payload['kind'] == '健康') 'temperature',
              if (payload['kind'] == '日程') 'starts',
            };
            if (!serverRecordsEnabled || !allowed.containsAll(changes.keys)) {
              throw StateError('invalid field');
            }
            for (final field in changes.entries) {
              if (field.value == null) {
                payload.remove(field.key);
              } else {
                payload[field.key] = field.value;
              }
            }
            payload.remove('approval');
          }
        }
        payload.remove('textPending');
        payload['version'] = edit.version + 1;
        await db.customStatement(
          'UPDATE diary SET payload=? WHERE id=? AND author=?',
          [jsonEncode(payload), edit.id, owner],
        );
      }
    }
    if (append != null) {
      if (appendActive?.call() == false ||
          append.containsKey('id') ||
          append['author'] != owner) {
        throw StateError('author');
      }
      final story = const Uuid().v4();
      final clip = append.remove('_clip') as ClipViewer?;
      final staged = append.remove('_stagedClip') as StagedClip?;
      if (staged != null && clip == null) throw StateError('probe');
      if (clip != null) {
        if (append['kind'] != '时光日记' ||
            append['recipients'] != null ||
            (append['backup'] == true && append['journalFamily'] != null) ||
            append['photo'] != null) {
          throw StateError('private');
        }
        var size = 0, part = 0;
        var container = false;
        Stream<Uint8List> chunks() async* {
          while (staged == null || size < staged.size) {
            if (appendActive?.call() != true) throw StateError('session');
            final chunk = staged == null
                ? (await clipChannel.invokeMethod<Uint8List>('readVideo'))!
                : await staged._read(size, min(131072, staged.size - size));
            if (chunk.isEmpty) break;
            if (size == 0) {
              container =
                  chunk.length >= 12 &&
                  String.fromCharCodes(chunk, 4, 8) == 'ftyp';
            }
            size += chunk.length;
            if (size > clipLimit) throw PlatformException(code: 'size');
            await db.customStatement('INSERT INTO journal_clip VALUES(?,?,?)', [
              story,
              part++,
              chunk,
            ]);
            yield chunk;
          }
        }

        append['video'] = (await sha256.bind(chunks()).single).toString();
        append['videoBytes'] = size;
        if (!container) throw StateError('format');
      }
      await db.customStatement('INSERT INTO diary VALUES (?, ?, ?)', [
        story,
        owner,
        jsonEncode(append),
      ]);
      if (clip != null) {
        await _serveClip(db, story, append['videoBytes'], appendActive!, clip);
      }
    }
    final rows = await db
        .customSelect(
          'SELECT diary.id, payload, drafts.body AS draft FROM diary LEFT JOIN drafts USING(id) WHERE author=? '
          "${recordId == null ? '' : 'AND diary.id=? '}"
          "${approval == null ? '' : "AND json_extract(payload, '\$.approval')=? AND json_extract(payload, '\$.textPending')=1 "}"
          'ORDER BY diary.rowid DESC',
          variables: [
            Variable.withString(owner),
            if (recordId != null) Variable.withString(recordId),
            if (approval != null) Variable.withString(approval),
          ],
        )
        .get();
    if (appendActive?.call() == false || (edit != null && !edit.active())) {
      throw StateError("session");
    }
    final records = rows
        .map((row) {
          final entry =
              jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
          if (entry['author'] != owner) throw StateError('owner');
          return {
            ...entry,
            if (row.readNullable<String>('draft') case final String draft)
              'draft': draft,
            'id': row.read<String>('id'),
          };
        })
        .where((e) => includeTrash || !e.containsKey('trashedAt'))
        .toList();
    if (checkpoint) {
      for (final r in records.where((r) => personalEligible(owner, r))) {
        await _saveBaseline(owner, r);
      }
    }
    return records;
  });
}

String? todoTitle(String raw) {
  final s = raw.trim();
  if (!s.contains(RegExp(r'[^\s\u200b-\u200f\ufeff]')) ||
      s.contains(RegExp(r'[\x00-\x1f\x7f\u2028\u2029]')) ||
      s.characters.length > 120) {
    return null;
  }
  return s;
}

typedef TodoRow = ({
  String id,
  String title,
  String? state,
  int due,
  int mine,
  int peer,
  String past,
  int deletedMs,
  int trashDays,
});
// Diary ids are UUIDs. Namespace private todo drafts in the same account vault.
Future<Map<String, String>> todoDrafts(String owner) =>
    _queued(owner, (db) async {
      final rows = await db
          .customSelect("SELECT id,body FROM drafts WHERE id LIKE 'todo:%'")
          .get();
      return {
        for (final r in rows)
          r.read<String>('id').substring(5): r.read<String>('body'),
      };
    });

Future<void> editTitle(
  String owner,
  TodoRow row,
  String title,
  Future<bool> Function() verify, {
  int? dueMs,
  bool shared = false,
  bool confirmed = false,
}) => _queued(owner, (db) async {
  if (!await verify() || todoTitle(title) != title) {
    throw StateError('identity');
  }
  if (dueMs != null && (row.mine != 0 || row.peer != 0)) {
    throw StateError('completed');
  }
  final active = await db
      .customSelect(
        'SELECT 1 FROM todos WHERE author=? AND id=? AND deleted_ms=0',
        variables: [Variable.withString(owner), Variable.withString(row.id)],
      )
      .getSingleOrNull();
  if (active == null) throw StateError('deleted');
  final key = 'todo:${row.id}';
  if (confirmed) {
    await db.customStatement('DELETE FROM drafts WHERE id=? AND body=?', [
      key,
      title,
    ]);
    return;
  }
  await db.customStatement('INSERT OR REPLACE INTO drafts VALUES (?,?)', [
    key,
    title,
  ]);
  if (shared) return;
  // A full-page edit updates content and deadline together. Never move a
  // completed task or overwrite a deadline changed while the page was open.
  final count = await db.customUpdate(
    "UPDATE todos SET title=?${dueMs == null ? '' : ',due_ms=?'} "
    "WHERE deleted_ms=0 AND author=? AND id=? AND title=? "
    "AND (assignment_state IS NULL OR assignment_state LIKE 'draft:%') "
    "AND due_ms=? AND mine=? AND peer=?",
    variables: [
      Variable.withString(title),
      if (dueMs != null) Variable.withInt(dueMs),
      Variable.withString(owner),
      Variable.withString(row.id),
      Variable.withString(row.title),
      Variable.withInt(row.due),
      Variable.withInt(row.mine),
      Variable.withInt(row.peer),
    ],
  );
  if (count != 1) throw StateError('changed');
  await db.customStatement('DELETE FROM drafts WHERE id=?', [key]);
});

Future<void> reopenLocal(
  String owner,
  TodoRow row,
  int now,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  await db.customStatement(
    "UPDATE todos SET mine=0,past=? WHERE deleted_ms=0 AND author=? AND id=? AND mine=? AND mine<>0 AND peer=0 AND past=? AND (assignment_state IS NULL OR assignment_state LIKE 'draft:%')",
    ['${row.past}${row.mine},$now;', owner, row.id, row.mine, row.past],
  );
});
Future<void> markTodo(
  String owner,
  String id,
  int mine,
  Future<bool> Function() verify, {
  int? peer,
  String? expectedPast,
  int? syncedDue,
  String? syncedTitle,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  final filter = peer == null
      ? "(assignment_state IS NULL OR assignment_state LIKE 'draft:%') AND mine=0"
      : "assignment_state='sent'";
  await db.customStatement(
    'UPDATE todos SET title=COALESCE(?,title),mine=?,peer=?,due_ms=COALESCE(?,due_ms) WHERE deleted_ms=0 AND author=? AND id=? AND $filter AND past=COALESCE(?,past)',
    [syncedTitle, mine, peer ?? 0, syncedDue, owner, id, expectedPast],
  );
});
Future<void> todoDue(
  String owner,
  String id,
  int due,
  Future<bool> Function() verify, {
  bool synced = false,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  final filter = synced
      ? "assignment_state='sent'"
      : "(assignment_state IS NULL OR assignment_state LIKE 'draft:%')";
  final count = await db.customUpdate(
    'UPDATE todos SET due_ms=? WHERE deleted_ms=0 AND author=? AND id=? AND mine=0 AND peer=0 AND $filter',
    variables: [
      Variable.withInt(due),
      Variable.withString(owner),
      Variable.withString(id),
    ],
  );
  if (count != 1) throw StateError('assignment');
});
Future<void> todoState(
  String owner,
  String id,
  String? state,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  await db.customStatement(
    'UPDATE todos SET assignment_state=? WHERE deleted_ms=0 AND author=? AND id=? AND mine=0 AND peer=0',
    [state, owner, id],
  );
});
// Persist the choice before sending so a lost response cannot extend the window.
Future<void> rememberTrashDays(
  String owner,
  TodoRow row,
  int days,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (![7, 30].contains(days) || !await verify()) throw StateError('invalid');
  await db.customStatement(
    'INSERT OR REPLACE INTO todo_bin SELECT id,? FROM todos WHERE author=? AND id=? AND deleted_ms=0',
    [days, owner, row.id],
  );
});
Future<void> trashRow(
  String owner,
  TodoRow row,
  Future<bool> Function() verify, {
  int? remoteMs,
  int? days,
  bool permanent = false,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  if (days != null) {
    if (![7, 30].contains(days)) throw StateError("days");
    await db.customStatement('INSERT OR REPLACE INTO todo_bin VALUES(?,?)', [
      row.id,
      days,
    ]);
  }
  if (remoteMs == null &&
      row.state != null &&
      !row.state!.startsWith('draft:')) {
    throw StateError('shared');
  }
  await db.customStatement(
    'UPDATE todos SET deleted_ms=? WHERE author=? AND id=? AND deleted_ms=0 AND title=? AND assignment_state IS ? AND due_ms=? AND mine=? AND peer=? AND past=?',
    [
      remoteMs ?? DateTime.now().millisecondsSinceEpoch,
      owner,
      row.id,
      row.title,
      row.state,
      row.due,
      row.mine,
      row.peer,
      row.past,
    ],
  );
  if ((await db.customSelect('SELECT changes() AS n').getSingle()).read<int>(
        'n',
      ) !=
      1) {
    throw StateError('stale');
  }
  if (permanent) {
    await _remove(db, 'todos', row.id, 'permanent');
    if (!await verify()) throw StateError('identity');
  }
});

bool remoteTodo(TodoRow r) => r.state != null && !r.state!.startsWith('draft:');
int trashEnd(TodoRow r) =>
    r.deletedMs + Duration(days: r.trashDays).inMilliseconds;

Future<void> restoreTodo(
  String owner,
  TodoRow r,
  Future<bool> Function() verify, {
  int? receipt,
  DateTime Function()? clock,
}) => _queued(owner, (db) async {
  if (r.deletedMs <= 0 ||
      !await verify() ||
      remoteTodo(r) && receipt != r.deletedMs) {
    throw StateError('owner');
  }
  final next = remoteTodo(r) ? const Uuid().v4() : r.id;
  await db.customStatement(
    'UPDATE todos SET id=?,deleted_ms=0,assignment_state=NULL,peer=0 WHERE id=? AND author=? AND deleted_ms=? AND assignment_state IS ? AND deleted_ms+86400000*COALESCE((SELECT days FROM todo_bin WHERE id=todos.id),30)>?',
    [
      next,
      r.id,
      owner,
      r.deletedMs,
      r.state,
      (clock ?? DateTime.now)().millisecondsSinceEpoch,
    ],
  );
  if ((await db.customSelect('SELECT changes() AS n').getSingle()).read<int>(
        'n',
      ) !=
      1) {
    throw StateError('stale');
  }
  await db.customStatement('DELETE FROM todo_bin WHERE id=?', [r.id]);
  if (next != r.id) {
    await db.customStatement(
      "UPDATE recorded SET id=? WHERE kind='todos' AND id=?",
      [next, r.id],
    );
    await db.customStatement('UPDATE drafts SET id=? WHERE id=?', [
      'todo:$next',
      'todo:${r.id}',
    ]);
  }
  if (!await verify()) throw StateError('session');
});

// Recover a rotation even if its first response was lost before local storage.
Future<void> rememberTurn(
  String owner,
  String id,
  String title,
  int due,
  int mine,
  int peer,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('identity');
  await db.customStatement(
    "INSERT INTO todos(id,author,title,due_ms,mine,peer,assignment_state) VALUES(?,?,?,?,?,?,'sent') ON CONFLICT(id) DO NOTHING",
    [id, owner, title, due, mine, peer],
  );
});

Future<List<TodoRow>> todoRows(
  String owner, {
  bool trash = false,
  int dueMs = 0,
  String? append,
  Future<bool> Function()? verify,
}) => _queued(owner, (db) async {
  if (append != null) {
    final title = todoTitle(append);
    if (title == null || verify == null || !await verify()) {
      throw StateError('invalid todo');
    }
    await db.customStatement(
      'INSERT INTO todos(id,author,title,due_ms) VALUES(?,?,?,?)',
      [const Uuid().v4(), owner, title, dueMs],
    );
  }
  final rows = await db
      .customSelect(
        'SELECT id,title,assignment_state,due_ms,mine,peer,past,deleted_ms,COALESCE((SELECT days FROM todo_bin WHERE id=todos.id),30) AS days FROM todos WHERE deleted_ms${trash ? '>0' : '=0'} AND author=? ORDER BY rowid DESC',
        variables: [Variable.withString(owner)],
      )
      .get();
  return rows
      .map(
        (r) => (
          id: r.read<String>('id'),
          title: r.read<String>('title'),
          mine: r.read<int>('mine'),
          past: r.read<String>('past'),
          deletedMs: r.read<int>('deleted_ms'),
          trashDays: r.read<int>('days'),
          peer: r.read<int>('peer'),
          due: r.read<int>('due_ms'),
          state: r.readNullable<String>('assignment_state'),
        ),
      )
      .toList();
});

Future<T> _queued<T>(String owner, Future<T> Function(_Database) action) {
  final revision = IdentityRepository.sessionRevision.value;
  void verifySession() {
    if (serverRecordsEnabled &&
        revision != IdentityRepository.sessionRevision.value) {
      throw StateError('session changed');
    }
  }

  final task = (_tail ?? Future<void>.value()).then((_) async {
    verifySession();
    final result = await _access(owner, (db) async {
      verifySession();
      final value = await action(db);
      verifySession();
      return value;
    });
    verifySession();
    return result;
  });
  final tail = task.then<void>((_) {}, onError: (Object _) {});
  _tail = tail;
  // 队列清空后释放上一次存取所在的 Zone，下一次使用调用方的调度环境。
  tail.then((_) {
    if (identical(_tail, tail)) _tail = null;
  });
  return task;
}

// 仅单元测试可以创建独立的本机样本。不能指定已有目录或切换真实账号库的模式。
String? _fixtureDirectory;
@visibleForTesting
Directory createLocalRecordFixture() {
  final dir = Directory.systemTemp.createTempSync();
  assert(() {
    _fixtureDirectory = dir.path;
    return true;
  }());
  return dir;
}

Future<T> _access<T>(String owner, Future<T> Function(_Database) action) async {
  const vault = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final directory = await const MethodChannel('yangyang/epoch')
      .invokeMethod<String>('diaryDirectory');
  if (directory == null || directory.isEmpty) throw StateError('directory');
  final fixture = directory == _fixtureDirectory;
  final records = fixture ? null : await _AccountRecords.open(owner);
  if (serverRecordsEnabled && records == null && !fixture) {
    // 同步视频分块使用当前令牌派生的独立命名空间，退出时也需要清理。
    final token = await vault.read(key: IdentityRepository.sessionKey);
    if (token == null ||
        !owner.startsWith('${IdentityRepository.photoPrefix(token)}.video.')) {
      throw StateError('session changed');
    }
  }
  final name = 'diary-development-${sha256.convert(utf8.encode(owner))}';
  final file = File('$directory/$name.db');
  var secret = await vault.read(key: name);
  if (secret == null) {
    if (file.existsSync()) throw StateError('missing key');
    final random = Random.secure();
    secret = base64Encode(List.generate(32, (_) => random.nextInt(256)));
    await vault.write(key: name, value: secret);
  }
  if (!RegExp(r'^[A-Za-z0-9+/]{43}=$').hasMatch(secret)) {
    throw StateError('key');
  }
  final db = _Database(
    NativeDatabase(
      file,
      setup: (db) {
        db.execute("PRAGMA key = '$secret'");
        db.select("SELECT sqlite3mc_version()");
        db.execute('PRAGMA temp_store = MEMORY');
      },
    ),
  );
  try {
    final revision = IdentityRepository.sessionRevision.value;
    final committed = await db.transaction(() async {
      await db.customStatement(
        'CREATE TABLE IF NOT EXISTS journal_clip(story TEXT,part INTEGER,bytes BLOB NOT NULL,PRIMARY KEY(story,part)) WITHOUT ROWID',
      );
      await db.customStatement(
        'CREATE TRIGGER IF NOT EXISTS drop_clip AFTER DELETE ON diary BEGIN DELETE FROM journal_clip WHERE story=old.id; END',
      );
      // Keep only opaque identities outside the replaceable account database.
      // Verify the action before publishing new barriers. A failed commit after
      // publication is completed on the next open, never by restoring content.
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final event in PolicyEvent.values) {
        await db.customStatement(
          'DELETE FROM policy_log WHERE event=? AND at_ms<=?',
          [event.name, nowMs - event.ttl.inMilliseconds],
        );
      }
      final key = 'erased-$name';
      final saved = await vault.read(key: key);
      final barriers = saved == null
          ? <String>{}
          : (jsonDecode(saved) as List).cast<String>().toSet();
      Future<Set<String>> markers() async =>
          (await db.customSelect('SELECT kind,id FROM erased').get())
              .map((r) => "${r.data['kind']}:${r.data['id']}")
              .toSet();
      final existing = await markers();
      for (final item in barriers.difference(existing)) {
        final split = item.indexOf(':');
        final kind = item.substring(0, split);
        if (kind != 'diary' && kind != 'todos') throw StateError('marker');
        await _remove(db, kind, item.substring(split + 1), 'replay');
      }
      // A lost database must never roll back edit or trash decisions.
      await db.customStatement(
        'CREATE TEMP TABLE invalidated(id TEXT PRIMARY KEY)',
      );
      for (final op in ['UPDATE', 'DELETE']) {
        await db.customStatement(
          'CREATE TEMP TRIGGER invalidate_$op AFTER $op ON diary BEGIN INSERT OR IGNORE INTO invalidated VALUES(old.id); END',
        );
      }
      final before = await records?.prepare(db);
      await _sweep(db, owner, DateTime.now());
      final result = await action(db);
      if (records != null && before != null) {
        await records.save(db, before);
      }
      await _clearArchivedDerivatives(db, owner);
      for (final row
          in await db.customSelect('SELECT id FROM invalidated').get()) {
        await vault.delete(key: _baselineKey(owner, row.read<String>('id')));
      }
      final current = await markers();
      if (current.difference(barriers).isNotEmpty) {
        await vault.write(key: key, value: jsonEncode(current.toList()));
      }
      return result;
    });
    if (db.changedStock.isNotEmpty) {
      await _syncStock(db, owner, revision);
    }
    return committed;
  } finally {
    await db.close();
  }
}

// Preserve retained originals and independently referenced copies. Recommendation
// rows may come from an older package or predate a remote change.
Future<void> _clearArchivedDerivatives(_Database db, String owner) async {
  final ids = await db
      .customSelect(
        "SELECT DISTINCT id FROM derivatives WHERE kind='diary' AND (preview IS NOT NULL OR recommendation IS NOT NULL)",
      )
      .get();
  if (ids.isEmpty) return;
  final marks = ArchiveMarks(owner);
  await marks.load();
  for (final row in ids) {
    final id = row.read<String>('id');
    if (marks.contains(id)) {
      await db.customStatement(
        "UPDATE derivatives SET preview=NULL,recommendation=NULL WHERE kind='diary' AND id=?",
        [id],
      );
    }
  }
}

Future<void> refreshDerivatives(String owner) => _queued(owner, (_) async {});

typedef HomeSummary = ({
  int todayRecords,
  int todayTodos,
  List<({String id, String past, String title, int due})> todos,
  List<({String subject, bool date, String day})> recent,
});

Future<HomeSummary> serverHomeSummary(
  IdentityRepository repo,
  String owner,
  DateTime date,
) async {
  final start = DateTime(date.year, date.month, date.day);
  final end = DateTime(date.year, date.month, date.day + 1);
  final result = await repo.authenticatedOwner(
    owner,
    (api, token) => api.privateRecordOverview(
      RecordOverviewWindow(
        startMs: start.millisecondsSinceEpoch,
        endMs: end.millisecondsSinceEpoch,
      ),
      token,
    ),
  );
  return (
    todayRecords: 0,
    todayTodos: result.todayTasks,
    todos: [
      for (final task in result.tasks)
        (id: task.record, past: task.past, title: task.title, due: task.dueMs),
    ],
    recent: [
      for (final row in result.recent)
        if (DateTime.tryParse(row.when) case final DateTime recordedAt)
          (
            subject: row.subject,
            date: row.appointment,
            day: calendarDay(recordedAt.toLocal()),
          ),
    ],
  );
}

Future<void> migrateExistingAccountRecords(String owner) =>
    _queued(owner, (_) async {});

// 首页只展示两条记录的对象和日期，正文与草稿留在日记内。
Future<HomeSummary> homeSummary(
  String owner,
  DateTime now, {
  bool includeRecords = true,
}) => _queued(owner, (db) async {
  final start = DateTime(now.year, now.month, now.day);
  final end = DateTime(now.year, now.month, now.day + 1);
  final todos = await db
      .customSelect(
        'SELECT id,past,title,due_ms,count(*) OVER() AS total FROM todos WHERE author=? AND deleted_ms=0 AND mine=0 AND peer=0 '
        "AND (assignment_state IS NULL OR assignment_state LIKE 'draft:%') "
        'AND due_ms>=? AND due_ms<? ORDER BY due_ms, rowid LIMIT 3',
        variables: [
          Variable.withString(owner),
          Variable.withInt(start.millisecondsSinceEpoch),
          Variable.withInt(end.millisecondsSinceEpoch),
        ],
      )
      .get();
  const visible =
      "FROM diary WHERE json_type(payload,'\$.journalFamily') IS NULL AND author=? AND json_extract(payload,'\$.author')=? AND json_type(payload,'\$.trashedAt') IS NULL ";
  const stamp =
      "coalesce(json_extract(payload,'\$.occurredAt'),json_extract(payload,'\$.time'))";
  final marks = ArchiveMarks(owner);
  if (includeRecords) await marks.load();
  final today = start.toIso8601String().substring(0, 10);
  final recent = <QueryRow>[];
  int count = 0;
  if (includeRecords) {
    final args = [Variable.withString(owner), Variable.withString(owner)];
    final ids = await db
        .customSelect(
          'SELECT id $visible AND substr($stamp,1,10)=?',
          variables: [...args, Variable.withString(today)],
        )
        .get();
    count = ids.where((r) => !marks.contains(r.read<String>('id'))).length;
    int? cursor;
    while (recent.length < 2) {
      final batch = await db
          .customSelect(
            "SELECT rowid AS position,id,json_extract(payload,'\$.subject') AS subject,json_extract(payload,'\$.date') AS date,$stamp AS stamp $visible "
            "${cursor == null ? '' : 'AND rowid<?'} ORDER BY rowid DESC LIMIT 12",
            variables: [...args, if (cursor != null) Variable.withInt(cursor)],
          )
          .get();
      recent.addAll(
        batch
            .where((r) => !marks.contains(r.read<String>('id')))
            .take(2 - recent.length),
      );
      if (batch.length < 12) break;
      cursor = batch.last.read<int>('position');
    }
  }
  return (
    todayRecords: count,
    todayTodos: todos.isEmpty ? 0 : todos.first.read<int>('total'),
    todos: [
      for (final row in todos)
        (
          id: row.read<String>('id'),
          past: row.read<String>('past'),
          title: row.read<String>('title'),
          due: row.read<int>('due_ms'),
        ),
    ],
    recent: [
      for (final row in recent)
        (
          subject: row.readNullable<String>('subject') ?? '自己',
          date: row.readNullable<int>('date') == 1,
          day: DateTime.parse(row.read<String>('stamp'))
              .toLocal()
              .toIso8601String()
              .substring(0, 10),
        ),
    ],
  );
});

enum LocalKind { diary, todos }

String calendarDay(DateTime time) => time.toIso8601String().split('T').first;
String plannedDay(String start, String? recorded, int days) {
  final first = recorded != null && recorded.compareTo(start) > 0
      ? recorded
      : start;
  return calendarDay(
    DateTime.parse('${first}T00:00:00Z').add(Duration(days: days)),
  );
}

typedef Plan = ({int days, String start, String digest, List<String> items});
const periods = [7, 30, 90, 0];
// Preview and commit use the same serialized account store. A change invalidates consent.
Future<Plan> retention(
  String owner,
  LocalKind kind,
  Future<bool> Function() verify, {
  int? days,
  String? consent,
}) => _queued(owner, (db) async {
  if (!await verify() || days != null && !periods.contains(days)) {
    throw StateError('invalid');
  }
  final name = kind.name;
  final rule = await db
      .customSelect("SELECT days,start FROM retention WHERE kind='$name'")
      .getSingleOrNull();
  final old = rule?.read<int>('days') ?? 0;
  final next = days ?? old;
  final today = calendarDay(DateTime.now());
  final start = old == 0 ? today : rule!.read<String>('start');
  final diary = kind == LocalKind.diary;
  final rows = await db
      .customSelect(
        "SELECT t.*,r.day FROM $name t LEFT JOIN recorded r ON r.kind='$name' AND r.id=t.id WHERE t.author=? ORDER BY t.id",
        variables: [Variable.withString(owner)],
      )
      .get();
  final items = <String>[];
  for (final row in rows) {
    String title;
    if (diary) {
      final p = jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
      if (p['author'] != owner ||
          p['backup'] != false ||
          p.containsKey('recipients') ||
          p.containsKey('memberKey') ||
          p.containsKey('trashedAt')) {
        continue;
      }
      title = p['body'] as String;
    } else {
      if (row.data['deleted_ms'] != 0 ||
          row.data['assignment_state'] != null ||
          row.data['assignee'] != null ||
          row.data['peer'] != 0) {
        continue;
      }
      title = row.read<String>('title');
    }
    final date = plannedDay(start, row.readNullable<String>('day'), next);
    items.add('$title\n计划清理 ${date.compareTo(today) < 0 ? today : date}');
  }
  final digest = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            owner,
            name,
            old,
            next,
            start,
            today,
            for (final row in rows) row.data,
          ]),
        ),
      )
      .toString();
  if (!await verify()) throw StateError('session');
  if (consent != null) {
    if (days == null || digest != consent) throw StateError('changed');
    await db.customStatement('INSERT OR REPLACE INTO retention VALUES(?,?,?)', [
      name,
      next,
      start,
    ]);
    if (!await verify()) throw StateError('session');
  }
  return (
    days: next,
    start: start,
    digest: digest,
    items: next == 0 ? <String>[] : items,
  );
});

Future<void> _remove(
  _Database db,
  String kind,
  String id,
  String reason,
) async {
  if (kind == 'diary') {
    await db.customStatement('UPDATE life_out SET pending=1 WHERE id=?', [id]);
  }
  await db.customStatement('INSERT INTO erased VALUES(?,?,?)', [
    kind,
    id,
    reason,
  ]);
  await db.customStatement('DELETE FROM $kind WHERE id=?', [id]);
  await db.customStatement('DELETE FROM drafts WHERE id=?', [
    kind == 'todos' ? 'todo:$id' : id,
  ]);
  if (kind == 'todos') {
    await db.customStatement('DELETE FROM todo_bin WHERE id=?', [id]);
  }
  await db.customStatement('DELETE FROM recorded WHERE kind=? AND id=?', [
    kind,
    id,
  ]);
  await db.customStatement(
    'DELETE FROM copies WHERE id IN (SELECT copy_id FROM derivatives WHERE kind=? AND id=?) AND NOT EXISTS (SELECT 1 FROM derivatives WHERE copy_id=copies.id AND (kind<>? OR id<>?))',
    [kind, id, kind, id],
  );
  await db.customStatement('DELETE FROM derivatives WHERE kind=? AND id=?', [
    kind,
    id,
  ]);
}

Future<void> _sweep(_Database db, String owner, DateTime now) async {
  final rows = await db
      .customSelect(
        r'''SELECT id,'diary' kind,json_extract(payload,'$.expiresAt') expiry FROM diary WHERE author=? AND json_type(payload,'$.trashedAt') IS NOT NULL
  UNION ALL SELECT id,'todos',NULL FROM todos WHERE author=? AND deleted_ms>0 AND deleted_ms+86400000*COALESCE((SELECT days FROM todo_bin WHERE id=todos.id),30)<=?''',
        variables: [
          Variable.withString(owner),
          Variable.withString(owner),
          Variable.withInt(now.millisecondsSinceEpoch),
        ],
      )
      .get();
  for (final row in rows) {
    final kind = row.read<String>('kind');
    if (kind == 'diary') {
      final end = DateTime.tryParse(row.readNullable<String>('expiry') ?? '');
      if (end == null || now.isBefore(end)) continue;
    }
    await _remove(db, kind, row.read<String>('id'), 'expired');
  }
}

Future<void> eraseTrash(
  String owner,
  String id,
  String reason,
  Future<bool> Function() verify, {
  int? diaryVersion,
  TodoRow? todo,
  int? receipt,
}) => _queued(owner, (db) async {
  if (!['legal', 'withdraw', 'permanent'].contains(reason) || !await verify()) {
    throw StateError('owner');
  }
  final args = [Variable.withString(owner), Variable.withString(id)];
  if (todo != null) {
    if (todo.id != id ||
        todo.deletedMs <= 0 ||
        remoteTodo(todo) && receipt != todo.deletedMs) {
      throw StateError('receipt');
    }
    final row = await db
        .customSelect(
          'SELECT deleted_ms,assignment_state FROM todos WHERE author=? AND id=?',
          variables: args,
        )
        .getSingleOrNull();
    if (row == null ||
        row.data['deleted_ms'] != todo.deletedMs ||
        row.data['assignment_state'] != todo.state) {
      throw StateError('changed');
    }
  } else {
    final row = await db
        .customSelect(
          'SELECT payload FROM diary WHERE author=? AND id=?',
          variables: args,
        )
        .getSingleOrNull();
    if (row == null) throw StateError('missing');
    final data = jsonDecode(row.read<String>('payload'));
    if (data['author'] != owner ||
        data['trashedAt'] == null ||
        !DateTime.now().isBefore(DateTime.parse(data['expiresAt'])) ||
        diaryVersion == null ||
        data['version'] != diaryVersion) {
      throw StateError('changed');
    }
  }
  await _remove(db, todo == null ? 'diary' : 'todos', id, reason);
  if (!await verify()) throw StateError('revoked');
});

enum PolicyEvent {
  checked(Duration(days: 90)),
  cleared(Duration(days: 14));

  const PolicyEvent(this.ttl);
  final Duration ttl;
}

Future<int> managePreviewCache(
  String owner,
  Future<bool> Function() verify, {
  required bool clear,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final n =
      (await db
              .customSelect(
                'SELECT count(*) AS n FROM derivatives WHERE preview IS NOT NULL',
              )
              .getSingle())
          .read<int>('n');
  if (clear) {
    await db.customStatement(
      'UPDATE derivatives SET preview=NULL WHERE preview IS NOT NULL',
    );
  }
  for (final event in [PolicyEvent.checked, if (clear) PolicyEvent.cleared]) {
    await db.customStatement('INSERT INTO policy_log VALUES(?,?)', [
      event.name,
      DateTime.now().millisecondsSinceEpoch,
    ]);
  }
  if (!await verify()) throw StateError('session');
  return n;
});

// A delayed deletion may withdraw only the sharing round that was sent.
Future<Map<String, int>> _pendingStops(_Database db) async => {
  for (final row
      in await db
          .customSelect('SELECT id, generation FROM life_out WHERE pending=1')
          .get())
    row.read<String>('id'): row.read<int>('generation'),
};

Future<Map<String, int>> pendingLifeStops(String owner) =>
    _queued(owner, _pendingStops);

Future<List<String>> pendingLife(
  String owner, {
  String? complete,
  String? begin,
}) => _queued(owner, (db) async {
  if (begin != null) {
    final row = await db
        .customSelect(
          "SELECT payload FROM diary WHERE id=? AND author=?",
          variables: [Variable.withString(begin), Variable.withString(owner)],
        )
        .getSingle();
    final data = jsonDecode(row.read<String>('payload'));
    if (data['trashedAt'] != null || data['recipients'] == null) {
      throw StateError('deleted');
    }
    await db.customStatement(
      'INSERT INTO life_out(id, pending, generation) VALUES(?, 0, ?) '
      'ON CONFLICT(id) DO UPDATE SET generation=excluded.generation WHERE life_out.pending=0',
      [begin, data['shareGeneration'] ?? 0],
    );
  }
  if (complete != null) {
    await db.customStatement('DELETE FROM life_out WHERE id=? AND pending=1', [
      complete,
    ]);
  }
  return (await _pendingStops(db)).keys.toList();
});

void resetTextShare(Map<String, dynamic> data, int generation) {
  data
    ..remove('textPending')
    ..remove('approval')
    ..remove('textSharedVersion')
    ..remove('recipients')
    ..['shareGeneration'] = generation
    ..['textSharingStopped'] = true;
}

Future<void> rememberStoppedShare(
  String owner,
  String id,
  int generation,
  bool Function() active,
) => _queued(owner, (db) async {
  if (!active()) return;
  final stored = await db
      .customSelect(
        'SELECT payload FROM diary WHERE id=? AND author=?',
        variables: [Variable.withString(id), Variable.withString(owner)],
      )
      .getSingleOrNull();
  if (stored == null || !active()) return;
  final data =
      jsonDecode(stored.read<String>('payload')) as Map<String, dynamic>;
  // Another device may already have confirmed a new share since this stop.
  if ((data['shareGeneration'] ?? 0) >= generation) return;
  resetTextShare(data, generation);
  await db.customStatement(
    'UPDATE diary SET payload=? WHERE id=? AND author=?',
    [jsonEncode(data), id, owner],
  );
});

// Only a local intent. life_out separately tracks possible remote copies.
Future<void> markTextPending(
  String owner,
  Map<String, dynamic> row,
  bool pending, {
  String? approval,
  List<Map<String, dynamic>>? selection,
  int? restartGeneration,
  bool Function()? active,
}) => _queued(owner, (db) async {
  final id = row['id'] as String;
  final stored = await db
      .customSelect(
        'SELECT payload FROM diary WHERE id=? AND author=? AND NOT EXISTS (SELECT 1 FROM drafts WHERE drafts.id=diary.id)',
        variables: [Variable.withString(id), Variable.withString(owner)],
      )
      .getSingle();
  final data =
      jsonDecode(stored.read<String>('payload')) as Map<String, dynamic>;
  if (data['author'] != owner ||
      row['author'] != owner ||
      data['trashedAt'] != null ||
      data['shareGeneration'] != row['shareGeneration'] ||
      data['textSharingStopped'] != row['textSharingStopped'] ||
      (data['textSharingStopped'] == true && restartGeneration == null) ||
      data['version'] != row['version'] ||
      data['body'] != row['body'] ||
      active?.call() == false ||
      data['draft'] != null ||
      jsonEncode(data['memberKey']) != jsonEncode(row['memberKey']) ||
      data['journalFamily'] != row['journalFamily'] ||
      jsonEncode(data['recipients']) != jsonEncode(row['recipients'])) {
    throw StateError('changed');
  }
  if (selection != null &&
      jsonEncode(data) != jsonEncode({...row}..remove('id'))) {
    throw StateError('changed');
  }
  if (restartGeneration != null) {
    if (!pending ||
        selection == null ||
        restartGeneration <= 0 ||
        restartGeneration < (data['shareGeneration'] ?? 0)) {
      throw StateError('changed');
    }
    // Re-select from scratch. Journal and member restrictions still apply.
    resetTextShare(data, restartGeneration);
    data.remove('textSharingStopped');
  }
  if (selection != null) {
    if (!pending ||
        data['recipients'] != null ||
        selection.isEmpty ||
        !canShareIn(data, selection.first['family']) ||
        selection.any(
          (p) => p['family'] != selection.first['family'] || p['id'] == owner,
        )) {
      throw StateError('changed');
    }
    data['recipients'] = selection;
  }
  if ((data['recipients'] as List?)?.isNotEmpty != true) {
    throw StateError('changed');
  }
  if (pending) {
    data['textPending'] = true;
    data['approval'] = approval;
  } else {
    if (data['approval'] != row['approval']) throw StateError('changed');
    data.remove('approval');
    data.remove('textPending');
    data['textSharedVersion'] = data['version'] ?? 0;
  }
  await db.customStatement(
    'UPDATE diary SET payload=? WHERE id=? AND author=?',
    [jsonEncode(data), id, owner],
  );
});

Future<void> togglePurchase(
  String owner,
  Map<String, dynamic> snapshot,
  String item,
  bool Function() active,
) => _queued(owner, (db) async {
  final id = snapshot['id'] as String;
  final raw =
      (await db
              .customSelect(
                'SELECT payload FROM diary WHERE author=? AND id=?',
                variables: [
                  Variable.withString(owner),
                  Variable.withString(id),
                ],
              )
              .getSingle())
          .read<String>('payload');
  final row = jsonDecode(raw);
  if (!active() ||
      row['author'] != owner ||
      row['trashedAt'] != null ||
      row['version'] != snapshot['version'] ||
      row['shopping'][item] is! bool) {
    throw StateError('changed');
  }
  row['shopping'][item] = !row['shopping'][item];
  row['version'] = (row['version'] ?? 0) + 1;
  row.remove('textPending');
  await db.customStatement(
    'UPDATE diary SET payload=? WHERE id=? AND author=?',
    [jsonEncode(row), id, owner],
  );
});

class PendingStatus implements Exception {}

Future<Map<String, String>> statusQueue(
  String owner, {
  String? id,
  String? insert,
  String? discard,
  Future<bool> Function()? verify,
}) => _queued(owner, (db) async {
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS todo_status(id TEXT PRIMARY KEY, payload TEXT NOT NULL)',
  );
  if (id != null) {
    if (verify == null || !await verify()) throw StateError('identity');
    if (insert != null) {
      final added = await db.customUpdate(
        'INSERT OR IGNORE INTO todo_status VALUES (?,?)',
        variables: [Variable(id), Variable(insert)],
      );
      if (added == 0) throw PendingStatus();
    } else {
      await db.customStatement(
        'DELETE FROM todo_status WHERE id=? AND payload=?',
        [id, discard],
      );
    }
  }
  return {
    for (final r in await db.customSelect('SELECT * FROM todo_status').get())
      r.read<String>('id'): r.read<String>('payload'),
  };
});

// Authorization and occurrence receipts share the encrypted todo transaction.
Future<String> checkBirthday(
  String owner,
  Future<bool> Function() verify, {
  BirthdayRule? confirm,
  bool automatic = false,
  DateTime? clock,
  DateTime? expectedDue,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final row = await _birthday(db, owner);
  if (confirm == null && row == null) return '尚无持续授权';
  final rule =
      confirm ??
      (
        md: row!.read<String>('md'),
        days: row.read<int>('lead'),
        hour: row.read<int>('hour'),
        end: row.read<String>('expiry'),
      );
  if (!await verify()) throw StateError('session');
  final now = clock ?? DateTime.now();
  if (confirm == null &&
      (row!.data['paused'] == 1 || row.data['skip'] == dayCode(now))) {
    if (dayCode(nextBirthdayAlert(now, rule.md, rule.days, rule.hour)) ==
        dayCode(now)) {
      await _record(db, '生日 · 跳过 · 暂停或已取消', now);
    }
    return '已暂停或本日任务已取消';
  }
  final due = nextBirthdayAlert(now, rule.md, rule.days, rule.hour);
  if (expectedDue != null &&
      due.millisecondsSinceEpoch != expectedDue.millisecondsSinceEpoch) {
    throw StateError('stale preview');
  }
  if (!inTerm(now, rule.end) || !inTerm(due, rule.end)) {
    if (confirm == null) await _record(db, '生日 · 跳过 · 期限内无可执行提醒', now);
    return '期限内无可执行提醒';
  }
  final info =
      '每年 ${rule.md} 生日提前 ${rule.days} 天 · ${rule.hour} 时 · 至 ${rule.end}';
  if (automatic && confirm != null) {
    await db.customStatement('DELETE FROM birthday_control');
    await db.customStatement('UPDATE auto_tasks SET stopped=1');
    await _record(db, '生日 · 已保存持续授权', now);
    await db.customStatement(
      'INSERT OR REPLACE INTO birthday_rules VALUES(?,?,?,?,?)',
      [owner, rule.md, rule.days, rule.hour, rule.end],
    );
  }
  if ((automatic || confirm == null) && dayCode(now) != dayCode(due)) {
    if (!await verify()) throw StateError('session');
    return '持续授权中 · $info';
  }
  final event = birthdayReceipt(owner, rule, due);
  if (await db
          .customSelect(
            'SELECT event FROM birthday_receipts WHERE event=?',
            variables: [Variable.withString(event)],
          )
          .getSingleOrNull() !=
      null) {
    return '本次已创建 · $info';
  }
  final id = const Uuid().v4();
  if (confirm == null || automatic) {
    await db.customStatement('INSERT INTO auto_tasks VALUES(?,?,0)', [
      id,
      rule.end,
    ]);
    await _record(db, '生日 · 已创建个人提醒', now);
  }
  if (!await verify()) throw StateError('session');
  await db.customStatement('INSERT INTO birthday_receipts VALUES(?)', [event]);
  await db.customStatement(
    'INSERT INTO todos(id,author,title,due_ms) VALUES(?,?,?,?)',
    [id, owner, '${rule.md} 生日提前 ${rule.days} 天提醒', due.millisecondsSinceEpoch],
  );
  if (!await verify() ||
      (clock == null && dayCode(DateTime.now()) != dayCode(now))) {
    throw StateError('stale');
  }
  return '已创建个人提醒 · $info';
});

Future<QueryRow?> _birthday(_Database db, String owner) async {
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS birthday_control(paused INTEGER,skip TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS auto_tasks(id TEXT PRIMARY KEY,expiry TEXT,stopped INTEGER)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS auto_history(at_ms INTEGER,result TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS birthday_rules(owner TEXT PRIMARY KEY, md TEXT, lead INTEGER, hour INTEGER, expiry TEXT)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS birthday_receipts(event TEXT PRIMARY KEY)',
  );
  return await db
      .customSelect(
        'SELECT * FROM birthday_rules LEFT JOIN birthday_control ON 1=1 WHERE owner=?',
        variables: [Variable.withString(owner)],
      )
      .getSingleOrNull();
}

Future<void> _record(_Database db, String result, DateTime now) async {
  final last = await db
      .customSelect('SELECT * FROM auto_history ORDER BY rowid DESC LIMIT 1')
      .getSingleOrNull();
  if (last?.data['result'] == result &&
      dayCode(DateTime.fromMillisecondsSinceEpoch(last!.read<int>('at_ms'))) ==
          dayCode(now)) {
    return;
  }
  await db.customStatement('INSERT INTO auto_history VALUES(?,?)', [
    now.millisecondsSinceEpoch,
    result,
  ]);
}

Future<Set<String>> stoppedTasks(String owner) => _queued(owner, (db) async {
  await _birthday(db, owner);
  return (await db
          .customSelect(
            'SELECT id FROM auto_tasks WHERE stopped=1 OR expiry<?',
            variables: [Variable.withString(dayCode(DateTime.now()))],
          )
          .get())
      .map((r) => r.read<String>('id'))
      .toSet();
});
Future<({String? info, bool paused, List<String> history})> automationStatus(
  String owner,
  Future<bool> Function() verify, {
  String? action,
}) => _queued(owner, (db) async {
  var row = await _birthday(db, owner);
  if (action != null && row != null) {
    await db.customStatement('DELETE FROM birthday_control');
    if (action == '删除') {
      await db.customStatement('DELETE FROM birthday_rules WHERE owner=?', [
        owner,
      ]);
    } else {
      await db.customStatement('INSERT INTO birthday_control VALUES(?,?)', [
        action == '恢复' ? 0 : 1,
        dayCode(DateTime.now()),
      ]);
    }
    await db.customStatement('UPDATE auto_tasks SET stopped=1');
    await _record(db, '生日 · 已$action · 旧任务跳过', DateTime.now());
    row = await _birthday(db, owner);
  }
  final history = await db
      .customSelect('SELECT * FROM auto_history ORDER BY rowid DESC LIMIT 100')
      .get();
  if (!await verify()) throw StateError('session');
  return (
    info: row == null
        ? null
        : "生日 ${row.data['md']} · 提前 ${row.data['lead']} 天 ${row.data['hour']} 时 · 至 ${row.data['expiry']}",
    paused: row?.data['paused'] == 1,
    history: [
      for (final r in history)
        "${DateTime.fromMillisecondsSinceEpoch(r.read<int>('at_ms')).toString().substring(0, 16)} ${r.data['result']}",
    ],
  );
});

Future<void> setJournalPeople(
  String owner,
  Map<String, dynamic> story,
  String family,
  Map<String, String> people,
  bool Function() active,
) => _queued(owner, (db) async {
  final id = story['id'] as String;
  final result = await db
      .customSelect(
        'SELECT payload FROM diary WHERE author=? AND id=?',
        variables: [Variable.withString(owner), Variable.withString(id)],
      )
      .getSingle();
  final row =
      jsonDecode(result.read<String>('payload')) as Map<String, dynamic>;
  if (!active() ||
      row['author'] != owner ||
      !canTagInFamily(row, family) ||
      row.containsKey('trashedAt') ||
      row['peopleRevision'] != story['peopleRevision'] ||
      row['version'] != story['version'] ||
      people.keys.any((p) => !p.startsWith('member:$family:'))) {
    throw StateError('stale');
  }
  row['journalFamily'] = family;
  row['journalPeople'] = people;
  row['peopleRevision'] = (row['peopleRevision'] ?? 0) + 1;
  await db.customStatement(
    'UPDATE diary SET payload=? WHERE author=? AND id=?',
    [jsonEncode(row), owner, id],
  );
  if (!active()) throw StateError('session');
});

const clipChannel = MethodChannel('yangyang/reminders');
const clipLimit = 50 * 1024 * 1024;
typedef ClipViewer = Future<void> Function(Uri url);

const journalMediaLimit = 9;

sealed class JournalMedia {}

final class PickedPhoto extends JournalMedia {
  PickedPhoto(this.bytes);
  final Uint8List bytes;
}

Future<List<JournalMedia>> pickJournalMedia({
  int limit = journalMediaLimit,
}) async {
  if (limit <= 0) return [];
  final count = min(limit, journalMediaLimit);
  final items = await clipChannel.invokeListMethod<Object?>(
    'pickJournalMedia',
    count,
  );
  if (items == null) return [];
  const invalid = FormatException('请重新选择照片或视频');
  final ids = <String>{};
  try {
    if (items.length > count) throw invalid;
    return items.map<JournalMedia>((item) {
      if (item is Uint8List) return PickedPhoto(item);
      if (item case {'id': final String id, 'size': final int size}) {
        if (id.isEmpty || !ids.add(id) || size < 12) throw invalid;
        if (size > clipLimit) throw PlatformException(code: 'size');
        return StagedClip._(id, size);
      }
      throw invalid;
    }).toList();
  } catch (_) {
    // The native picker has handed over the whole batch, even entries after
    // a malformed one. Release each handle once if we can't accept the batch.
    for (final item in items) {
      if (item case {'id': final String id} when id.isNotEmpty) ids.add(id);
    }
    await Future.wait(
      ids.map((id) => clipChannel.invokeMethod<void>('closeStagedVideo', id)),
    );
    rethrow;
  }
}

/// A picker handle, never a database row. Explicit offsets keep a seek or
/// failed save from consuming the next preview or save attempt.
final class StagedClip extends JournalMedia {
  StagedClip._(this._id, this.size);
  final String _id;
  final int size;
  bool _closed = false;

  Future<Uint8List> _read(int offset, int length) async {
    if (_closed) throw StateError('closed');
    final bytes = await clipChannel.invokeMethod<Uint8List>('readStagedVideo', {
      'id': _id,
      'offset': offset,
      'length': length,
    });
    if (_closed || bytes == null || bytes.length != length) {
      throw StateError('read');
    }
    return bytes;
  }

  Future<void> preview(ClipViewer view, bool Function() active) async {
    if (_closed || !active()) throw StateError('closed');
    await _serveClip(
      null,
      '',
      size,
      () => !_closed && active(),
      view,
      readRange: _read,
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await clipChannel.invokeMethod<void>('closeStagedVideo', _id);
  }
}

Future<void> serveSharedClip(
  Uint8List bytes,
  bool Function() active,
  ClipViewer view,
) async {
  if (bytes.isEmpty || bytes.length > clipLimit) throw const FormatException();
  await _serveClip(
    null,
    '',
    bytes.length,
    active,
    view,
    readRange: (start, length) async =>
        Uint8List.sublistView(bytes, start, start + length),
  );
}

Future<void> readClip(
  String owner,
  String story,
  bool Function() active,
  ClipViewer view,
) async {
  final size = await _queued(owner, (db) async {
    final row = await db
        .customSelect(
          "SELECT payload FROM diary WHERE id=? AND author=?",
          variables: [Variable.withString(story), Variable.withString(owner)],
        )
        .getSingle();
    final data = jsonDecode(row.read<String>('payload'));
    if (data['trashedAt'] != null || data['video'] == null) {
      throw StateError('unavailable');
    }
    return data['videoBytes'] as int;
  });
  await _serveClip(null, story, size, active, view, owner: owner);
}

// Only the current controller receives the single-session random URL.
Future<void> _serveClip(
  _Database? source,
  String story,
  int size,
  bool Function() active,
  ClipViewer view, {
  String? owner,
  bool synced = false,
  Uint8List? remote,
  Future<Uint8List> Function(int offset, int length)? readRange,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final path = '/${const Uuid().v4()}.mp4';
  var open = true;
  server.listen((request) async {
    final response = request.response;
    try {
      if (!open ||
          !active() ||
          request.uri.path != path ||
          !['GET', 'HEAD'].contains(request.method)) {
        response.statusCode = 404;
        return;
      }
      final range = request.headers.value('range');
      final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
      final start = int.tryParse(match?[1] ?? '') ?? 0;
      final end = min(size - 1, int.tryParse(match?[2] ?? '') ?? size - 1);
      if (start > end) {
        response.statusCode = 416;
        return;
      }
      response.headers.set('Accept-Ranges', 'bytes');
      response.headers.set('Cache-Control', 'no-store');
      response.headers.contentType = ContentType('video', 'mp4');
      if (match != null) {
        response.statusCode = 206;
        response.headers.set('Content-Range', 'bytes $start-$end/$size');
      }
      response.contentLength = end - start + 1;
      if (request.method == 'HEAD') return;
      if (remote != null) {
        for (var at = start; at <= end && open && active(); at += 131072) {
          response.add(
            Uint8List.sublistView(remote, at, min(end + 1, at + 131072)),
          );
          await response.flush();
        }
        return;
      }
      for (var offset = start; offset <= end && open && active();) {
        if (readRange != null) {
          final bytes = await readRange(offset, min(131072, end - offset + 1));
          if (!open || !active()) return;
          response.add(bytes);
          await response.flush();
          offset += bytes.length;
          continue;
        }
        Future<List<QueryRow>> fetch(_Database db) => db
            .customSelect(
              synced
                  ? "SELECT part,bytes FROM journal_clip WHERE story=? AND part BETWEEN ? AND ? ORDER BY part"
                  : "SELECT part,bytes FROM journal_clip JOIN diary ON diary.id=story WHERE story=? AND part BETWEEN ? AND ? AND json_extract(payload, '\$.trashedAt') IS NULL ORDER BY part",
              variables: [
                Variable.withString(story),
                Variable.withInt(offset ~/ 131072),
                Variable.withInt(min(end ~/ 131072, offset ~/ 131072 + 15)),
              ],
            )
            .get();
        final batch = source != null
            ? await fetch(source)
            : await _queued(owner!, fetch);
        if (batch.isEmpty) break;
        for (final part in batch) {
          if (part.read<int>('part') != offset ~/ 131072) {
            throw StateError('missing');
          }
          final bytes = part.read<Uint8List>('bytes');
          final from = offset % 131072;
          final n = min(bytes.length - from, end - offset + 1);
          if (!open || !active() || n <= 0) return;
          response.add(Uint8List.sublistView(bytes, from, from + n));
          await response.flush();
          offset += n;
        }
      }
    } catch (_) {
      /* Player seeks cancel outstanding range requests. */
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  });
  try {
    if (!active()) throw StateError('session');
    await view(Uri.http('127.0.0.1:${server.port}', path));
  } finally {
    open = false;
    await server.close(force: true);
  }
}

// Separate encrypted database per session and family. Never a diary/export row.
Future<void> pruneVideos(String key, Set<String> keep) => _queued(key, (
  db,
) async {
  for (final row
      in await db
          .customSelect('SELECT DISTINCT story FROM journal_clip')
          .get()) {
    final id = row.read<String>('story');
    if (!keep.contains(id)) {
      await db.customStatement('DELETE FROM journal_clip WHERE story=?', [id]);
    }
  }
});

Future<void> receiveVideo(
  String key,
  String id,
  int size,
  String digest,
  bool Function() active,
  Future<Uint8List> Function(int) fetch,
  Future<void> Function() confirm,
  ClipViewer probe,
) => _queued(key, (db) async {
  if (size <= 0 || size > clipLimit) throw const FormatException();
  await db.customStatement('DELETE FROM journal_clip WHERE story=?', [id]);
  Stream<Uint8List> parts() async* {
    for (int i = 0; i * 131072 < size; i++) {
      if (!active()) throw StateError('inactive');
      final bytes = await fetch(i);
      if (bytes.length != min(131072, size - i * 131072) || !active()) {
        throw const FormatException();
      }
      await db.customStatement('INSERT INTO journal_clip VALUES (?,?,?)', [
        id,
        i,
        bytes,
      ]);
      yield bytes;
    }
  }

  if ((await sha256.bind(parts()).single).toString() != digest) {
    throw const FormatException();
  }
  await _serveClip(db, id, size, active, probe, synced: true);
  await confirm();
  if (!active()) throw StateError('inactive');
});

Future<void> playSynced(
  String key,
  String id,
  int size,
  String digest,
  bool Function() active,
  ClipViewer view,
) async {
  await _queued(key, (db) async {
    Stream<Uint8List> parts() async* {
      for (int i = 0; i * 131072 < size; i++) {
        if (!active()) throw StateError('inactive');
        final part = await db
            .customSelect(
              'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
              variables: [Variable.withString(id), Variable.withInt(i)],
            )
            .getSingle();
        final bytes = part.read<Uint8List>('bytes');
        if (bytes.length != min(131072, size - i * 131072)) {
          throw const FormatException();
        }
        yield bytes;
      }
    }

    if (size <= 0 ||
        size > clipLimit ||
        (await sha256.bind(parts()).single).toString() != digest) {
      throw const FormatException();
    }
  });
  if (active()) {
    await _serveClip(null, id, size, active, view, owner: key, synced: true);
  }
}

@visibleForTesting
Future<int> syncedBlockCount(String key) => _queued(
  key,
  (db) async =>
      (await db
              .customSelect('SELECT count(*) AS n FROM journal_clip')
              .getSingle())
          .read<int>('n'),
);

Future<void> backupClip(
  String owner,
  Map<String, dynamic> row,
  EmitBytes emit,
) => _queued(owner, (db) => _checkClip(db, row, emit));

class MissingClipPart extends FormatException {
  const MissingClipPart();
}

Future<void> _checkClip(
  _Database db,
  Map<String, dynamic> row,
  EmitBytes emit,
) async {
  final expected = row['videoBytes'];
  if (expected is! int || expected < 12 || expected > clipLimit) {
    throw const FormatException();
  }
  int size = 0;
  Stream<List<int>> chunks() async* {
    for (int part = 0; size < expected; part++) {
      final chunk = await db
          .customSelect(
            'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
            variables: [Variable.withString(row['id']), Variable.withInt(part)],
          )
          .getSingleOrNull();
      final data = chunk?.read<Uint8List>('bytes');
      if (data == null) throw const MissingClipPart();
      if (data.isEmpty || size + data.length > expected) {
        throw const FormatException();
      }
      size += data.length;
      yield data;
    }
  }

  // Split at multiples of three so only the final fragment has padding.
  var tail = Uint8List(0);
  final digest = await sha256
      .bind(
        chunks().asyncMap((data) async {
          final joined = Uint8List(tail.length + data.length)
            ..setAll(0, tail)
            ..setAll(tail.length, data);
          final end = joined.length - joined.length % 3;
          if (end > 0) {
            await emit(
              ascii.encode(base64Encode(Uint8List.sublistView(joined, 0, end))),
            );
          }
          tail = joined.sublist(end);
          return data;
        }),
      )
      .single;
  if (digest.toString() != row['video']) throw const FormatException();
  if (tail.isNotEmpty) await emit(ascii.encode(base64Encode(tail)));
}

// Strip originals and recipient details in SQLite before crossing into Dart.
Future<List<Map<String, dynamic>>> timelineRows(String owner) =>
    _queued(owner, (db) async {
      final rows = await db
          .customSelect(
            """
 SELECT id, json_extract(payload,'\$.author') AS author,
 json_extract(payload,'\$.memberKey') AS memberKey,
 json_extract(payload,'\$.subject') AS subject,
 json_extract(payload,'\$.journalFamily') AS journalFamily,
 json_extract(payload,'\$.journalPeople') AS tags,
 json_extract(payload,'\$.kind') AS kind,
 json_extract(payload,'\$.time') AS time,
 json_extract(payload,'\$.occurredAt') AS occurredAt,
 json_extract(payload,'\$.starts') AS starts,
 json_extract(payload,'\$.temperature') AS temperature,
 json_extract(payload,'\$.title') AS title,
 json_extract(payload,'\$.date') AS date,
 substr(json_extract(payload,'\$.body'),1,100) AS body,
 json_type(payload,'\$.photo') AS photo,
 json_type(payload,'\$.video') AS video
 FROM diary WHERE author=? AND json_type(payload,'\$.trashedAt') IS NULL
 """,
            variables: [Variable.withString(owner)],
          )
          .get();
      return rows
          .map(
            (r) => {
              ...r.data,
              if (r.data['tags'] case final String tags)
                'journalPeople': jsonDecode(tags),
            },
          )
          .toList();
    });

// Release the account queue between chunks so revocations can take effect.
Future<void> sendNasClip(
  String owner,
  Map<String, dynamic> row,
  EmitBytes emit,
) async {
  var sent = 0;
  for (int part = 0; sent < row['videoBytes']; part++) {
    final data = await _queued(owner, (db) async {
      final result = await db
          .customSelect(
            'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
            variables: [Variable.withString(row['id']), Variable.withInt(part)],
          )
          .getSingle();
      return result.read<Uint8List>('bytes');
    });
    sent += data.length;
    if (data.isEmpty || sent > row['videoBytes']) throw const FormatException();
    await emit(data);
  }
}

Future<bool> nasEligible(String owner, Map<String, dynamic> row) async =>
    (await diaryRows(owner, recordId: row['id'])).any(
      (r) =>
          personalEligible(owner, r) &&
          r['version'] == row['version'] &&
          r['photo'] == row['photo'] &&
          r['photoHash'] == row['photoHash'] &&
          r['video'] == row['video'] &&
          r['videoBytes'] == row['videoBytes'],
    );

Future<void> _consume(
  _Database db,
  StockUse use,
  bool returning, {
  bool adjust = true,
}) async {
  if (returning && (use.discard || use.batch == null)) {
    throw ArgumentError('return batch');
  }
  if (use.id.trim().isEmpty || use.quantity < 1 || use.quantity > 99999999) {
    throw ArgumentError('use');
  }
  final old = await db
      .customSelect(
        'SELECT * FROM inventory_uses WHERE id=?',
        variables: [Variable.withString(use.id)],
      )
      .getSingleOrNull();
  if (old != null) {
    final returned = await db
        .customSelect(
          'SELECT id FROM stock_returns WHERE id=?',
          variables: [Variable.withString(use.id)],
        )
        .getSingleOrNull();
    if (returning != (returned != null) ||
        old.data['discarded'] != (use.discard ? 1 : 0) ||
        old.data['item'] != use.item ||
        old.data['batch'] != use.batch ||
        old.data['quantity'] != use.quantity) {
      throw StateError('use conflict');
    }
    return;
  }
  // The total already includes all deductions. Subtract only live batch stock.
  await _unitTables(db);
  final source = use.batch == null
      ? 'quantity - COALESCE((SELECT SUM(remaining) FROM unit_stock WHERE item=inventory.id),0)'
      : '(SELECT remaining-reserved FROM unit_stock WHERE item=inventory.id AND id=?)';
  final changed = await db.customUpdate(
    'UPDATE inventory SET quantity=quantity-? WHERE id=? AND ($source)>=?',
    variables: [
      Variable.withInt(use.quantity),
      Variable.withString(use.item),
      if (use.batch != null) Variable.withString(use.batch!),
      Variable.withInt(use.quantity),
    ],
  );
  if (changed != 1) throw StateError('stock');
  if (use.batch != null) {
    db.changedStock.add(use.batch!);
    await db.customStatement(
      "UPDATE stock_openings SET closed=? WHERE id IN (SELECT id FROM stock_openings WHERE batch=? AND closed=0 AND id NOT IN (SELECT opening FROM stock_units WHERE opening IS NOT NULL AND state IN ('在家','借出')) ORDER BY rowid LIMIT ?)",
      [
        use.discard || returning ? 1 : DateTime.now().millisecondsSinceEpoch,
        use.batch,
        use.quantity,
      ],
    );
  }
  if (adjust) await _adjustPlaces(db, use.item, -use.quantity);
  await db.customStatement('INSERT INTO inventory_uses VALUES(?,?,?,?,?,?)', [
    use.id,
    use.item,
    use.batch,
    use.quantity,
    DateTime.now().millisecondsSinceEpoch,
    use.discard ? 1 : 0,
  ]);
}

// Keep an invitation bound to its original member even if the reply is lost.
Future<void> transitionRestock(
  String owner,
  TodoRow row,
  Future<bool> Function() verify, {
  String? recipient,
  bool withdrawn = false,
  int? completed,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final parts = row.state!.split(':');
  final count = int.parse(parts[1]);
  final sending = parts.first == 'handoff';
  final actions = [withdrawn, recipient != null, completed != null];
  if (actions.where((v) => v).length != 1 ||
      (completed != null && completed <= 0) ||
      (withdrawn && !sending) ||
      (completed != null && sending) ||
      (recipient != null && sending && parts.last != recipient) ||
      (!sending && parts.first != 'restock')) {
    throw StateError('state');
  }
  final next = withdrawn ? const Uuid().v4() : row.id;
  final state = recipient == null
      ? 'restock:$count'
      : 'handoff:$count:$recipient';
  final changed = await db.customUpdate(
    'UPDATE todos SET id=?,assignment_state=?,mine=? WHERE author=? AND id=? AND assignment_state=? AND deleted_ms=0 AND mine=0 AND peer=0',
    variables: [
      Variable.withString(next),
      Variable.withString(state),
      Variable.withInt(completed ?? 0),
      Variable.withString(owner),
      Variable.withString(row.id),
      Variable.withString(row.state!),
    ],
  );
  if (changed != 1) throw StateError('changed');
  if (withdrawn) {
    await db.customStatement(
      'UPDATE stock_rules SET proposal=? WHERE proposal=?',
      [next, row.id],
    );
  }
  if (!await verify()) throw StateError('session');
});

// Only a definitive rejection of the first send can release this reservation.
// A failed retry cannot establish what happened to the earlier request.
Future<void> rejectFirstHandoff(
  String owner,
  TodoRow row,
  String member,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify() || !row.state!.startsWith('restock:')) {
    throw StateError('session');
  }
  final pending = 'handoff:${row.state!.split(':')[1]}:$member';
  await db.customStatement(
    'UPDATE todos SET assignment_state=? WHERE author=? AND id=? AND assignment_state=? AND mine=0 AND peer=0 AND deleted_ms=0',
    [row.state, owner, row.id, pending],
  );
  if (!await verify()) throw StateError('session');
});

typedef RestockDraft = ({
  String proposal,
  int floor,
  int quantity,
  int count,
  String batches,
});
String restockBatches(List batches) => jsonEncode([
  for (final b in batches)
    [
      b['id'],
      b['remaining'],
      if ((b['expiryRevision'] ?? 0) > 0) b['expiryRevision'],
    ],
]);

Future<({bool hidden, List<Map<String, dynamic>> items})> localInventory(
  String owner,
  Future<bool> Function() verify, {
  UnitEdit? unitEdit,
  StockLimits? limits,
  BatchChange? change,
  RestockDraft? draft,
  DurableCost? cost,
  String? renew,
  ({String item, int floor})? reminder,
  StockUse? use,
  bool returning = false,
  StockBatch? batch,
  bool? mask,
  bool omitPhotos = false,
  String? reminderKey,
  Map<String, dynamic>? add,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement('''CREATE TABLE IF NOT EXISTS durable_costs(
item TEXT NOT NULL REFERENCES inventory(id), source TEXT NOT NULL,
repair INTEGER NOT NULL,resale INTEGER NOT NULL,times INTEGER NOT NULL,
revision INTEGER NOT NULL, PRIMARY KEY(item,source))''');
  await _unitTables(db);
  if (cost != null) {
    if ([add, batch, use, mask, reminder, renew].any((v) => v != null) ||
        cost.times < 0 ||
        cost.times > 99999999 ||
        [cost.repair, cost.resale].any((n) => n < 0 || n > 9999999999)) {
      throw ArgumentError('cost');
    }
    final source = await db
        .customSelect(
          '''SELECT id FROM inventory WHERE id=? AND
(EXISTS(SELECT 1 FROM inventory_batches WHERE item=inventory.id AND id=?)
OR (?='' AND quantity + (SELECT count(*) FROM stock_units WHERE item=inventory.id AND state='转赠') + COALESCE((SELECT SUM(quantity) FROM inventory_uses WHERE item=inventory.id),0)
> COALESCE((SELECT SUM(quantity) FROM inventory_batches WHERE item=inventory.id),0)))''',
          variables: [
            for (final v in [cost.item, cost.source, cost.source])
              Variable.withString(v),
          ],
        )
        .getSingleOrNull();
    if (source == null) throw StateError('source');
    final old = await db
        .customSelect(
          'SELECT * FROM durable_costs WHERE item=? AND source=?',
          variables: [
            Variable.withString(cost.item),
            Variable.withString(cost.source),
          ],
        )
        .getSingleOrNull();
    final revision = old?.read<int>('revision') ?? 0;
    if (revision == cost.revision) {
      await db.customStatement(
        'INSERT OR REPLACE INTO durable_costs VALUES(?,?,?,?,?,?)',
        [
          cost.item,
          cost.source,
          cost.repair,
          cost.resale,
          cost.times,
          revision + 1,
        ],
      );
    } else if (old == null ||
        revision != cost.revision + 1 ||
        old.data['times'] != cost.times ||
        old.data['repair'] != cost.repair ||
        old.data['resale'] != cost.resale) {
      throw StateError('cost conflict');
    }
  }
  final costs = <String, Map<String, Map<String, dynamic>>>{};
  for (final r in await db.customSelect('SELECT * FROM durable_costs').get()) {
    (costs[r.read<String>('item')] ??= {})[r.read<String>('source')] = r.data;
  }
  if (add != null && (add['quantity'] as int) < 1) {
    throw ArgumentError('quantity');
  }
  await db.customStatement(
    "CREATE TABLE IF NOT EXISTS stock_returns(id TEXT PRIMARY KEY)",
  );
  if (use != null) {
    if (batch != null || add != null || mask != null) {
      throw ArgumentError('mixed action');
    }
    await _consume(db, use, returning);
    if (returning) {
      await db.customStatement(
        'INSERT OR IGNORE INTO stock_returns VALUES(?)',
        [use.id],
      );
    }
  }
  if (mask != null) {
    await db.customStatement(
      'INSERT OR REPLACE INTO inventory_mask VALUES(1,?)',
      [mask ? 1 : 0],
    );
  }
  if (batch != null &&
      (batch.id.trim().isEmpty ||
          batch.item.trim().isEmpty ||
          !validPurchase(batch.bought, batch.expires, DateTime.now()) ||
          (add != null &&
              (batch.item != add['id'] ||
                  batch.quantity != add['quantity'] ||
                  batch.id != batch.item)))) {
    throw ArgumentError('batch');
  }
  if (add != null) {
    await db.customStatement(
      'INSERT INTO inventory(id,name,location,quantity,unit,photo) VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING',
      [
        add['id'],
        add['name'],
        add['location'],
        add['quantity'],
        add['unit'],
        add['photo'],
      ],
    );
  }
  if (batch != null) {
    final args = [
      batch.id,
      batch.item,
      batch.quantity,
      batch.bought,
      batch.cents,
      batch.expires,
    ];
    final old = await db
        .customSelect(
          'SELECT * FROM inventory_batches WHERE id=?',
          variables: [Variable.withString(batch.id)],
        )
        .getSingleOrNull();
    if (old != null) {
      if (old.data['item'] != batch.item ||
          old.data['quantity'] != batch.quantity ||
          old.data['bought'] != batch.bought ||
          old.data['cents'] != batch.cents ||
          old.data['expires'] != batch.expires) {
        throw StateError('batch conflict');
      }
    } else {
      if (add != null) {
        if ((await db.customSelect('SELECT changes() AS n').getSingle())
                .read<int>('n') !=
            1) {
          throw StateError('existing item');
        }
      } else {
        final changed = await db.customUpdate(
          'UPDATE inventory SET quantity=quantity+? WHERE id=? AND quantity+?<=99999999',
          variables: [
            Variable.withInt(batch.quantity),
            Variable.withString(batch.item),
            Variable.withInt(batch.quantity),
          ],
        );
        if (changed != 1) throw StateError('inventory');
        await _adjustPlaces(db, batch.item, batch.quantity);
      }
      await db.customStatement(
        'INSERT INTO inventory_batches(id,item,quantity,bought,cents,expires) VALUES(?,?,?,?,?,?)',
        args,
      );
    }
  }
  final hidden =
      (await db
              .customSelect('SELECT hidden FROM inventory_mask')
              .getSingleOrNull())
          ?.read<int>('hidden') ==
      1;
  if (unitEdit != null) {
    if (hidden ||
        omitPhotos ||
        [use, add, batch, change, mask].any((v) => v != null)) {
      throw StateError('private');
    }
    await _editUnit(db, unitEdit);
  }
  final units = <String, List<Map<String, dynamic>>>{};
  for (final r
      in await db
          .customSelect('SELECT * FROM stock_units ORDER BY rowid')
          .get()) {
    db.changedStock.add(r.read<String>('batch'));
    (units[r.read<String>('batch')] ??= []).add({
      ...r.data,
      ...jsonDecode(r.read<String>('payload')) as Map<String, dynamic>,
    });
  }
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS stock_rules(item TEXT PRIMARY KEY,minimum INTEGER NOT NULL,proposal TEXT NOT NULL)',
  );
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS stock_limits(item TEXT PRIMARY KEY,days INTEGER,sealed INTEGER)',
  );
  if (limits != null) {
    if (limits.days < 0 ||
        limits.days > 365 ||
        limits.sealed < 0 ||
        limits.sealed > 99999999) {
      throw ArgumentError('limits');
    }
    await db.customStatement(
      'INSERT OR IGNORE INTO stock_rules VALUES(?,0,?)',
      [limits.item, const Uuid().v4()],
    );
    await db.customStatement(
      'INSERT OR REPLACE INTO stock_limits VALUES(?,?,?)',
      [limits.item, limits.days, limits.sealed],
    );
  }
  if (reminder != null) {
    if (reminder.floor < 0 || reminder.floor > 99999999) {
      throw ArgumentError('floor');
    }
    await db.customStatement(
      'INSERT INTO stock_rules VALUES(?,?,?) ON CONFLICT(item) DO UPDATE SET minimum=excluded.minimum',
      [reminder.item, reminder.floor, const Uuid().v4()],
    );
  }
  if (renew != null) {
    await db.customStatement(
      'UPDATE stock_rules SET proposal=? WHERE proposal=?',
      [const Uuid().v4(), renew],
    );
  }
  final rules = {
    for (final r
        in await db
            .customSelect(
              'SELECT * FROM stock_rules LEFT JOIN stock_limits USING(item)',
            )
            .get())
      r.data['item']: r.data,
  };
  final columns = hidden || omitPhotos
      ? 'id,name,location,quantity,unit'
      : 'id,name,location,quantity,unit,photo';
  final rows = await db
      .customSelect('SELECT $columns FROM inventory ORDER BY rowid DESC')
      .get();
  await _placeTables(db);
  final events = <String, List<Map<String, dynamic>>>{};
  final photos = <String, List<Map<String, dynamic>>>{};
  if (!hidden && !omitPhotos) {
    for (final e
        in await db
            .customSelect(
              'SELECT rowid,* FROM place_events ORDER BY rowid DESC',
            )
            .get()) {
      (events[e.read<String>('item')] ??= []).add(e.data);
    }
    for (final e in await db.customSelect('SELECT * FROM place_photos').get()) {
      (photos[e.read<String>('item')] ??= []).add(e.data);
    }
  }
  Map<String, dynamic> storage(Map<String, dynamic> row) {
    if (omitPhotos && !hidden) return {};
    if (hidden) return {'location': '位置已遮挡'};
    final history = events[row['id']] ?? [];
    final latest = history.firstOrNull;
    final places = latest == null
        ? <String, int>{
            if (row['quantity'] > 0) row['location']: row['quantity'],
          }
        : _distribution(latest['distribution']);
    if (_sum(places) != row['quantity']) throw StateError('distribution');
    return {
      'places': places,
      'revision': latest?['rowid'] ?? -(row['quantity'] as int),
      'events': history,
      'labels': jsonDecode(latest?['labels'] ?? '{}'),
      'markers': photos[row['id']] ?? [],
    };
  }

  final uses = <String, List<Map<String, dynamic>>>{};
  for (final row
      in await db
          .customSelect(
            'SELECT *,id IN (SELECT id FROM stock_returns) AS returned FROM inventory_uses ORDER BY rowid DESC',
          )
          .get()) {
    (uses[row.read<String>('item')] ??= []).add(row.data);
  }
  await _receiptSources(db);
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final row in await db.customSelect(
    '''SELECT b.*,(SELECT reference FROM receipt_sources WHERE batch=b.id) AS original FROM unit_stock b ORDER BY b.bought,(SELECT rowid FROM inventory_batches WHERE id=b.id)''',
  ).get()) {
    (groups[row.read<String>('item')] ??= []).add({...row.data});
  }
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS stock_expiry(batch TEXT PRIMARY KEY,revision INTEGER,lead INTEGER)',
  );
  final settings = {
    for (final r in await db.customSelect('SELECT * FROM stock_expiry').get())
      r.data['batch']: r.data,
  };
  final opened = <String, List<Map<String, dynamic>>>{};
  for (final r
      in await db
          .customSelect(
            'SELECT * FROM stock_openings WHERE closed=0 ORDER BY rowid',
          )
          .get()) {
    (opened[r.read<String>('batch')] ??= []).add(r.data);
  }
  final durations = <String, List<String>>{};
  for (final r
      in await db
          .customSelect(
            'SELECT * FROM stock_openings WHERE closed>1 ORDER BY closed DESC',
          )
          .get()) {
    final start = r.read<String>('date');
    final end = stockDay(
      DateTime.fromMillisecondsSinceEpoch(r.read<int>('closed')),
    );
    final days =
        end.difference(DateTime.parse('${start}T00:00:00Z')).inDays + 1;
    if (days > 0) {
      (durations[r.read<String>('batch')] ??= []).add('$start 开封至领用 · $days 天');
    }
  }
  var found = false;
  for (final b in groups.values.expand((g) => g)) {
    final id = b['id'];
    final active = opened[id] ?? <Map<String, dynamic>>[];
    final cards = units[id] ?? [];
    final bound = cards.where((u) => ['在家', '借出'].contains(u['state']));
    if (!hidden) {
      if (!omitPhotos) b['units'] = cards;
      if (reminderKey != null) {
        b['unitNotices'] = [
          for (final u in bound)
            if (['care', 'warranty'].any(
              (phase) => stockAlarmKey(owner, u['id'], phase) == reminderKey,
            ))
              {
                for (final k in ['id', 'name', 'care', 'warranty', 'lead'])
                  k: u[k],
              },
        ];
      }
    }
    b['boundOpenings'] = bound
        .map((u) => u['opening'])
        .whereType<String>()
        .toList();
    b['boundSealed'] = bound.where((u) => u['opening'] == null).length;
    final config = settings[id];
    int rev = config?['revision'] ?? 0;
    int lead = config?['lead'] ?? -1;
    if (change != null && change.batch == id) {
      db.changedStock.add(id);
      found = true;
      if (change.revision != rev ||
          change.remaining != b['remaining'] ||
          change.lead < -1 ||
          change.lead > 365) {
        throw StateError('expired');
      }
      lead = change.lead;
      if (change.undo.isNotEmpty) {
        if (bound.any((u) => u['opening'] == change.undo)) {
          throw StateError('bound');
        }
        final previous = active.singleWhere((a) => a['id'] == change.undo);
        await db.customStatement(
          'UPDATE stock_openings SET closed=1 WHERE id=?',
          [change.undo],
        );
        active.remove(previous);
      } else if (change.date.isNotEmpty) {
        if (active.length + bound.where((u) => u['opening'] == null).length >=
                change.remaining ||
            !validPurchase(b['bought'], change.date, DateTime.now()) ||
            change.date.compareTo(
                  DateTime.now().toIso8601String().substring(0, 10),
                ) >
                0 ||
            change.life < 1 ||
            change.life > 3650) {
          throw ArgumentError('opening');
        }
        final key = const Uuid().v4();
        await db.customStatement(
          'INSERT INTO stock_openings VALUES(?,?,?,?,0)',
          [key, id, change.date, change.life],
        );
        active.add({'id': key, 'date': change.date, 'life': change.life});
      }
      await db.customStatement(
        'INSERT OR REPLACE INTO stock_expiry VALUES(?,?,?)',
        [id, ++rev, lead],
      );
    }
    if (config != null) db.changedStock.add(id);
    b.addAll({
      'durations': durations[id] ?? <String>[],
      'opened': active.length,
      'openings': active,
      'expiryRevision': rev,
      'lead': lead,
    });
  }
  if (change != null && !found) throw StateError('batch');
  if (draft != null) {
    final rule = rules.values.singleWhere(
      (r) => r['proposal'] == draft.proposal,
    );
    final item = rows.singleWhere((r) => r.data['id'] == rule['item']).data;
    final batches = groups[item['id']] ?? [];
    var loose = draft.quantity;
    for (final b in batches) {
      final n = b['remaining'] as int;
      if (n < 0 || n > loose) throw StateError('batch');
      loose -= n;
    }
    if (draft.count < 1 ||
        draft.count > 99999999 ||
        draft.quantity < 0 ||
        stockAdvice({
              ...item,
              ...rule,
              'batches': batches,
              'uses': uses[item['id']],
            }, DateTime.now()).count ==
            0 ||
        rule['minimum'] != draft.floor ||
        item['quantity'] != draft.quantity ||
        restockBatches(batches) != draft.batches) {
      throw StateError('stale');
    }
    final title = "采购 · ${item['name']} × ${draft.count} ${item['unit']}";
    await _avoidBagDuplicate(db, owner, title);
    await db.customStatement(
      'INSERT INTO todos(id,author,title,assignment_state) VALUES(?,?,?,?)',
      [draft.proposal, owner, title, 'restock:${draft.count}'],
    );
  }
  final jobs = {
    for (final job
        in await db
            .customSelect(
              'SELECT t.id,t.mine,t.peer,t.deleted_ms,t.assignment_state FROM todos t JOIN stock_rules s ON s.proposal=t.id',
            )
            .get())
      job.data['id']: job.data,
  };
  if (!await verify()) throw StateError('session');
  return (
    hidden: hidden,
    items: rows
        .map(
          (row) => {
            ...row.data,
            ...storage(row.data),
            'job': jobs[rules[row.data['id']]?['proposal']],
            ...?rules[row.data['id']],
            'uses': uses[row.data['id']] ?? <Map<String, dynamic>>[],
            'costs': costs[row.data['id']] ?? {},
            'batches': groups[row.data['id']] ?? <Map<String, dynamic>>[],
          },
        )
        .toList(),
  );
});

Future<void> _receiptSources(_Database db) => db.customStatement(
  'CREATE TABLE IF NOT EXISTS receipt_sources(batch TEXT PRIMARY KEY, reference TEXT NOT NULL)',
);

// One durable local intent per purchase. The server only sees its random id.
Future<Map<String, dynamic>?> stockReceipt(
  String owner,
  Future<bool> Function() verify,
  String request, {
  Map<String, dynamic>? prepare,
  String? apply,
  String? finish,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS stock_receipts(request TEXT PRIMARY KEY, payload TEXT NOT NULL, applied INTEGER NOT NULL)',
  );
  final vars = [Variable.withString(request)];
  final row = await db
      .customSelect(
        'SELECT * FROM stock_receipts WHERE request=?',
        variables: vars,
      )
      .getSingleOrNull();
  if (prepare != null) {
    if (row != null) throw StateError('pending');
    await db.customStatement('INSERT INTO stock_receipts VALUES(?,?,0)', [
      request,
      jsonEncode(prepare),
    ]);
    if (!await verify()) throw StateError('session');
    return prepare;
  }
  if (row == null) return null;
  final data = jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
  final applied = row.read<int>('applied') == 1;
  if (finish != null || apply != null) {
    if (data['intent'] != (finish ?? apply)) throw StateError('changed');
    if (finish != null) {
      await db.customStatement('DELETE FROM stock_receipts WHERE request=?', [
        request,
      ]);
    } else if (!applied) {
      final count = data['count'] as int, cost = data['cost'] as int;
      if (count <= 0 ||
          cost <= 0 ||
          !validPurchase(data['bought'], data['expires'], DateTime.now())) {
        throw ArgumentError('batch');
      }
      final changed = await db.customUpdate(
        'UPDATE inventory SET quantity=quantity+? WHERE id=? AND quantity+?<=99999999',
        variables: [
          Variable.withInt(count),
          Variable.withString(data['item']),
          Variable.withInt(count),
        ],
      );
      if (changed != 1) throw StateError('inventory');
      await _adjustPlaces(db, data['item'], count);
      // Preserve the exact total when the unit price is a fraction of a cent.
      await _receiptSources(db);
      final extra = cost % count;
      for (final (id, n, price) in [
        (apply, count - extra, cost ~/ count),
        if (extra > 0) ('$apply-extra', extra, cost ~/ count + 1),
      ]) {
        await db.customStatement(
          'INSERT INTO inventory_batches(id,item,quantity,bought,cents,expires) VALUES(?,?,?,?,?,?)',
          [id, data['item'], n, data['bought'], price, data['expires']],
        );
        await db.customStatement('INSERT INTO receipt_sources VALUES(?,?)', [
          id,
          data['reference'] ?? data['bill'],
        ]);
      }
      await db.customStatement(
        'UPDATE stock_receipts SET applied=1 WHERE request=?',
        [request],
      );
    }
  }
  if (!await verify()) throw StateError('session');
  return data;
});

// Serialize the duplicate check and the entire selection with other todo writes.
Future<void> saveShopping(
  String owner,
  List<({String title, int count})> rows,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  await _insertShopping(db, owner, rows, verify);
});

Future<void> _insertShopping(
  _Database db,
  String owner,
  List<({String title, int count})> rows,
  Future<bool> Function() verify,
) async {
  if (!await verify() || rows.isEmpty) throw StateError('session');
  for (final row in rows) {
    if (todoTitle(row.title) != row.title ||
        row.count < 1 ||
        row.count > 99999999) {
      throw StateError('invalid');
    }
    final existing = await db
        .customSelect(
          'SELECT id FROM todos WHERE author=? AND title=? AND deleted_ms=0 AND mine=0 AND peer=0',
          variables: [
            Variable.withString(owner),
            Variable.withString(row.title),
          ],
        )
        .get();
    if (existing.isNotEmpty) throw StateError('duplicate');
    await _avoidBagDuplicate(db, owner, row.title);
    await db.customStatement(
      'INSERT INTO todos(id,author,title,assignment_state) VALUES(?,?,?,?)',
      [const Uuid().v4(), owner, row.title, 'restock:${row.count}'],
    );
  }
  if (!await verify()) throw StateError('session');
}

Future<void> saveVoiceTodo(
  String owner,
  String title,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (todoTitle(title) != title || !await verify()) throw StateError('invalid');
  final count = await db.customUpdate(
    'INSERT INTO todos(id,author,title) SELECT ?,?,? WHERE NOT EXISTS '
    '(SELECT 1 FROM todos WHERE author=? AND title=? AND deleted_ms=0 AND mine=0 AND peer=0)',
    variables: [
      for (final value in [const Uuid().v4(), owner, title, owner, title])
        Variable.withString(value),
    ],
  );
  if (count != 1 || !await verify()) throw StateError('duplicate or stale');
});

// Private checklist. Only a separately confirmed purchase becomes a normal todo.
typedef BagNeed = ({String name, int count, String unit});
typedef BagLine = ({
  BagNeed need,
  int stock,
  bool mixed,
  int packed,
  bool pending,
  String purchases,
});

int? bagGap(BagLine row, [int? overlap]) {
  if (row.mixed) return null;
  final limit = min(row.stock, row.packed);
  if (limit == 0) overlap = 0;
  if (overlap == null || overlap < 0 || overlap > limit) return null;
  return max(0, row.need.count - row.stock - row.packed + overlap);
}

bool bagMatches(String name, String title) {
  name = name.toLowerCase();
  final value = title
      .toLowerCase()
      .replaceFirst(RegExp(r'^采购\s*·\s*'), '')
      .trim();
  return value == name ||
      value.startsWith('$name ') ||
      RegExp('^${RegExp.escape(name)}[0-9×]').hasMatch(value);
}

Future<List<BagLine>> hospitalBag(
  String owner,
  Future<bool> Function() verify, {
  BagNeed? add,
  BagLine? revise,
  BagLine? toggle,
  int? prepared,
  BagLine? remove,
  BagLine? buy,
  int? overlap,
  Iterable<String> shared = const [],
  String? reviewed,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await _bagTable(db);
  if (add != null) {
    if (!RegExp(r'^[一-鿿A-Za-z]{1,24}$').hasMatch(add.name) ||
        !RegExp(r'^[一-鿿]{1,4}$').hasMatch(add.unit) ||
        add.count < 1 ||
        add.count > 99999999) {
      throw StateError('input');
    }
    if (revise == null) {
      await db.customStatement(
        'INSERT INTO bag_items(name,count,unit) VALUES(?,?,?)',
        [add.name, add.count, add.unit],
      );
    }
  }
  Future<List<BagLine>> read() async {
    final completed = await db
        .customSelect(
          'SELECT id,title,mine,peer FROM todos WHERE author=? AND deleted_ms=0 AND (mine<>0 OR peer<>0) ORDER BY id',
          variables: [Variable.withString(owner)],
        )
        .get();
    final titles = [
      ...shared,
      for (final r
          in await db
              .customSelect(
                'SELECT title FROM todos WHERE author=? AND deleted_ms=0 AND mine=0 AND peer=0',
                variables: [Variable.withString(owner)],
              )
              .get())
        r.read<String>('title'),
    ];
    final rows = await db.customSelect('''
      SELECT b.*, COALESCE(SUM(CASE WHEN i.unit=b.unit THEN i.quantity ELSE 0 END),0) AS stock,
      COUNT(CASE WHEN i.unit<>b.unit AND i.quantity>0 THEN 1 END) AS mixed
      FROM bag_items b LEFT JOIN inventory i ON trim(i.name)=b.name COLLATE NOCASE
      GROUP BY b.name ORDER BY b.rowid''').get();
    return rows.map((r) {
      final name = r.read<String>('name');
      return (
        need: (
          name: name,
          count: r.read<int>('count'),
          unit: r.read<String>('unit'),
        ),
        stock: r.read<int>('stock'),
        mixed: r.read<int>('mixed') > 0,
        packed: r.read<int>('packed'),
        purchases: jsonEncode([
          for (final job in completed)
            if (bagMatches(name, job.read<String>('title'))) job.data,
        ]),
        pending: titles.any((t) => bagMatches(name, t)),
      );
    }).toList();
  }

  var lines = await read();
  final old = revise ?? buy ?? toggle ?? remove;
  if (old != null) {
    if (!lines.contains(old)) throw StateError('stale');
    final n = old.need;
    if (revise != null) {
      if (add == null ||
          add.name != n.name ||
          add.unit != n.unit ||
          add.count < old.packed ||
          old.pending) {
        throw StateError('changed');
      }
      await db.customStatement('UPDATE bag_items SET count=? WHERE name=?', [
        add.count,
        n.name,
      ]);
    } else if (buy != null) {
      final gap = bagGap(old, overlap);
      if ((old.purchases != "[]" && reviewed != old.purchases) ||
          old.mixed ||
          old.pending ||
          gap == null ||
          gap <= 0) {
        throw StateError('blocked');
      }
      await db.customStatement(
        'INSERT INTO todos(id,author,title,assignment_state) VALUES(?,?,?,?)',
        [
          const Uuid().v4(),
          owner,
          '采购 · ${n.name} × $gap ${n.unit}',
          'restock:$gap',
        ],
      );
    } else if (toggle != null) {
      final amount = prepared ?? (old.packed == n.count ? 0 : n.count);
      if (amount < 0 || amount > n.count) throw StateError('amount');
      await db.customStatement('UPDATE bag_items SET packed=? WHERE name=?', [
        amount,
        n.name,
      ]);
    } else {
      await db.customStatement('DELETE FROM bag_items WHERE name=?', [n.name]);
    }
    lines = await read();
  }
  if (!await verify()) throw StateError('session');
  return lines;
});

Future<void> _bagTable(_Database db) async {
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS bag_items(name TEXT COLLATE NOCASE PRIMARY KEY NOT NULL, count INTEGER NOT NULL, unit TEXT NOT NULL, packed INTEGER NOT NULL DEFAULT 0)',
  );
}

// Recheck the other direction when a stock or shopping preview commits second.
Future<void> _avoidBagDuplicate(
  _Database db,
  String owner,
  String title,
) async {
  await _bagTable(db);
  final names = await db.customSelect('SELECT name FROM bag_items').get();
  for (final row in names) {
    final name = row.read<String>('name');
    if (!bagMatches(name, title)) continue;
    final pending = await db
        .customSelect(
          'SELECT title FROM todos WHERE author=? AND deleted_ms=0 AND mine=0 AND peer=0',
          variables: [Variable.withString(owner)],
        )
        .get();
    if (pending.any((r) => bagMatches(name, r.read<String>('title')))) {
      throw StateError('duplicate');
    }
  }
}

typedef BagPlan = ({
  String season,
  String hospital,
  String family,
  String names,
});
const emptyPlan = (season: '未定', hospital: '', family: '', names: '');
const bagSeasons = ['未定', '春', '夏', '秋', '冬'];

bool validPlan(BagPlan plan) =>
    bagSeasons.contains(plan.season) &&
    plan.hospital.length <= 600 &&
    plan.family.length <= 600 &&
    plan.names.length <= 120;

Future<BagPlan> bagPlan(
  String owner,
  Future<bool> Function() verify, {
  BagPlan? expected,
  BagPlan? save,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement(
    'CREATE TABLE IF NOT EXISTS bag_plan(id INTEGER PRIMARY KEY CHECK(id=1),season TEXT NOT NULL,hospital TEXT NOT NULL,family TEXT NOT NULL,names TEXT NOT NULL)',
  );
  final r = await db
      .customSelect('SELECT * FROM bag_plan WHERE id=1')
      .getSingleOrNull();
  final plan = r == null
      ? emptyPlan
      : (
          season: r.read<String>('season'),
          hospital: r.read<String>('hospital'),
          family: r.read<String>('family'),
          names: r.read<String>('names'),
        );
  if (!validPlan(plan)) throw StateError('invalid');
  if (save != null) {
    if (expected != plan || !validPlan(save)) throw StateError('changed');
    await db.customStatement(
      'INSERT OR REPLACE INTO bag_plan(id,season,hospital,family,names) VALUES(1,?,?,?,?)',
      [save.season, save.hospital, save.family, save.names],
    );
  }
  if (!await verify()) throw StateError('session');
  return save ?? plan;
});

const diaperKinds = ['干', '湿', '便便', '混合'];
typedef CareEntry = ({
  String id,
  String kind,
  String name,
  int time,
  String? item,
  String? batch,
  Uint8List? photo,
});

Future<List<Map<String, dynamic>>> localCare(
  String owner,
  String target,
  Future<bool> Function() verify, {
  CareEntry? entry,
}) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  await db.customStatement('''CREATE TABLE IF NOT EXISTS diaper_care(
 id TEXT PRIMARY KEY NOT NULL,target TEXT NOT NULL,kind TEXT NOT NULL,
 name TEXT NOT NULL,time INTEGER NOT NULL,item TEXT,batch TEXT,photo BLOB)''');
  if (entry != null) {
    final e = entry;
    if (e.id.isEmpty ||
        (e.photo != null && (e.photo!.isEmpty || e.photo!.length > 524288)) ||
        ![...diaperKinds, '洗澡', '抚触', '自定义'].contains(e.kind) ||
        (e.kind == '自定义'
            ? e.name.trim().isEmpty || e.name.runes.length > 32
            : e.name.isNotEmpty) ||
        (e.item == null ? e.batch != null : !diaperKinds.contains(e.kind))) {
      throw ArgumentError('care');
    }
    final args = [
      e.id,
      target,
      e.kind,
      e.name,
      e.time,
      e.item,
      e.batch,
      e.photo,
    ];
    final old = await db
        .customSelect(
          'SELECT * FROM diaper_care WHERE id=?',
          variables: [Variable.withString(e.id)],
        )
        .getSingleOrNull();
    if (old != null) {
      if (!listEquals(
            old.data.values.take(7).toList(),
            args.take(7).toList(),
          ) ||
          !listEquals(old.data['photo'] as Uint8List?, e.photo)) {
        throw StateError('conflict');
      }
    } else {
      if (e.item != null) {
        final item = await db
            .customSelect(
              'SELECT unit FROM inventory WHERE id=?',
              variables: [Variable.withString(e.item!)],
            )
            .getSingleOrNull();
        if (item?.data['unit'] != '片') throw StateError('stock');
        await _consume(db, (
          id: 'care:${e.id}',
          item: e.item!,
          batch: e.batch,
          quantity: 1,
          discard: false,
        ), false);
      }
      await db.customStatement(
        'INSERT INTO diaper_care VALUES(?,?,?,?,?,?,?,?)',
        args,
      );
    }
  }
  final rows = await db
      .customSelect(
        'SELECT id,kind,name,time,item,photo IS NOT NULL AS attached FROM diaper_care WHERE target=? ORDER BY time DESC,rowid DESC',
        variables: [Variable.withString(target)],
      )
      .get();
  if (!await verify()) throw StateError('session');
  return rows.map((r) => r.data).toList();
});

Future<Uint8List> carePhoto(
  String owner,
  String target,
  String id,
  Future<bool> Function() verify,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  final row = await db
      .customSelect(
        'SELECT photo FROM diaper_care WHERE target=? AND id=? AND photo IS NOT NULL',
        variables: [Variable.withString(target), Variable.withString(id)],
      )
      .getSingle();
  if (!await verify()) throw StateError('session');
  return row.read<Uint8List>('photo');
});

Future<void> storeBasket(
  String owner,
  Future<bool> Function() verify,
  List<StockEntry> basket,
) {
  final rows = List<StockEntry>.unmodifiable(basket);
  return _queued(owner, (db) async {
    if (!await verify() ||
        rows.isEmpty ||
        rows.map((r) => r.id).toSet().length != rows.length) {
      throw StateError('basket');
    }
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS intake_rows(item TEXT PRIMARY KEY REFERENCES inventory(id),barcode TEXT NOT NULL,payload TEXT NOT NULL)',
    );
    for (final r in rows) {
      if (!r.valid) throw ArgumentError('row');
      final key = codeKey(r.code);
      final payload = jsonEncode([
        r.name,
        r.spec,
        r.location,
        r.count,
        r.each,
        r.unit,
        r.code,
      ]);
      final prior = await db
          .customSelect(
            'SELECT payload FROM intake_rows WHERE item=?',
            variables: [Variable.withString(r.id)],
          )
          .getSingleOrNull();
      if (prior != null) {
        if (prior.data['payload'] != payload) throw StateError('changed');
        continue;
      }
      if (key.isNotEmpty &&
          !r.approved &&
          await db
                  .customSelect(
                    'SELECT item FROM intake_rows WHERE barcode=? LIMIT 1',
                    variables: [Variable.withString(key)],
                  )
                  .getSingleOrNull() !=
              null) {
        throw StateError('duplicate');
      }
      await db.customStatement(
        'INSERT INTO inventory(id,name,location,quantity,unit) VALUES(?,?,?,?,?)',
        [r.id, r.label, r.location, r.total, r.unit],
      );
      await db.customStatement(
        'INSERT INTO intake_rows(item,barcode,payload) VALUES(?,?,?)',
        [r.id, key, payload],
      );
    }
    if (!await verify()) throw StateError('session');
  });
}

Future<StockEntry?> lookupStock(
  String owner,
  Future<bool> Function() verify,
  String code,
) => _queued(owner, (db) async {
  if (!await verify()) throw StateError('session');
  if (await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='intake_rows'",
          )
          .getSingleOrNull() ==
      null) {
    return null;
  }
  final found = await db
      .customSelect(
        'SELECT a.payload,i.location,(SELECT hidden FROM inventory_mask) AS masked FROM intake_rows a JOIN inventory i ON i.id=a.item WHERE a.barcode=? ORDER BY a.rowid DESC LIMIT 1',
        variables: [Variable.withString(codeKey(code))],
      )
      .getSingleOrNull();
  if (found == null) return null;
  final v = jsonDecode(found.read<String>('payload')) as List;
  if (!await verify()) throw StateError('session');
  return StockEntry(
    '',
    v[0],
    v[1],
    found.data['masked'] == 1 ? '' : found.data['location'],
    1,
    v[4],
    v[5],
    code,
  );
});
Future<bool> knownBarcode(
  String owner,
  Future<bool> Function() verify,
  String code,
) async => await lookupStock(owner, verify, code) != null;
