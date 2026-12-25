part of 'anniversary.dart';

const _kinds = ['相识', '领证'];
const _notifications = MethodChannel('yangyang/reminders');
final _dateChanges = ValueNotifier(0);
Future<void> _writes = Future.value();

// Keep the consumed events and the move in one durable snapshot. Never import
// legacy fields again after a crash between commit and legacy cleanup.
Future<Map<String, dynamic>> _legacyDates(String owner) async {
  final raw = await _vault.read(key: _key(owner, 'personal'));
  if (raw != null) return jsonDecode(raw);
  // The 123.3 device may already have saved a list. Even an empty list
  // supersedes the old two slots. Never re-import it after the first commit.
  final list = await _vault.read(key: _key(owner, 'dates.v2'));
  if (list != null) {
    final rows = [
      for (final row in jsonDecode(list) as List) SpecialDay.parse(row),
    ];
    final data = <String, dynamic>{
      'past': <String, dynamic>{},
      'seen': <String>[],
      'extra': [
        for (final e in rows)
          if (!_kinds.contains(e.id)) e.toJson(),
      ],
    };
    for (final row in rows.where((e) => _kinds.contains(e.id))) {
      data[row.id] = row.date;
      data['title.${row.id}'] = row.title;
      data['lead.${row.id}'] = row.lead?.toString();
      if (row.minute != null) data['minute.${row.id}'] = row.minute;
    }
    _activeDates(data);
    return data;
  }
  return {
    'past': <String, dynamic>{},
    'seen': <String>[],
    for (final name in _kinds) ...{
      name: await _vault.read(key: _key(owner, name)),
      'lead.$name': await _vault.read(key: _key(owner, 'lead.$name')),
    },
  };
}

Future<AnniversaryState> _accountDates(String owner) async {
  final migrated = _key(owner, 'account.v1');
  if (await _vault.read(key: migrated) != 'done') {
    final legacy = await _legacyDates(owner);
    final hasRecords =
        _activeDates(legacy).isNotEmpty ||
        (legacy['past'] as Map).isNotEmpty ||
        (legacy['seen'] as List).isNotEmpty ||
        _kinds.any((kind) => legacy['pending.$kind'] != null);
    if (hasRecords) {
      final imported = await accountStorage.authenticatedOwner(
        owner,
        (api, token) => api.importPrivateAnniversaries(
          AnniversaryState(version: 0, payload: jsonEncode(legacy)),
          token,
        ),
      );
      await _vault.write(key: migrated, value: 'done');
      return imported;
    }
    await _vault.write(key: migrated, value: 'done');
  }
  return accountStorage.authenticatedOwner(
    owner,
    (api, token) => api.privateAnniversaries(token),
  );
}

Future<Map<String, dynamic>> _dates(String owner) async => serverRecordsEnabled
    ? jsonDecode((await _accountDates(owner)).payload) as Map<String, dynamic>
    : _legacyDates(owner);

Future<void> migrateAccountAnniversaries(String owner) async {
  if (serverRecordsEnabled) await _accountDates(owner);
}

Future<void> _update(String owner, bool Function(Map<String, dynamic>) change) {
  final next = _writes.then((_) async {
    if (serverRecordsEnabled) {
      final snapshot = await _accountDates(owner);
      final data = jsonDecode(snapshot.payload) as Map<String, dynamic>;
      if (!change(data)) return;
      await accountStorage.authenticatedOwner(
        owner,
        (api, token) => api.writePrivateAnniversaries(
          AnniversaryState(
            version: snapshot.version,
            payload: jsonEncode(data),
          ),
          token,
        ),
      );
      return;
    }
    final data = await _legacyDates(owner);
    if (!change(data)) return;
    await _vault.write(key: _key(owner, 'personal'), value: jsonEncode(data));
    await _vault.delete(key: _key(owner, 'dates.v2'));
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
  if (ended.isEmpty) return;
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
      final title = data.remove('title.$k');
      data.remove('lead.$k');
      data.remove('minute.$k');
      if (date != null) {
        data['past']['${relation ?? fresh.first}.$k'] = {
          'kind': k,
          'title': ?title,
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
    if (usesAnniversaryAlerts) {
      await syncAnniversaryAlerts(
        owner,
        verify: () async => await accountStorage.diaryOwner() == owner,
      );
    }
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
