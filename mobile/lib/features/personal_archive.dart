part of 'anniversary.dart';

const _kinds = ['相识', '领证'];
const _notifications = MethodChannel('yangyang/reminders');
final _dateChanges = ValueNotifier(0);
Future<void> _writes = Future.value();

// Keep the consumed events and the move in one durable snapshot. Never import
// legacy fields again after a crash between commit and legacy cleanup.
Future<Map<String, dynamic>> _dates(String owner) async {
  final raw = await _vault.read(key: _key(owner, 'personal'));
  if (raw != null) return jsonDecode(raw);
  return {
    'past': <String, dynamic>{},
    'seen': <String>[],
    for (final name in _kinds) ...{
      name: await _vault.read(key: _key(owner, name)),
      'lead.$name': await _vault.read(key: _key(owner, 'lead.$name')),
    },
  };
}

Future<void> _update(String owner, bool Function(Map<String, dynamic>) change) {
  final next = _writes.then((_) async {
    final data = await _dates(owner);
    if (!change(data)) return;
    await _vault.write(key: _key(owner, 'personal'), value: jsonEncode(data));
    for (final k in _kinds) {
      await _vault.delete(key: _key(owner, k));
      await _vault.delete(key: _key(owner, 'lead.$k'));
    }
  });
  _writes = next.catchError((Object _) {});
  return next;
}

Future<void> saveDateField(String owner, String field, String? value) =>
    _update(owner, (data) {
      data[field] = value;
      return true;
    });

Future<Map<String, dynamic>> memories(String owner) async =>
    (await _dates(owner))['past'];

Future<void> editMemory(String owner, String key, bool? hidden) =>
    _update(owner, (data) {
      final past = data['past'] as Map;
      if (!past.containsKey(key)) return false;
      if (hidden == null) {
        past.remove(key);
      } else {
        past[key]['hidden'] = hidden;
      }
      return true;
    });

Future<void> reconcileDates(String owner, Set<String> ended) async {
  bool moved = false;
  await _update(owner, (data) {
    final seen = Set<String>.from(data['seen']);
    final fresh = ended.difference(seen);
    if (fresh.isEmpty) return false;
    for (final k in _kinds) {
      final relation = data['relation.$k'];
      if (relation != null && !fresh.contains(relation)) continue;
      data.remove('relation.$k');
      final date = data.remove(k);
      data.remove('lead.$k');
      if (date != null) {
        data['past']['${relation ?? fresh.first}.$k'] = {
          'kind': k,
          'date': date,
          'hidden': false,
        };
        moved = true;
      }
    }
    data['seen'] = [...seen, ...fresh];
    return true;
  });
  if (moved) {
    _dateChanges.value++;
    try {
      await _notifications.invokeMethod<void>('clearDate');
    } catch (_) {}
  }
}

Future<PersonalArchive> checkArchive(
  IdentityRepository repo,
  String owner,
) async {
  final result = await repo.authenticated((a, t) => a.personalArchive(t));
  if (result.owner != owner || await repo.diaryOwner() != owner) {
    throw StateError('session');
  }
  await reconcileDates(owner, result.ended.map((e) => e.relation).toSet());
  return result;
}
