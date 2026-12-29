import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/lock_entry.dart';

void main() {
  test('权限慢返回和后台跨过授权截止都拒绝', () async {
    var now = DateTime.utc(2026);
    final end = now.add(const Duration(seconds: 2));
    final entry = LockEntry((method, args) async => true, () => now);
    expect(
      await entry.enable(LockChoice.timer, () async {
        now = end;
        return true;
      }, until: end),
      false,
    );
    expect(await entry.enable(LockChoice.photo, () async => true), true);
    now = now.add(const Duration(minutes: 16));
    expect(await entry.consume(), isNull);
    expect(entry.choice, isNull);
  });
  test('旧动作、应用锁与点击途中失权均不可打开', () async {
    var match = false;
    final entry = LockEntry((m, a) async => m != 'consumeEntry' || match);
    await entry.enable(LockChoice.record, () async => true);
    expect(await entry.consume(), isNull);
    match = true;
    expect(
      await entry.consume(() async {
        LockEntry.revoke();
        return true;
      }),
      isNull,
    );
    expect(await entry.consume(), isNull);
  });

  test('换号撤销后迟到授权不能发通知', () async {
    final gate = Completer<bool>();
    final calls = <String>[];
    final entry = LockEntry((method, args) async {
      calls.add(method);
      return method == 'request' ? gate.future : true;
    });
    final pending = entry.enable(LockChoice.photo, () async => true);
    await Future<void>.delayed(Duration.zero);
    entry.clear();
    gate.complete(true);
    expect(await pending, false);
    expect(calls, isNot(contains('postEntry')));
    expect(entry.choice, isNull);
  });
  test('单选替换、撤权清除且只投递随机标识与状态', () async {
    final entry = LockEntry((method, args) async {
      if (method == 'postEntry') {
        expect(args.keys, unorderedEquals(['id', 'timer', 'deadline']));
      }
      return true;
    });
    for (final mode in LockChoice.values) {
      expect(await entry.enable(mode, () async => true), true);
      expect(entry.choice, mode);
    }
    expect(await entry.enable(LockChoice.record, () async => false), false);
    expect(entry.choice, isNull);
  });
  test('迟到投递不能覆盖新选择', () async {
    final gate = Completer<bool>();
    var first = true;
    final entry = LockEntry((m, a) async {
      if (m == 'postEntry' && first) {
        first = false;
        return gate.future;
      }
      return true;
    });
    final old = entry.enable(LockChoice.photo, () async => true);
    await Future<void>.delayed(Duration.zero);
    expect(await entry.enable(LockChoice.record, () async => true), true);
    gate.complete(true);
    expect(await old, false);
    expect(entry.choice, LockChoice.record);
    entry.clear();
  });
}
