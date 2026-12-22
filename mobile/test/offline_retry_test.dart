import 'package:file_selector/file_selector.dart';

import 'dart:io';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/offline_record.dart';

void main() {
  test('无效字段不可保存，旧记录原样重试', () {
    for (final field in [
      ('影像', ''),
      ('健康', 'NaN'),
      ('账目', '0'),
      ('账目', '3.001'),
      ('购物清单', '苹果\n苹果'),
      ('日程', '2027-02-29 12:00'),
    ]) {
      expect(
        () => offlineFields(field.$1, field.$2, null),
        throwsFormatException,
      );
    }
    expect(sharedText({'body': '旧正文', 'time': 'legacy'}), '旧正文');
    final max = sharedText({
      'kind': '购物清单',
      'body': '字' * 500,
      'occurredAt': '2026-01-02',
      'shopping': {for (int i = 0; i < 30; i++) '${"字" * 48}$i': true},
    });
    expect(max.runes.length, lessThanOrEqualTo(20000));
  });

  testWidgets('八类离线记录按账号重开，原图只留本机，发生时间不随重试变化', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    const owner = '虚构甲';
    const at = '2026-01-02T03:04:05.000Z';
    for (final kind in recordKinds) {
      final row = (await diaryRows(
        owner,
        append: {
          'author': owner,
          'body': '虚构$kind',
          'time': '2026-12-22',
          'occurredAt': at,
          ...offlineFields(
            kind,
            {
                  '健康': '36.5',
                  '账目': '5.60',
                  '购物清单': '苹果',
                  '日程': '2027-02-03 09:30',
                }[kind] ??
                '',
            kind == '影像'
                ? await t.runAsync(() => readPhoto(XFile('assets/bud.png')))
                : null,
          ),
        },
      )).first;
      final read = (await diaryRows(owner))
          .singleWhere((r) => r['id'] == row['id']);
      expect(read['kind'], kind);
      expect(sharedText(read), startsWith('$kind · $at'));
      if (kind == '购物清单') {
        await togglePurchase(owner, read, '苹果', () => true);
        expect(details((await diaryRows(owner)).first), '已购 苹果');
        await expectLater(
          togglePurchase(owner, read, '苹果', () => true),
          throwsStateError,
        );
      }
      if (kind == '影像') {
        expect(
          base64Decode(read['photo']),
          File('assets/bud.png').readAsBytesSync(),
        );
      }
    }
    expect(await diaryRows(owner), hasLength(recordKinds.length));
    await todoRows(owner, append: '虚构待办', verify: () async => true);
    expect((await todoRows(owner)).single.title, '虚构待办');
    expect(await diaryRows('虚构乙'), isEmpty);
  });
}
