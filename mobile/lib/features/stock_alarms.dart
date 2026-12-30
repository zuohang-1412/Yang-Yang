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
          'SELECT e.*, b.expires,b.quantity-COALESCE((SELECT SUM(quantity) FROM inventory_uses WHERE batch=e.batch),0) AS remaining FROM stock_expiry e JOIN inventory_batches b ON b.id=e.batch',
        )
        .get();
    if (plans.isEmpty) return;
    final allowed = await clipChannel.invokeMethod<bool>('authorized') == true;
    final pending =
        await clipChannel.invokeMapMethod<String, int>('cardReminders') ?? {};
    var failed = false;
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
        if (target == saved[key] &&
            (target <= now.millisecondsSinceEpoch || pending[key] == target)) {
          continue;
        }
        if (target == 0 && saved[key] == null && !pending.containsKey(key)) {
          continue;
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
          continue;
        }
        await db.customStatement(
          'INSERT OR REPLACE INTO stock_alarms VALUES(?,?)',
          [key, target],
        );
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
