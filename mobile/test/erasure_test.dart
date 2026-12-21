import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:yangyang/features/delete_dialog.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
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
