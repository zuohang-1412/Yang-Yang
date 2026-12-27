import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'package:flutter/services.dart';
import 'package:yangyang/features/diary_store.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  testWidgets('已发送待办核对删除回执、撤权回滚、旧指派隔离', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );

    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;

    for (final days in [7, 30]) {
      final owner = '禾$days';
      final row = (await todoRows(owner, append: '虚构待办', verify: ok)).single;
      await todoState(owner, row.id, 'sent', ok);
      final sent = (await todoRows(owner)).single;
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await rememberTrashDays(owner, sent, days, ok);
      await trashRow(owner, sent, ok, remoteMs: stamp);
      final bin = (await todoRows(owner, trash: true)).single;
      expect(bin.trashDays, days);
      final end = stamp + Duration(days: days).inMilliseconds;
      Future<void> run({
        int? receipt = -1,
        int delta = -1,
        Future<bool> Function()? verify,
      }) => restoreTodo(
        owner,
        bin,
        verify ?? ok,
        receipt: receipt == -1 ? stamp : receipt,
        clock: () => DateTime.fromMillisecondsSinceEpoch(end + delta),
      );
      await expectLater(run(receipt: null), throwsStateError);
      await expectLater(run(receipt: stamp + 1), throwsStateError);
      await expectLater(run(delta: 0), throwsStateError);
      await expectLater(run(delta: 1), throwsStateError);
      int checks = 0;
      await expectLater(
        run(verify: () async => ++checks == 1),
        throwsStateError,
      );
      expect(checks, 2);
      expect(await todoRows(owner), isEmpty);
      expect((await todoRows(owner, trash: true)).single, bin);
      await run();
      await expectLater(run(), throwsStateError);
      await expectLater(
        trashRow(owner, sent, ok, remoteMs: stamp),
        throwsStateError,
      );
      await todoState(owner, row.id, 'sent', ok);
      final restored = (await todoRows(owner)).single;
      expect(restored.id, isNot(row.id));
      expect(restored.state, isNull);
      expect(restored.title, row.title);
      expect(restored.peer, 0);
      expect(await todoRows(owner, trash: true), isEmpty);
    }
  });
  testWidgets('回收站期限、撤权、换号和重复恢复', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );

    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;

    for (final days in [30, 7]) {
      final r = (await diaryRows(
        "甲",
        append: {
          "author": "甲",
          "body": "虚构",
          "backup": true,
          "recipients": ["乙"],
        },
      )).first;
      final bin = (await diaryRows(
        "甲",
        trash: true,
        trashDays: days,
        includeTrash: true,
        edit: (id: r["id"] as String, text: "", version: 0, active: () => true),
      )).first;
      final end = DateTime.parse(bin["expiresAt"]);
      expect(
        end.difference(DateTime.parse(bin["trashedAt"])),
        Duration(days: days),
      );
      Future<void> run(
        int delta, {
        String owner = "甲",
        Future<bool> Function()? verify,
      }) => restoreDiary(
        owner,
        bin,
        verify ?? ok,
        clock: () => end.add(Duration(microseconds: delta)),
      );
      await expectLater(run(0), throwsStateError);
      await expectLater(run(1), throwsStateError);
      await expectLater(run(-1, verify: () async => false), throwsStateError);
      await expectLater(run(-1, owner: "乙"), throwsStateError);
      await run(-1);
      await expectLater(run(-1), throwsStateError);
      final restored = (await diaryRows("甲")).first;
      expect(restored["id"], r["id"]);
      expect(restored["backup"], false);
      expect(restored.containsKey("recipients"), false);
      expect(restored["version"], 2);
    }
  });
  testWidgets('保存期限限定本人本机，预览变化或撤权回滚', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );

    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    const k = LocalKind.diary;
    expect(plannedDay('2028-02-24', null, 7), '2028-03-02');
    expect(plannedDay('2028-02-24', '2028-12-31', 30), '2029-01-30');
    for (final extra in <Map<String, dynamic>>[
      {},
      {'backup': true},
      {
        'recipients': ['乙'],
      },
      {'memberKey': '孩子'},
      {'trashedAt': '昨天'},
    ]) {
      await diaryRows(
        '甲',
        append: {
          'author': '甲',
          'backup': false,
          'body': '旧日记',
          'time': '2000-01-01',
          ...extra,
        },
      );
    }
    Future<Plan> plan(int days, [String? consent]) =>
        retention('甲', k, ok, days: days, consent: consent);
    await expectLater(plan(8), throwsStateError);
    final p = await plan(90);
    expect(p.items.single, contains(plannedDay(p.start, null, 90)));
    await plan(90, p.digest);
    final shorter = await plan(7);
    expect((await retention('甲', k, ok)).days, 90);
    expect((await retention('乙', k, ok)).days, 0);
    expect((await retention('甲', LocalKind.todos, ok)).days, 0);
    await diaryRows(
      '甲',
      append: {'author': '甲', 'backup': false, 'body': '新增'},
    );
    await expectLater(plan(7, shorter.digest), throwsStateError);
    final fresh = await plan(7);
    int calls = 0;
    await expectLater(
      retention(
        '甲',
        k,
        () async => ++calls < 3,
        days: 7,
        consent: fresh.digest,
      ),
      throwsStateError,
    );
    expect((await retention('甲', k, ok)).days, 90);
    await plan(7, fresh.digest);
    expect((await retention('甲', k, ok)).days, 7);
    expect(await diaryRows('甲', includeTrash: true), hasLength(6));
    await todoRows('甲', append: '本人待办', verify: ok);
    expect(
      (await retention('甲', LocalKind.todos, ok, days: 30)).items.single,
      contains('本人待办'),
    );
  });
  testWidgets('账号缓存不能在退出或换号时退回本机模式读取', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (_) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const vault = FlutterSecureStorage();
    const owner = 'YY0000000264';
    final row = (await diaryRows(
      owner,
      append: {
        'author': owner,
        'body': '秘密',
        'time': DateTime.now().toIso8601String(),
        'subject': '自己',
      },
    )).single;
    expect(row['body'], '秘密');
    final restored = Directory.systemTemp.createTempSync();
    addTearDown(() => restored.deleteSync(recursive: true));
    final source = dir.listSync().single as File;
    final copy = source.copySync(
      '${restored.path}/${source.uri.pathSegments.last}',
    );
    final original = copy.readAsBytesSync();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (_) async => restored.path,
    );
    await expectLater(diaryRows(owner), throwsStateError);
    await expectLater(
      diaryRows(owner, append: {'author': owner, 'body': '冒写'}),
      throwsStateError,
    );
    await vault.write(key: IdentityRepository.sessionKey, value: 'parent');
    await vault.write(
      key: IdentityRepository.bindingKey,
      value: '${sha256.convert(utf8.encode("parent"))}:YY0000000265',
    );
    await expectLater(diaryRows(owner, recordId: row['id']), throwsStateError);
    await expectLater(timelineRows(owner), throwsStateError);
    await expectLater(homeSummary(owner, DateTime.now()), throwsStateError);
    await expectLater(
      diaryRows(owner, append: {'author': owner, 'body': '冒写'}),
      throwsStateError,
    );
    expect(copy.readAsBytesSync(), original);
    final key = (await vault.readAll()).entries
        .singleWhere((e) => e.key.startsWith('diary-development-'))
        .value;
    final db = sqlite3.open(copy.path);
    db.execute("PRAGMA key = '$key'");
    db.execute('BEGIN');
    db.execute('CREATE TABLE account_record_import(done INTEGER NOT NULL)');
    db.execute('ROLLBACK');
    db.close();
    await expectLater(diaryRows(owner), throwsStateError);
  }, skip: !serverRecordsEnabled);
  testWidgets('本机版独自记事、备份逐篇另选、换号锁定', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    const vault = FlutterSecureStorage();
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'a',
      IdentityRepository.bindingKey: '${sha256.convert(utf8.encode("a"))}:禾',
    });
    expect(await diaryRows("禾"), isEmpty);
    Future<void> open() async {
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: Diary(key: UniqueKey())),
        ),
      );
      await t.pumpAndSettle();
    }

    expect(await diaryRows('禾'), isEmpty);
    await open();
    expect(
      find.byKey(const ValueKey('entryBody')),
      findsOneWidget,
      reason: t.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(),
    );
    for (final s in ['晴天的虚构日记样本', '雨']) {
      await t.enterText(find.byKey(const ValueKey('entryBody')), s);
      if (s == '雨') {
        await t.ensureVisible(find.text('记录选项'));
        await t.tap(find.text('记录选项'));
        await t.pumpAndSettle();
        await t.pumpAndSettle();
        await t.scrollUntilVisible(
          find.text('本篇加入个人备份'),
          160,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('本篇加入个人备份'));
        await t.pump();
      }
      await t.scrollUntilVisible(
        find.text('保存到本机'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('保存到本机'));
      await t.pumpAndSettle();
    }
    final values = await vault.readAll();
    expect(values.length, 3);
    final rows = await diaryRows('禾');
    expect(rows.map((r) => r['id']).toSet(), hasLength(2));
    final bytes = (dir.listSync().single as File).readAsBytesSync();
    expect(latin1.decode(bytes), isNot(contains('SQLite format')));
    expect(
      latin1.decode(bytes),
      isNot(contains(latin1.decode(utf8.encode('晴天的虚构日记样本')))),
    );
    final file = dir.listSync().single as File;
    final slot = values.keys.singleWhere(
      (k) => k.startsWith('diary-development-'),
    );
    final db = sqlite3.open(file.path);
    db.execute("PRAGMA key = '${values[slot]}'");
    db.execute('DROP TABLE todos');
    db.execute('DROP TABLE drafts');
    db.execute('PRAGMA user_version=1');
    db.close();
    final original = rows.first;
    expect(await diaryRows('禾'), rows);
    final v2 = sqlite3.open(file.path);
    v2.execute("PRAGMA key = '${values[slot]}'");
    v2.execute('DROP TABLE todos');
    v2.execute('INSERT INTO drafts VALUES (?, ?)', [original['id'], '草稿']);
    v2.execute('PRAGMA user_version=2');
    v2.close();
    await Future.wait([
      for (var i = 0; i < 3; i++)
        todoRows('禾', append: '周末去看海', verify: () async => true),
    ]);
    final todos = await todoRows('禾');
    expect(todos.map((e) => e.id).toSet(), hasLength(3));
    expect(todos.map((e) => e.title), everyElement('周末去看海'));
    await expectLater(
      todoRows('禾', append: '失效', verify: () async => false),
      throwsStateError,
    );
    expect(await todoRows('禾'), todos);
    expect(await todoRows('远'), isEmpty);
    expect(await diaryRows('禾'), [
      {...original, 'draft': '草稿'},
      ...rows.skip(1),
    ]);
    await todoState('禾', todos.first.id, 'draft:阿远', () async => true);
    expect((await todoRows('禾')).first.state, 'draft:阿远');
    await todoDue('禾', todos.first.id, 1800000000000, () async => true);
    expect((await todoRows('禾')).first.due, 1800000000000);
    final dueDay = DateTime.fromMillisecondsSinceEpoch(1800000000000);
    final summary = await homeSummary('禾', dueDay);
    expect(summary.todos.single.title, '周末去看海');
    expect(summary.recent.map((e) => e.subject), ['自己', '自己']);
    expect(
      (await homeSummary('禾', dueDay.add(const Duration(days: 1)))).todos,
      isEmpty,
    );
    expect((await homeSummary('远', dueDay)).recent, isEmpty);
    expect(await todoRows('远'), isEmpty);
    await todoState('禾', todos.first.id, 'retry:ref', () async => true);
    expect((await todoRows('禾')).first.state, 'retry:ref');
    final beforeDiary = await diaryRows('禾');
    final beforeTodos = await todoRows('禾');
    final v13 = sqlite3.open(file.path);
    v13.execute("PRAGMA key = '${values[slot]}'");
    v13.execute('DROP TABLE inventory_uses');
    v13.execute('DROP TABLE inventory_batches');
    v13.execute('DROP TABLE inventory');
    v13.execute('DROP TABLE inventory_mask');
    v13.execute('PRAGMA user_version=13');
    v13.close();
    expect((await localInventory('禾', () async => true)).items, isEmpty);
    expect(await diaryRows('禾'), beforeDiary);
    expect(await todoRows('禾'), beforeTodos);
    // Trial v14 had share generations but no inventory. Dev v14 had
    // inventory and no generation. Both must converge without losing rows.
    final trial = sqlite3.open(file.path);
    trial.execute("PRAGMA key = '${values[slot]}'");
    trial.execute('DROP TABLE inventory_uses');
    trial.execute('DROP TABLE inventory_batches');
    trial.execute('DROP TABLE inventory');
    trial.execute('DROP TABLE inventory_mask');
    trial.execute("INSERT INTO life_out VALUES('trial',1,3)");
    trial.execute('PRAGMA user_version=14');
    trial.close();
    expect((await localInventory('禾', () async => true)).items, isEmpty);
    expect(await todoRows('禾'), beforeTodos);
    final dev = sqlite3.open(file.path);
    dev.execute("PRAGMA key = '${values[slot]}'");
    expect(
      dev
          .select("SELECT generation FROM life_out WHERE id='trial'")
          .single['generation'],
      3,
    );
    dev.execute('ALTER TABLE life_out DROP COLUMN generation');
    dev.execute('PRAGMA user_version=17');
    dev.close();
    expect(await diaryRows('禾'), beforeDiary);
    final v3 = sqlite3.open(file.path);
    v3.execute("PRAGMA key = '${values[slot]}'");
    expect(v3.select('PRAGMA user_version').single['user_version'], 18);
    final out = v3.select("SELECT * FROM life_out WHERE id='trial'").single;
    expect(out['generation'], 0);
    expect(out['pending'], 1);
    v3.execute("DELETE FROM life_out WHERE id='trial'");
    v3.execute('ALTER TABLE life_out DROP COLUMN generation');
    v3.execute('DROP TABLE durable_costs');
    v3.execute('DROP TABLE inventory_uses');
    v3.execute('DROP TABLE inventory_batches');
    v3.execute('DROP TABLE inventory');
    const oldSchema =
        'CREATE TABLE inventory(id TEXT PRIMARY KEY NOT NULL,name TEXT NOT NULL,location TEXT NOT NULL,quantity INTEGER NOT NULL CHECK(quantity BETWEEN 1 AND 99999999),unit TEXT NOT NULL,photo BLOB)';
    v3.execute(oldSchema);
    v3.execute("INSERT INTO inventory VALUES('old','酸奶','冰箱',2,'盒',NULL)");
    v3.execute('PRAGMA user_version=14');
    v3.close();
    final oldItem = (await localInventory('禾', () async => true)).items.single;
    expect(oldItem['quantity'], 2);
    expect(oldItem['batches'], isEmpty);
    final v15 = sqlite3.open(file.path);
    v15.execute("PRAGMA key = '${values[slot]}'");
    v15.execute('DROP TABLE inventory_uses');
    v15.execute('DROP TABLE inventory_batches');
    v15.execute('DROP TABLE inventory');
    v15.execute(oldSchema);
    v15.execute("INSERT INTO inventory VALUES('old','酸奶','冰箱',2,'盒',NULL)");
    v15.execute(
      'CREATE TABLE inventory_batches(id TEXT PRIMARY KEY NOT NULL,item TEXT NOT NULL REFERENCES inventory(id),quantity INTEGER NOT NULL CHECK(quantity BETWEEN 1 AND 99999999),bought TEXT NOT NULL,cents INTEGER NOT NULL CHECK(cents BETWEEN 0 AND 9999999999),expires TEXT NOT NULL)',
    );
    v15.execute(
      "INSERT INTO inventory_batches VALUES('batch','old',1,'2024-01-01',350,'2024-01-02')",
    );
    v15.execute('PRAGMA user_version=15');
    v15.close();
    await localInventory(
      '禾',
      () async => true,
      use: (
        discard: false,
        id: 'old-use',
        item: 'old',
        batch: 'batch',
        quantity: 1,
      ),
    );
    final v16 = sqlite3.open(file.path);
    v16.execute("PRAGMA key = '${values[slot]}'");
    v16.execute('ALTER TABLE inventory_uses DROP COLUMN discarded');
    v16.execute('PRAGMA user_version=16');
    v16.close();
    final zero = (await localInventory(
      '禾',
      () async => true,
      use: (
        discard: true,
        id: 'old-left',
        item: 'old',
        batch: null,
        quantity: 1,
      ),
    )).items.single;
    expect(zero['quantity'], 0);
    expect(zero['batches'].single['cents'], 350);
    expect(zero['uses'], hasLength(2));
    expect(zero['uses'].last['discarded'], 0);
    expect(zero['uses'].first['discarded'], 1);
    expect(zero['costs'], isEmpty);
    await localInventory(
      '禾',
      () async => true,
      cost: (
        item: 'old',
        source: '',
        repair: 5,
        resale: 0,
        times: 0,
        revision: 0,
      ),
    );
    expect(
      (await localInventory(
        '禾',
        () async => true,
      )).items.single['costs']['']['repair'],
      5,
    );
    final reopened = sqlite3.open(file.path);
    reopened.execute("PRAGMA key = '${values[slot]}'");
    expect(
      reopened.select('SELECT count(assignee) AS n FROM todos').single['n'],
      0,
    );
    reopened.execute('DELETE FROM drafts');
    reopened.execute('ALTER TABLE todos DROP COLUMN deleted_ms');
    reopened.execute('ALTER TABLE todos DROP COLUMN past');
    reopened.execute('ALTER TABLE todos DROP COLUMN mine');
    reopened.execute('ALTER TABLE todos DROP COLUMN peer');
    reopened.execute('ALTER TABLE todos DROP COLUMN due_ms');
    reopened.execute('PRAGMA user_version=4');
    reopened.close();
    final upgraded = await todoRows('禾');
    expect(upgraded.first.state, 'retry:ref');
    expect(upgraded.first.due, 0);
    final v5 = sqlite3.open(file.path);
    v5.execute("PRAGMA key = '${values[slot]}'");
    v5.execute('ALTER TABLE todos DROP COLUMN deleted_ms');
    v5.execute('ALTER TABLE todos DROP COLUMN past');
    v5.execute('ALTER TABLE todos DROP COLUMN mine');
    v5.execute('ALTER TABLE todos DROP COLUMN peer');
    v5.execute('PRAGMA user_version=5');
    v5.close();
    expect(await todoRows('禾'), upgraded);
    final id = (await todoRows(
      '禾',
      append: '个人',
      verify: () async => true,
    )).first.id;
    await expectLater(
      markTodo('禾', id, 1, () async => false),
      throwsStateError,
    );
    await markTodo('远', id, 2, () async => true);
    expect((await todoRows('禾')).first.mine, 0);
    await Future.wait([
      for (final ms in [3, 4]) markTodo('禾', id, ms, () async => true),
    ]);
    final v6 = sqlite3.open(file.path);
    v6.execute("PRAGMA key = '${values[slot]}'");
    v6.execute('ALTER TABLE todos DROP COLUMN deleted_ms');
    v6.execute('ALTER TABLE todos DROP COLUMN past');
    v6.execute('PRAGMA user_version=6');
    v6.close();
    final done = (await todoRows('禾')).first;
    expect(done.mine, 3);
    await expectLater(
      reopenLocal('禾', done, 5, () async => false),
      throwsStateError,
    );
    await reopenLocal('远', done, 5, () async => true);
    expect((await todoRows('禾')).first, done);
    await Future.wait([
      for (final ms in [5, 6]) reopenLocal('禾', done, ms, () async => true),
    ]);
    await markTodo('禾', id, 7, () async => true, expectedPast: done.past);
    final openRow = (await todoRows('禾')).first;
    expect(openRow.mine, 0);
    expect(openRow.past, '3,5;');
    await markTodo('禾', id, 3, () async => true, expectedPast: openRow.past);
    await reopenLocal('禾', done, 8, () async => true);
    expect((await todoRows('禾')).singleWhere((r) => r.id == id).mine, 3);
    expect(await todoRows('远'), isEmpty);
    await expectLater(
      todoDue('禾', upgraded.first.id, 1800000000000, () async => true),
      throwsStateError,
    );
    expect(await diaryRows('禾'), rows);
    final v7 = sqlite3.open(file.path);
    v7.execute("PRAGMA key = '${values[slot]}'");
    v7.execute('ALTER TABLE todos DROP COLUMN deleted_ms');
    v7.execute('PRAGMA user_version=7');
    v7.close();
    final before = (await todoRows('禾')).singleWhere((r) => r.id == id);
    await editTitle('禾', before, '保留草稿', () async => true, shared: true);
    await expectLater(
      trashRow('禾', before, () async => false),
      throwsStateError,
    );
    await expectLater(
      trashRow('禾', openRow, () async => true),
      throwsStateError,
    );
    await trashRow('禾', before, () async => true, days: 7);
    await markTodo('禾', id, 22, () async => true, expectedPast: before.past);
    final removed = (await todoRows('禾', trash: true)).single;
    expect(removed.deletedMs, greaterThan(0));
    expect(removed.mine, before.mine);
    expect(removed.past, before.past);
    expect((await todoRows('禾')).any((r) => r.id == id), isFalse);
    expect(await todoRows('远', trash: true), isEmpty);
    await expectLater(
      editTitle('禾', before, '迟到修改', () async => true, shared: true),
      throwsStateError,
    );
    expect((await todoDrafts('禾'))[id], '保留草稿');
    expect(removed.trashDays, 7);
    await expectLater(
      restoreTodo('禾', removed, () async => false),
      throwsStateError,
    );
    await restoreTodo('禾', removed, () async => true);
    await expectLater(
      restoreTodo('禾', removed, () async => true),
      throwsStateError,
    );
    expect((await todoRows('禾')).singleWhere((r) => r.id == id).state, isNull);
    expect(await diaryRows('禾'), rows);
    Future<List<Map<String, dynamic>>> edit(
      String text, {
      String owner = '禾',
      bool active = true,
      bool trash = false,
      int version = 0,
    }) => diaryRows(
      owner,
      trash: trash,
      edit: (
        id: original['id'] as String,
        text: text,
        version: version,
        active: () => active,
      ),
    );
    expect(await diaryRows('禾'), rows);
    await expectLater(edit('拒绝', active: false), throwsStateError);
    final changed = await edit('修改后');
    expect(changed.first, {...original, 'body': '修改后', 'version': 1});
    await edit('另一端');
    expect((await diaryRows('禾')).first, {...changed.first, 'draft': '另一端'});
    await expectLater(edit('', trash: true), throwsStateError);
    await expectLater(
      edit('', owner: '雨', version: 1, trash: true),
      throwsStateError,
    );
    final blocked = sqlite3.open(file.path);
    blocked.execute("PRAGMA key = '${values[slot]}'");
    blocked.execute(
      "CREATE TRIGGER noedit BEFORE UPDATE ON diary BEGIN SELECT RAISE(ABORT,'failed'); END",
    );
    blocked.execute(
      "CREATE TRIGGER block BEFORE INSERT ON diary BEGIN SELECT RAISE(ABORT,'failed'); END",
    );
    blocked.close();
    await expectLater(edit('', version: 1, trash: true), throwsA(anything));
    await expectLater(edit('失败', version: 1), throwsA(anything));
    expect((await diaryRows('禾')).first, {...changed.first, 'draft': '另一端'});
    await t.ensureVisible(find.byKey(const ValueKey('entryBody')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('entryBody')), '保留输入');
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('保存到本机'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    await t.tap(find.text('保存到本机'));
    await t.pumpAndSettle();
    expect(find.text('保留输入'), findsOneWidget);
    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(find.text('已加密保存在本机'), findsNothing);
    expect(await diaryRows('禾'), hasLength(2));
    final unlocked = sqlite3.open(file.path);
    unlocked.execute("PRAGMA key = '${values[slot]}'");
    unlocked.execute('DROP TRIGGER noedit');
    unlocked.close();
    expect(await edit('', version: 1, trash: true), [rows.last]);
    expect((await homeSummary('禾', dueDay)).recent, hasLength(1));
    await expectLater(edit('复活', version: 1), throwsStateError);
    expect(await diaryRows('禾'), [rows.last]);
    final saved = file.readAsBytesSync();
    await vault.delete(key: slot);
    await expectLater(diaryRows('禾'), throwsStateError);
    expect(file.readAsBytesSync(), saved);
    expect(await vault.read(key: slot), isNull);
    expect(await diaryRows('雨'), isEmpty);
    await expectLater(edit('越权', owner: '雨'), throwsStateError);
    expect(rows.map((e) => e['backup']), [true, false]);
    expect(rows.last['subject'], '自己');
    expect(rows.last['author'], '禾');
    await t.ensureVisible(find.text('补记发生时间'));
    await t.pumpAndSettle();
    await t.tap(find.text('补记发生时间'));
    await t.pumpAndSettle();
    expect(find.byType(TextFormField), findsOneWidget);
    await vault.write(key: IdentityRepository.sessionKey, value: 'b');
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await open();
    expect(find.textContaining('请先联网'), findsOneWidget);
    final scoped = (await diaryRows(
      '甲',
      append: {
        'author': '甲',
        'body': '旧',
        'recipients': [
          {'family': 'A', 'id': '乙', 'name': '禾', 'version': 1},
        ],
      },
    )).single;
    final edited = (await diaryRows(
      '甲',
      edit: (
        id: scoped['id'] as String,
        version: 0,
        text: '新',
        active: () => true,
      ),
    )).single;
    expect(edited['recipients'], scoped['recipients']);
    expect(edited['body'], '新');
    expect(await diaryRows('乙'), isEmpty);
    expect(await diaryRows('后来加入的同名成员'), isEmpty);
  }, skip: serverRecordsEnabled);
}
