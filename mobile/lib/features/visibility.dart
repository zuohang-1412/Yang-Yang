import '../api/client.g.dart';

class Audience {
  const Audience(this.family, this.version, this.id, this.name, {this.avatar});
  final String family, id, name;
  final int version;
  final String? avatar;
  Map<String, dynamic> get json => {
    'family': family,
    'version': version,
    'id': id,
    'name': name,
  };
  @override
  bool operator ==(Object other) =>
      other is Audience &&
      other.family == family &&
      other.version == version &&
      other.id == id &&
      other.name == name;
  @override
  int get hashCode => Object.hash(family, version, id, name);
}

bool allowed(Set<Audience> chosen, Set<Audience> current, String? family) =>
    chosen.isNotEmpty &&
    current.containsAll(chosen) &&
    chosen.every((a) => a.family == (family ?? chosen.first.family));

String scopeLabel(Map<String, dynamic> row) {
  final people = row['recipients'] as List?;
  if (people == null || people.isEmpty) return '仅自己';
  return '原选接收人 · ${people.map((p) => "${p['name']}（${p['id']}）").join("、")} · 本机保存，未发送前需单独确认';
}

Future<Map<Audience, String>> recipients(
  ApiClient api,
  String token,
  String owner,
  String? family,
) async {
  final result = <Audience, String>{};
  for (final home in (await api.myFamilies(token)).items) {
    if (family != null && family != home.familyId) continue;
    if (!home.members.any(
      (m) => m.relation == 'me' && m.profile.yangyangId == owner,
    )) {
      continue;
    }
    for (final m in home.members) {
      final p = m.profile;
      if (p.yangyangId == owner ||
          !{'partner', 'parent', 'elder'}.contains(m.relation)) {
        continue;
      }
      if (m.relation == 'partner') {
        final state = await api.managePartnership(
          PartnershipAction(
            familyId: home.familyId,
            rosterVersion: home.rosterVersion,
            action: 'preview',
          ),
          token,
        );
        if (state.outgoing != 'active' ||
            state.rosterVersion != home.rosterVersion) {
          continue;
        }
      }
      result[Audience(
            home.familyId,
            home.rosterVersion,
            p.yangyangId,
            p.nickname,
            avatar: m.avatar,
          )] =
          '${home.name} · ${home.familyId.substring(0, 8)}';
    }
  }
  return result;
}

Future<LifeBoard> sendCheckedLife(
  ApiClient api,
  String token,
  LifeCheck check,
  String content,
  bool Function() stillHere,
) async {
  await api.checkLife(check, token);
  if (!stillHere()) throw StateError('session');
  return api.syncLife(
    LifeRequest.fromJson({...check.toJson(), 'content': content}),
    token,
  );
}
