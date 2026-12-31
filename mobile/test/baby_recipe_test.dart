import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/food_trial.dart';

void main() {
  test('阶段、食材和质地取交集，来源可查', () {
    expect(
      recipes.where((r) => r.accepts('7–9个月', '胡萝卜', '压碎')).single.source,
      contains('www.nhs.uk/'),
    );
    expect(recipes.where((r) => r.accepts('6个月起', '胡萝卜', '细泥')), isEmpty);
    expect(recipes.where((r) => r.accepts('', '', '')), hasLength(3));
  });
  test('只按实际食材全名核对，原话可另搜', () {
    const t = FoodTrial('西兰花泥', '胡萝卜、大米', '西兰花换掉了');
    final saved = FoodTrial.read(t.note)!;
    expect(saved.matches('西兰花'), isTrue);
    expect(saved.ate('西兰花'), isFalse);
    expect(saved.ate('米'), isFalse);
    expect(saved.ate('大米'), isTrue);
  });
}
