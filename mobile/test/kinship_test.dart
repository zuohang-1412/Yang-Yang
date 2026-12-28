import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/family/domain/kinship.dart';

void main() {
  const mother = RelationMember(
    memberRef: 'a',
    nickname: '小禾',
    personalLabel: '',
    kind: 'adult',
    isMe: true,
  );
  const father = RelationMember(
    memberRef: 'b',
    nickname: '阿远',
    personalLabel: '',
    kind: 'adult',
    isMe: false,
  );
  const elder = RelationMember(
    memberRef: 'g',
    nickname: '云姨',
    personalLabel: '外婆',
    kind: 'elder',
    isMe: false,
  );
  const kid = RelationMember(
    memberRef: 'c',
    nickname: '豆豆',
    personalLabel: '',
    kind: 'child',
    isMe: false,
  );
  const parents = [
    ConfirmedLink(source: 'c', target: 'a', kind: 'mother'),
    ConfirmedLink(source: 'c', target: 'b', kind: 'father'),
  ];
  const partnership = ConfirmedLink(source: 'a', target: 'b', kind: 'partner');
  const grandma = ConfirmedLink(
    source: 'c',
    target: 'g',
    kind: 'maternal_grandmother',
  );
  Kinship graph(List<ConfirmedLink> links) => Kinship(
    RelationMap(
      familyId: 'home',
      name: '家',
      rosterVersion: 3,
      members: const [mother, father, kid, elder],
      links: links,
    ),
  );
  test('仅凭伴侣身份不能补全亲子或姻亲关系', () {
    final kin = graph([partnership, parents.first, grandma]);
    expect(kin.title('b', kid), '家人');
    expect(kin.title('c', father), '家人');
    expect(kin.title('b', elder), '家人');
    expect(kin.title('a', elder), '妈妈');
    expect(kin.title('a', father), '伴侣');
    expect(graph([...parents, grandma]).title('b', elder), '家人');
  });
  test('多个孩子关联同一长辈时按已确认的称呼推算，冲突时只称家人', () {
    const sibling = RelationMember(
      memberRef: 'd',
      nickname: '芽芽',
      personalLabel: '',
      kind: 'child',
      isMe: false,
    );
    final links = [
      partnership,
      ...parents,
      grandma,
      const ConfirmedLink(source: 'd', target: 'a', kind: 'mother'),
      const ConfirmedLink(source: 'd', target: 'b', kind: 'father'),
      const ConfirmedLink(
        source: 'd',
        target: 'g',
        kind: 'paternal_grandmother',
      ),
    ];
    final kin = Kinship(
      RelationMap(
        familyId: 'home',
        name: '家',
        rosterVersion: 5,
        members: const [mother, father, kid, sibling, elder],
        links: links,
      ),
    );
    expect(kin.title('c', sibling), '手足');
    expect(kin.title('c', elder), '姥姥');
    expect(kin.title('d', elder), '奶奶');
    expect(kin.title('a', elder), '家人');
    expect(kin.title('g', father), '家人');
  });
  test('不同登录人看到各自的已确认称呼，个人备注不干预推算', () {
    final kin = graph([...parents, partnership, grandma]);
    expect(kin.title('c', mother), '妈妈');
    expect(kin.title('c', father), '爸爸');
    expect(kin.title('a', mother), '我');
    expect(kin.title('b', mother), '伴侣');
    expect(kin.title('c', elder), '姥姥');
    expect(kin.title('a', elder), '妈妈');
    expect(kin.title('b', elder), '岳母');
    expect(kin.title('g', kid), '外孙辈');
    expect(kin.title('g', father), '女婿');
    expect(kin.title('g', mother), '女儿');
  });
}
