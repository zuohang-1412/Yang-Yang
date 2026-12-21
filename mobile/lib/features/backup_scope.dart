import '../api/client.g.dart';

typedef BackupText = ({String id, String body});

List<BackupText> personalTexts(
  String owner,
  bool selected,
  List<Map<String, dynamic>> rows,
) => [
  for (final r in rows)
    if (selected &&
        r['author'] == owner &&
        r['backup'] == true &&
        !r.containsKey('trashedAt') &&
        r['id'] is String &&
        r['body'] is String)
      (id: r['id'] as String, body: r['body'] as String),
];

String grantKey(LifeScope s) => [
  s.account,
  s.family,
  s.member,
  s.revision,
  s.generation,
  s.session,
].join('.');

List<BackupText> familyTexts(String owner, String? selected, LifeBoard board) {
  final latest = <String, LifeItem>{};
  final conflicts = <String>{};
  for (final s in board.scopes) {
    if (s.account != owner || !s.enabled || grantKey(s) != selected) continue;
    for (final item in board.items) {
      if (item.family != s.family || item.incoming) continue;
      final old = latest[item.record];
      if (old == null || item.version > old.version) {
        latest[item.record] = item;
        conflicts.remove(item.record);
      } else if (item.version == old.version && item.content != old.content) {
        conflicts.add(item.record);
      }
    }
  }
  return [
    for (final item in latest.values)
      if (!conflicts.contains(item.record))
        (id: item.record, body: item.content),
  ];
}

String mediaDestination(Map<String, String> prefs, String kind) {
  final dest = prefs[kind];
  if ((kind == '照片' || kind == '视频') && (dest == '云' || dest == '自有设备')) {
    return dest!;
  }
  return '仅本机';
}
