import 'dart:convert';
import 'dart:io';

import 'package:yangyang/features/archive_package.dart' show recoverArchives;
import 'package:yangyang/features/take_story.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/story_package.dart';

void main() {
  test('本人作品不得来自家庭、只读、撤权、代记或附带他人', () {
    final work = <String, dynamic>{
      'author': '甲',
      'subject': '自己',
      'kind': '日记',
      'body': '作品',
      'readingNote': true,
    };
    expect(portableWork(work, '甲'), isTrue);
    for (final change in [
      {'author': '乙'},
      {'viewOnly': true},
      {
        'permissions': ['view'],
      },
      {'exportAllowed': false},
      {'journalFamily': '原家'},
      {'memberKey': '乙'},
      {'revoked': true},
      {'subject': '孩子'},
      {
        'recipients': ['乙'],
      },
      {'photo': 'p'},
    ]) {
      expect(portableWork({...work, ...change}, '甲'), isFalse);
    }
  });
  test('启动时清理中断的故事包和未写完的分享缓存', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final job = await dir.createTemp('yy-export-story-');
    final share = await Directory('${dir.path}/share_plus').create();
    final copy = await File('${share.path}/story-test.zip').writeAsBytes([0]);
    await File('${job.path}/story-test.zip').writeAsBytes([0, 1]);
    await recoverArchives(dir);
    expect(job.existsSync(), isFalse);
    expect(copy.existsSync(), isFalse);
  });

  test('作品和副本逐件核对，缺件、篡改和额外文件拒绝', () {
    final item = PortableStory(
      '本人作品',
      '甲',
      '2026-01-02',
      '本人',
      '星空',
      'txt',
      utf8.encode('原文'),
    );
    final files = storyFiles([item]);
    expect(readStory(packStory(files)).single.bytes, item.bytes);
    for (final bad in [
      {...files}..remove('1.txt'),
      {
        ...files,
        '1.txt': [1],
      },
      {
        ...files,
        'cover': [2],
      },
      {
        ...files,
        'manifest.json': [3],
      },
    ]) {
      expect(() => readStory(packStory(bad)), throwsA(anything));
    }
    final compressed = packStory(files)..[8] = 8;
    expect(() => readStory(compressed), throwsFormatException);
    expect(
      () => readStory(packStory(files).sublist(0, 20)),
      throwsFormatException,
    );
    expect(() => storyFiles(List.filled(201, item)), throwsFormatException);
    expect(() => storyFiles([]), throwsA(anything));
  });
}
