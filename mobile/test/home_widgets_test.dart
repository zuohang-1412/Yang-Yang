import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/home_widgets.dart';

void main() {
  final now = DateTime(2026, 12, 31, 23, 58);
  test('只传数字，跨日立即过期', () {
    expect(widgetSummary(now, 3, 0), {
      'today': 3,
      'days': 0,
      'expires': DateTime(2027).millisecondsSinceEpoch,
    });
    expect(widgetSummary(DateTime(2027), 0, null), {
      'today': 0,
      'expires': DateTime(2027, 1, 1, 0, 15).millisecondsSinceEpoch,
    });
  });
  test('撤权清空后旧请求不能回填或跳转', () async {
    final writes = <Map<String, int>>[];
    final gate = WidgetGate(writes.add);
    final pending = Completer<Map<String, int>>();
    final result = gate.refresh(() => pending.future, () => true);
    gate.clear();
    pending.complete(widgetSummary(now, 2, 4));
    expect(await result, isFalse);
    expect(writes, [<String, int>{}]);
  });

  for (final before in [true, false]) {
    test('已有摘要在读取${before ? "前" : "中"}失权时清空', () async {
      final writes = <Map<String, int>>[];
      final gate = WidgetGate(writes.add);
      final data = widgetSummary(now, 2, 4);
      await gate.refresh(() async => data, () => true);
      var allowed = !before;
      expect(
        await gate.refresh(() async {
          expect(before, isFalse);
          allowed = false;
          return data;
        }, () => allowed),
        isFalse,
      );
      expect(writes, [data, <String, int>{}]);
    });
  }
  test('未开启应用锁时切换账号，旧请求不能清空新摘要', () async {
    final writes = <Map<String, int>>[];
    final gate = WidgetGate(writes.add);
    final pending = Completer<Map<String, int>>();
    var current = true;
    final result = gate.refresh(() => pending.future, () => current);
    current = false;
    gate.clear();
    final data = widgetSummary(now, 8, null);
    await gate.refresh(() async => data, () => true);
    pending.complete(widgetSummary(now, 2, 4));
    expect(await result, isFalse);
    expect(writes, [<String, int>{}, data]);
  });

  test('断网只发过期标记，旧离线响应不能覆盖下一会话', () async {
    final writes = <Map<String, int>>[];
    final gate = WidgetGate(writes.add);
    final pending = Completer<Map<String, int>>();
    final old = gate.refresh(() => pending.future, () => true);
    expect(
      await gate.refresh(() async => throw const WidgetOffline(), () => true),
      isFalse,
    );
    expect(writes.single, {'expires': 1});
    final fresh = widgetSummary(now, 1, null);
    await gate.refresh(() async => fresh, () => true);
    pending.completeError(const WidgetOffline());
    expect(await old, isFalse);
    expect(writes.last, fresh);
  });
}
