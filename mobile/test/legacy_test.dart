import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/offline_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/legacy.dart';

void main() {
  testWidgets('生产日记存取路径复核原稿、空名单、编辑与回收站', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    for (final empty in [true, false]) {
      final owner = '禾$empty';
      await diaryRows(
        owner,
        append: {
          'author': owner,
          'subject': '自己',
          'date': false,
          'body': '河边',
          'backup': false,
          'time': DateTime.now().toIso8601String(),
          if (empty) 'recipients': [],
          ...offlineFields('日记', '', null),
        },
      );
      final original = (await diaryRows(owner)).single;
      final digest = legacyDiary(owner, original);
      expect(digest, isNotNull);
      final id = original['id'] as String;
      await diaryRows(
        owner,
        edit: (id: id, version: 0, text: '山间', active: () => true),
      );
      final edited = legacyDiary(owner, (await diaryRows(owner)).single);
      expect(edited, isNotNull);
      expect(edited, isNot(digest));
      await diaryRows(
        owner,
        edit: (id: id, version: 1, text: '山间', active: () => true),
        trash: true,
      );
      expect(await diaryRows(owner), isEmpty);
      expect(
        legacyDiary(owner, (await diaryRows(owner, includeTrash: true)).single),
        isNull,
      );
    }
  });

  test('仅本人私人文字日记，空名单可选，修改原稿后旧摘要失效', () {
    const row = <String, dynamic>{
      'id': 'one',
      'author': 'a',
      'kind': '日记',
      'subject': '自己',
      'time': '2025-06-01',
      'body': '河边',
      'recipients': [],
    };
    final digest = legacyDiary('a', row);
    expect(digest, isNotNull);
    expect(legacyDiary('a', {...row, 'body': '山上'}), isNot(digest));
    for (final mix in <Map<String, dynamic>>[
      {'author': 'b'},
      {'subject': '孩子'},
      {'memberKey': 'b'},
      {'journal': true},
      {'journalFamily': 'h'},
      {'viewOnly': true},
      {'permissions': []},
      {'exportAllowed': true},
      {'revoked': false},
      {
        'recipients': ['b'],
      },
      {'kind': '健康'},
      {'temperature': 37},
      {'health': true},
      {'attachment': 'file'},
      {'trashedAt': 'today'},
      {'textSharedVersion': 1},
      {'session': 'test'},
      {'key': 'test'},
    ]) {
      expect(
        legacyDiary('a', {...row, ...mix}),
        isNull,
        reason: mix.keys.single,
      );
    }
  });
}
