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
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) => customStatement(
      'CREATE TABLE diary(id TEXT PRIMARY KEY, author TEXT NOT NULL, payload TEXT NOT NULL)',
    ),
  );
}

// Serialize key creation as well as opening and closing each account file.
Future<void> _tail = Future.value();
Future<List<Map<String, dynamic>>> diaryRows(
  String owner, {
  Map<String, dynamic>? append,
}) {
  final task = _tail.then((_) => _access(owner, append));
  _tail = task.then<void>((_) {}, onError: (Object _) {});
  return task;
}

Future<List<Map<String, dynamic>>> _access(
  String owner,
  Map<String, dynamic>? append,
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
            'SELECT id, payload FROM diary WHERE author=? ORDER BY rowid DESC',
            variables: [Variable.withString(owner)],
          )
          .get();
      return rows.map((row) {
        final entry =
            jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
        if (entry['author'] != owner) throw StateError('owner');
        return {...entry, 'id': row.read<String>('id')};
      }).toList();
    });
  } finally {
    await db.close();
  }
}
