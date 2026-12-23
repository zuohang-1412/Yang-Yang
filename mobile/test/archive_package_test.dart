import 'dart:io';

import 'package:share_plus/share_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/archive_package.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  const entry = (
    id: '1/diary',
    kind: ArchiveKind.diary,
    label: '日记',
    author: '甲',
    date: '2024-12-31',
    body: '跨年',
    stamp: '1',
    accepted: '',
    missing: false,
  );
  test('独立解包、损坏拒绝、最后撤权与交付异常不留文件', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final bytes = await packageBytes('diary', [entry], {}, null);
    expect(readPackage(bytes).single['body'], '跨年');
    for (final allowed in [true, false]) {
      var sent = false;
      await expectLater(
        publishPackage(bytes, () async => allowed, (file) async {
          sent = true;
          throw StateError('interrupt');
        }, root: root),
        throwsStateError,
      );
      expect(sent, allowed);
      expect(root.listSync(), isEmpty);
    }
    bytes[45] ^= 1;
    expect(() => readPackage(bytes), throwsA(anything));
  });

  test('系统取消或复制中断只清理本次文件，接收方仍可读成功副本', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final folder = await Directory('${root.path}/share_plus').create();
    final other = await File('${folder.path}/other').create();
    final copy = File('${folder.path}/archive-123.zip');
    for (final status in [
      null,
      ShareResultStatus.dismissed,
      ShareResultStatus.success,
    ]) {
      final call = shareArchive(File('${root.path}/archive-123.zip'), () async {
        await copy.writeAsBytes([1, 2]);
        if (status == null) throw StateError('copy');
        return ShareResult('', status);
      }, cache: root);
      if (status == ShareResultStatus.success) {
        await call;
      } else {
        await expectLater(call, throwsStateError);
      }
      expect(copy.existsSync(), status == ShareResultStatus.success);
      expect(other.existsSync(), isTrue);
    }
  });

  test('进程中断清理未完成包与短写副本，保留已交接完整件', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final folder = await Directory('${root.path}/share_plus').create();
    final job = await root.createTemp('yy-export-');
    await File('${job.path}/partial').writeAsBytes([1]);
    for (final k in ['one', 'two']) {
      await File('${job.path}/$k.zip').writeAsBytes([1, 2]);
      await File('${folder.path}/$k.zip').writeAsBytes([1, if (k == 'two') 2]);
    }
    await recoverArchives(root);
    expect(job.existsSync(), isFalse);
    expect(folder.listSync().single.path, endsWith('two.zip'));
  });
}
