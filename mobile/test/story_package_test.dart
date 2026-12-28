import 'dart:convert';
import 'dart:io';

import 'package:yangyang/api/transport.dart';
import 'package:file_selector/file_selector.dart';

import 'package:yangyang/api/client.g.dart' show GiftPage;
import 'package:yangyang/features/archive_package.dart' show recoverArchives;
import 'package:yangyang/features/take_story.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/story_package.dart';

void main() {
  test('删除只计缺件，断网和会话失效中断整批', () async {
    expect(
      await availableStoryPayload(
        () async => throw const ApiFailure('record_missing'),
      ),
      isNull,
    );
    expect(await availableStoryPayload(() async => ''), isNull);
    for (final code in ['network', 'sign_in_required']) {
      await expectLater(
        availableStoryPayload(() async => throw ApiFailure(code)),
        throwsA(isA<ApiFailure>()),
      );
    }
    expect(missingSelections(['work:a', 'work:b', 'copy:c'], {'work:b'}), [
      '第 1 件缺少原件或授权已变化',
      '第 3 件缺少原件或授权已变化',
    ]);
  });
  test('不把截断的图片或只有容器头的视频当作原件', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    for (final entry in {
      'png': [137, 80, 78, 71, 13, 10, 26, 10],
      'jpg': [255, 216, 255],
      'mp4': [0, 0, 0, 12, ...ascii.encode('ftypisom')],
    }.entries) {
      final file = await File('${dir.path}/原件.${entry.key}')
          .writeAsBytes(entry.value);
      final source = XFile(file.path);
      await expectLater(
        readOriginal(source, 3, '2026-01-01', 100),
        throwsA(
          isA<StoryFileIssues>().having((e) => e.details, '明细', [
            '本人原件 3 损坏或格式不支持',
          ]),
        ),
      );
    }
  });
  test('选择后原件被移除只提示编号', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/虚构.txt').writeAsString('星光');
    final source = XFile(file.path);
    expect(
      (await readOriginal(source, 1, '2026-01-01', 100)).bytes,
      utf8.encode('星光'),
    );
    await file.delete();
    await expectLater(
      readOriginal(source, 1, '2026-01-01', 100),
      throwsA(
        isA<StoryFileIssues>().having((e) => e.details, '明细', [
          '本人原件 1 缺少原件或无法读取',
        ]),
      ),
    );
  });
  test('导出前按副本与原件编号列出缺失和损坏，明细不含内容', () {
    GiftPage photo(String value) => GiftPage(
      digest: 'bad',
      author: '虚构',
      recorder: '虚构',
      source: '虚构',
      kind: '影像',
      occurred: '2026-01-02',
      value: value,
    );
    final issues = <String>[];
    expect(checkStoryOriginals(1, [], issues), isEmpty);
    expect(issues, isEmpty);
    final data = checkStoryOriginals(2, [photo(''), photo('秘密')], issues);
    expect(data, isEmpty);
    expect(issues, ['副本 2 第 1 件（影像）缺少原件', '副本 2 第 2 件（影像）原件损坏']);
  });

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
    final broken = storyFiles([item, item, item])
      ..remove('1.txt')
      ..remove('3.txt')
      ..['2.txt'] = [0];
    expect(
      () => readStory(packStory(broken)),
      throwsA(
        isA<StoryFileIssues>().having((e) => e.details, '逐件诊断', [
          '缺少 1.txt',
          '损坏 2.txt',
          '缺少 3.txt',
        ]),
      ),
    );
    final files = storyFiles([item]);
    expect(utf8.decode(files['manifest.json']!), contains('离线试读故事包'));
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
