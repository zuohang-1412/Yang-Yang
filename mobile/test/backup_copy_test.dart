import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/backup_copy.dart';
import 'package:yangyang/features/backup_scope.dart';

void main() {
  test('仅本人在用个人记录入选，关联草稿不替换已提交正文', () {
    final base = {
      'id': '1',
      'author': 'a',
      'body': '已提交',
      'backup': true,
      'draft': '未提交',
    };
    expect(personalEligible('a', base), isTrue);
    expect(personalEligible('b', base), isFalse);
    for (final change in [
      {'journalFamily': 'b'},
      {'trashedAt': 1},
      {'revoked': true},
      {'viewOnly': true},
      {'backup': false},
    ]) {
      expect(personalEligible('a', {...base, ...change}), isFalse);
    }
  });
  test('中断清理、重试、丢提交回执、密文损坏和错误恢复密钥', () async {
    final code = recoveryCode();
    final clear = utf8.encode('虚构秘密');
    String stored = '';
    var offline = true, commits = 0, cancels = 0;
    Future<CopyReceipt> send(CopyRequest request) async {
      switch (request.action) {
        case 'put':
          stored = request.data;
          if (offline) throw StateError('offline');
        case 'commit':
          if (++commits == 1) throw StateError('lost receipt');
        case 'cancel':
          cancels++;
      }
      return CopyReceipt(data: stored, created: 0, ready: true);
    }

    Future<void> copy() =>
        createArchive('a', '个人', code, clear, send, () async => true);
    await expectLater(copy(), throwsStateError);
    expect(cancels, 1);
    offline = false;
    await copy();
    expect(commits, 2);
    final raw = base64Decode(stored);
    expect(utf8.decode(raw, allowMalformed: true), isNot(contains('虚构秘密')));
    await expectLater(openCopy(raw, recoveryCode()), throwsA(anything));
    raw.last ^= 1;
    await expectLater(openCopy(raw, code), throwsA(anything));
  });
  test('换号、切家或删除导致快照失效，禁止提交', () async {
    final actions = <String>[];
    await expectLater(
      createArchive('a', 'home', '', utf8.encode('内容'), (r) async {
        actions.add(r.action);
        return CopyReceipt(data: '', created: 0, ready: false);
      }, () async => false),
      throwsStateError,
    );
    expect(actions, ['put', 'cancel']);
  });
}
