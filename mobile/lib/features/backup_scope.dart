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

bool personalEligible(String owner, Map<String, dynamic> row) =>
    row['author'] == owner &&
    row['backup'] == true &&
    row['id'] is String &&
    row['body'] is String &&
    !row.containsKey('trashedAt') &&
    row['draft'] != true &&
    !row.containsKey('revoked') &&
    row['journalFamily'] == null &&
    row['viewOnly'] != true &&
    !row.containsKey('expiresAt') &&
    row['memberKey'] == null &&
    row['recipients'] == null;

bool dailyMediaAllowed(Map<String, dynamic> r, Map<String, String> choices) {
  final photo =
      r['photo'] != null || r['photoHash'] != null || r['kind'] == '影像';
  final video = r['video'] != null || r['videoBytes'] != null;
  return (!photo || mediaDestination(choices, '照片') == '云') &&
      (!video || mediaDestination(choices, '视频') == '云');
}
