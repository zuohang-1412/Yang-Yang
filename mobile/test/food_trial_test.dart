import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/food_trial.dart';

void main() {
  test('辅食按名称、食材和观察查原话，餐桌照和普通备注不混入', () {
    const trial = FoodTrial('南瓜粥', '南瓜、大米', '先闻了闻，吃了两口。');
    final saved = FoodTrial.read(trial.note);
    expect(FoodTrial.read('辅食 · 南瓜粥\n食材 · 大米\n观察 · 原话'), isNull);
    expect(
      FoodTrial.meals([(id: 'a', mergedInto: ''), (id: 'b', mergedInto: 'a')]),
      1,
    );
    expect(FoodTrial.meals([(id: 'b', mergedInto: 'a')]), 1);
    expect(saved?.observation, trial.observation);
    for (final q in ['南瓜', '大米', '闻了闻']) {
      expect(saved?.matches(q), true);
    }
    expect(saved?.matches('苹果'), false);
    expect(FoodTrial.read('餐桌照 · 南瓜粥'), isNull);
    expect(FoodTrial.read(const FoodTrial('粥', '', '观察').note), isNull);
  });
}
