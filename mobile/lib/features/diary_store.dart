import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

class _Database extends GeneratedDatabase {
  _Database(super.executor);
  @override
  int get schemaVersion => 2;
  Future<void> createDrafts() => customStatement(
    'CREATE TABLE drafts(id TEXT PRIMARY KEY, body TEXT NOT NULL)',
  );
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (_, from, to) => createDrafts(),
    onCreate: (_) async {
      await customStatement(
        'CREATE TABLE diary(id TEXT PRIMARY KEY, author TEXT NOT NULL, payload TEXT NOT NULL)',
      );
      await createDrafts();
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
Future<void> _tail = Future.value();
Future<List<Map<String, dynamic>>> diaryRows(
  String owner, {
  Map<String, dynamic>? append,
  DiaryEdit? edit,
  bool trash = false,
  bool includeTrash = false,
}) {
  final task = _tail.then(
    (_) => _access(owner, append, edit, trash, includeTrash),
  );
  _tail = task.then<void>((_) {}, onError: (Object _) {});
  return task;
}

Future<List<Map<String, dynamic>>> _access(
  String owner,
  Map<String, dynamic>? append,
  DiaryEdit? edit,
  bool trash,
  bool includeTrash,
) async {
  const vault = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final directory = await const MethodChannel('yangyang/epoch')
      .invokeMethod<String>('diaryDirectory');
  if (directory == null || directory.isEmpty) throw StateError('directory');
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
    return await db.transaction(() async {
      if (edit != null) {
        final text = edit.text.trim();
        if (append != null ||
            !edit.active() ||
            (!trash && text.isEmpty) ||
            text.runes.length > 500) {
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
        if ((payload['version'] ?? 0) != edit.version) {
          if (trash) throw StateError('changed');
          await db.customStatement(
            'INSERT OR REPLACE INTO drafts VALUES (?,?)',
            [edit.id, text],
          );
        } else {
          await db.customStatement('DELETE FROM drafts WHERE id=?', [edit.id]);
          if (trash) {
            final now = DateTime.now().toUtc();
            payload['trashedAt'] = now.toIso8601String();
            payload['expiresAt'] = now
                .add(const Duration(days: 30))
                .toIso8601String();
            payload['backup'] = false;
          } else {
            payload['body'] = text;
          }
          payload['version'] = edit.version + 1;
          await db.customStatement(
            'UPDATE diary SET payload=? WHERE id=? AND author=?',
            [jsonEncode(payload), edit.id, owner],
          );
        }
      }
      if (append != null) {
        if (append['author'] != owner) throw StateError('author');
        await db.customStatement('INSERT INTO diary VALUES (?, ?, ?)', [
          const Uuid().v4(),
          owner,
          jsonEncode(append),
        ]);
      }
      final rows = await db
          .customSelect(
            'SELECT diary.id, payload, drafts.body AS draft FROM diary LEFT JOIN drafts USING(id) WHERE author=? ORDER BY diary.rowid DESC',
            variables: [Variable.withString(owner)],
          )
          .get();
      if (edit != null && !edit.active()) throw StateError("session");
      return rows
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
    });
  } finally {
    await db.close();
  }
}
