import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/backup_scope.dart';

void main() {
  test('只取本人另选的在用日记编号和正文', () {
    final row = <String, dynamic>{
      'author': 'a',
      'id': '1',
      'body': '日记',
      'backup': true,
      'draft': '草稿',
      'key': '密钥',
      'memory': '助手记忆',
      'unknown': true,
    };
    final rows = [
      row,
      {...row, 'backup': false},
      {...row, 'trashedAt': 1},
      {...row, 'author': 'b'},
    ];
    expect(personalTexts('a', false, rows), isEmpty);
    expect(personalTexts('a', true, rows), [(id: '1', body: '日记')]);
  });
  test('按家庭授权去重并排除旧版、冲突、他人来件和过期授权', () {
    const s = LifeScope(
      session: 's',
      device: 'd',
      account: 'a',
      family: 'f',
      member: 'm',
      name: '家',
      revision: 1,
      generation: 2,
      enabled: true,
    );
    LifeItem copy(
      String peer,
      int v,
      String text, {
      bool incoming = false,
      String family = 'f',
      String id = '1',
    }) => LifeItem(
      peer: peer,
      version: v,
      content: text,
      family: family,
      record: id,
      incoming: incoming,
    );
    final items = [
      copy('p', 1, '旧'),
      copy('q', 2, '新'),
      copy('r', 2, '新'),
      copy('z', 1, '旧'),
      copy('p', 3, '他人', incoming: true),
      copy('p', 4, '跨家', family: 'g'),
      copy('p', 2, '冲突甲', id: '2'),
      copy('q', 2, '冲突乙', id: '2'),
    ];
    LifeBoard board(LifeScope scope) =>
        LifeBoard(items: items, scopes: [scope]);
    final key = grantKey(s);
    expect(familyTexts('a', key, board(s)), [(id: '1', body: '新')]);
    expect(familyTexts('b', key, board(s)), isEmpty);
    expect(familyTexts('a', null, board(s)), isEmpty);
    for (final change in [
      {'enabled': false},
      {'revision': 2},
      {'generation': 3},
      {'session': 'new'},
      {'member': 'other'},
    ]) {
      expect(
        familyTexts(
          'a',
          key,
          board(LifeScope.fromJson({...s.toJson(), ...change})),
        ),
        isEmpty,
      );
    }
  });
  test('影像分开选择，未知目标保留在手机', () {
    const prefs = {'照片': '云', '视频': '自有设备', '密钥': '云', '助手记忆': '云'};
    expect(mediaDestination(prefs, '照片'), '云');
    expect(mediaDestination(prefs, '视频'), '自有设备');
    expect(mediaDestination({'照片': '未知'}, '照片'), '仅本机');
    for (final k in ['密钥', '助手记忆']) {
      expect(mediaDestination(prefs, k), '仅本机');
    }
  });
}
