import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/subscription_calendar.dart';

void main() {
  test('按账户和账期匹配，跨月补记只计付款月，一期一笔', () {
    final p = Subscription(DateTime(2026, 11), 7200, 1, account: '甲');
    expect(p.matches('月刊', '月刊#乙', 202611), false);
    expect(p.matches('月刊', '月刊#甲', 202611), true);
    expect(p.matches('月刊', '月刊#甲', 202613), false);
    final q = p.confirm(
      'a',
      202612,
      7300,
      period: 202611,
      original: 'USD 10.01',
    );
    final r = Subscription.read(
      jsonDecode(jsonEncode(q.pause(DateTime(2026)).resume())),
    );
    expect(r.originals['a'], 'USD 10.01');
    expect(r.confirm('b', 202612, 7400, period: 202611).paid(202612), 7300);
    final retry = r.confirm(
      'a',
      202701,
      9900,
      period: 202612,
      original: 'JPY 100',
    );
    expect(retry.periodOf('a'), 202611);
    expect(retry.originals['a'], 'USD 10.01');
    expect(retry.payments['a'], [202612, 7300]);
    expect(r.paid(202612), 7300);
    expect(r.confirm('b', 202612, 7400).paid(202612), 14700);
    expect(r.confirm('a', 0, 0).originals, isEmpty);
  });
  test('旧流水仍按付款月读取，代号与跨月后缀分隔', () {
    final p = Subscription.read({
      'anchor': '2026-01-01',
      'months': 1,
      'cents': 7200,
      'payments': {
        'old': [202612, 7200],
      },
    });
    expect(p.periodOf('old'), 202612);
    expect(p.paid(202612), 7200);
    expect(p.billingMonth('月刊', '月刊#202611', 202612), 0);
    expect(p.billingMonth('月刊', '月刊##202611', 202612), 202611);
  });
  test('旧名称歧义、跨订阅付款和历史年费错月均拒绝', () {
    final old = Subscription(DateTime(2026, 11), 7200, 12);
    final other = old.confirm('taken', 202511, 7100);
    expect(other.conflicts('月刊#甲', '月刊#甲', 202612, 'new'), isTrue);
    expect(other.conflicts('旧服务', '月刊#甲', 202612, 'taken'), isTrue);
    expect(other.conflicts('旧服务', '月刊#甲', 202612, 'new'), isFalse);
    expect(other.confirm('bad', 202612, 7300, period: 202610).payments.keys, [
      'taken',
    ]);
    expect(other.paid(202511), 7100);
    expect(other.aligned(202611), isTrue);
  });
  test('原币小数位严格校验，不做浮点换算', () {
    expect(originalAmount('USD', '1.001'), isNull);
    expect(originalAmount('JPY', '1.1'), isNull);
    expect(originalAmount('KWD', '0.001'), 'KWD 0.001');
    expect(originalAmount('EUR', '0'), isNull);
  });
}
