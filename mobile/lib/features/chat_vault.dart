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
      UsageLedger(owner).clear(),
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

  Future<void> erase(String key) {
    epoch++;
    return serial(() async {
      await ChatVault.storage.delete(key: key);
      epoch++;
    });
  }
}

// One serialized ledger per account, shared by all its model connections.
// A receipt may only finish a pending call. Erasure fences late callbacks.
class UsageLedger {
  UsageLedger(String owner) : key = 'usage.${ChatVault.slot(owner, silicon)}';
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
  Future<void> clear() {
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
