import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// The conversation screen never loads preferences. Keep old, owner-scoped
// keys erasable from data retention without reading their contents.
class LegacyPreferences {
  const LegacyPreferences(this.owner, this.space);
  final String owner, space;
  static const storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static const categories = ['个人偏好', '生活习惯', '阶段目标', '家庭习惯', '临时记忆'];
  String keyFor(int index) =>
      'yangyang.development.preference.$owner.$space${index == 0 ? '' : '.c$index'}';
  Future<String?> epoch({required String key, bool renew = false}) async {
    final token = renew ? const Uuid().v4() : null;
    final value = await const MethodChannel('yangyang/epoch')
        .invokeMethod<String>('epoch', {
          'id': const Uuid().v5(Namespace.url.value, key),
          'token': ?token,
        });
    if (renew && value != token) throw const FormatException();
    return value;
  }

  Future<void> invalidate(String key) async {
    await epoch(key: key, renew: true);
    await storage.delete(key: key);
  }

  Future<int> clear(Future<bool> Function() verify) async {
    var removed = 0;
    for (var i = 0; i < categories.length; i++) {
      final key = keyFor(i);
      if (!await verify()) throw StateError('session');
      if (!await storage.containsKey(key: key)) continue;
      if (!await verify()) throw StateError('session');
      await invalidate(key);
      removed++;
    }
    return removed;
  }
}
