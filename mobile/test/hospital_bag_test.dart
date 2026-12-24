import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  const line = (
    need: (name: '毛巾', count: 5, unit: '条'),
    stock: 3,
    packed: 2,
    mixed: false,
    pending: false,
    purchases: '[]',
  );
  test('已备与库存先核对交集，超出两边较小值时不建单', () {
    expect(bagGap(line), isNull);
    expect(bagGap(line, 0), 0);
    expect(bagGap(line, 1), 1);
    expect(bagGap(line, 2), 2);
    expect(bagGap(line, 3), isNull);
    expect(bagGap(line, -1), isNull);
  });
  test('普通、购物和补货待办都按名称阻止重复', () {
    for (final title in ['毛巾', '采购 · 毛巾 × 2 条', '采购 · 毛巾2条', '采购 · 毛巾 伴侣 2条']) {
      expect(bagMatches('毛巾', title), isTrue);
    }
    expect(bagMatches('毛巾', '采购 · 毛巾架'), isFalse);
  });
}
