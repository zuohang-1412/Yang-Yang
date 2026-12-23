import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/transport.dart';

enum ChatProvider {
  siliconFlow(
    '硅基流动',
    'https://api.siliconflow.cn/v1',
    'deepseek-ai/DeepSeek-V4.1-Flash',
  );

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

  static Future<void> eraseFor(String owner) async {
    for (final service in ChatProvider.values) {
      await storage.delete(key: slot(owner, service));
    }
  }
}
