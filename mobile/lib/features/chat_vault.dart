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
    await Future.wait(
      ChatProvider.values.map((service) {
        final key = slot(owner, service);
        return access(key).erase(key);
      }),
    );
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
