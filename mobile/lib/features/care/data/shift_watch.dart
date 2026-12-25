import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/transport.dart';

// One foreground reader per route. A user operation invalidates any older read.
class ShiftWatch {
  ShiftWatch(this.live, this.read, this.close, this.hide) {
    _schedule();
  }
  final bool Function() live;
  final Future<void> Function(int) read;
  final VoidCallback close, hide;
  Timer? _timer;
  int _epoch = 0;
  bool _stopped = false;
  final seen = ShiftEvents();
  DateTime? last;
  bool stale = false;
  String notice = '';

  void invalidate() => _epoch++;
  bool accepts(int epoch) => !_stopped && epoch == _epoch && live();
  void cancel() {
    _stopped = true;
    _timer?.cancel();
  }

  void sync(Iterable<String> keys, {bool notify = false}) {
    final changed = seen.update(keys);
    last = DateTime.now();
    notice = notify && changed ? '有新实记，请核对' : '';
    stale = false;
  }

  void disconnect() {
    stale = true;
    notice = '';
  }

  void _schedule() {
    if (!_stopped) _timer = Timer(const Duration(seconds: 5), _check);
  }

  Future<void> _check() async {
    final epoch = _epoch;
    try {
      if (accepts(epoch)) await read(epoch);
    } on ApiFailure catch (e) {
      if (!accepts(epoch)) return;
      if (e.code == 'network') {
        disconnect();
        hide();
      } else {
        close();
      }
    } catch (_) {
      // Corrupt local data or a failed secure read cannot establish access.
      if (accepts(epoch)) close();
    } finally {
      _schedule();
    }
  }

  Widget status() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (last != null) Text('最近同步 · ${last.toString().split('.').first}'),
      if (stale) const Text('网络不可用，信息可能过期。重连后先核对授权、重复记录和未发送草稿。'),
      if (notice.isNotEmpty) Semantics(liveRegion: true, child: Text(notice)),
    ],
  );
}

class ShiftEvents {
  final _seen = <String>{};
  bool _initialized = false;
  bool update(Iterable<String> keys) {
    final before = _seen.length;
    _seen.addAll(keys);
    final changed = _initialized && before != _seen.length;
    _initialized = true;
    return changed;
  }
}
