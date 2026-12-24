import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// No bundled model or automatic provider selection. A future opt-in adapter
// must check device support, language and available resources before generation.
final localDraftProvider = Provider<MethodChannel?>((_) => null);

class LocalDraft {
  LocalDraft(this.adapter);
  final MethodChannel? adapter;
  Completer<void>? _interrupt;

  Future<bool> ready() async {
    try {
      return await adapter
              ?.invokeMethod<bool>('available')
              .timeout(const Duration(seconds: 3)) ==
          true;
    } catch (_) {
      return false;
    }
  }

  void cancel() {
    _interrupt?.complete();
    _interrupt = null;
  }

  Future<String?> generate(String approved, bool Function() current) async {
    cancel();
    final stop = _interrupt = Completer<void>();
    try {
      if (!current() || !await ready() || stop.isCompleted || !current()) {
        return null;
      }
      final draft = await Future.any([
        adapter!
            .invokeMethod<String>('reply', approved)
            .timeout(const Duration(seconds: 30)),
        stop.future.then<String?>((_) => null),
      ]);
      return current() && !stop.isCompleted ? draft?.trim() : null;
    } catch (_) {
      return null;
    } finally {
      if (identical(_interrupt, stop)) _interrupt = null;
    }
  }
}
