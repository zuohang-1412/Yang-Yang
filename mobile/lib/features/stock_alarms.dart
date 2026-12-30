part of 'diary_store.dart';

String stockAlarmKey(String owner, String batch, String phase) => sha256
    .convert(utf8.encode(jsonEncode(['stock', owner, batch, phase])))
    .toString();

final stockIssues = <String>{};

// Run after commit, still inside the owner queue. A failed notification must
// never replay a stock mutation. The next inventory read retries reconciliation.
Future<void> _syncStock(_Database db, String owner, int revision) async {
  bool current() => revision == IdentityRepository.sessionRevision.value;
  if (!current()) return;
  try {
    final table = await db
        .customSelect("SELECT 1 FROM sqlite_master WHERE name='stock_expiry'")
        .get();
    if (table.isEmpty) return;
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS stock_alarms(id TEXT PRIMARY KEY,target INTEGER)',
    );
    final saved = {
      for (final r in await db.customSelect('SELECT * FROM stock_alarms').get())
        r.data['id']: r.data['target'],
    };
    final plans = await db
        .customSelect(
          'SELECT e.*, b.expires,b.remaining FROM stock_expiry e JOIN unit_stock b ON b.id=e.batch',
        )
        .get();
    final cards = await db.customSelect('SELECT * FROM stock_units').get();
    if (plans.isEmpty && cards.isEmpty) return;
    final allowed = await clipChannel.invokeMethod<bool>('authorized') == true;
    final pending =
        await clipChannel.invokeMapMethod<String, int>('cardReminders') ?? {};
    var failed = false;
    Future<void> reconcile(String key, int target, DateTime now) async {
      if (!current()) return;
      if (target == saved[key] &&
          (target <= now.millisecondsSinceEpoch || pending[key] == target)) {
        return;
      }
      if (target == 0 && saved[key] == null && !pending.containsKey(key)) {
        return;
      }
      final due = target > 0 && target <= now.millisecondsSinceEpoch
          ? now.millisecondsSinceEpoch + 5000
          : target;
      final ok = await clipChannel.invokeMethod<bool>('setCard', {
        'id': key,
        'dueMs': due,
      });
      if (!current()) {
        await clipChannel.invokeMethod<bool>('setCard', {
          'id': key,
          'dueMs': 0,
        });
        return;
      }
      if (ok != true) {
        failed = true;
        return;
      }
      await db.customStatement(
        'INSERT OR REPLACE INTO stock_alarms VALUES(?,?)',
        [key, target],
      );
    }

    for (final card in cards) {
      final data = jsonDecode(card.read<String>('payload'));
      for (final phase in ['care', 'warranty']) {
        final end = DateTime.tryParse(data[phase] ?? '');
        final active = end != null && ['在家', '借出'].contains(card.data['state']);
        if (active && !allowed) failed = true;
        final target = active && allowed
            ? DateTime(
                end.year,
                end.month,
                end.day - (data['lead'] as int),
                9,
              ).millisecondsSinceEpoch
            : 0;
        await reconcile(
          stockAlarmKey(owner, card.read<String>('id'), phase),
          target,
          DateTime.now(),
        );
      }
    }
    for (final plan in plans) {
      final b = plan.data;
      final id = b['batch'] as String;
      final active = b['lead'] >= 0 && b['remaining'] > 0;
      final opened = await db
          .customSelect(
            'SELECT * FROM stock_openings WHERE closed=0 AND batch=?',
            variables: [Variable.withString(id)],
          )
          .get();
      final end = DateTime.parse(
        expiryEnd({...b, 'openings': opened.map((r) => r.data)}),
      );
      final now = DateTime.now();
      for (final phase in ['soon', 'end']) {
        if (!current()) return;
        final advance = phase == 'soon' ? b['lead'] as int : 0;
        final day = DateTime(end.year, end.month, end.day - advance, 9);
        final key = stockAlarmKey(owner, id, phase);
        final enabled =
            active &&
            (phase == 'end' ||
                advance > 0 && stockDay(end).isAfter(stockDay(now)));
        final target = enabled && allowed ? day.millisecondsSinceEpoch : 0;
        if (enabled && !allowed) failed = true;
        await reconcile(key, target, now);
      }
    }
    if (failed) {
      stockIssues.add(owner);
    } else {
      stockIssues.remove(owner);
    }
  } catch (_) {
    stockIssues.add(owner);
  }
}

// Only unlocked inventory reads supply active, unmasked units. The native
// notification continues to carry an opaque key and generic text.
String? unitReminderDetail(
  String owner,
  Map<String, dynamic> batch,
  String key,
  DateTime now,
) {
  for (final u in batch['unitNotices'] ?? []) {
    for (final phase in ['care', 'warranty']) {
      if (stockAlarmKey(owner, u['id'], phase) != key) continue;
      final end = DateTime.tryParse(u[phase]);
      if (end == null ||
          DateTime(
            end.year,
            end.month,
            end.day - (u['lead'] as int),
            9,
          ).isAfter(now)) {
        return null;
      }
      return "${u['name']} · ${phase == 'care' ? '保养日' : '保修到期'} · ${u[phase]}";
    }
  }
  return null;
}
