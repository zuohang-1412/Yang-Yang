import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('采购只接收目录食材和限定整数，单位由目录决定', () {
    expect(foodPurchase('鸡蛋', 3), (title: '采购 · 鸡蛋 × 3 个', count: 3));
    for (final text in ['鸡蛋 私密备注', '鸡蛋\n来源', '课程', '鸡蛋×2', '孕期', '鸡蛋\u200b']) {
      expect(() => foodPurchase(text, 2), throwsStateError);
    }
    for (final amount in [-1, 0, 10000]) {
      expect(() => foodPurchase('番茄', amount), throwsStateError);
    }
    for (final food in foodUnits.keys) {
      expect(bagMatches(food, foodPurchase(food, 9999).title), isTrue);
      expect(bagMatches(food, '采购 · ${food}1份'), isTrue);
    }
  });
}
