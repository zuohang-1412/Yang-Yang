import '../../../api/client.g.dart';

/// 称呼只用于展示。这里没有切换账号或取得其他人权限的入口。
class Kinship {
  Kinship(this.graph);
  final RelationMap graph;

  static const _direct = {
    'mother': '妈妈',
    'father': '爸爸',
    'partner': '伴侣',
    'maternal_grandmother': '姥姥',
    'maternal_grandfather': '姥爷',
    'paternal_grandfather': '爷爷',
    'paternal_grandmother': '奶奶',
  };
  static const _reverse = {
    'mother': '孩子',
    'father': '孩子',
    'partner': '伴侣',
    'maternal_grandmother': '外孙辈',
    'maternal_grandfather': '外孙辈',
    'paternal_grandfather': '孙辈',
    'paternal_grandmother': '孙辈',
  };
  static const _byParent = {
    'mother': {
      'maternal_grandmother': '妈妈',
      'maternal_grandfather': '爸爸',
      'paternal_grandfather': '公公',
      'paternal_grandmother': '婆婆',
    },
    'father': {
      'maternal_grandmother': '岳母',
      'maternal_grandfather': '岳父',
      'paternal_grandfather': '爸爸',
      'paternal_grandmother': '妈妈',
    },
  };
  static const _byElder = {
    'maternal_grandmother': {'mother': '女儿', 'father': '女婿'},
    'maternal_grandfather': {'mother': '女儿', 'father': '女婿'},
    'paternal_grandfather': {'mother': '儿媳', 'father': '儿子'},
    'paternal_grandmother': {'mother': '儿媳', 'father': '儿子'},
  };

  bool _partner(String a, String b) => graph.links.any(
    (r) =>
        r.kind == 'partner' &&
        ((r.source == a && r.target == b) || (r.source == b && r.target == a)),
  );

  String title(String center, RelationMember member) {
    final target = member.memberRef;
    if (center == target) return member.isMe ? '我' : '视角中心';
    if (_partner(center, target)) return '伴侣';
    final names = <String>{};
    for (final link in graph.links) {
      if (link.source == center && link.target == target) {
        names.add(_direct[link.kind] ?? '家人');
      }
      if (link.source == target && link.target == center) {
        names.add(_reverse[link.kind] ?? '家人');
      }
    }
    if (names.isNotEmpty) return names.length == 1 ? names.single : '家人';
    final parents = graph.links.where(
      (r) => r.kind == 'mother' || r.kind == 'father',
    );
    if (parents.any(
      (r) =>
          r.source == center &&
          parents.any((p) => p.target == r.target && p.source == target),
    )) {
      return '手足';
    }
    for (final p in parents) {
      if (p.target != center && p.target != target) continue;
      final child = p.source;
      final side = parents.where((r) => r.source == child && r.kind == p.kind);
      if (side.length != 1) continue;
      final forward = p.target == center;
      for (final g in graph.links.where(
        (r) => r.source == child && r.target == (forward ? target : center),
      )) {
        final title = forward
            ? (_byParent[p.kind]?[g.kind])
            : (_byElder[g.kind]?[p.kind]);
        if (title == null) continue;
        final sameSide = (p.kind == 'mother') == g.kind.startsWith('maternal_');
        if (!sameSide) {
          final others = parents.where(
            (r) => r.source == child && r.kind != p.kind,
          );
          if (others.length != 1 || !_partner(p.target, others.single.target)) {
            continue;
          }
        }
        names.add(title);
      }
    }
    return names.length == 1 ? names.single : '家人';
  }
}
