import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/original_batch.dart';

void main() {
  test('校验日历与时区，不把非法时间纳入年月', () {
    for (final date in [
      '2023-02-29T00:00:00Z',
      '2024-02-30T01:00:00Z',
      '2024-02-03T24:00:00Z',
      '2024-02-03T20:00:00+14:01',
      '2024-02-03',
    ]) {
      final note = MediaNote(day: '2024-01-01', captured: date);
      expect(note.valid, isFalse);
      expect(note.matches(date.substring(0, 7), '', ''), isFalse);
      expect(
        () => packOriginals({'x/photo': note}, {'x/photo': Uint8List(4)}),
        throwsFormatException,
      );
    }
    expect(
      MediaNote(day: '', captured: '2024-02-29T00:01:02-03:30').valid,
      isTrue,
    );
  });

  test('按拍摄年月、人物、主题交集筛选，缺拍摄时间明确回退', () {
    final note = MediaNote(
      day: '2024-01-02',
      person: '小叶',
      topic: '春游',
      captured: '2023-12-31T23:59:00+08:00',
    );
    expect(note.matches('2023-12', '小叶', '春游'), isTrue);
    expect(note.matches('2024-01', '', ''), isFalse);
    expect(note.matches('', '小禾', '春游'), isFalse);
    expect(MediaNote(day: '2024-01-02').source, '日记日期');
  });
  test('实况必须成对，同名不覆盖，不含私有标识', () {
    final note = MediaNote(day: '2024-01-02', caption: '散步', pair: '一');
    final files = {
      'private/photo': Uint8List.fromList([255, 216]),
      'b/video': Uint8List.fromList([1, 2, 3]),
    };
    expect(
      () => packOriginals({'private/photo': note}, files),
      throwsFormatException,
    );
    final zip = ZipDecoder().decodeBytes(
      packOriginals({for (final id in files.keys) id: note}, files),
    );
    expect(zip.length, 3);
    expect(zip.first.content, files.values.first);
    final manifest = utf8.decode(zip.last.content);
    expect(manifest, contains('散步'));
    expect(manifest, isNot(contains('private')));
  });
}
