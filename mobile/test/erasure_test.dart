import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:yangyang/features/delete_dialog.dart';
import 'package:yangyang/features/archive_marks.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  testWidgets('归档先过滤首页再取两条，失联不推送，清理派生但保留原件', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '匿名127';
    final now = DateTime(2026, 12, 23);
    for (final name in ['甲', '乙', ...List.filled(13, '丙')]) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'body': name,
          'subject': name,
          'date': false,
          'time': now.toIso8601String(),
        },
      );
    }
    final id = (await diaryRows(owner)).first['id'];
    final key = (await const FlutterSecureStorage().readAll()).values.single;
    Database open() {
      final db = sqlite3.open(dir.listSync().single.path);
      db.execute("PRAGMA key = '$key'");
      return db;
    }

    var db = open();
    db.execute(
      "INSERT INTO derivatives VALUES('diary',?,'索引',X'AB','往年今天','副本')",
      [id],
    );
    db.execute("INSERT INTO copies VALUES('副本',X'02')");
    db.close();
    final marks = ArchiveMarks(owner);
    for (final r in (await diaryRows(owner)).take(13)) {
      await marks.setLocal(r['id'], true);
    }
    final result = await homeSummary(owner, now);
    expect(result.todayRecords, 2);
    expect(result.recent.map((e) => e.subject), ['乙', '甲']);
    expect(
      (await homeSummary(owner, now, includeRecords: false)).recent,
      isEmpty,
    );
    expect((await diaryRows(owner)).first['body'], '丙');
    db = open();
    expect(
      db.select(
        'SELECT * FROM derivatives WHERE recommendation IS NOT NULL OR preview IS NOT NULL',
      ),
      isEmpty,
    );
    expect(db.select('SELECT * FROM copies'), hasLength(1));
    db.close();
    await marks.setLocal(id, false);
    expect((await homeSummary(owner, now)).todayRecords, 3);
  });

  testWidgets('同日纯图共用副本，最后一个回收站引用到期才清除', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构112';
    const image =
        'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAUklEQVR4nO3PMQ0AAAgDMLQgDv8OhgQuviY10Mr0q568KgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywK9kHFpfO54dgAAAABJRU5ErkJggg==';
    Future<bool> ok() async => true;
    for (var i = 0; i < 2; i++) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'kind': '时光日记',
          'journalFamily': 'A',
          'body': '',
          'photo': image,
          'time': '2026-01-01T10:00:00',
        },
      );
    }
    final ids = (await diaryRows(owner)).map((r) => r['id'] as String).toList();
    final key = (await const FlutterSecureStorage().readAll()).values.single;
    Database open() {
      final db = sqlite3.open(dir.listSync().single.path);
      db.execute("PRAGMA key = '$key'");
      return db;
    }

    var db = open();
    for (final id in ids) {
      db.execute(
        "INSERT INTO derivatives VALUES('diary',?,NULL,NULL,NULL,'合照')",
        [id],
      );
    }
    db.execute("INSERT INTO copies VALUES('合照',X'010203')");
    db.close();
    var calls = 0;
    await expectLater(
      diaryRows(
        owner,
        trash: true,
        edit: (id: ids.first, version: 0, text: '', active: () => ++calls < 3),
      ),
      throwsStateError,
    );
    expect(await diaryRows(owner), hasLength(2));
    for (final id in ids) {
      await diaryRows(
        owner,
        trash: true,
        trashDays: id == ids.first ? 30 : 7,
        edit: (id: id, version: 0, text: '', active: () => true),
      );
    }
    final rows = await diaryRows(owner, includeTrash: true);
    for (final r in rows) {
      expect(r['photo'], image);
      expect(
        DateTime.parse(r['expiresAt'])
            .difference(DateTime.parse(r['trashedAt']))
            .inDays,
        r == rows.first ? 30 : 7,
      );
    }
    await expectLater(
      restoreDiary(
        owner,
        rows.last,
        ok,
        clock: () => DateTime.parse(rows.last['expiresAt']),
      ),
      throwsStateError,
    );
    await expectLater(
      eraseTrash(owner, ids.first, 'permanent', ok, diaryVersion: 0),
      throwsStateError,
    );
    await expectLater(
      restoreDiary(owner, {...rows.first, 'author': '另一作者'}, ok),
      throwsStateError,
    );
    var checks = 0;
    await expectLater(
      eraseTrash(
        owner,
        ids.first,
        'permanent',
        () async => ++checks == 1,
        diaryVersion: 1,
      ),
      throwsStateError,
    );
    expect(await diaryRows(owner, includeTrash: true), hasLength(2));
    await eraseTrash(owner, ids.first, 'permanent', ok, diaryVersion: 1);
    expect((await diaryRows(owner, includeTrash: true)).single['photo'], image);
    db = open();
    expect(db.select('SELECT * FROM copies'), hasLength(1));
    db.execute(
      """UPDATE diary SET payload=json_set(payload,'\$.expiresAt','2020-01-01T00:00:00Z') WHERE id=?""",
      [ids.last],
    );
    db.close();
    expect(await diaryRows(owner, includeTrash: true), isEmpty);
    db = open();
    expect(db.select('SELECT * FROM copies'), isEmpty);
    expect(db.select('SELECT * FROM derivatives'), isEmpty);
    db.close();
  });
  testWidgets('同图两故事独立恢复，永久清除其中一个并保留撤销请求', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构112独立';
    Future<bool> ok() async => true;
    for (var i = 0; i < 2; i++) {
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'kind': '时光日记',
          'body': '同文',
          'photo': 'AQID',
          'recipients': [
            {'id': '乙'},
          ],
        },
      );
    }
    final stories = await diaryRows(owner);
    final id = stories.first['id'] as String;
    await markTextPending(owner, stories.first, true, approval: '本次发送');
    await pendingLife(owner, begin: id);
    await diaryRows(
      owner,
      trash: true,
      edit: (id: id, version: 0, text: '', active: () => true),
    );
    final deleted = (await diaryRows(owner, includeTrash: true)).first;
    expect(deleted['approval'], isNull);
    expect(deleted['textPending'], isNull);
    expect((await diaryRows(owner)).single['id'], stories.last['id']);
    await restoreDiary(owner, deleted, ok);
    final recovered = (await diaryRows(owner)).first;
    expect(recovered['photo'], stories.last['photo']);
    expect(recovered['recipients'], isNull);
    await diaryRows(
      owner,
      trash: true,
      edit: (id: id, version: 2, text: '', active: () => true),
    );
    await expectLater(restoreDiary(owner, deleted, ok), throwsStateError);
    await eraseTrash(owner, id, 'permanent', ok, diaryVersion: 3);
    expect((await diaryRows(owner)).single['photo'], 'AQID');
    expect(await pendingLife(owner), [id]);
  });
  testWidgets('失效仅关闭删除确认，永久清除在到期时关闭', (t) async {
    final end = DateTime(2031);
    var now = end.subtract(const Duration(seconds: 10));
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: Scaffold(
          body: TrashTile(
            title: '虚构照片',
            subtitle: '虚构时间',
            restore: '恢复',
            end: end,
            clock: () => now,
            onAction: (_) => fail('stale'),
            expired: () {},
          ),
        ),
      ),
    );
    for (final permanent in [false, true]) {
      if (permanent) {
        await t.tap(find.text('永久删除'));
      } else {
        confirmRemoval(
          t.element(find.byType(TrashTile)),
          '虚构确认',
          preview: const Text('私密预览'),
        );
      }
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('上层页面')),
        ),
      );
      await t.pumpAndSettle();
      IdentityRepository.sessionRevision.value++;
      await t.pumpAndSettle();
      expect(find.text('上层页面'), findsOneWidget);
      nav.currentState!.pop();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('私密预览'), findsNothing);
    }
    await t.tap(find.text('永久删除'));
    await t.pumpAndSettle();
    now = end;
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(find.text('虚构照片'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('旧发送回执不可覆盖本地修改，编辑后需重新确认', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构作者';
    final local = (await diaryRows(
      owner,
      append: {'author': owner, 'body': '私人'},
    )).first;
    await expectLater(markTextPending(owner, local, true), throwsStateError);
    final old = (await diaryRows(
      owner,
      append: {
        'author': owner,
        'body': '旧文',
        'recipients': [
          {'id': '乙'},
        ],
      },
    )).first;
    await markTextPending(owner, old, true);
    final updated = (await diaryRows(
      owner,
      edit: (
        id: old['id'] as String,
        version: 0,
        text: '新文',
        active: () => true,
      ),
    )).first;
    expect(updated['textPending'], isNull);
    await markTextPending(owner, updated, true);
    await expectLater(markTextPending(owner, old, false), throwsStateError);
    final latest = (await diaryRows(owner)).first;
    expect(latest['body'], '新文');
    expect(latest['textPending'], true);
    expect(await pendingLife(owner), isEmpty);
  });
  testWidgets('停留、后台恢复、迟到结果与重新打开均不显示过期预览', (t) async {
    final end = DateTime(2030);
    var now = end.subtract(const Duration(seconds: 1));
    int expired = 0;
    Widget tile(int n) => MaterialApp(
      home: Scaffold(
        body: TrashTile(
          key: ValueKey(n),
          end: end,
          clock: () => now,
          title: '虚构正文',
          subtitle: '预览',
          restore: '恢复',
          onAction: (_) {},
          expired: () => expired++,
        ),
      ),
    );
    await t.pumpWidget(tile(1));
    expect(find.text('虚构正文'), findsOneWidget);
    now = end;
    await t.pump(const Duration(seconds: 1));
    expect(find.text('预览'), findsNothing);
    expect(expired, 1);
    now = end.subtract(const Duration(hours: 1));
    await t.pumpWidget(tile(2));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = end;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.text('虚构正文'), findsNothing);
    await t.pumpWidget(tile(3));
    expect(find.text('虚构正文'), findsNothing);
    expect(expired, 3);
  });
  testWidgets('同步撤销独立于恢复、永久清除和换号', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    const owner = '虚构甲';
    for (final restore in [true, false]) {
      final id =
          (await diaryRows(
                owner,
                append: {
                  'author': owner,
                  'body': '虚构文字',
                  'recipients': [
                    {'id': '乙'},
                  ],
                },
              )).first['id']
              as String;
      final original = (await diaryRows(owner)).first;
      await markTextPending(owner, original, true);
      expect((await diaryRows(owner)).first["textPending"], true);
      expect(await pendingLife(owner), isEmpty);
      expect(await diaryRows("虚构乙"), isEmpty);
      await markTextPending(owner, original, false);
      expect((await diaryRows(owner)).first["textPending"], isNull);
      await pendingLife(owner, begin: id);
      await rememberStoppedShare(owner, id, 1, () => true);
      final stopped = (await diaryRows(owner)).first;
      expect(stopped['recipients'], isNull);
      await markTextPending(
        owner,
        stopped,
        true,
        restartGeneration: 1,
        selection: [
          {'family': '虚构家庭', 'id': '乙'},
        ],
      );
      final again = (await diaryRows(owner)).first;
      await pendingLife(owner, begin: id);
      await markTextPending(owner, again, false);
      final row = (await diaryRows(
        owner,
        trash: true,
        includeTrash: true,
        edit: (id: id, version: 0, text: '', active: () => true),
      )).firstWhere((r) => r['id'] == id);
      if (restore) {
        await restoreDiary(owner, row, ok);
        expect((await diaryRows(owner)).first['recipients'], isNull);
      } else {
        await eraseTrash(
          owner,
          id,
          'permanent',
          ok,
          diaryVersion: row['version'],
        );
      }
      expect(await pendingLifeStops(owner), {id: 1});
      expect(await pendingLife('虚构乙'), isEmpty);
      expect(await pendingLife(owner), [id]);
      expect(await pendingLife(owner, complete: id), isEmpty);
    }
  });
  testWidgets('旧备份与离线回写、撤权回滚、引用和到期清理', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    const owner = '虚构甲';
    final work = (await todoRows(owner, append: '独立作品', verify: ok)).single;
    final row = (await diaryRows(
      owner,
      append: {'author': owner, 'body': '虚构日记'},
    )).single;
    final id = row['id'] as String;
    final secret = (await const FlutterSecureStorage().readAll()).values.single;
    Database open() {
      final db = sqlite3.open(dir.listSync().single.path);
      db.execute("PRAGMA key = '$secret'");
      return db;
    }

    var db = open();
    final backup = db.select('SELECT payload FROM diary').single['payload'];
    for (final copy in ['共用', '单独']) {
      db.execute(
        "INSERT INTO derivatives VALUES('diary',?,'索引',X'CD','推荐',?)",
        [id, copy],
      );
      db.execute("INSERT INTO copies VALUES(?,X'AB')", [copy]);
    }
    db.execute(
      "INSERT INTO derivatives VALUES('todos',?,'独立',NULL,NULL,'共用')",
      [work.id],
    );
    db.close();
    int auth = 0;
    await expectLater(
      managePreviewCache(owner, () async => ++auth == 1, clear: true),
      throwsStateError,
    );
    expect(await managePreviewCache(owner, ok, clear: false), 2);
    expect(await managePreviewCache(owner, ok, clear: true), 2);
    expect(await managePreviewCache(owner, ok, clear: true), 0);
    db = open();
    expect(
      db.select('SELECT * FROM derivatives WHERE preview IS NOT NULL'),
      isEmpty,
    );
    expect(db.select("SELECT * FROM copies WHERE content=X'AB'"), hasLength(2));
    expect(
      db.select(
        "SELECT * FROM derivatives WHERE search='索引' AND recommendation='推荐'",
      ),
      hasLength(2),
    );
    expect(db.select('SELECT * FROM policy_log'), hasLength(5));
    db.execute('UPDATE policy_log SET at_ms=?', [
      DateTime.now().subtract(const Duration(days: 15)).millisecondsSinceEpoch,
    ]);
    db.close();
    await diaryRows(owner);
    db = open();
    expect(
      db.select("SELECT * FROM policy_log WHERE event='checked'"),
      hasLength(3),
    );
    expect(
      db.select("SELECT * FROM policy_log WHERE event='cleared'"),
      isEmpty,
    );
    db.execute('UPDATE policy_log SET at_ms=0');
    db.close();
    await diaryRows(owner);
    db = open();
    expect(db.select('SELECT * FROM policy_log'), isEmpty);
    db.close();
    final file = File(dir.listSync().single.path);
    final snapshot = Directory.systemTemp.createTempSync();
    addTearDown(() => snapshot.deleteSync(recursive: true));
    final old = file.copySync('${snapshot.path}/old.db');
    final bin = (await diaryRows(
      owner,
      trash: true,
      includeTrash: true,
      edit: (id: id, text: '', version: 0, active: () => true),
    )).single;
    int checks = 0;
    await expectLater(
      eraseTrash(
        owner,
        id,
        'legal',
        () async => ++checks == 1,
        diaryVersion: 1,
      ),
      throwsStateError,
    );
    expect((await diaryRows(owner, includeTrash: true)).single['id'], id);
    await eraseTrash(owner, id, 'withdraw', ok, diaryVersion: 1);
    await expectLater(restoreDiary(owner, bin, ok), throwsStateError);
    await expectLater(diaryRows(owner, append: row), throwsStateError);
    db = open();
    expect(
      () => db.execute('INSERT OR REPLACE INTO diary VALUES(?,?,?)', [
        id,
        owner,
        backup,
      ]),
      throwsA(isA<SqliteException>()),
    );
    db.execute("ATTACH DATABASE ? AS old KEY '$secret'", [old.path]);
    for (final table in ['diary', 'recorded', 'derivatives']) {
      expect(
        () => db.execute(
          "INSERT OR REPLACE INTO $table SELECT * FROM old.$table WHERE id=?",
          [id],
        ),
        throwsA(isA<SqliteException>()),
      );
    }
    expect(
      () => db.execute("INSERT INTO drafts VALUES(?,'离线编辑')", [id]),
      throwsA(isA<SqliteException>()),
    );
    expect(
      () => db.execute(
        "INSERT INTO copies SELECT * FROM old.copies WHERE id='单独'",
      ),
      throwsA(isA<SqliteException>()),
    );
    expect(db.select("SELECT * FROM recorded WHERE kind='diary'"), isEmpty);
    expect(db.select('SELECT search FROM derivatives').single['search'], '独立');
    expect(db.select('SELECT id FROM copies').single['id'], '共用');
    db.close();
    old.copySync(file.path);
    expect(await diaryRows(owner, includeTrash: true), isEmpty);
    expect((await todoRows(owner)).single.id, work.id);
    await trashRow(owner, work, ok);
    db = open();
    db.execute('UPDATE todos SET deleted_ms=1');
    db.close();
    expect(await todoRows(owner, trash: true), isEmpty);
    db = open();
    expect(
      () => db.execute(
        "INSERT INTO derivatives VALUES('todos',?,'旧预览',NULL,NULL,NULL)",
        [work.id],
      ),
      throwsA(isA<SqliteException>()),
    );
    db.close();
    old.copySync(file.path);
    expect(await todoRows(owner), isEmpty);
    expect(await diaryRows(owner), isEmpty);
    db = open();
    expect(db.select('SELECT * FROM copies'), isEmpty);
    expect(db.select('SELECT * FROM derivatives'), isEmpty);
    db.close();
  });
  testWidgets('旧版库升级、指派回执不符和依法立即清除', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    const owner = '虚构乙';
    final work = (await todoRows(owner, append: '独立待办', verify: ok)).single;
    final secret = (await const FlutterSecureStorage().readAll()).values.single;
    final db = sqlite3.open(dir.listSync().single.path);
    db.execute("PRAGMA key = '$secret'");
    for (final trigger in db.select(
      "SELECT name FROM sqlite_master WHERE type='trigger' AND (name LIKE 'block_%' OR name LIKE 'live_%')",
    )) {
      db.execute("DROP TRIGGER ${trigger['name']}");
    }
    db.execute(
      'DROP TABLE erased; DROP TABLE derivatives; DROP TABLE copies; PRAGMA user_version=10;',
    );
    db.close();
    expect((await todoRows(owner)).single, work);
    await todoState(owner, work.id, 'sent', ok);
    final sent = (await todoRows(owner)).single;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    await trashRow(owner, sent, ok, remoteMs: stamp);
    final bin = (await todoRows(owner, trash: true)).single;
    Future<void> run(int? ms) =>
        eraseTrash(owner, bin.id, 'legal', ok, todo: bin, receipt: ms);
    await expectLater(run(null), throwsStateError);
    await expectLater(run(stamp + 1), throwsStateError);
    await run(stamp);
    expect(await todoRows(owner, trash: true), isEmpty);
    await expectLater(
      restoreTodo(owner, bin, ok, receipt: stamp),
      throwsStateError,
    );
  });
}
