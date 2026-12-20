import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One writer per simulated grant, shared by both assistant entry points.
class ActionPermission extends ChangeNotifier {
  ActionPermission._(this.key) {
    _read();
  }
  static final _instances = <String, ActionPermission>{};
  static ActionPermission forGrant(List<String?> scope) {
    final key =
        'yangyang.development.action.${base64Url.encode(utf8.encode(jsonEncode(scope)))}';
    return _instances.putIfAbsent(key, () => ActionPermission._(key));
  }

  @visibleForTesting
  static void reopen() {
    for (final item in _instances.values) {
      item._timer?.cancel();
    }
    _instances.clear();
  }

  static const _store = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  final String key;
  final history = <String>[];
  int version = 0;
  String state = '有效';
  bool pending = true, failed = false;
  DateTime? deadline;
  Timer? _timer;

  bool get expired => deadline != null && !DateTime.now().isBefore(deadline!);
  bool get allowed => !pending && !failed && state == '有效' && !expired;

  Future<void> _read() async {
    try {
      final raw = await _store.read(key: key);
      if (raw != null) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        state = data['state'] as String;
        history.addAll((data['history'] as List).cast<String>());
        if (data['until'] != null) {
          deadline = DateTime.parse(data['until'] as String);
        }
      }
    } catch (_) {
      failed = true;
    }
    _finish();
  }

  void _finish() {
    pending = false;
    if (!failed && deadline != null) {
      if (expired) {
        change('已到期');
        return;
      }
      _timer = Timer(deadline!.difference(DateTime.now()), () => change("已到期"));
    }
    notifyListeners();
  }

  Future<void> change(String next, {Duration? duration}) async {
    if (pending || failed) return;
    version++;
    pending = true;
    _timer?.cancel();
    state = next;
    deadline = duration == null ? null : DateTime.now().add(duration);
    final reason = duration != null
        ? '设置限时'
        : next == '有效'
        ? '重核通过，重新授权'
        : '$next，原预览与排队操作失效';
    history.insert(
      0,
      '${DateTime.now().toString().split('.').first} · $reason',
    );
    notifyListeners();
    try {
      await _store.write(
        key: key,
        value: jsonEncode({
          'state': state,
          'until': deadline?.toIso8601String(),
          'history': history,
        }),
      );
    } catch (_) {
      failed = true;
    }
    _finish();
  }
}
