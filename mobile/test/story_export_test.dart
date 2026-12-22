import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const base = {
    'author': 'fiction',
    'kind': '时光日记',
    'body': '可导出',
    'subject': '虚构',
    'time': '2026-12-22T10:00:00',
  };
  test('成员引用和每个标记都必须核权', () {
    final row = {
      ...base,
      'journalFamily': 'home',
      'memberKey': 'member:home:me',
      'recipients': [],
    };
    expect(ownsStory(row, 'fiction', 'home', 'me'), isTrue);
    for (final patch in [
      {'memberKey': 'member:home:other'},
      {
        'journalPeople': {'member:home:me': '自己', 'member:home:other': '家人'},
      },
      {
        'journalPeople': {'member:other:me': '跨家'},
      },
      {'author': 'someone'},
      {'viewOnly': true},
      {'revoked': true},
      {'expiresAt': 1},
      {'trashedAt': 1},
    ]) {
      expect(ownsStory({...row, ...patch}, 'fiction', 'home', 'me'), isFalse);
    }
  });
  test('只写已选正文，缺件不含无权资料，故障和失权关闭输出', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    messenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final selected = <String>{};
    for (final extra in [
      {'body': '未选'},
      {'body': '无权', 'viewOnly': true, 'photoHash': 'x'},
      {'photoHash': 'x', 'draft': '私密草稿'},
      {'privateAttachment': true, 'photoHash': 'x'},
    ]) {
      final rows = await diaryRows(
        'fiction',
        append: {...base, ...extra},
        appendActive: () => true,
      );
      if (extra['body'] != '未选') selected.add(rows.first['id']);
    }
    var valid = true;
    Future<StoryPlan> run([StoryPlan? plan]) => exportStories(
      'fiction',
      null,
      null,
      selected,
      () async => valid,
      () => valid,
      confirm: plan,
    );
    final plan = await run();
    expect(plan.count, 2);
    expect(plan.summary, contains('缺件 1 件'));
    expect(plan.summary, isNot(contains('虚构')));
    for (final mode in ['full', 'family', 'session', 'stale', 'ok']) {
      valid = mode != 'session';
      bool? saved;
      final files = <String>[];
      messenger.setMockMethodCallHandler(clipChannel, (call) async {
        if (call.method == 'finishStories') {
          saved = call.arguments;
          return null;
        }
        if (mode == 'full') throw PlatformException(code: 'space');
        if (mode == 'family') valid = false;
        files.add(utf8.decode(call.arguments['bytes']));
        return null;
      });
      if (mode == 'stale') selected.remove(selected.last);
      if (mode == 'ok') {
        await run(await run());
        expect(files, ['可导出']);
      } else {
        await expectLater(run(plan), throwsA(anything));
      }
      expect(saved, mode == 'ok');
      if (mode == 'session' || mode == 'stale') expect(files, isEmpty);
    }
    final selectedId = selected.last;
    final before = await run();
    var writes = 0;
    messenger.setMockMethodCallHandler(clipChannel, (call) async {
      if (call.method == 'writeStory') writes++;
      return null;
    });
    final changed = await diaryRows(
      'fiction',
      edit: (id: selectedId, version: 0, text: '新的正文', active: () => true),
    );
    await expectLater(run(before), throwsStateError);
    final beforeTags = await run();
    await setJournalPeople(
      'fiction',
      changed.singleWhere((r) => r['id'] == selectedId),
      'home',
      {'member:home:other': '其他人'},
      () => true,
    );
    await expectLater(run(beforeTags), throwsStateError);
    expect(writes, 0);
  });
}
