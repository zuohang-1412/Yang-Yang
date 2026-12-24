import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/transport.dart';

enum ChatProvider {
  siliconFlow(
    '硅基流动',
    'https://api.siliconflow.cn/v1',
    'deepseek-ai/DeepSeek-V4.1-Flash',
  ),
  fixture('隔离测试', 'https://fixture.invalid/v1', 'fixture/demo');

  const ChatProvider(this.label, this.base, this.recommended);
  final String label, base, recommended;
  Uri get endpoint => Uri.parse('$base/chat/completions');
}

const silicon = ChatProvider.siliconFlow;

abstract final class ChatVault {
  static const storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
  );
  static String slot(String owner, ChatProvider provider) {
    final scope = jsonEncode([
      Transport.origin,
      owner,
      provider.name,
      provider.base,
    ]);
    return 'yangyang.chat.v1.${sha256.convert(utf8.encode(scope))}';
  }

  static final _slots = <String, VaultSlot>{};
  static VaultSlot access(String key) => _slots.putIfAbsent(key, VaultSlot.new);

  static Future<void> eraseFor(String owner) async {
    await Future.wait([
      UsageLedger(owner)._deleteHistory(),
      MonthlyBudget(owner).erase(),
      ...ChatProvider.values.map((service) {
        final key = slot(owner, service);
        return access(key).erase(key);
      }),
    ]);
  }
}

// Only local storage operations enter this queue. Invalidate before waiting
// for a writer and again after deletion to fence reads started in between.
class VaultSlot {
  int epoch = 0;
  bool stopping = false;
  bool unsaved = false;
  final interrupts = <void Function()>{};
  void interrupt() {
    epoch++;
    for (final stop in interrupts.toList()) {
      stop();
    }
  }

  Future<void>? _tail;

  Future<T> serial<T>(Future<T> Function() work) {
    final result = (_tail ?? Future<void>.value()).then((_) => work());
    late final Future<void> tail;
    void finish() {
      if (identical(_tail, tail)) _tail = null;
    }

    tail = result.then<void>((_) => finish(), onError: (Object _) => finish());
    _tail = tail;
    return result;
  }

  Future<int?> stop(Future<void> Function() persist) {
    stopping = true;
    interrupt();
    final fence = epoch;
    return serial(() async {
      try {
        await persist();
        unsaved = false;
      } catch (_) {
        unsaved = true;
        rethrow;
      } finally {
        if (epoch == fence) {
          stopping = false;
          epoch++;
        }
      }
      return stopping ? null : epoch;
    });
  }

  Future<void> erase(String key) async {
    await stop(() => ChatVault.storage.delete(key: key));
  }
}

// One serialized ledger per account, shared by all its model connections.
// A receipt may only finish a pending call. Erasure fences late callbacks.
class UsageLedger {
  final String owner;
  UsageLedger(this.owner) : key = 'usage.${ChatVault.slot(owner, silicon)}';
  final String key;
  VaultSlot get _queue => ChatVault.access(key);
  int get revision => _queue.epoch;
  Future<int> _last() async =>
      int.parse(await ChatVault.storage.read(key: key) ?? '0');
  Future<List<Map<String, dynamic>>> _read(int page) async {
    final raw = await ChatVault.storage.read(key: '$key.$page');
    return (jsonDecode(raw ?? '[]') as List).cast<Map<String, dynamic>>();
  }

  Future<void> _save(int page, List<Map<String, dynamic>> rows) =>
      ChatVault.storage.write(key: '$key.$page', value: jsonEncode(rows));
  Future<List<Map<String, dynamic>>> read() => _queue.serial(() async {
    final rows = <Map<String, dynamic>>[];
    for (var i = await _last(); i >= 0; i--) {
      rows.addAll(await _read(i));
    }
    return rows;
  });
  Future<void> clear() async {
    // Migrate any pre-budget history before removing the only evidence.
    await MonthlyBudget(owner).read();
    await _deleteHistory();
  }

  Future<void> _deleteHistory() {
    _queue.epoch++;
    return _queue.serial(() async {
      for (var i = await _last(); i >= 0; i--) {
        await ChatVault.storage.delete(key: '$key.$i');
      }
      await ChatVault.storage.delete(key: key);
    });
  }

  Future<int> start(
    String id,
    DateTime time,
    ChatProvider provider,
    String model,
    String category,
    String basis,
  ) => _queue.serial(() async {
    var page = await _last();
    var rows = await _read(page);
    if (rows.length >= 10) {
      page++;
      await ChatVault.storage.write(key: key, value: '$page');
      rows = [];
    }
    rows.insert(0, {
      'id': id,
      'time': time.toIso8601String(),
      'provider': provider.label,
      'model': model,
      'category': category,
      'basis': basis,
      'state': '结果未知',
    });
    await _save(page, rows);
    return page;
  });
  Future<void> finish(
    int page,
    String id,
    String? state,
    Object? usage,
  ) => _queue.serial(() async {
    final rows = await _read(page);
    final row = rows
        .where((r) => r['id'] == id && r['state'] == '结果未知')
        .firstOrNull;
    if (row == null) return;
    if (state == null) {
      rows.remove(row);
      await _save(page, rows);
      return;
    }
    row['state'] = state;
    int? count(String name) {
      final value = usage is Map ? usage[name] : null;
      return value is int && value >= 0 && value <= 1000000000 ? value : null;
    }

    final input = count('prompt_tokens'), output = count('completion_tokens');
    final sum = input != null && output != null ? input + output : null;
    final total = count('total_tokens') ?? sum;
    if ((sum == null || total == sum) &&
        (total == null || ((input ?? 0) <= total && (output ?? 0) <= total))) {
      row.addAll({'input': input, 'output': output, 'total': total});
    }
    await _save(page, rows);
  });
}

// Prices and limits in cents. Accumulate millionths of a cent to avoid
// rounding each short message down to zero.
class BudgetStop implements Exception {
  const BudgetStop(this.message);
  final String message;
}

typedef BudgetData = Map<String, dynamic>;

class MonthlyBudget {
  MonthlyBudget(String owner) : ledger = UsageLedger(owner);
  final UsageLedger ledger;
  late final key = 'budget.${ledger.key}';
  late final slot = ChatVault.access(key);
  static String month(DateTime time) => time.toIso8601String().substring(0, 7);
  static String amount(int units) =>
      '¥${(units / 100000000).toStringAsFixed(8)}';
  static final _live = <String>{};
  Future<void> erase() => slot.erase(key);
  Future<BudgetData> _load() async {
    final raw = await ChatVault.storage.read(key: key);
    if (raw != null) return jsonDecode(raw) as BudgetData;
    final data = <String, dynamic>{};
    for (final row in await ledger.read()) {
      final m = (row['time'] as String).substring(0, 7);
      _bucket(data, m)['unknown'] = true;
    }
    return data;
  }

  BudgetData _bucket(BudgetData data, String m) => data.putIfAbsent(
    m,
    () => <String, dynamic>{'spent': 0, 'pending': <String, dynamic>{}},
  ) as BudgetData;
  Future<void> _save(BudgetData data) =>
      ChatVault.storage.write(key: key, value: jsonEncode(data));
  Future<BudgetData> read() => slot.serial(() async {
    final data = await _load();
    await _save(data);
    return data;
  });
  Future<void> configure(
    String model,
    int limit,
    int alert,
    int input,
    int output, {
    int supplement = 0,
  }) {
    final epoch = slot.epoch;
    return slot.serial(() async {
      if (epoch != slot.epoch ||
          limit <= 0 ||
          alert < 0 ||
          alert > limit ||
          input < 0 ||
          output < 0 ||
          input + output == 0 ||
          [limit, input, output, supplement].any((x) => x < 0 || x > 1000000)) {
        throw const BudgetStop('请核对金额与单价');
      }
      final data = await _load();
      final b = _bucket(data, month(DateTime.now()));
      b['spent'] = ((b['spent'] as int) + supplement * 1000000).clamp(
        0,
        10000000000000000,
      );
      data['policy'] = {
        'limit': limit,
        'alert': alert,
        'model': model,
        'input': input,
        'output': output,
      };
      await _save(data);
      slot.epoch++;
    });
  }

  static int held(BudgetData b) => (b['pending'] as Map).values.fold<int>(
    0,
    (s, p) => s + (p['cost'] as int),
  );
  static bool uncertain(BudgetData b) =>
      (b["pending"] as Map).values.any((v) => v["cost"] == 0) ||
      b['unknown'] == true ||
      (b['pending'] as Map).keys.any((id) => !_live.contains(id));
  Future<String?> reserve(
    String id,
    DateTime time,
    String model,
    int bytes,
    int maxOutput, {
    bool automatic = false,
    bool background = false,
  }) {
    final epoch = slot.epoch;
    return slot.serial(() async {
      if (epoch != slot.epoch) throw const BudgetStop('预算已变更，请重新核对');
      final data = await _load();
      final b = _bucket(data, month(time));
      final p = data['policy'] as BudgetData?;
      final pending = b['pending'] as Map;
      final unknown = uncertain(b);
      var cost = 0;
      String? message;
      if (p != null) {
        if (p['model'] != model) {
          throw const BudgetStop('模型已变更，请在 AI 使用中心核对单价，未发送。');
        }
        cost =
            (bytes + 64) * (p['input'] as int) +
            maxOutput * (p['output'] as int);
        final used = (b['spent'] as int) + held(b);
        final limit = (p['limit'] as int) * 1000000;
        if (used >= limit || used + cost > limit) {
          throw const BudgetStop('已达或预计超出月度预算，未发送。可继续手动记录。');
        }
        if (p['alert'] > 0 && used + cost >= p['alert'] * 1000000) {
          message =
              '达到提醒金额。本次预留 ${amount(cost)}，含在途预计共 ${amount(used + cost)}。';
        }
      }
      if (automatic && (unknown || p == null)) {
        throw const BudgetStop('费用未知，暂停自动调用，请核对账单。');
      }
      if (p != null && unknown) {
        message = '${message ?? ""} 本月有费用未知，请核对服务商账单和剩余额度。';
      }
      if (background) message = '${message ?? ""} 后台请求可能计费，请再次确认。';
      if (pending.containsKey(id)) throw const BudgetStop('重复请求');
      pending[id] = {'cost': cost, 'i': p?['input'], 'o': p?['output']};
      await _save(data);
      _live.add(id);
      return message;
    });
  }

  Future<void> settle(String id, DateTime time, bool sent, Object? usage) =>
      slot.serial(() async {
        _live.remove(id);
        if (await ChatVault.storage.read(key: key) == null) return;
        final data = await _load();
        final b = _bucket(data, month(time));
        final r = (b['pending'] as Map).remove(id);
        if (r == null) return;
        if (sent) {
          int? count(String name) {
            final n = usage is Map ? usage[name] : null;
            return n is int && n >= 0 && n <= 1000000000 ? n : null;
          }

          final i = count('prompt_tokens'), o = count('completion_tokens');
          final total = usage is Map ? usage['total_tokens'] : null;
          int fee = r['cost'];
          if (r['i'] != null &&
              i != null &&
              o != null &&
              (total == null || total == i + o)) {
            fee = i * (r['i'] as int) + o * (r['o'] as int);
          } else {
            b['unknown'] = true;
            if (data["policy"] != null) slot.epoch++;
          }
          // A costlier receipt invalidates quotes still awaiting consent.
          if (fee > r['cost']) slot.epoch++;
          b['spent'] = ((b['spent'] as int) + fee).clamp(0, 10000000000000000);
        }
        await _save(data);
      });
}
