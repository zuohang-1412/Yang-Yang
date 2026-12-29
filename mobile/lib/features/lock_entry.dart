import 'dart:async';

import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

enum LockChoice { countdown, photo, record, timer }

typedef EntryCall = Future<bool> Function(String, Map<String, Object>);

Future<bool> _native(String method, Map<String, Object> args) async {
  return await const MethodChannel('yangyang/reminders')
          .invokeMethod<bool>(method, args) ??
      false;
}

/// The OS gets an opaque, single-use handle. The destination stays on its route.
class LockEntry {
  LockEntry([this.call = _native, this.now = DateTime.now]);
  final EntryCall call;
  final DateTime Function() now;
  late DateTime deadline;
  bool valid(String id) {
    if (_id != id) return false;
    if (now().isBefore(deadline)) return true;
    clear();
    return false;
  }

  static LockEntry? _owner;
  static void revoke() => _owner?.clear();
  String? _id;
  LockChoice? choice;
  Timer? _expiry;
  void Function()? onClear;

  Future<bool> _send(
    String method,
    String id, [
    Map<String, Object> extra = const {},
  ]) async {
    try {
      return await call(method, {'id': id, ...extra});
    } catch (_) {
      return false;
    }
  }

  void clear() {
    final id = _id;
    if (id == null) return;
    _id = null;
    if (_owner == this) _owner = null;
    _expiry?.cancel();
    choice = null;
    unawaited(_send('removeEntry', id));
    onClear?.call();
  }

  Future<bool> enable(
    LockChoice selected,
    Future<bool> Function() verify, {
    DateTime? until,
  }) async {
    _owner?.clear();
    _owner = this;
    final id = _id = const Uuid().v4();
    try {
      if (!await _send('request', id) ||
          _id != id ||
          !await verify() ||
          _id != id) {
        return false;
      }
      final timer = selected == LockChoice.timer;
      final max = timer ? 60000 : 900000;
      final start = now();
      final ttl = (until?.difference(start).inMilliseconds ?? max).clamp(
        0,
        max,
      );
      deadline = start.add(Duration(milliseconds: ttl));
      if (ttl == 0) return false;
      _expiry = Timer(Duration(milliseconds: ttl), clear);
      final posted = await _send('postEntry', id, {
        'timer': timer,
        'deadline': deadline.millisecondsSinceEpoch,
      });
      if (!valid(id) || !posted) {
        await _send('removeEntry', id);
        return false;
      }
      choice = selected;
      return true;
    } catch (_) {
      return false;
    } finally {
      if (_id == id && choice == null) clear();
    }
  }

  Future<LockChoice?> consume([Future<bool> Function()? verify]) async {
    final id = _id;
    if (id == null || choice == null || !valid(id)) return null;
    if (!await _send('authorized', id)) {
      if (id == _id) clear();
      return null;
    }
    if (!valid(id) || !await _send('consumeEntry', id) || !valid(id)) {
      return null;
    }
    try {
      if (verify != null && !await verify()) {
        if (id == _id) clear();
        return null;
      }
    } catch (_) {
      if (id == _id) clear();
      return null;
    }
    if (!valid(id)) return null;
    final result = choice;
    clear();
    return result;
  }
}
