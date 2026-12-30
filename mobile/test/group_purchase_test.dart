import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/group_purchase.dart';

import 'dart:convert';

void main() {
  test('两家按片，半分给实付方，全部余数守恒', () {
    final g = GroupPurchase(9000, 60, 40);
    expect([g.mine, g.other], [6000, 3000]);
    expect(GroupPurchase(101, 2, 1).mine, 51);
    for (var i = 1; i < 60; i++) {
      final a = GroupPurchase(9999999999, 60, i);
      expect(a.mine + a.other, a.paid);
      expect((a.mine * 60 - i * a.paid).abs(), lessThanOrEqualTo(30));
    }
    expect(jsonDecode(g.payload), [9000, 60, 40]);
  });
  test('拒绝越界、异常类型和附加字段', () {
    for (final s in [
      '[0,60,40]',
      '[90,0,0]',
      '[90,60,-1]',
      '[90,60,60]',
      '[90,60,61]',
      '[90,60,0]',
      '[90,60,2.5]',
      '[90,60,40,"private"]',
      '[90,1000000000,2]',
    ]) {
      expect(() => GroupPurchase.read(s), throwsFormatException);
    }
  });
}
