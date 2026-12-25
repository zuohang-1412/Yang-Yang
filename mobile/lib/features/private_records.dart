part of 'diary_store.dart';

typedef _RecordId = (String, String);
typedef _Records = Map<_RecordId, String>;

class _AccountRecords {
  _AccountRecords(this.owner);

  final String owner;
  final _versions = <_RecordId, int>{};

  static Future<_AccountRecords?> open(String owner) async {
    if (!serverRecordsEnabled || await accountStorage.diaryOwner() != owner) {
      return null;
    }
    return _AccountRecords(owner);
  }

  Future<T> request<T>(Future<T> Function(ApiClient, String) send) =>
      accountStorage.authenticatedOwner(owner, send);

  Future<_Records> prepare(_Database db) async {
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS account_record_versions('
      'kind TEXT,id TEXT,version INTEGER NOT NULL,PRIMARY KEY(kind,id))',
    );
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS account_record_import(done INTEGER NOT NULL)',
    );
    final cached = <_RecordId, int>{
      for (final row
          in await db
              .customSelect(
                'SELECT kind,id,version FROM account_record_versions',
              )
              .get())
        (row.read<String>('kind'), row.read<String>('id')): row.read<int>(
          'version',
        ),
    };
    var index = await request((api, token) => api.privateRecordIndex(token));
    for (final row in index.items) {
      _versions[(row.kind, row.record)] = row.version;
    }
    final migrated = await db
        .customSelect('SELECT done FROM account_record_import')
        .getSingleOrNull();
    if (migrated == null) {
      final legacy = await snapshot(db);
      for (final entry in legacy.entries) {
        final id = entry.key;
        if (!_versions.containsKey(id)) {
          await write(db, [entry], importing: true);
          continue;
        }
        final remote = await request(
          (api, token) => api.readPrivateRecord(
            RecordKey(kind: id.$1, record: id.$2),
            token,
          ),
        );
        if (remote.payload.isEmpty || entry.value.isEmpty) continue;
        final cloud = jsonDecode(remote.payload) as Map<String, dynamic>;
        final local = jsonDecode(entry.value) as Map<String, dynamic>;
        final cloudContent = {...cloud}
          ..remove('_privateDraft')
          ..remove('_assignmentDraft');
        final localContent = {...local}
          ..remove('_privateDraft')
          ..remove('_assignmentDraft');
        if (jsonEncode(cloudContent) != jsonEncode(localContent)) {
          await preserveLegacyCopy(db, entry);
        }
      }
      await db.customStatement('INSERT INTO account_record_import VALUES (1)');
    }
    if ((migrated?.read<int>('done') ?? 0) < 2) {
      if (await migrateDrafts(db)) {
        index = await request((api, token) => api.privateRecordIndex(token));
      }
      await db.customStatement('UPDATE account_record_import SET done=2');
    }
    for (final row in index.items) {
      final id = (row.kind, row.record);
      if (cached[id] == row.version) continue;
      if (row.deleted) {
        await apply(db, id, '', row.version);
        continue;
      }
      final result = await request(
        (api, token) => api.readPrivateRecord(
          RecordKey(kind: row.kind, record: row.record),
          token,
        ),
      );
      await apply(db, id, result.payload, result.version);
    }
    return snapshot(db);
  }

  Future<bool> migrateDrafts(_Database db) async {
    var changed = false;
    for (final entry in (await snapshot(db)).entries) {
      final id = entry.key;
      if (entry.value.isEmpty || !_versions.containsKey(id)) continue;
      final local = jsonDecode(entry.value) as Map<String, dynamic>;
      final fields = [
        for (final field in ['_privateDraft', '_assignmentDraft'])
          if (local[field] != null) field,
      ];
      if (fields.isEmpty) continue;
      final remote = await request(
        (api, token) =>
            api.readPrivateRecord(RecordKey(kind: id.$1, record: id.$2), token),
      );
      if (remote.payload.isEmpty) continue;
      final cloud = jsonDecode(remote.payload) as Map<String, dynamic>;
      if (fields.any(
        (field) => cloud[field] != null && cloud[field] != local[field],
      )) {
        await preserveLegacyCopy(db, entry);
        continue;
      }
      final missing = fields.where((field) => !cloud.containsKey(field));
      if (missing.isEmpty) continue;
      for (final field in missing) {
        cloud[field] = local[field];
      }
      _versions[id] = remote.version;
      await write(db, [MapEntry(id, jsonEncode(cloud))]);
      changed = true;
    }
    return changed;
  }

  Future<void> preserveLegacyCopy(
    _Database db,
    MapEntry<_RecordId, String> entry,
  ) async {
    final key = entry.key;
    final checksum = sha256.convert(utf8.encode(entry.value));
    final id = const Uuid().v5(
      Namespace.url.value,
      'yangyang:$owner:${key.$1}:${key.$2}:$checksum',
    );
    final copy = (key.$1, id);
    if (_versions.containsKey(copy)) return;
    final payload = jsonDecode(entry.value) as Map<String, dynamic>;
    if (key.$1 == 'diary') {
      payload.remove('approval');
      payload.remove('textPending');
    }
    // The older device may hold edits never sent to the server. Save a
    // private copy under a stable ID, so a migration retry cannot duplicate it.
    await write(
      db,
      [MapEntry(copy, jsonEncode(payload))],
      importing: true,
      videoSource: key.$2,
    );
    final result = await request(
      (api, token) => api.readPrivateRecord(
        RecordKey(kind: copy.$1, record: copy.$2),
        token,
      ),
    );
    await apply(db, copy, result.payload, result.version);
  }

  Future<_Records> snapshot(_Database db) async {
    final entries = <_RecordId, String>{};
    final diary = await db
        .customSelect(
          "SELECT diary.id,payload,recorded.day,drafts.body AS draft FROM diary "
          "LEFT JOIN recorded ON recorded.id=diary.id AND recorded.kind='diary' "
          "LEFT JOIN drafts ON drafts.id=diary.id WHERE author=?",
          variables: [Variable.withString(owner)],
        )
        .get();
    for (final row in diary) {
      final payload =
          jsonDecode(row.read<String>('payload')) as Map<String, dynamic>;
      payload['_recordedDay'] = row.readNullable<String>('day');
      payload['_privateDraft'] = row.readNullable<String>('draft');
      entries[('diary', row.read<String>('id'))] = jsonEncode(payload);
    }
    final tasks = await db
        .customSelect(
          "SELECT todos.id,title,due_ms,mine,peer,past,deleted_ms,recorded.day,"
          "COALESCE(todo_bin.days,30) AS days,drafts.body AS draft, "
          "CASE WHEN assignment_state LIKE 'draft:%' "
          "THEN substr(assignment_state,7) ELSE NULL END AS assignment_draft FROM todos "
          "LEFT JOIN todo_bin ON todos.id=todo_bin.id "
          "LEFT JOIN drafts ON drafts.id='todo:'||todos.id "
          "LEFT JOIN recorded ON recorded.id=todos.id AND recorded.kind='todos' "
          "WHERE author=?",
          variables: [Variable.withString(owner)],
        )
        .get();
    for (final row in tasks) {
      final data = {...row.data};
      final id = data.remove('id') as String;
      data['_privateDraft'] = data.remove('draft');
      data['_assignmentDraft'] = data.remove('assignment_draft');
      entries[('todos', id)] = jsonEncode(data);
    }
    for (final row
        in await db.customSelect('SELECT kind,id FROM erased').get()) {
      entries[(row.read<String>('kind'), row.read<String>('id'))] = '';
    }
    return entries;
  }

  Future<void> apply(
    _Database db,
    _RecordId id,
    String payload,
    int version,
  ) async {
    final (kind, record) = id;
    final erased = await db
        .customSelect(
          'SELECT id FROM erased WHERE kind=? AND id=?',
          variables: [Variable.withString(kind), Variable.withString(record)],
        )
        .getSingleOrNull();
    if (payload.isEmpty) {
      if (erased == null) await _remove(db, kind, record, 'server');
    } else if (erased == null) {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final recorded = data.remove(kind == 'diary' ? '_recordedDay' : 'day');
      final hasDraft = data.containsKey('_privateDraft');
      final draft = data.remove('_privateDraft') as String?;
      final hasAssignment = data.containsKey('_assignmentDraft');
      final assignment = data.remove('_assignmentDraft') as String?;
      if (kind == 'diary') {
        if (data['author'] != owner) throw StateError('owner');
        await db.customStatement(
          'INSERT INTO diary VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
          [record, owner, jsonEncode(data)],
        );
        if (data['video'] case final String digest) {
          await download(db, record, digest, data['videoBytes'] as int);
        }
      } else {
        await db.customStatement(
          'INSERT INTO todos(id,author,title,due_ms,mine,peer,past,deleted_ms) '
          'VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET '
          'title=excluded.title,due_ms=excluded.due_ms,mine=excluded.mine,'
          'peer=excluded.peer,past=excluded.past,deleted_ms=excluded.deleted_ms',
          [
            record,
            owner,
            data['title'],
            data['due_ms'],
            data['mine'],
            data['peer'],
            data['past'],
            data['deleted_ms'],
          ],
        );
        if (data['deleted_ms'] != 0) {
          await db.customStatement(
            'INSERT OR REPLACE INTO todo_bin VALUES(?,?)',
            [record, data['days']],
          );
        } else {
          await db.customStatement('DELETE FROM todo_bin WHERE id=?', [record]);
        }
      }
      if (hasDraft) {
        final key = kind == 'diary' ? record : 'todo:$record';
        if (draft == null) {
          await db.customStatement('DELETE FROM drafts WHERE id=?', [key]);
        } else {
          await db.customStatement(
            'INSERT OR REPLACE INTO drafts VALUES(?,?)',
            [key, draft],
          );
        }
      }
      if (kind == 'todos' && hasAssignment) {
        await db.customStatement(
          "UPDATE todos SET assignment_state=? WHERE id=? AND author=? "
          "AND (assignment_state IS NULL OR assignment_state LIKE 'draft:%')",
          [assignment == null ? null : 'draft:$assignment', record, owner],
        );
      }
      if (recorded is String) {
        await db.customStatement(
          'INSERT OR REPLACE INTO recorded VALUES(?,?,?)',
          [kind, record, recorded],
        );
      }
    }
    await remember(db, id, version);
  }

  Future<void> remember(_Database db, _RecordId id, int version) async {
    _versions[id] = version;
    await db.customStatement(
      'INSERT OR REPLACE INTO account_record_versions VALUES(?,?,?)',
      [id.$1, id.$2, version],
    );
  }

  Future<void> save(_Database db, _Records before) async {
    final after = await snapshot(db);
    for (final id in before.keys) {
      if (!after.containsKey(id)) after[id] = '';
    }
    final batch = <MapEntry<_RecordId, String>>[];
    var size = 0;
    for (final entry in after.entries) {
      if (before[entry.key] == entry.value) continue;
      final bytes = utf8.encode(entry.value).length;
      if (batch.length == 100 || size + bytes > 11_000_000) {
        await write(db, batch);
        batch.clear();
        size = 0;
      }
      batch.add(entry);
      size += bytes;
    }
    if (batch.isNotEmpty) await write(db, batch);
  }

  Future<void> write(
    _Database db,
    List<MapEntry<_RecordId, String>> changes, {
    bool importing = false,
    String? videoSource,
  }) async {
    for (final entry in changes) {
      if (_versions.containsKey(entry.key) ||
          entry.key.$1 != 'diary' ||
          entry.value.isEmpty) {
        continue;
      }
      final data = jsonDecode(entry.value) as Map<String, dynamic>;
      if (data['video'] case final String digest) {
        await upload(
          db,
          entry.key.$2,
          digest,
          data['videoBytes'] as int,
          source: videoSource,
        );
      }
    }
    final body = RecordChanges(
      importing: importing,
      items: [
        for (final entry in changes)
          RecordUpdate(
            kind: entry.key.$1,
            record: entry.key.$2,
            version: _versions[entry.key] ?? 0,
            payload: entry.value,
          ),
      ],
    );
    final result = await request(
      (api, token) => api.writePrivateRecords(body, token),
    );
    for (final row in result.items) {
      final id = (row.kind, row.record);
      if (importing && (row.deleted || row.version > 1)) {
        final current = await request(
          (api, token) => api.readPrivateRecord(
            RecordKey(kind: row.kind, record: row.record),
            token,
          ),
        );
        await apply(db, id, current.payload, current.version);
      } else {
        await remember(db, id, row.version);
      }
    }
  }

  Future<void> upload(
    _Database db,
    String record,
    String digest,
    int size, {
    String? source,
  }) async {
    if (size < 12 || size > clipLimit) throw const FormatException();
    for (var offset = 0; offset < size; offset += 131072) {
      final part = offset ~/ 131072;
      final row = await db
          .customSelect(
            'SELECT bytes FROM journal_clip WHERE story=? AND part=?',
            variables: [
              Variable.withString(source ?? record),
              Variable.withInt(part),
            ],
          )
          .getSingle();
      final data = base64Encode(row.read<Uint8List>('bytes'));
      await request(
        (api, token) => api.writePrivateVideoBlock(
          VideoBlockWrite(
            record: record,
            video: digest,
            part: part,
            data: data,
          ),
          token,
        ),
      );
    }
  }

  Future<void> download(
    _Database db,
    String record,
    String digest,
    int size,
  ) async {
    if (size < 12 || size > clipLimit) throw const FormatException();
    final count = await db
        .customSelect(
          'SELECT COALESCE(SUM(length(bytes)),0) AS size FROM journal_clip WHERE story=?',
          variables: [Variable.withString(record)],
        )
        .getSingle();
    if (count.read<int>('size') == size) return;
    await db.customStatement('DELETE FROM journal_clip WHERE story=?', [
      record,
    ]);
    for (var offset = 0; offset < size; offset += 131072) {
      final part = offset ~/ 131072;
      final block = await request(
        (api, token) => api.readPrivateVideoBlock(
          VideoBlockKey(record: record, video: digest, part: part),
          token,
        ),
      );
      final bytes = base64Decode(block.data);
      if (bytes.length != min(131072, size - offset)) {
        throw const FormatException();
      }
      await db.customStatement('INSERT INTO journal_clip VALUES(?,?,?)', [
        record,
        part,
        bytes,
      ]);
    }
  }
}
